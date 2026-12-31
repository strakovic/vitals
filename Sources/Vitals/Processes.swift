import AppKit
import Darwin
import Foundation

/// One app's share of the machine: every process it is responsible for, added up.
struct AppUsage: Identifiable {
    var id: String
    var name: String
    var cpu: Double = 0          // percent of the whole chip (all cores together)
    var gpu: Double = 0          // percent of the GPU
    var memory: UInt64 = 0       // physical footprint, bytes
    var watts: Double = 0        // energy the kernel attributes to it
    var written: Double = 0      // bytes per second to the disk
    var processes = 0
    /// Programs it runs that are not a part of it, like the shell in a Terminal window.
    var strangers = 0
    var own: [ProcessRef] = []   // its processes that run as this user, which we are allowed to stop
    /// A coding agent, whose chats are listed one by one under it.
    var tool: AITool?
    /// The app itself runs, not only a widget or another small part of it.
    var isOpen = true
    var isAgent: Bool { tool != nil }
    /// macOS's own background work, all in one row.
    var isSystem: Bool { id == ProcessScanner.systemKey }
}

/// The coding agents Vitals recognises. Claude Code reports its own sessions; the others are found
/// by their process while they run.
enum AITool: String, CaseIterable {
    case claudeCode, codex, gemini, aider, opencode, amp, goose, cursorAgent, copilot, qwen, crush

    var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .aider: "Aider"
        case .opencode: "OpenCode"
        case .amp: "Amp"
        case .goose: "Goose"
        case .cursorAgent: "Cursor Agent"
        case .copilot: "Copilot CLI"
        case .qwen: "Qwen Code"
        case .crush: "Crush"
        }
    }

    /// Executable names (or script names under node, bun or python) that mean this tool.
    static let executables: [String: AITool] = [
        "codex": .codex, "gemini": .gemini, "gemini-cli": .gemini, "aider": .aider, "opencode": .opencode,
        "amp": .amp, "goose": .goose, "cursor-agent": .cursorAgent, "copilot": .copilot, "qwen": .qwen, "crush": .crush,
    ]
}

/// A running agent session (Claude Code, Codex, Gemini CLI...) and the work it is doing right now.
struct ClaudeSession: Identifiable {
    var id: pid_t { pid }
    var pid: pid_t
    var name: String
    var status: String           // busy, idle, ...
    var folder: String
    var startedAt: Date?
    var cpu: Double = 0
    var gpu: Double = 0
    var memory: UInt64 = 0
    var watts: Double = 0
    var tasks: [ClaudeTask] = []
    var tool: AITool = .claudeCode
    /// Claude Code's id for this chat; stays the same when the chat is closed and opened again.
    var chat = ""
    /// When it stopped talking. Only Claude Code tells.
    var idleSince: Date?
    /// The app whose window the chat is in, like Terminal. Closing that would end the chat.
    var host: String?
    /// The agent's own process, known after the first look at the processes.
    var process: ProcessRef?
    var isBusy: Bool { status == "busy" }
    /// Busy, or done talking while something it started still runs: a build, a render, a job on another computer that it
    /// looks after. A command that only waits counts for two hours, one that does a little now and then for twelve, and one
    /// that keeps a small part of a core busy for a day, or a forgotten server would keep the Mac awake for ever. Real work,
    /// half a core and more, counts for as long as it runs.
    var isWorking: Bool {
        let quiet = idleSince.map { Date().timeIntervalSince($0) / 3600 } ?? .infinity
        return isBusy || tasks.contains {
            !$0.isHelper && ($0.cpu >= 5 || ($0.cpu >= 0.5 && (quiet < 24 || idleSince == nil)) || ($0.cpu >= 0.03 && quiet < 12)
                || (!$0.isDetached && quiet < 2))
        }
    }
}

/// A process a Claude session started: a shell command, a build, a server.
struct ClaudeTask: Identifiable {
    var id: pid_t { pid }
    var pid: pid_t
    var command: String
    var cpu: Double
    var memory: UInt64
    var age: TimeInterval
    var processes: [ProcessRef] = []       // the task and everything it started
    /// Part of the agent itself, like an MCP server. An agent runs those in its own process group and gives every command
    /// a group of its own.
    var isHelper = false
    /// It runs on its own: the command that started it is long over.
    var isDetached = false
    /// Set when a program in it holds a lock that others wait for, like git: so much of its work is that program's, or was
    /// started by it. A pause leaves this alone (see PauseKeeper).
    var locked: Double?
    /// Nothing is left that a pause could stop.
    var isLocked: Bool { locked.map { cpu - $0 < 2 } ?? false }
}

