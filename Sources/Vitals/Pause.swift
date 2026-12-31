import Darwin
import Foundation

/// A process for sure. A process number alone could belong to something else by now; together with its start time it can't.
struct ProcessRef: Codable, Hashable {
    var pid: pid_t
    var start: UInt64            // microseconds since 1970

    init(pid: pid_t, start: UInt64) { self.pid = pid; self.start = start }

    /// The process that has this number right now.
    init?(pid: pid_t) {
        guard let info = Self.info(of: pid) else { return nil }
        self.init(pid: pid, start: Self.start(info))
    }

    /// Still there, and still the same one.
    var isAlive: Bool { Self.info(of: pid).map(Self.start) == start }

    static func start(_ info: proc_bsdinfo) -> UInt64 { UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec) }

    /// The name and the parent of any process, also of one that belongs to another user or that just ended.
    static func brief(_ pid: pid_t) -> (name: String, parent: pid_t)? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 1, &info, size) == size else { return nil }
        return (withUnsafeBytes(of: &info.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }, pid_t(info.pbsi_ppid))
    }

    static func info(of pid: pid_t) -> proc_bsdinfo? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_status != UInt32(SZOMB) else { return nil }
        return bsd
    }
}

/// Freezes the commands a chat started and lets them go on later from the exact same spot (SIGSTOP and SIGCONT).
/// Nothing is closed, and the chat itself keeps running, so you can still read it and type.
///
/// A chat waits only so long for a command before it gives up on it, so a pause ends by itself after five minutes. What is
/// paused is also written to a file: when Vitals quits, is restarted or crashes, everything goes on by itself.
final class PauseKeeper: ObservableObject {
    static let shared = PauseKeeper()
    static let limit: TimeInterval = 5 * 60

    struct Pause: Codable, Identifiable {
        var id: pid_t               // the chat's own process, which keeps running
        var name: String
        var since: Date
        var processes: [ProcessRef]
        var until: Date { since.addingTimeInterval(PauseKeeper.limit) }
        /// "4 min", "50 s": how long until it goes on by itself.
        var left: String {
            let seconds = Int(max(0, until.timeIntervalSinceNow).rounded(.up))
            return seconds > 60 ? "\((seconds + 59) / 60) min" : "\(seconds) s"
        }
    }

    @Published private(set) var pauses: [Pause] = []
    private let file: URL
    private let disk = DispatchQueue(label: "vitals.pause", qos: .userInitiated)

    init(file: URL = HistoryStore.folder.appendingPathComponent("paused.json")) { self.file = file }

    func pause(of session: ClaudeSession) -> Pause? { pauses.first { $0.id == session.pid } }

    /// The commands worth pausing. Not the helpers the chat needs to answer (MCP servers), unless one of them is the heavy
    /// part, and not servers that just wait.
    static func work(of session: ClaudeSession) -> [ClaudeTask] {
        session.tasks.filter { $0.isHelper ? $0.cpu >= 5 : $0.age <= 300 || $0.cpu >= 0.1 }
    }

    /// The part of it that a pause really stops: not a commit and the tests it runs first.
    private static func pausable(_ session: ClaudeSession) -> [ClaudeTask] { work(of: session).filter { !$0.isLocked } }

    /// What a pause gives back, in percent of the processor.
    static func gain(_ session: ClaudeSession) -> Double { pausable(session).reduce(0) { $0 + $1.cpu - ($1.locked ?? 0) } }

    /// Something that would make a difference. To stop a small server next to a commit that runs all the tests helps nobody.
    static func canPause(_ session: ClaudeSession) -> Bool {
        !pausable(session).isEmpty && gain(session) >= work(of: session).reduce(0) { $0 + ($1.locked ?? 0) } / 2
    }

