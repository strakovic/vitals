import AppKit
import Darwin

/// Stops apps and Claude tasks from the panel. Apps get a normal Quit first (so they can save),
/// plain processes get SIGTERM; `force` sends SIGKILL to whatever is still alive.
enum Killer {
    /// Groups that would take down the Mac's own UI or this app. Everything else, Claude included, can go.
    private static let protectedNames: Set<String> = [
        "loginwindow", "Dock", "SystemUIServer", "ControlCenter", "WindowManager", "WindowServer",
        "launchd", "kernel_task", "Vitals", "NotificationCenter", "MenuBarAgent",
    ]

    static func canQuit(_ app: AppUsage) -> Bool {
        if app.own.isEmpty || app.isSystem { return false }
        if protectedNames.contains(app.name) { return false }
        if app.id.hasSuffix("/Vitals.app") { return false }
        if app.own.contains(where: { $0.pid == getpid() }) { return false }
        return true
    }

    /// Fine to suggest stopping. Not the Finder, and not Claude, which may be in the middle of a task.
    static func canSuggest(_ app: AppUsage) -> Bool {
        canQuit(app) && !app.isAgent && !app.id.hasSuffix("/Finder.app") && !app.id.hasSuffix("/Claude.app")
    }

    /// Still there. For an app that's its window side; a helper that needs a second longer doesn't count.
    static func isOpen(_ app: AppUsage) -> Bool {
        app.id.hasSuffix(".app") ? NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == app.id } : isAlive(app.own)
    }

    static func quit(_ app: AppUsage) {
        // A real app: ask it to quit the normal way, which also closes its helpers.
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app.id }
        if !running.isEmpty {
            running.forEach { $0.terminate() }
            return
        }
        signal(app.own, SIGTERM)
    }

    static func force(_ app: AppUsage) {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app.id }.forEach { $0.forceTerminate() }
        signal(app.own, SIGKILL)
    }

    /// Ends a whole agent session: everything it started, then the agent itself.
    static func stop(_ session: ClaudeSession) {
        signal(session.tasks.flatMap(\.processes) + own(session), SIGTERM)
        PauseKeeper.shared.resume(session.pid)      // paused work only hears about it once it runs again
    }

    /// Ends what a chat is running. The chat itself stays open, and so do the helpers it needs.
    static func stopWork(of session: ClaudeSession) {
        signal(session.tasks.filter { !$0.isHelper || $0.memory >= 300 << 20 || $0.cpu >= 5 }.flatMap(\.processes), SIGTERM)
        PauseKeeper.shared.resume(session.pid)
    }

    static func forceStop(_ session: ClaudeSession) {
        signal(session.tasks.flatMap(\.processes) + own(session), SIGKILL)
    }

    /// The agent's own process.
    static func own(_ session: ClaudeSession) -> [ProcessRef] { [session.process ?? ProcessRef(pid: session.pid)].compactMap { $0 } }

    static func isAlive(_ processes: [ProcessRef]) -> Bool { processes.contains(where: \.isAlive) }

    static func end(_ processes: [ProcessRef]) { signal(processes, SIGTERM) }

    /// Only to the very processes that were on the list, never to a stranger that got the same number since.
    private static func signal(_ processes: [ProcessRef], _ sig: Int32) {
        for process in processes where process.pid > 1 && process.pid != getpid() && process.isAlive { Darwin.kill(process.pid, sig) }
    }
}

/// Keeps a list's order still while the pointer is on it, and otherwise lets it change only every few seconds, so rows don't
/// jump out from under the mouse. What ends in the meantime keeps its place too, and what is new waits: with a row less or
/// more, another one would move right under your click.
struct StableOrder<Item: Identifiable> {
    struct Row: Identifiable {
        var item: Item
        /// It has ended. These are its last numbers.
        var isGone = false
        var id: Item.ID { item.id }
    }

    private var ids: [Item.ID] = []
    private var known: [Item.ID: Item] = [:]
    private var last: Date = .distantPast

    /// `ranked` is the fresh order.
    mutating func update(_ ranked: [Item], frozen: Bool, every seconds: TimeInterval, force: Bool = false) {
        let fresh = Self.byID(ranked)
        // A list that was never filled takes everything, also under the pointer. One that was filled with nothing holds still like any other.
        if force || last == .distantPast || (!frozen && (ids.isEmpty || Date().timeIntervalSince(last) >= seconds)) {
            ids = ranked.map(\.id)
            last = Date()
        } else if !frozen {
            // Everyone stays where they are, newcomers go to the end.
            ids.removeAll { fresh[$0] == nil }
            let old = Set(ids)
            ids += ranked.map(\.id).filter { !old.contains($0) }
        }
        known = frozen ? known.merging(fresh) { $1 } : fresh
    }

    /// The pointer comes onto the list. What ended before that has no row any more, and must not get one back under it.
    mutating func hold(_ now: [Item]) {
        let open = Set(now.map(\.id))
        ids.removeAll { !open.contains($0) }
    }

    /// From the top to the bottom, with the numbers of now.
    func rows(_ ranked: @autoclosure () -> [Item], now: [Item], frozen: Bool) -> [Row] {
        if last == .distantPast || (ids.isEmpty && !frozen) { return ranked().map { Row(item: $0) } }           // the very first time it is drawn
        let fresh = Self.byID(now)
        return ids.compactMap { id in fresh[id].map { Row(item: $0) } ?? (frozen ? known[id].map { Row(item: $0, isGone: true) } : nil) }
    }

    private static func byID(_ items: [Item]) -> [Item.ID: Item] { Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
}

/// Shuts iOS Simulators down once the chats have had nothing to do for a while. They boot simulators to
/// build and test, then move on and leave them running at 6 to 7 GB each.
final class SimulatorJanitor {
    static let shared = SimulatorJanitor()
    static let idleMinutes: Double = 10

    /// When a chat last worked. nil until one did: without AI at work the simulators are yours.
    private var lastBusy: Date?
    private var working = false

    /// Called after every sample on the main thread.
    func check(sessions: [ClaudeSession], apps: [AppUsage]) {
        if sessions.contains(where: \.isWorking) || !PauseKeeper.shared.pauses.isEmpty { lastBusy = Date(); return }
        guard let lastBusy else { return }
        // You are using the Simulator yourself, or Xcode, which runs your app in it: the ten minutes begin again.
        if let front = NSWorkspace.shared.menuBarOwningApplication?.bundleIdentifier, front == "com.apple.dt.Xcode" || ProcessScanner.simulatorApps.contains(front) {
            self.lastBusy = Date()
            return
        }
        guard Prefs.shared.autoSimulators, !working,
              let sims = apps.first(where: { $0.id == ProcessScanner.simulatorsKey }), sims.memory > 0,
              Date().timeIntervalSince(lastBusy) >= Self.idleMinutes * 60 else { return }
        let window = Self.windows.first?.bundleURL?.path ?? ProcessScanner.simulatorApps.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }.first
        shutdownAll { if let window { Tidy.shared.note("iOS Simulators", path: window, memory: sims.memory) } }
    }

    private static var windows: [NSRunningApplication] { ProcessScanner.simulatorApps.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) } }

    func shutdownAll(then done: (() -> Void)? = nil) {
        working = true
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p.arguments = ["simctl", "shutdown", "all"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            DispatchQueue.main.async {
                Self.windows.forEach { $0.terminate() }
                self.lastBusy = nil
                self.working = false
                done?()
            }
        }
    }
}
