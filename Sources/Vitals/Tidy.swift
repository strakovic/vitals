import AppKit

/// What an app is for, as far as it says so itself: in its Info.plist and in what it brings along. Read once per app.
struct AppTraits: Equatable {
    /// Why an app can matter although nobody looks at it.
    enum Role {
        case plain
        case messages           // people write or call you there; closed, nobody reaches you
        case reminders          // a calendar that has to run to remind you
        case service            // works without a window on purpose: a VPN, a sync service, a menu bar app
        case music
        case loader             // a torrent app
        case browser            // has pages open that you may want back
        case developer          // may run something for you

        var reason: String? {
            switch self {
            case .messages: "for messages"
            case .reminders: "reminds you"
            case .service: "works in the background"
            case .music: "for music"
            case .loader: "loads files"
            case .plain, .browser, .developer: nil
            }
        }
    }

    var role = Role.plain
    /// Its windows hold documents. macOS does not bring them back.
    var isEditor = false

    init(role: Role = .plain, isEditor: Bool = false) { (self.role, self.isEditor) = (role, isEditor) }

    /// `library` is what the app keeps in Contents/Library, `parts` what its extensions are for.
    init(info: [String: Any], library: Set<String> = [], parts: Set<String> = []) {
        func lower(_ list: [[String: Any]]?, _ key: String) -> Set<String> { Set((list ?? []).flatMap { $0[key] as? [String] ?? [] }.map { $0.lowercased() }) }
        let documents = info["CFBundleDocumentTypes"] as? [[String: Any]]
        let schemes = lower(info["CFBundleURLTypes"] as? [[String: Any]], "CFBundleURLSchemes")
        let files = lower(documents, "CFBundleTypeExtensions").union(lower(documents, "LSItemContentTypes"))
        let category = info["LSApplicationCategoryType"] as? String ?? ""
        func yes(_ key: String) -> Bool { (info[key] as? NSNumber)?.boolValue ?? ((info[key] as? String).map { ["1", "yes", "true"].contains($0.lowercased()) } ?? false) }

        isEditor = (documents ?? []).contains { $0["CFBundleTypeRole"] as? String == "Editor" }
        if category.hasSuffix(".social-networking") || !schemes.isDisjoint(with: ["mailto", "sms", "im", "imessage", "tel", "facetime", "callto", "sip", "slack", "msteams", "zoommtg"]) {
            role = .messages
        } else if !schemes.isDisjoint(with: ["webcal", "ical"]) || !files.isDisjoint(with: ["ics", "com.apple.ical.ics"]) {
            role = .reminders
        } else if schemes.contains("https") {
            role = .browser
        } else if schemes.contains("magnet") || !files.isDisjoint(with: ["torrent", "org.bittorrent.torrent"]) {
            role = .loader
        } else if category.hasSuffix(".music") {
            role = .music
        } else if yes("LSUIElement") || yes("LSBackgroundOnly") || !library.isDisjoint(with: ["LoginItems", "LaunchAgents", "LaunchDaemons", "SystemExtensions"])
            || parts.contains(where: { $0.hasPrefix("com.apple.networkextension") || $0.hasPrefix("com.apple.fileprovider") || $0 == "com.apple.FinderSync" }) {
            role = .service
        } else if category.hasSuffix(".developer-tools") {
            role = .developer
        }
    }

    private static var known: [String: AppTraits] = [:]

    /// Main thread. A few small files, only the first time an app is asked for.
    static func of(_ path: String) -> AppTraits {
        if let traits = known[path] { return traits }
        func inside(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path + "/Contents/" + folder)) ?? []).filter { !$0.hasPrefix(".") } }
        let info = Bundle(path: path)?.infoDictionary ?? [:]
        let parts = ["PlugIns", "Extensions"].flatMap { folder in
            inside(folder).filter { $0.hasSuffix(".appex") }.compactMap { AppPart.point(of: path + "/Contents/" + folder + "/" + $0) }
        }
        var traits = AppTraits(info: info, library: Set(inside("Library").filter { !inside("Library/" + $0).isEmpty }), parts: Set(parts))
        // For the apps of the Mac, macOS does the work in the background: messages and calls come in, calendars remind you and
        // pictures sync while they are closed. Only Mail has to run.
        if path.hasPrefix("/System/"), traits.role != .browser, traits.role != .music, !path.hasSuffix("/Mail.app") { traits.role = info["LSUIElement"] == nil ? .plain : .service }
        known[path] = traits
        return traits
    }
}