    func pause(_ session: ClaudeSession) {
        guard pause(of: session) == nil else { return }
        let frozen = Self.freeze(Self.pausable(session).flatMap(\.processes), of: session.pid)
        guard !frozen.isEmpty else { return }
        pauses.append(Pause(id: session.pid, name: session.name, since: Date(), processes: frozen))
        save()
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + Self.limit) { [weak self] in self?.endOverdue() }
    }

    func resume(_ id: pid_t) {
        guard let i = pauses.firstIndex(where: { $0.id == id }) else { return }
        Self.thaw(pauses[i].processes)
        pauses.remove(at: i)
        save()
    }

    func resumeAll() {
        guard !pauses.isEmpty else { return }
        pauses.forEach { Self.thaw($0.processes) }
        pauses.removeAll()
        save()
        disk.sync {}                 // on the way out: the file has to be gone before we are
    }

    /// Whatever an earlier Vitals left frozen goes on now. Called at start, and by the guard.
    func resumeLeftovers() {
        guard let data = try? Data(contentsOf: file) else { return }
        if let left = try? JSONDecoder().decode([Pause].self, from: data) { left.forEach { Self.thaw($0.processes) } }
        try? FileManager.default.removeItem(at: file)
    }

    private func endOverdue() { pauses.filter { $0.until <= Date() }.forEach { resume($0.id) } }

    /// After each look at the processes: heavy new commands of a paused chat wait too, and a pause ends when its work is gone.
    func check(sessions: [ClaudeSession]) {
        guard !pauses.isEmpty else { return }
        endOverdue()
        var next: [Pause] = []
        for var pause in pauses {
            pause.processes.removeAll { !$0.isAlive }
            if let session = sessions.first(where: { $0.pid == pause.id }) {
                let known = Set(pause.processes)
                // Small commands may pass: a chat that can still look around doesn't get confused.
                let new = Self.pausable(session).filter { $0.cpu >= 2 || $0.memory >= 500 << 20 }.flatMap(\.processes).filter { !known.contains($0) }
                if !new.isEmpty { pause.processes += Self.freeze(new, of: session.pid).filter { !known.contains($0) } }
            }
            if !pause.processes.isEmpty { next.append(pause) }
        }
        if next.map(\.processes) != pauses.map(\.processes) {
            pauses = next
            save()
        }
    }

    // MARK: Signals

    /// These hold locks that others wait for, and they wait for what they started: a commit for its hook. So they go on, with
    /// everything below them.
    static let locks: Set<String> = ["git", "ssh", "sshd", "sudo", "postgres", "mysqld", "redis-server", "mongod"]
    /// Somebody's only way in. They go on, what runs in them does not.
    private static let doors: Set<String> = ["tmux", "screen", "login"]

    /// Stops the processes and everything below them. Parents first, so they can't start more children meanwhile,
    /// then another look for children that were just being started. `chat`: the agent they work for.
    static func freeze(_ targets: [ProcessRef], of chat: pid_t) -> [ProcessRef] {
        var done: [ProcessRef] = []
        var seen: Set<pid_t> = [chat, getpid()]
        for _ in 0..<4 {
            var queue = targets.filter { $0.isAlive && !isBelowLock($0.pid, of: chat) }.map(\.pid) + done.flatMap { children(of: $0.pid) }
            for pid in queue where locks.contains(name(pid)) { seen.formUnion(tree(pid)) }
            var found = false
            var i = 0
            while i < queue.count {
                let pid = queue[i]
                i += 1
                guard pid > 1, seen.insert(pid).inserted else { continue }
                let name = name(pid)
                if locks.contains(name) { seen.formUnion(tree(pid)); continue }
                guard let info = ProcessRef.info(of: pid) else { continue }
                queue += children(of: pid)
                if info.pbi_status == UInt32(SSTOP) || doors.contains(name) { continue }          // you paused it yourself (Control Z)
                guard Darwin.kill(pid, SIGSTOP) == 0 else { continue }                            // another user's process: leave it
                done.append(ProcessRef(pid: pid, start: ProcessRef.start(info)))
                found = true
            }
            if !found { break }
        }
        return done
    }

    /// Children first, so a parent that wakes up finds them already running.
    static func thaw(_ processes: [ProcessRef]) {
        for process in processes.reversed() where process.isAlive { Darwin.kill(process.pid, SIGCONT) }
    }

    private static func name(_ pid: pid_t) -> String { ProcessRef.brief(pid)?.name ?? "" }

    /// A program with a lock started it, or something above it. sudo belongs to another user, so it is never a target itself.
    private static func isBelowLock(_ pid: pid_t, of chat: pid_t) -> Bool {
        var up = pid, hops = 0
        while up > 1, up != chat, hops < 64, let brief = ProcessRef.brief(up) {
            if locks.contains(brief.name) { return true }
            up = brief.parent
            hops += 1
        }
        return false
    }

    /// A process and everything below it.
    private static func tree(_ pid: pid_t) -> Set<pid_t> {
        var all: Set<pid_t> = [pid], queue = [pid]
        while let next = queue.popLast() { for child in children(of: next) where all.insert(child).inserted { queue.append(child) } }
        return all
    }

    static func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 512)
        let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(0, count))).filter { $0 > 1 }
    }

    /// Written down at once, in the background: on a Mac that is swapping, one write can take a while, and the panel must
    /// not wait for it. The guard wakes everything up again should Vitals crash.
    private func save() {
        let now = pauses
        Guard.need(.pause, !now.isEmpty)
        disk.async { [weak self, file] in
            if now.isEmpty {
                try? FileManager.default.removeItem(at: file)
            } else if (try? JSONEncoder().encode(now).write(to: file, options: .atomic)) == nil {
                // A full disk. Without the list nobody could wake them up after a crash, so nothing is paused then.
                DispatchQueue.main.async { self?.resumeAll() }
            }
        }
    }
}

