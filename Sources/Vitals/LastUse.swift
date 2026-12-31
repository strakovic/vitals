import AppKit

/// When you last worked with each app. macOS keeps that to itself, so Vitals remembers which app was in front.
/// Time is counted in hours you really used the Mac: a night, a lunch or a week without it make no app unused.
final class LastUse {
    static let shared = LastUse()

    struct Entry: Codable {
        /// When you last worked with it, in seconds since 1970.
        var at: Double
        var work: Double            // your working time until then, in seconds
        /// You did not use it since it was opened, or since Vitals watches. Then `at` is when that was.
        var neverUsed: Bool?
        /// Vitals closed it by itself, and it was not open since. In working time.
        var closed: Double?
        /// How often you needed it again within a day of work.
        var regrets: Int?
    }

    private struct Saved: Codable {
        var work: Double
        var apps: [String: Entry]
        /// Which start of the Mac it is from, when that was, and if it was the last thing Vitals did.
        var boot: String?, at: Double?, isLast: Bool?
    }

    /// How long you have worked on this Mac since Vitals began to count.
    private(set) var work = 0.0
    private(set) var apps: [String: Entry] = [:]
    /// When the saved numbers are from. nil after a crash or another start of the Mac.
    private var leftAt: Double?
    /// Not used for a while, or the Mac slept: apps wake up now, and so do you.
    private var restUntil: TimeInterval = 0
    private var isAway = false
    private let file: URL
    private let disk = DispatchQueue(label: "vitals.lastuse", qos: .utility)
    private var lastTick: TimeInterval = 0, lastClock: TimeInterval = 0
    private var changed = false
    private var savedAt = ProcessInfo.processInfo.systemUptime
    /// An app you opened again twice is one you want open.
    var keep: (String) -> Void = { Prefs.shared.boostApps.remove($0); Prefs.shared.keepApps.insert($0) }
    /// Seconds since anything was typed, clicked or moved.
    var idle: () -> Double = { CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0 }

    /// Needed again within a day of work means that closing it was wrong.
    static let regret: Double = 8 * 3600

    init(file: URL = HistoryStore.folder.appendingPathComponent("lastuse.json")) {
        self.file = file
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        (work, apps) = (saved.work, saved.apps)
        if saved.isLast == true, saved.boot == Self.boot { leftAt = saved.at }
    }

    /// From now on hears about every app that is opened, comes to the front or leaves it.
    /// `open`: what is open now, and since when.
    func watch(open: [(path: String, since: Date?)]) {
        // While Vitals was off, or in the minutes before it crashed, you may have used anything. Then what is open counts from
        // here. After a new version, which takes a few seconds, only what you opened in that time does.
        let off = leftAt.map { Date().timeIntervalSince1970 - $0 } ?? .infinity
        for app in open where off < 0 || off > 60 || app.since.map({ $0.timeIntervalSinceNow > -off - 1 }) ?? true { begin(app.path) }
        func on(_ name: Notification.Name, _ run: @escaping (String) -> Void) {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { note in
                if let path = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL?.path { run(path) }
            }
        }
        on(NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.opened($0) }
        on(NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.touch($0) }
        on(NSWorkspace.didDeactivateApplicationNotification) { [weak self] in self?.touch($0) }
        // The file on the disk still says that Vitals ended in peace. Should it crash now, the next one must not believe that.
        changed = true
        save(wait: false)
    }

    /// After every reading: counts your working time, and the app in front is in use.
    func tick(front: String?, now: TimeInterval = ProcessInfo.processInfo.systemUptime, clock: TimeInterval = secondsWithSleep()) {
        let gap = now - lastTick, slept = clock - lastClock - gap, idle = idle()
        (lastTick, lastClock) = (now, clock)
        let isBack = isAway && idle < 120
        isAway = idle >= 300 || (isAway && !isBack)
        if gap <= 0 || gap >= 30 || slept >= 30 || isBack { restUntil = now + 300 }
        guard gap > 0, gap < 30, idle < 120 else { return }
        work += gap
        touch(front)
        if now - savedAt > 300 { save(wait: false) }
    }

    /// You have been here for five minutes, and so has Vitals.
    var isSettled: Bool { ProcessInfo.processInfo.systemUptime >= restUntil }

    /// In use right now: in front, on your screen, or playing.
    func touch(_ path: String?) {
        guard let path else { return }
        learn(path)                 // macOS may tell that it is in front before it tells that it was opened
        var entry = apps[path] ?? Entry(at: 0, work: 0)
        (entry.at, entry.work, entry.neverUsed) = (Date().timeIntervalSince1970, work, nil)
        apps[path] = entry
        changed = true
    }

    func opened(_ path: String) {
        learn(path)
        begin(path)
    }

    /// Counts from now, although you did not use it yet.
    private func begin(_ path: String) {
        var entry = apps[path] ?? Entry(at: 0, work: 0)
        (entry.at, entry.work, entry.neverUsed) = (Date().timeIntervalSince1970, work, true)
        apps[path] = entry
        changed = true
    }

    /// An app that Vitals closed not long ago is open again. That was a mistake: it waits longer the next time, and after the
    /// second mistake the app is left alone.
    private func learn(_ path: String) {
        guard let closed = apps[path]?.closed else { return }
        apps[path]?.closed = nil
        guard work - closed < Self.regret else { return }
        let regrets = (apps[path]?.regrets ?? 0) + 1
        apps[path]?.regrets = regrets < 2 ? regrets : nil
        if regrets >= 2 { keep(path) }
    }

    func closedByItself(_ path: String) {
        guard apps[path] != nil else { return }
        apps[path]?.closed = work
        changed = true
    }

    /// How long you worked without it, in seconds, when you last used it, and how often closing it was wrong.
    func unused(_ path: String) -> (work: Double, at: Date, isKnown: Bool, regrets: Int) {
        if apps[path] == nil { begin(path) }
        let entry = apps[path]!
        return (max(0, work - entry.work), Date(timeIntervalSince1970: entry.at), entry.neverUsed != true, entry.regrets ?? 0)
    }

    /// `wait`: Vitals ends now, and this is the last word.
    func save(wait: Bool = true) {
        guard changed || wait else { return }
        (changed, savedAt) = (false, ProcessInfo.processInfo.systemUptime)
        // Nobody needs to know after a year.
        let now = Date().timeIntervalSince1970
        let saved = Saved(work: work, apps: apps.filter { $0.value.at > now - 365 * 86400 }, boot: Self.boot, at: now, isLast: wait)
        let write = { [file] in
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? data.write(to: file, options: .atomic)
        }
        if wait { disk.sync(execute: write) } else { disk.async(execute: write) }
    }

    /// Another one after every start of the Mac.
    private static let boot: String = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var text = [CChar](repeating: 0, count: size)
        return sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 ? String(cString: text) : ""
    }()
}