/// Everything that counts when Vitals decides about one open app.
struct AppFacts {
    var traits = AppTraits()
    var isFront = false
    var isSeen = false               // you can see a window of it right now
    var windows = 0                  // on any desktop, also hidden ones
    var isPlaying = false, isListening = false, keepsAwake = false
    var isServing = false            // other programs connect to it
    var areWindowsKnown = true
    var quitsQuietly: Bool?          // macOS: it would quit without a question. nil: macOS can't tell
    var isKnown = true               // Vitals sees what it runs and how much it does
    var worksForChat = false         // a chat started it
    var chats = 0                    // AI chats that would end with it
    var strangers = 0                // programs it runs for you, like a shell in Terminal
    var cpu = 0.0                    // percent of the whole chip, over the last minutes
    var written = 0.0                // bytes per second it saves, over the last minutes
    var unused = 0.0                 // seconds you worked since you last had it in front
    var lastUsed = Date()
    var opened: Date?                // only when you did not use it since Vitals watches
    var regrets = 0                  // times you needed it again soon after Vitals closed it
    var isTicked = false             // you said in Boost that it may go
    var isKept = false               // you took the tick away
}

/// What Vitals thinks of an open app, and the reason in a few words.
struct Judgement: Equatable {
    enum Answer { case needed, yours, unused }
    /// needed: in use right now. yours: only you can know. unused: nobody needs it, so it has a tick in Boost.
    var answer: Answer
    var reason: String
    /// Vitals may close it without you. That needs more than being unused: no window that could be missed, nothing to save and
    /// nothing to do.
    var canGoAlone = false

    /// How long you have to work without an app until it counts as unused. With memory running out, a quarter of that.
    static let withoutWindow: Double = 3600, withWindow: Double = 8 * 3600

    static func of(_ app: AppFacts, tight: Bool, now: Date = Date()) -> Judgement {
        func needed(_ reason: String) -> Judgement { Judgement(answer: .needed, reason: reason) }
        func yours(_ reason: String) -> Judgement { Judgement(answer: .yours, reason: reason) }
        if app.isFront { return needed("in use") }
        if app.chats > 0 { return needed(app.chats == 1 ? "holds a chat" : "holds \(app.chats) chats") }
        if app.worksForChat { return needed("works for a chat") }
        if app.isListening { return needed("uses the microphone") }
        if app.isPlaying { return needed("playing sound") }
        if app.keepsAwake { return needed("busy") }
        if app.strangers > 0 { return needed("runs other programs") }
        if app.isSeen { return yours("on your screen") }
        if app.cpu >= 1 || app.written >= 50_000 { return yours("working") }
        if app.isServing { return yours("works in the background") }

        let quiet = now.timeIntervalSince(app.lastUsed)
        let reason = quiet < 3600 ? app.opened.map { "open since " + day($0, now) } ?? ago(quiet) : ago(quiet)
        if app.isKept || !app.isKnown { return yours(reason) }
        var limit = withoutWindow
        if !app.isTicked {                      // a tick of yours counts more than what an app says about itself
            if app.traits.role != .plain { return yours(app.traits.role.reason ?? reason) }
            if app.windows > 0, app.traits.isEditor { return yours(reason) }
            if app.windows > 0 || !app.areWindowsKnown { limit = withWindow }
        }
        limit *= (tight ? 0.25 : 1) * (app.regrets > 0 ? 4 : 1)
        guard app.unused >= limit else { return yours(reason) }
        let hasNoWindow = app.areWindowsKnown && app.windows == 0
        let isYourWish = app.isTicked && app.traits.role != .browser && !app.traits.isEditor
        return Judgement(answer: .unused, reason: reason, canGoAlone: (hasNoWindow || isYourWish) && app.quitsQuietly == true)
    }