/// Walks every process, works out which app (or Claude session) owns it, and turns
/// cumulative counters into rates between calls.
final class ProcessScanner {
    /// What a process has used since it started, in nanoseconds.
    private struct Sample {
        var start: UInt64, parent: pid_t = 0
        var own: UInt64 = 0
        /// The work of everything it started that has ended. macOS hands that on to the parent.
        var ended: UInt64 = 0
        var energy: UInt64 = 0, gpu: UInt64 = 0, written: UInt64 = 0
    }
    private struct Identity {
        var start: UInt64, path: String, name: String
        let app: String?                // the app it is part of
        let isPart: Bool                // a widget or the like
        let isMain: Bool                // the program that is the app

        init(start: UInt64, path: String, name: String) {
            (self.start, self.path, self.name) = (start, path, name)
            app = ProcessScanner.appBundle(in: path)
            isPart = path.contains(".appex/")
            let inside = app.map { path.dropFirst($0.count) } ?? ""
            // An iPad app on a Mac sits in a wrapper of its own, and one that Xcode starts has the program right inside.
            isMain = !isPart && (inside.hasPrefix("/Contents/MacOS/") || (inside.hasPrefix("/Wrapper/") && !inside.contains("/PlugIns/")) || inside.lastIndex(of: "/") == inside.startIndex)
        }
    }

