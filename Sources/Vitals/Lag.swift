import CoreGraphics
import Darwin
import Foundation

/// The one thing that costs the Mac the most right now.
enum Culprit: Equatable {
    case chat(pid_t, name: String)       // the work of one chat
    case chats([pid_t])                  // several chats together, none of them big enough alone
    case app(String, name: String)
    case simulators
    case system                          // macOS itself
}

/// Why the Mac is slow, and what is behind it.
struct Lag: Equatable {
    enum Cause { case memory, processor, graphics, heat, unknown }
    var cause: Cause
    var culprit: Culprit?
    /// What the culprit takes: percent of the processor or the graphics chip, or bytes when memory is the problem.
    var amount = 0.0
    /// The part of its speed the Mac loses to heat (0...1).
    var heat = 0.0
}

/// How long the Mac takes to answer, the way you would feel it: a thread that may go first asks the window system
/// something small. Normal is a few thousandths of a second, also with the processor at 100%. A Mac that is busy
/// swapping needs a tenth of a second and more.
final class ReactionProbe {
    private let queue = DispatchQueue(label: "vitals.reaction", qos: .userInteractive)
    private let lock = NSLock()
    private var askedAt: TimeInterval?       // still waiting for an answer since then
    /// CGWindowListCreate, the smallest public question to the window system. Swift can't call it by its name.
    private static let windowNumbers = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreate")
        .map { unsafeBitCast($0, to: (@convention(c) (UInt32, UInt32) -> Unmanaged<CFArray>?).self) }
    private var last = 0.0

    /// How long the last answer took, or how long we have been waiting for it. Then asks again, for the next time.
    func read() -> Double {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if let askedAt { return max(last, now - askedAt) }
        askedAt = now
        queue.async { [self] in
            _ = Self.windowNumbers?(1, 0)?.takeRetainedValue()          // which windows are on screen: a list of numbers
            lock.lock()
            last = ProcessInfo.processInfo.systemUptime - now
            askedAt = nil
            lock.unlock()
        }
        return last
    }
}

/// Notices when the Mac gets slow, in every kind of slow and not only when it is about to freeze: memory full and
/// moving to the disk, more work than the processor can take, heat, or simply late answers. It only looks and tells;
/// nothing is ever paused or closed unless you press the button.
final class LagWatch {
    static let shared = LagWatch()

    private(set) var lag: Lag?

    /// The last seconds of readings for one kind of slow. One bad moment is normal; most of ten seconds is not.
    private struct Recent {
        private var readings: [(at: TimeInterval, bad: Bool)] = []
        private(set) var isOn = false

        mutating func add(_ bad: Bool, now: TimeInterval) {
            readings.append((now, bad))
            readings.removeAll { now - $0.at > 10.5 }
            guard let first = readings.first, now - first.at >= 7.5 else { return }
            let share = Double(readings.filter(\.bad).count) / Double(readings.count)
            if share >= 0.75 { isOn = true } else if share <= 0.25 { isOn = false }
        }
    }