    /// "24 Dec", or "9:40 AM" today.
    static func day(_ date: Date, _ now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// "used 5 min ago", "not used for 3 h", "not used for 2 days".
    static func ago(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60), hours = Int((seconds / 3600).rounded()), days = Int((seconds / 86400).rounded())
        if minutes < 1 { return "used just now" }
        if minutes < 60 { return "used \(minutes) min ago" }
        if hours < 36 { return "not used for \(hours) h" }
        return "not used for \(days) days"
    }
}

/// Finds open apps nobody needs, and closes them if you let it. Always the way you would: a normal Quit, so an app can save
/// first or ask you. What it closed is listed in Boost, one click from open again.
final class Tidy: ObservableObject {
    static let shared = Tidy()

    struct Closed: Codable, Identifiable, Equatable {
        var id: String { path }
        var path: String
        var name: String
        var at: Date
        var memory: UInt64
    }

    /// What Vitals closed by itself during the last day, the newest first.
    @Published private(set) var closed: [Closed] = []
    /// What it thinks of each open app, by path. Known a moment after Boost opens.
    @Published private(set) var judgements: [String: Judgement] = [:]
    /// Small parts of closed apps that nobody needs.
    @Published private(set) var helpers: [AppPart] = []

    private let prefs: Prefs
    private let use: LastUse
    private let file: URL
    private let work = DispatchQueue(label: "vitals.tidy", qos: .utility)
    /// Processor and disk of each app over the last five minutes.
    private var loads: [String: (cpu: Double, written: Double, at: TimeInterval)] = [:]
    /// Asked to quit once and stayed. It may have a question for you; not again until it was opened anew.
    private var refused: [String: pid_t] = [:]
    private var closing: [String: DispatchSourceProcess] = [:]
    private var lastLook: TimeInterval = 0, lastSigns: TimeInterval = 0, lastSweep: TimeInterval = 0
    private let sweeper = Sweeper()
    private var isReading = false, isLooking = false

    /// Real apps can be closed only by the real Vitals, not by a test or a picture.
    var isLive = false
    var list: () -> [NSRunningApplication] = Tidy.open
    var isAway: () -> Bool = { Signs.isAway }
    /// Seconds between two looks.
    var pace: TimeInterval = 55
    var changed: () -> Void = {}