    private var samples: [pid_t: Sample] = [:]
    private var hiddenGpu: [pid_t: UInt64] = [:]
    private var identities: [pid_t: Identity] = [:]
    private var commandLines: [pid_t: (UInt64, String)] = [:]
    private var groupOf: [pid_t: (start: UInt64, group: (key: String, name: String))] = [:]
    /// Engines inside an app: when each one last ran a command for a chat, and where.
    private var engines: [pid_t: (start: UInt64, at: TimeInterval, folder: String)] = [:]
    /// A chat thinks and waits for you between two commands. So long after the last one it is over.
    var engineRest: TimeInterval = 30 * 60
    /// Programs of other users. macOS tells their names and parents, and nothing else.
    private var strangers: [pid_t: String] = [:]
    /// Widgets and the like whose app is closed, from the last scan.
    private(set) var parts: [AppPart] = []
    private var lastScan: TimeInterval = 0
    private var lastScanAt: UInt64 = 0           // the same moment on the clock of start times
    private let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))

    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private let responsible: Responsible? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: Responsible.self)
    }()

    /// `busy` is how much of the chip was used since the last look, in percent.
    func scan(gpuTimes: [pid_t: UInt64], sessions: [ClaudeSession], busy: Double) -> (apps: [AppUsage], sessions: [ClaudeSession]) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = lastScan > 0 ? now - lastScan : 0, since = lastScanAt
        lastScan = now
        lastScanAt = UInt64(Date().timeIntervalSince1970 * 1_000_000)

        // 1. Every pid with its parent, start time and counters. macOS only shows us the programs of this user.
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return ([], sessions) }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        pids = Array(pids.prefix(Int(max(0, filled))))

        struct Live { var pid: pid_t; var ppid: pid_t; var group: pid_t; var uid: uid_t; var start: UInt64; var cpu: Double; var memory: UInt64; var watts: Double; var gpu: Double; var written: Double }
        var live: [pid_t: Live] = [:]
        var nextSamples: [pid_t: Sample] = [:]
        let wallNanos = elapsed * 1e9
        func nanos(_ ticks: UInt64) -> UInt64 { UInt64(Double(ticks) * machToNanos) }
        /// Share of the whole chip, so apps add up to the CPU gauge.
        func share(_ work: Double) -> Double { work / wallNanos * 100 / cores }
        var inherited: [pid_t: Double] = [:]

        for pid in pids where pid > 0 {
            var bsd = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) == Int32(MemoryLayout<proc_bsdinfo>.size) else { continue }
            let start = UInt64(bsd.pbi_start_tvsec) * 1_000_000 + UInt64(bsd.pbi_start_tvusec)
            var usage = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard ok == 0 else { continue }
            let sample = Sample(start: start, parent: pid_t(bsd.pbi_ppid), own: nanos(usage.ri_user_time + usage.ri_system_time),
                                ended: nanos(usage.ri_child_user_time + usage.ri_child_system_time), energy: usage.ri_energy_nj, gpu: gpuTimes[pid] ?? 0,
                                written: usage.ri_diskio_byteswritten)
            nextSamples[pid] = sample

            var cpu = 0.0, watts = 0.0, gpu = 0.0, written = 0.0
            // Whatever started since the last look did all of its work since then.
            let known = samples[pid].flatMap { $0.start == start ? $0 : nil }
            if wallNanos > 0, let before = known ?? (start >= since ? Sample(start: start) : nil) {
                func new(_ value: KeyPath<Sample, UInt64>) -> Double { Double(sample[keyPath: value]) - Double(before[keyPath: value]) }
                cpu = min(100, max(0, share(new(\.own))))
                watts = max(0, new(\.energy)) / wallNanos
                gpu = max(0, new(\.gpu)) / wallNanos * 100
                written = max(0, new(\.written)) / elapsed
                if new(\.ended) > 0 { inherited[pid] = new(\.ended) }
            }
            live[pid] = Live(pid: pid, ppid: pid_t(bsd.pbi_ppid), group: pid_t(bsd.pbi_pgid), uid: bsd.pbi_uid, start: start, cpu: cpu, memory: usage.ri_phys_footprint, watts: watts, gpu: min(gpu, 100), written: written)

            let name = Self.name(from: bsd)
            if identities[pid]?.start != start || identities[pid]?.name != name {
                // New, or the same process as another program: launchd and shells start things that way.
                identities[pid] = Identity(start: start, path: Self.path(of: pid), name: name)
                (groupOf[pid], agentKinds[pid], commandLines[pid], chatOf[pid]) = (nil, nil, nil, nil)
            }
        }

        // The window system belongs to another user, but its time on the graphics chip is known. That goes to macOS.
        let hidden = gpuTimes.filter { live[$0.key] == nil }
        let drawing = wallNanos > 0 ? hidden.reduce(0.0) { $0 + max(0, Double($1.value) - Double(hiddenGpu[$1.key] ?? $1.value)) } / wallNanos * 100 : 0
        hiddenGpu = hidden

        // Behind a program of another user everything seems to have no parent. A Terminal tab is like that: its "login"
        // belongs to root. So go on to the first parent that can be seen.
        func climb(from pid: pid_t) -> (pid: pid_t, isLocked: Bool) {
            var up = pid, hops = 0, isLocked = false
            while up > 1, live[up] == nil, hops < 8 {
                guard let brief = ProcessRef.brief(up) else { return (0, isLocked) }
                isLocked = isLocked || PauseKeeper.locks.contains(brief.name)
                up = brief.parent
                hops += 1
            }
            return (up, isLocked)
        }
        var held = Set<pid_t>()                 // started by such a program that holds a lock, like sudo
        for (pid, process) in live where process.ppid > 1 && live[process.ppid] == nil {
            let up = climb(from: process.ppid)
            live[pid]?.ppid = up.pid
            nextSamples[pid]?.parent = up.pid
            if up.isLocked { held.insert(pid) }
        }
        let others = pids.filter { $0 > 1 && live[$0] == nil }
        strangers = Dictionary(others.map { ($0, strangers[$0] ?? ProcessRef.brief($0)?.name ?? "") }, uniquingKeysWith: { a, _ in a })
        let waiters = Set(strangers.filter { PauseKeeper.locks.contains($0.value) }.map { climb(from: $0.key).pid })     // and these wait for one
        func isLock(_ pid: pid_t) -> Bool { held.contains(pid) || PauseKeeper.locks.contains(identities[pid]?.name ?? "") }

        // A build is hundreds of short programs that start and end between two looks. Their work is found at their parent, and
        // the part that was counted while they still ran is taken off there.
        let waiting = samples.filter { live[$0.key] == nil && kill($0.key, 0) == 0 }        // ended, but their parent didn't ask yet
        nextSamples.merge(waiting) { now, _ in now }
        var counted: [pid_t: UInt64] = [:]
        for (pid, old) in samples where live[pid]?.start != old.start && waiting[pid] == nil {
            var up = old.parent, hops = 0
            while hops < 64, waiting[up] == nil, let gone = samples[up], live[up]?.start != gone.start { up = gone.parent; hops += 1 }
            if waiting[up] != nil { nextSamples[up]?.ended += old.own + old.ended } else { counted[up, default: 0] += old.own + old.ended }
        }
        // All together never more than the chip really did. When a program of another user ends (sudo, top), its parent gets
        // everything that one ever did in one piece, also what is long over.
        let room = max(0, busy - live.values.reduce(0) { $0 + $1.cpu })
        let more = inherited.map { (pid: $0.key, cpu: min(room, share($0.value - Double(counted[$0.key] ?? 0)))) }.filter { $0.cpu > 0 }
        let fits = min(1, room / max(0.001, more.reduce(0) { $0 + $1.cpu }))
        for (pid, cpu) in more { live[pid]?.cpu += cpu * fits }
        samples = nextSamples
        identities = identities.filter { live[$0.key] != nil }
        commandLines = commandLines.filter { live[$0.key]?.start == $0.value.0 }
        groupOf = groupOf.filter { live[$0.key]?.start == $0.value.start }

        // 2. Other coding agents running in a terminal (Codex, Gemini CLI, Aider...): each outermost
        // process of one becomes a session, with its tasks found the same way as Claude's.
        let myUid = getuid()
        var sessions = sessions
        let claudePids = Set(sessions.map(\.pid))
        agentKinds = agentKinds.filter { live[$0.key]?.start == $0.value.start }
        func kind(_ pid: pid_t) -> AITool? {
            guard let process = live[pid] else { return nil }
            if let cached = agentKinds[pid], cached.start == process.start { return cached.tool }
            let tool = detectAgent(pid)
            agentKinds[pid] = (process.start, tool)
            return tool
        }
        for (pid, process) in live where process.uid == myUid && !claudePids.contains(pid) {
            guard let tool = kind(pid) else { continue }
            if kind(process.ppid) == tool { continue }                 // a child of the same agent
            var up = process.ppid, hops = 0, insideClaude = false
            while up > 1, hops < 64, let parent = live[up] {             // started by Claude: it's a Claude task
                if claudePids.contains(up) { insideClaude = true; break }
                up = parent.ppid; hops += 1
            }
            if insideClaude { continue }
            var folder = Self.workingDirectory(pid)
            if folder == "/" {
                // The engine inside an app: ChatGPT runs Codex this way, from the moment it is opened. It is no chat until it
                // runs a command for one, and then the place where that works says more than the engine's own. Between two
                // commands it still is one, or in such a moment quitting the app would look harmless.
                let last = engines[pid].flatMap { $0.start == process.start ? $0 : nil }
                let jobs = live.filter { $0.value.ppid == pid && $0.value.group != process.group }.sorted { $0.value.start < $1.value.start }
                if !jobs.isEmpty {
                    let place = jobs.lazy.map { Self.workingDirectory($0.key) }.first { $0.count > 1 }
                    engines[pid] = (process.start, now, place ?? last?.folder ?? "")
                } else if inherited[pid, default: 0] > 0 {
                    // Short commands, over before anyone looked. An app may run a few when it is opened, so once is not enough.
                    engines[pid] = (process.start, last == nil ? -.infinity : now, last?.folder ?? "")
                }
                guard let work = engines[pid], work.start == process.start, now - work.at < engineRest else { continue }
                folder = work.folder
            }
            sessions.append(ClaudeSession(pid: pid, name: folder.count > 1 ? (folder as NSString).lastPathComponent : tool.title, status: "idle", folder: folder,
                                          startedAt: Date(timeIntervalSince1970: Double(process.start) / 1_000_000),
                                          tool: tool))
        }

        engines = engines.filter { live[$0.key]?.start == $0.value.start }

        // 3. Which session (if any) each process belongs to: the session pid or any descendant. Work that outlived the
        // command that started it (a server, a render sent to the background) has no such parent any more. macOS still knows
        // which program is responsible for it, and it carries the id of its chat, also when that was closed and opened again.
        let sessionPids = Set(sessions.map(\.pid))
        let sessionOfChat = Dictionary(sessions.filter { !$0.chat.isEmpty }.map { ($0.chat, $0.pid) }, uniquingKeysWith: { a, _ in a })
        chatOf = chatOf.filter { live[$0.key]?.start == $0.value.start }
        var sessionOf: [pid_t: pid_t] = [:]
        var withoutParent: [pid_t: pid_t?] = [:]
        func adopted(_ pid: pid_t, _ process: Live) -> pid_t? {
            guard process.uid == myUid else { return nil }
            if let owner = responsible?(pid), sessionPids.contains(owner) { return owner }
            guard !sessionOfChat.isEmpty else { return nil }
            if chatOf[pid] == nil {
                let chat = Self.chat(of: pid)
                // An app that a chat only opened (open -a Safari) carries the id too. That one is yours, with a row of its own.
                let isApp = chat != nil && NSRunningApplication(processIdentifier: pid).map { $0.activationPolicy != .prohibited } ?? false
                let found = isApp ? nil : chat
                // It needs a few seconds until macOS knows it as an app. Before that, no answer is final.
                if Date().timeIntervalSince1970 - Double(process.start) / 1_000_000 < 10 { return found.flatMap { sessionOfChat[$0] } }
                chatOf[pid] = (process.start, found)
            }
            return chatOf[pid]?.chat.flatMap { sessionOfChat[$0] }
        }
        func owner(_ pid: pid_t) -> pid_t? {
            var current = pid
            var hops = 0
            while hops < 64, let process = live[current] {
                if let known = sessionOf[current] { return known }
                if sessionPids.contains(current) { return current }
                if process.ppid <= 1 || live[process.ppid] == nil {
                    if let known = withoutParent[current] { return known }
                    let found = adopted(current, process)
                    withoutParent[current] = .some(found)
                    return found
                }
                current = process.ppid
                hops += 1
            }
            return nil
        }
        for pid in live.keys { if let s = owner(pid) { sessionOf[pid] = s } }

        // 4. Group by app.
        var groups: [String: AppUsage] = [:]
        let openApps = Set(live.keys.compactMap { identities[$0].flatMap { $0.isMain ? $0.app : nil } })
        parts = []
        var sessionTotals = Dictionary(uniqueKeysWithValues: sessions.map { ($0.pid, $0) })
        for (pid, process) in live {
            let key: String
            var app: AppUsage
            if let session = sessionOf[pid] {
                let tool = sessionTotals[session]?.tool ?? .claudeCode
                key = tool == .claudeCode ? "claude-code" : "agent:" + tool.rawValue
                app = groups[key] ?? AppUsage(id: key, name: tool.title, tool: tool)
                if var s = sessionTotals[session] {
                    s.cpu += process.cpu
                    s.gpu += process.gpu
                    s.memory += process.memory
                    s.watts += process.watts
                    let ref = ProcessRef(pid: pid, start: process.start)
                    if pid == session {
                        s.process = ref
                    } else {
                        // Fold each process into the tool call it came from (the session's direct child),
                        // so a shell running a Python script reads as one task.
                        var top = pid
                        var hops = 0, isLocked = isLock(pid)
                        while let parent = live[top]?.ppid, parent != session, parent > 1, hops < 64 { top = parent; hops += 1; isLocked = isLocked || isLock(top) }
                        var i = s.tasks.firstIndex { $0.pid == top }
                        if i == nil, let root = live[top] {
                            let age = Date().timeIntervalSince1970 - Double(root.start) / 1_000_000
                            s.tasks.append(ClaudeTask(pid: top, command: commandLine(top, start: root.start), cpu: 0, memory: 0, age: age,
                                                      isHelper: root.group == live[session]?.group, isDetached: root.ppid != session))
                            i = s.tasks.count - 1
                        }
                        if let i {
                            s.tasks[i].cpu += process.cpu
                            s.tasks[i].memory += process.memory
                            s.tasks[i].processes.append(ref)
                            if isLocked || waiters.contains(pid) { s.tasks[i].locked = (s.tasks[i].locked ?? 0) + (isLocked ? process.cpu : 0) }
                        }
                    }
                    sessionTotals[session] = s
                }
            } else {
                // Which app a process belongs to never changes while it lives, so work it out once.
                let group: (key: String, name: String)
                if let cached = groupOf[pid], cached.start == process.start {
                    group = cached.group
                } else {
                    let owner = responsible?(pid) ?? pid
                    let ownerIdentity = identities[owner] ?? identities[pid]
                    let ownPath = identities[pid]?.path ?? ""
                    let ownerPath = ownerIdentity?.path ?? ownPath
                    if ownPath.contains(".simruntime/") || ownPath.contains("/CoreSimulator/") {
                        // Everything an iOS Simulator runs counts as one thing, not dozens of fake iPhone apps.
                        group = (Self.simulatorsKey, "iOS Simulators")
                    } else if Self.isSystem(ownerPath) {
                        group = (Self.systemKey, "macOS")
                    } else if let bundle = ownerIdentity.flatMap({ Self.appBundle(in: $0.path) }) ?? identities[pid].flatMap({ Self.appBundle(in: $0.path) }) {
                        group = (bundle, Self.displayName(bundle))
                    } else {
                        let name = identities[pid]?.name ?? "pid \(pid)"
                        group = ("proc:" + name, name)
                    }
                    groupOf[pid] = (process.start, group)
                }
                // Claude Code without a chat we know yet is still an agent, or its chats would have no place to go.
                let isOpen = !group.key.hasSuffix(".app") || openApps.contains(group.key)
                if !isOpen, process.uid == myUid, let me = identities[pid], me.isPart, me.app == group.key {
                    parts.append(AppPart(process: ProcessRef(pid: pid, start: process.start), app: group.key, name: group.name, path: me.path, work: samples[pid]?.own ?? 0, memory: process.memory))
                }
                // Podcasts is not open because macOS keeps its widget ready. That is work of macOS.
                key = !isOpen && group.key.hasPrefix("/System/") ? Self.systemKey : group.key
                app = groups[key] ?? AppUsage(id: key, name: key == Self.systemKey ? "macOS" : group.name + (isOpen ? "" : " helper"),
                                              tool: key == "claude-code" ? .claudeCode : nil, isOpen: isOpen || key == Self.systemKey)
                // A virtual machine is a program of macOS, but it runs for the app.
                if let me = identities[pid], me.app != group.key, !Self.isSystem(me.path) || me.path.contains(".VirtualMachine") { app.strangers += 1 }
            }
            app.cpu += process.cpu
            app.gpu += process.gpu
            app.memory += process.memory
            app.watts += process.watts
            app.written += process.written
            app.processes += 1
            if process.uid == myUid { app.own.append(ProcessRef(pid: pid, start: process.start)) }
            groups[key] = app
        }

        groups[Self.systemKey]?.gpu += min(100, drawing)

        let updatedSessions = sessions.map { session -> ClaudeSession in
            var s = sessionTotals[session.pid] ?? session
            // Agents other than Claude Code don't report a status: working means using the CPU.
            if s.tool != .claudeCode { s.status = s.cpu >= 1 ? "busy" : "idle" }
            // The first app above it, on the way up to launchd.
            var up = live[s.pid]?.ppid ?? 0, hops = 0
            while up > 1, hops < 16, s.host == nil {
                s.host = identities[up].flatMap { Self.appBundle(in: $0.path) }
                up = live[up]?.ppid ?? 0
                hops += 1
            }
            s.tasks.sort { ($0.isHelper ? 1 : 0, -$0.cpu) < ($1.isHelper ? 1 : 0, -$1.cpu) }
            return s
        }
        return (Array(groups.values), updatedSessions)
    }

    static let simulatorsKey = "ios-simulators"
    static let systemKey = "macos"

    /// Part of macOS itself: background services, the window system, the Dock. Nothing you could close, so they share
    /// one row. The apps that come with the Mac (Mail, Finder, Terminal...) are apps like any other.
    static func isSystem(_ path: String) -> Bool {
        if path.hasSuffix("/Finder.app/Contents/MacOS/Finder") || path.contains("/System/Applications/")
            || path.hasPrefix("/System/Library/CoreServices/Applications/") { return false }
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains(where: path.hasPrefix)
    }
    /// The window of the simulators: Simulator, and since Xcode 27 Device Hub. Known by their ids, wherever Xcode is.
    static let simulatorApps = ["com.apple.iphonesimulator", "com.apple.dt.Devices"]

    // MARK: Identity helpers

    private var agentKinds: [pid_t: (start: UInt64, tool: AITool?)] = [:]
    private var chatOf: [pid_t: (start: UInt64, chat: String?)] = [:]

    /// The Claude chat that started a process. Claude Code sets CLAUDE_CODE_SESSION_ID for everything it runs.
    /// Only this one value is looked for; the rest of the environment is not read out, kept or shown.
    private static func chat(of pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let key = Array("\0CLAUDE_CODE_SESSION_ID=".utf8)
        return buffer.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress, let hit = memmem(base, size, key, key.count) else { return nil }
            let start = base.distance(to: UnsafeRawPointer(hit)) + key.count
            var end = start
            while end < size, raw[end] != 0, end - start < 64 { end += 1 }
            return end > start ? String(decoding: raw[start..<end], as: UTF8.self) : nil
        }
    }

    private static let runtimes: Set<String> = ["node", "bun", "deno", "python", "python3", "Python"]

    /// Which agent a process is, from its name, or for node/bun/python from the script it runs.
    private func detectAgent(_ pid: pid_t) -> AITool? {
        let name = identities[pid]?.name ?? ""
        if let tool = AITool.executables[name] { return tool }
        guard Self.runtimes.contains(name) || name.hasPrefix("python3") else { return nil }
        for arg in Self.arguments(pid).dropFirst().prefix(3) {
            if let tool = AITool.executables[(arg as NSString).lastPathComponent] { return tool }
            if arg.contains("@google/gemini-cli") { return .gemini }
            if arg.contains("@openai/codex") { return .codex }
            if arg.contains("opencode-ai") { return .opencode }
            if arg.contains("@sourcegraph/amp") { return .amp }
        }
        return nil
    }

    /// A process's current folder.
    static func workingDirectory(_ pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    private static func path(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : ""
    }

    private static let invisible = CharacterSet(charactersIn: "\u{200E}\u{200F}").union(.whitespaces)

    private static func name(from bsd: proc_bsdinfo) -> String {
        var info = bsd
        let long = withUnsafeBytes(of: &info.pbi_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let trimmed = long.trimmingCharacters(in: invisible)
        if !trimmed.isEmpty { return trimmed }
        return withUnsafeBytes(of: &info.pbi_comm) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    /// The outermost .app bundle in a path, so helpers count toward their app.
    static func appBundle(in path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<range.lowerBound]) + ".app"
        // Claude Code's own runtime ships as claude.app somewhere inside Application Support. (The desktop app is Claude.app.)
        if bundle.hasSuffix("/claude.app") { return "claude-code" }
        return bundle
    }

    /// Only used while the processes are looked at, so on one queue.
    private static var names: [String: String] = [:]
    private static func displayName(_ bundle: String) -> String {
        if bundle == "claude-code" { return "Claude Code" }
        if let cached = names[bundle] { return cached }
        let info = Bundle(path: bundle)?.infoDictionary
        let name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
            ?? (bundle as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        let clean = name.trimmingCharacters(in: invisible)
        names[bundle] = clean
        return clean
    }

    /// The command a process was started with, shortened for display: "swift build -c release".
    private func commandLine(_ pid: pid_t, start: UInt64) -> String {
        if let cached = commandLines[pid], cached.0 == start { return cached.1 }
        let text = Self.arguments(pid).map(Self.tidy).joined(separator: " ")
        let result = text.isEmpty ? (identities[pid]?.name ?? "process") : String(text.prefix(140))
        commandLines[pid] = (start, result)
        return result
    }

    private static func tidy(_ arg: String) -> String {
        // Paths read better as their last part: /opt/homebrew/bin/node -> node.
        if arg.hasPrefix("/"), !arg.contains(" ") { return (arg as NSString).lastPathComponent }
        return arg
    }

    static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }      // executable path
        while index < size, buffer[index] == 0 { index += 1 }      // padding
        var args: [String] = []
        var current: [UInt8] = []
        while index < size, args.count < min(Int(argc), 8) {
            if buffer[index] == 0 {
                args.append(String(decoding: current, as: UTF8.self))
                current.removeAll()
            } else {
                current.append(buffer[index])
            }
            index += 1
        }
        // Shells running a one-liner: show the one-liner, not "zsh -c".
        if args.count >= 3, ["zsh", "bash", "sh", "/bin/zsh", "/bin/bash", "/bin/sh"].contains(args[0]),
           let c = args.firstIndex(of: "-c") ?? args.firstIndex(of: "-lc"), c + 1 < args.count {
            return [cleanShell(args[c + 1])]
        }
        return args
    }

    /// Claude's Bash tool wraps commands in a snapshot-sourcing preamble; keep the actual command.
    private static func cleanShell(_ script: String) -> String {
        var s = script
        if let eval = s.range(of: "eval '") {
            s = String(s[eval.upperBound...])
            if let end = s.range(of: "' < /dev/null") ?? s.range(of: "'\n") { s = String(s[..<end.lowerBound]) }
            s = s.replacingOccurrences(of: "'\\''", with: "'")
        }
        // Skip setup steps (VAR=..., cd ...) and show the first real command, with … if more follow.
        let parts = s.components(separatedBy: CharacterSet(charactersIn: "\n;"))
            .flatMap { $0.components(separatedBy: "&&") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let isSetup: (String) -> Bool = { part in
            if part.hasPrefix("cd ") || part.hasPrefix("export ") || part.hasPrefix("set ") || part.hasPrefix("source ") { return true }
            if let eq = part.firstIndex(of: "="), !part[..<eq].contains(" "), !part.contains(" ") || part.firstIndex(of: " ")! > eq {
                return part.split(separator: " ").allSatisfy { $0.contains("=") }
            }
            return false
        }
        guard let first = parts.firstIndex(where: { !isSetup($0) }) else { return parts.first ?? s }
        return parts[first] + (first < parts.count - 1 ? " …" : "")
    }
}