/// A second, tiny Vitals that puts back what this one would leave behind if it crashed or hung: work that is paused, and a
/// lid that no longer puts the Mac to sleep. It runs only while there is something to put back, and listens on a line that
/// Vitals says "still here" on. The line ends when Vitals does, however that happens.
enum Guard {
    enum Reason { case lid, pause }

    private static let queue = DispatchQueue(label: "vitals.guard", qos: .userInitiated)
    private static var reasons: Set<Reason> = []
    private static var process: Process?
    private static var line: Pipe?
    private static var beatAt: TimeInterval = 0
    /// So long without a word, awake, means Vitals hangs.
    private static let patience: TimeInterval = 180

    static func need(_ reason: Reason, _ on: Bool) { queue.async { set(reason, on) } }

    /// The same, but waits until the guard is there. False if it can't be started.
    static func start(_ reason: Reason) -> Bool { queue.sync { set(reason, true); return process?.isRunning == true } }

    private static func set(_ reason: Reason, _ on: Bool) {
        if on { reasons.insert(reason) } else { reasons.remove(reason) }
        if reasons.isEmpty {
            process?.terminate()
            (process, line) = (nil, nil)
        } else if process?.isRunning != true, let binary = Bundle.main.executableURL {
            let p = Process(), pipe = Pipe()
            p.executableURL = binary
            p.arguments = ["--guard"]
            p.standardInput = pipe
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            let end = pipe.fileHandleForWriting.fileDescriptor
            _ = fcntl(end, F_SETNOSIGPIPE, 1)
            _ = fcntl(end, F_SETFL, O_NONBLOCK)              // never wait for the guard
            do { try p.run(); (process, line) = (p, pipe) } catch { (process, line) = (nil, nil) }
        }
    }

    /// "Still here, and still minding the rules." Said after every check; one word in ten seconds is enough.
    static func beat() {
        queue.async {
            let now = ProcessInfo.processInfo.systemUptime
            guard let line, now - beatAt >= 9.9 else { return }
            beatAt = now
            var word: UInt8 = 1
            _ = write(line.fileHandleForWriting.fileDescriptor, &word, 1)
        }
    }

    /// What the guard itself does. It sleeps almost all of the time.
    static func watch() -> Never {
        setsid()                                             // launchd ends everything in the group of a job that ends
        signal(SIGHUP, SIG_IGN)
        func putBack() {
            PauseKeeper.shared.resumeLeftovers()
            LidSleep.restoreLeftovers()
            UserDefaults.standard.synchronize()
        }
        var line = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        var words = [UInt8](repeating: 0, count: 64)
        var heard = ProcessInfo.processInfo.systemUptime, isLost = false        // a clock that stands still while the Mac sleeps
        while true {
            if poll(&line, 1, 30_000) > 0 {
                guard read(STDIN_FILENO, &words, words.count) > 0 else { break }             // Vitals is gone
                (heard, isLost) = (ProcessInfo.processInfo.systemUptime, false)
            } else if !isLost, ProcessInfo.processInfo.systemUptime - heard > patience {
                isLost = true                                // should it wake up again, it flips the switch itself
                putBack()
            }
        }
        putBack()
        exit(0)
    }
}