    init(prefs: Prefs = .shared, use: LastUse = .shared, file: URL = HistoryStore.folder.appendingPathComponent("closed.json")) {
        (self.prefs, self.use, self.file) = (prefs, use, file)
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Closed].self, from: data) { closed = saved }
        forgetOld()
    }

    // MARK: Judging

    /// The apps in question: with a place in the Dock, and nothing the Mac or your chats live in.
    static func open() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, !app.isTerminated, let path = app.bundleURL?.path else { return false }
            return !ProcessScanner.simulatorApps.contains(app.bundleIdentifier ?? "") && !["/Finder.app", "/Claude.app", "/Vitals.app"].contains(where: path.hasSuffix)
        }
    }

    private func facts(_ app: NSRunningApplication, path: String, usage: AppUsage?, signs: Signs) -> AppFacts {
        let pids = Self.pids(app, usage)
        var facts = AppFacts(traits: .of(path))
        facts.isFront = app.isActive || path == NSWorkspace.shared.menuBarOwningApplication?.bundleURL?.path
        facts.isSeen = !pids.isDisjoint(with: signs.seen)
        facts.windows = pids.reduce(0) { $0 + (signs.windows[$1] ?? 0) }
        facts.areWindowsKnown = signs.isComplete
        facts.isPlaying = !pids.isDisjoint(with: signs.playing)
        facts.isListening = !pids.isDisjoint(with: signs.listening)
        facts.keepsAwake = !pids.isDisjoint(with: signs.awake)
        facts.isServing = !pids.isDisjoint(with: signs.serving)
        facts.quitsQuietly = signs.quietly[app.processIdentifier]
        facts.isKnown = usage != nil
        facts.strangers = usage?.strangers ?? 0
        (facts.cpu, facts.written) = loads[path].map { ($0.cpu, $0.written) } ?? (usage?.cpu ?? 0, usage?.written ?? 0)
        // Music until a minute ago, or a window on the second screen, is use as well.
        if facts.isSeen || facts.isPlaying || facts.isListening || facts.keepsAwake { use.touch(path) }
        let used = use.unused(path)
        (facts.unused, facts.lastUsed, facts.regrets) = (used.work, used.at, used.regrets)
        if !used.isKnown { facts.opened = app.launchDate }
        facts.isTicked = prefs.boostApps.contains(path)
        facts.isKept = prefs.keepApps.contains(path)
        return facts
    }

    private func judge(_ list: [NSRunningApplication], _ monitor: Monitor, tight: Bool, signs: Signs) -> [String: Judgement] {
        let usage = Dictionary(monitor.apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let forChats = Set(monitor.sessions.flatMap { $0.tasks.flatMap { $0.processes.map(\.pid) } })
        return list.reduce(into: [:]) { result, app in
            guard let path = app.bundleURL?.path else { return }
            var facts = facts(app, path: path, usage: usage[path], signs: signs)
            facts.chats = monitor.chats(inApp: path)
            facts.worksForChat = forChats.contains(app.processIdentifier)
            result[path] = .of(facts, tight: tight)
        }
    }

    /// The app and everything that runs for it.
    private static func pids(_ app: NSRunningApplication, _ usage: AppUsage?) -> Set<pid_t> { Set((usage?.own.map(\.pid) ?? []) + [app.processIdentifier]) }

    /// Reads the signs of these apps in the background, then goes on here. `urgent`: somebody is waiting for it.
    private func read(_ list: [NSRunningApplication], _ monitor: Monitor, urgent: Bool = false, then: @escaping (Signs) -> Void) {
        let usage = Dictionary(monitor.apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let apps = list.map(\.processIdentifier), all = list.reduce(into: Set<pid_t>()) { $0.formUnion(Self.pids($1, $1.bundleURL.flatMap { usage[$0.path] })) }
        (urgent ? .global(qos: .userInitiated) : work).async {
            let signs = Signs.read(apps: apps, all: all)
            DispatchQueue.main.async { then(signs) }
        }
    }

    /// For Boost: what each open app is there for. `first`: the page just opened. What was true the last time may be wrong by
    /// now, and a tick from then could close an app you are using again.
    func look(_ monitor: Monitor, first: Bool = false) {
        guard !monitor.isDemo else { return }
        if first { judgements = [:] }
        guard !isLooking else { return }
        isLooking = true
        let next = sweeper.unused(monitor.parts, now: ProcessInfo.processInfo.systemUptime)
        if next.map(\.id) != helpers.map(\.id) { helpers = next }
        read(list(), monitor, urgent: true) { [weak self] signs in
            guard let self else { return }
            self.isLooking = false
            let next = self.judge(self.list(), monitor, tight: Self.isTight(monitor.system), signs: signs)
            if next != self.judgements { self.judgements = next }
        }
    }

    /// Memory runs out, or the Mac is slow because of it. The middle warning of macOS alone means little (see LagWatch).
    static func isTight(_ system: SystemSnapshot) -> Bool { system.memory.pressure >= 4 || LagWatch.shared.lag?.cause == .memory }

    // MARK: Closing by itself

    /// After every look at the processes, on the main thread.
    func check(_ monitor: Monitor) {
        let now = ProcessInfo.processInfo.systemUptime
        for app in monitor.apps where app.id.hasSuffix(".app") {
            guard let old = loads[app.id] else { loads[app.id] = (app.cpu, app.written, now); continue }
            let part = 1 - exp(-(now - old.at) / 300)
            loads[app.id] = (old.cpu + (app.cpu - old.cpu) * part, old.written + (app.written - old.written) * part, now)
        }
        sweeper.note(monitor.parts, now: now)
        guard isLive, prefs.autoTidy, !monitor.panelOpen, !isReading, now - lastLook >= pace else { return }
        lastLook = now
        forgetOld()
        loads = loads.filter { now - $0.value.at < 600 }
        if now - lastSweep >= 600 { lastSweep = now; endHelpers(monitor) }
        // First as if no app had a window or something to do: that costs nothing, and mostly nobody is left. The real signs are
        // read then, and every five minutes, to know which apps play or can be seen.
        let tight = Self.isTight(monitor.system), apps = list()
        let isDue = use.isSettled && judge(apps, monitor, tight: tight, signs: Signs(isComplete: true)).contains { $0.value.answer == .unused }
        guard isDue || now - lastSigns >= 290, !isAway() else { return }
        lastSigns = now
        isReading = true
        read(apps, monitor) { [weak self, weak monitor] signs in
            self?.isReading = false
            guard let self, let monitor else { return }
            let final = self.judge(apps, monitor, tight: tight, signs: signs)
            // Not in the middle of a call or a film, and not under your fingers: an app may answer with a question.
            guard self.use.isSettled, !signs.isPresenting, !monitor.panelOpen, self.use.idle() >= 3 else { return }
            let unused = apps.filter { app in
                guard !app.isTerminated, let path = app.bundleURL?.path else { return false }
                return final[path]?.canGoAlone == true && self.refused[path] != app.processIdentifier && self.closing[path] == nil
            }
            // One at a time, unless memory is needed now.
            for app in tight ? unused : Array(unused.prefix(1)) { self.close(app, memory: monitor.apps.first { $0.id == app.bundleURL?.path }?.memory ?? 0) }
        }
    }

    /// Nothing you would notice: macOS starts a widget again when it needs one.
    func endHelpers(_ monitor: Monitor) {
        let now = ProcessInfo.processInfo.systemUptime, parts = sweeper.unused(monitor.parts, now: now)
        sweeper.end(parts, now: now)
        if !helpers.isEmpty { helpers = [] }
    }

    private func close(_ app: NSRunningApplication, memory: UInt64) {
        guard let path = app.bundleURL?.path, app.processIdentifier > 0 else { return }
        let pid = app.processIdentifier, name = app.localizedName ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let gone = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        closing[path] = gone
        func end(_ closed: Bool) {
            guard self.closing[path] === gone else { return }
            gone.cancel()
            self.closing[path] = nil
            guard closed else { self.refused[path] = pid; return }
            self.use.closedByItself(path)
            self.note(name, path: path, memory: memory)
        }
        gone.setEventHandler { end(true) }
        gone.resume()
        // The first request of a program takes a few hundredths of a second.
        work.async { _ = app.terminate() }
        // Most are gone in a second. One that has to come back from the disk first can need a minute, and one that is still
        // there after two has a question for you.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { end(app.isTerminated) }
    }

    /// Puts it into the list in Boost.
    func note(_ name: String, path: String, memory: UInt64) {
        closed.removeAll { $0.path == path }
        closed.insert(Closed(path: path, name: name, at: Date(), memory: memory), at: 0)
        forgetOld()
        save()
        changed()
    }

    /// From the list in Boost.
    func openAgain(_ one: Closed) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: one.path), configuration: .init())
        closed.removeAll { $0 == one }
        save()
    }

    private func forgetOld() {
        let fresh = closed.filter { $0.at.timeIntervalSinceNow > -86400 }.prefix(5)
        if fresh.count != closed.count { closed = Array(fresh); save() }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(closed) else { return }
        work.async { [file] in try? data.write(to: file, options: .atomic) }
    }

    // MARK: Demo pictures

    func pretend() {
        judgements = [
            "/Applications/Xcode.app": Judgement(answer: .needed, reason: "runs other programs"), "/Applications/Docker.app": Judgement(answer: .yours, reason: "works in the background"),
            "/Applications/Safari.app": Judgement(answer: .yours, reason: "used 12 min ago"), "/Applications/Figma.app": Judgement(answer: .unused, reason: "not used for 9 h"),
            "/Applications/Spotify.app": Judgement(answer: .needed, reason: "playing sound"), "/System/Applications/Mail.app": Judgement(answer: .yours, reason: "for messages"),
        ]
        helpers = ["Clock", "Podcasts", "Stocks", "Weather"].map { AppPart(process: ProcessRef(pid: 1, start: 0), app: "/System/Applications/\($0).app", name: $0, path: "", work: 0, memory: 48_000_000) }
        closed = [Closed(path: "/System/Applications/Preview.app", name: "Preview", at: Date().addingTimeInterval(-4200), memory: 310_000_000)]
    }
}