/// Running Claude Code sessions, from the files Claude Code keeps in ~/.claude/sessions.
enum ClaudeSessions {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")

    private struct Stamp: Equatable { var seconds: Int; var nanos: Int; var size: Int64; var inode: UInt64 }
    private static var cache: [String: (stamp: Stamp, session: ClaudeSession?)] = [:]

    /// Called from the sampler queue only. Checking a file's date is nearly free; parsing it is not,
    /// so a file is parsed again only when Claude Code has written to it.
    static func read() -> [ClaudeSession] {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        var sessions: [ClaudeSession] = []
        var next: [String: (stamp: Stamp, session: ClaudeSession?)] = [:]
        for file in files where file.hasSuffix(".json") {
            let path = folder.path + "/" + file
            var info = stat()
            guard stat(path, &info) == 0 else { continue }
            let stamp = Stamp(seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec, size: info.st_size, inode: info.st_ino)
            let entry: (stamp: Stamp, session: ClaudeSession?)
            if let known = cache[path], known.stamp == stamp { entry = known }
            else if let data = FileManager.default.contents(atPath: path) { entry = (stamp, parse(data)) }
            else { continue }       // could not be read right now: try again next time
            next[path] = entry
            // After a crash the file stays, and its number can belong to a stranger by now. That one started later than the chat.
            if let session = entry.session, let process = ProcessRef(pid: session.pid),
               Double(process.start) / 1_000_000 <= (session.startedAt ?? .distantFuture).timeIntervalSince1970 + 60 { sessions.append(session) }
        }
        cache = next
        var known = Set<pid_t>()                // two files with the same number: the newer one counts
        sessions = sessions.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }.filter { known.insert($0.pid).inserted }
        return sessions.sorted { ($0.isBusy ? 0 : 1, $0.startedAt ?? .distantPast) < ($1.isBusy ? 0 : 1, $1.startedAt ?? .distantPast) }
    }

    private static func parse(_ data: Data) -> ClaudeSession? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (json["pid"] as? NSNumber)?.int32Value else { return nil }
        let cwd = json["cwd"] as? String ?? ""
        var name = (json["name"] as? String) ?? ""
        if name.isEmpty || name == "New session" { name = (cwd as NSString).lastPathComponent }
        func date(_ key: String) -> Date? { (json[key] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        let status = json["status"] as? String ?? "idle"
        return ClaudeSession(
            pid: pid,
            name: name,
            status: status,
            folder: cwd,
            startedAt: date("startedAt"),
            chat: json["sessionId"] as? String ?? "",
            idleSince: status == "busy" ? nil : date("statusUpdatedAt")
        )
    }
}