    private var memory = Recent(), processor = Recent(), heat = Recent(), late = Recent(), graphics = Recent()
    private var lastSwapped: UInt64?
    private var lastCheck: TimeInterval = 0, lastClock: TimeInterval = 0
    private var lookedAt: TimeInterval = 0
    /// Right after the start and after sleep everything is slow for a moment. That is not news.
    private var ignoreUntil: TimeInterval = 0
    private let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))

    /// Called after every reading. `fresh` asks for a new look at the processes, so the culprit is named from now and
    /// not from a minute ago. `now` and `clock` are from when it was read: after a hang, many readings arrive at once.
    @discardableResult
    func check(system s: SystemSnapshot, apps: [AppUsage], sessions: [ClaudeSession], now: TimeInterval, clock: TimeInterval, fresh: () -> Void) -> Lag? {
        let gap = now - lastCheck
        defer { (lastCheck, lastClock, lastSwapped) = (now, clock, s.memory.swapped) }
        // The second clock goes on while the Mac sleeps. A Mac that hangs for a minute moves both.
        if lastCheck == 0 || clock - lastClock - gap > 30 {
            (memory, processor, heat, late, graphics) = (Recent(), Recent(), Recent(), Recent(), Recent())
            lag = nil
            ignoreUntil = now + 15
        }
        guard now >= ignoreUntil, gap > 0, let lastSwapped, s.memory.swapped >= lastSwapped else { return lag }

        let mb = 1_048_576.0
        let swapping = Double(s.memory.swapped - lastSwapped) / gap
        let pressure = s.memory.pressure
        var load = [0.0]
        getloadavg(&load, 1)
        // The middle warning level alone means little: a Mac with 16 GB can sit there all day and feel fine.
        memory.add(pressure >= 4 || swapping >= 30 * mb || (pressure >= 2 && swapping >= 8 * mb && s.reaction >= 0.06), now: now)
        processor.add(s.cpu >= 0.9 && (s.reaction >= 0.1 || load[0] >= 3 * cores), now: now)
        heat.add((s.heat.loss ?? 0) >= 0.5, now: now)
        late.add(s.reaction >= 0.15, now: now)
        graphics.add(s.gpu >= 0.85, now: now)

        guard memory.isOn || processor.isOn || heat.isOn || late.isOn else { lag = nil; return nil }
        // The first look still covers up to a minute. While the Mac is slow, look again every ten seconds.
        if lag == nil || now - lookedAt >= 10 {
            lookedAt = now
            fresh()
        }
        let cause: Lag.Cause = memory.isOn ? .memory : heat.isOn ? .heat : processor.isOn ? .processor
            : graphics.isOn ? .graphics : pressure >= 2 ? .memory : .unknown
        var next = Self.name(cause, apps: apps, sessions: sessions, ram: Double(s.memory.total), keeping: lag?.cause == cause ? lag?.culprit : nil)
        next.heat = s.heat.loss ?? 0
        lag = next
        return next
    }

    /// Who takes the most, counting the work of every chat on its own. Someone who was named keeps the name until they
    /// take less than half of what the biggest one does, so the words don't jump.
    static func name(_ cause: Lag.Cause, apps: [AppUsage], sessions: [ClaudeSession], ram: Double, keeping: Culprit? = nil) -> Lag {
        let byMemory = cause == .memory, byGraphics = cause == .graphics
        let work = sessions.map { chat -> (chat: ClaudeSession, amount: Double) in
            // The graphics chip is only known for a chat as a whole.
            if byGraphics { return (chat, PauseKeeper.work(of: chat).isEmpty ? 0 : chat.gpu) }
            return (chat, PauseKeeper.work(of: chat).reduce(0) { $0 + (byMemory ? Double($1.memory) : $1.cpu) })
        }
        var list = work.map { (culprit: Culprit.chat($0.chat.pid, name: $0.chat.name), amount: $0.amount) }
        let hosts = Set(sessions.compactMap(\.host))       // closing Terminal would end the chats in it
        for app in apps where !app.isAgent {
            let amount = byMemory ? Double(app.memory) : byGraphics ? app.gpu : app.cpu
            // On the graphics chip macOS only draws what the apps ask for.
            if app.isSystem { if !byMemory, !byGraphics { list.append((.system, amount)) } }
            else if app.id == ProcessScanner.simulatorsKey { list.append((.simulators, amount)) }
            else if Killer.canSuggest(app), !hosts.contains(app.id) { list.append((.app(app.id, name: app.name), amount)) }
        }
        let enough = byMemory ? max(1_073_741_824, ram * 0.1) : 20.0
        guard let top = list.max(by: { $0.amount < $1.amount }) else { return Lag(cause: cause) }

        let heavy = work.filter { $0.amount >= (byMemory ? 300 * 1_048_576 : 2) }
        let together = heavy.reduce(0) { $0 + $1.amount }
        if heavy.count > 1, together >= max(top.amount, enough * 2), (heavy.map(\.amount).max() ?? 0) < together / 2 {
            return Lag(cause: cause, culprit: .chats(heavy.map(\.chat.pid)), amount: together)
        }
        guard top.amount >= enough else { return Lag(cause: cause) }
        let same = list.first { $0.culprit == keeping && $0.amount >= top.amount / 2 }
        return Lag(cause: cause, culprit: (same ?? top).culprit, amount: (same ?? top).amount)
    }
}
