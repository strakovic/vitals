import AppKit
import IOKit.pwr_mgt
import Network
import os
import SwiftUI

/// When to keep the Mac from going to sleep on its own.
enum AwakeMode: String, CaseIterable {
    case off, working, always
    var title: String {
        switch self {
        case .off: "Off"
        case .working: "While AI works"
        case .always: "Always"
        }
    }
}

/// Keeps the Mac awake while AI agents work, while chosen apps are open, or until turned off, with a standard power
/// assertion (the same mechanism video players use).
///
/// That alone doesn't stop the sleep that comes from closing the lid, which is what ended most of the long tasks. So, if
/// you want it, the lid is switched off too, for exactly as long as there is a reason. When the work is done with the lid
/// closed, the Mac goes to sleep right then.
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()
    /// Agents often pause between steps; stay awake this long after the last busy moment. With the lid closed every gap
    /// would be a sleep nobody wakes it from, so then longer.
    private static let grace: TimeInterval = 3 * 60, graceClosed: TimeInterval = 10 * 60

    /// Something that went wrong while you were away.
    struct News {
        var short: String, text: String
        var at = Date()
        var from: Date?             // when that sleep began, if it was one
    }

    @Published private(set) var since: Date?
    @Published private(set) var reason = ""
    /// The Mac stays awake with the lid closed, right now.
    @Published private(set) var lidToo = false
    /// macOS refused. Nobody should think it is on when it isn't.
    @Published private(set) var refused = false
    /// Another app has switched off all sleep.
    @Published private(set) var sleepIsOff = false
    @Published private(set) var news: News?

    private let queue = DispatchQueue(label: "vitals.awake", qos: .userInitiated)
    private let locks = PowerLocks()                // only touched on that queue
    private var closed = false
    private var lastBusy: Date = .distantPast
    private var openApp: (path: String?, at: Date) = (nil, .distantPast)
    private var last: (sessions: [ClaudeSession], system: SystemSnapshot, wall: Date, up: TimeInterval)?
    /// Demo pictures must not change anything on the Mac.
    var pretending = false

    var isOn: Bool { since != nil }

    /// Called after every sample on the main thread.
    func check(sessions: [ClaudeSession], system: SystemSnapshot) {
        let wall = Date(), up = ProcessInfo.processInfo.systemUptime
        if let last, isOn { noticeSleep(from: last.wall, to: wall, awake: up - last.up) }
        last = (sessions, system, wall, up)
        decide()
    }

    /// Right after a change in the settings.
    func recheck() { if last != nil { decide() } }

    private func decide() {
        guard let last else { return }
        let prefs = Prefs.shared, s = last.system
        let working = last.sessions.filter(\.isWorking).count
        if working > 0 { lastBusy = Date() }
        // The longer wait only goes on with something that is on. It never starts it again.
        let byAI = Date().timeIntervalSince(lastBusy) < (closed && isOn ? Self.graceClosed : Self.grace)
        var why: String?
        switch AwakeMode(rawValue: prefs.awakeMode) ?? .off {
        case .always: why = Self.always
        case .working where working > 0: why = working == 1 ? "1 chat is working" : "\(working) chats are working"
        case .working where byAI: why = "a chat just finished"
        case .working, .off: break
        }
        if why == nil, let app = chosenApp(prefs.awakeApps) {
            why = "\((app as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")) is open"
        }
        let plan = PowerLocks.Plan(on: why != nil, screen: prefs.awakeScreen, lid: prefs.awakeLid, byAI: byAI,
                                   onBattery: s.power.hasBattery && !s.power.pluggedIn, charge: s.power.batteryPercent,
                                   heat: s.heat.level, body: max(s.batteryTemp, s.power.batteryTemp))
        if pretending { return publish(why, .init(on: plan.on, lid: plan.on && plan.lid, closed: false, sleepIsOff: false)) }
        queue.async { [locks] in
            let result = locks.apply(plan)
            DispatchQueue.main.async { self.publish(why, result) }
        }
    }

    private func publish(_ why: String?, _ result: PowerLocks.Result) {
        closed = result.closed
        let failed = why != nil && !result.on
        if refused != failed { refused = failed }
        if result.on, since == nil { since = Date() } else if !result.on, since != nil { since = nil }
        if reason != (why ?? "") { reason = why ?? "" }
        if lidToo != result.lid { lidToo = result.lid }
        if sleepIsOff != result.sleepIsOff { sleepIsOff = result.sleepIsOff }
        if let stop = result.stopped {
            let time = Date().formatted(date: .omitted, time: .shortened)
            news = News(short: "Slept at \(time)", text: "Slept at \(time): \(stop.text)")
        } else if let old = news, Date().timeIntervalSince(old.at) > 12 * 3600 { news = nil }
    }

    /// The clock went on, but the Mac didn't: it slept, although it was supposed to stay awake.
    private func noticeSleep(from: Date, to: Date, awake: TimeInterval) {
        guard to.timeIntervalSince(from) - awake > 60 else { return }
        since = to                                  // awake for so long, not the night too
        // A sleeping Mac wakes up for a moment every quarter of an hour. That is still the same sleep, for the same reason.
        var from = from
        if let old = news, from.timeIntervalSince(old.at) < 600 {
            guard let start = old.from else { news?.at = to; return }
            from = start
        }
        let a = from.formatted(date: .omitted, time: .shortened), b = to.formatted(date: .omitted, time: .shortened)
        let then = reason == Self.always ? "keep awake was on" : reason.replacingOccurrences(of: " are ", with: " were ").replacingOccurrences(of: " is ", with: " was ")
        let advice = !LidSleep.hasLid || lidToo ? "" : Prefs.shared.awakeLid ? lidNote : " Closing the lid does that. Turn on “Also with the lid closed” if it should go on."
        news = News(short: "Slept \(a) to \(b)", text: "Slept from \(a) to \(b), although \(then)." + advice, from: from)
    }

    /// Awake, but only while the lid is open.
    private var lidMustStayOpen: Bool { LidSleep.hasLid && !lidToo && !closed }
    /// You didn't ask for more, or right now it is not possible.
    private var lidNote: String {
        Prefs.shared.awakeLid ? " With a low battery, a hot Mac, or on battery without AI at work, closing the lid still puts it to sleep."
            : " Closing the lid still puts it to sleep. You can change that in the settings."
    }
    private static let always = "until you turn it off"

    /// One of the chosen apps that is open. Looked up every 10 seconds, not at every reading.
    private func chosenApp(_ chosen: Set<String>) -> String? {
        guard !chosen.isEmpty else { return nil }
        if Date().timeIntervalSince(openApp.at) >= 10 || openApp.path.map(chosen.contains) == false {
            openApp = (NSWorkspace.shared.runningApplications.lazy.compactMap { $0.bundleURL?.path }.first(where: chosen.contains), Date())
        }
        return openApp.path
    }

    /// Quitting: everything back to normal, before we are gone.
    func letGo() { queue.sync { _ = locks.apply(.init(on: false, screen: false, lid: false, byAI: false, onBattery: false, charge: 100, heat: 0, body: 0)) } }

    /// Demo pictures only: pretend it has been awake for a while.
    func backdate(_ seconds: TimeInterval) { if since != nil { since = Date().addingTimeInterval(-seconds) } }

    /// What is true right now, in a few words.
    var status: String {
        if refused { return "macOS did not allow it" }
        if let news { return news.short }
        if sleepIsOff { return "Another app blocks all sleep" }
        guard isOn else { return Prefs.shared.awakeMode == AwakeMode.working.rawValue ? "Off now, no chat is working" : "Sleeps as usual" }
        return lidToo ? "On, you can close the lid" : lidMustStayOpen ? "On, but keep the lid open" : "On, " + reason
    }

    /// The same with everything there is to know, for the settings and the tooltip.
    var details: String {
        if refused { return "macOS did not allow Vitals to keep the Mac awake." }
        if let news { return news.text }
        if sleepIsOff { return "Another app has turned sleep off. The Mac will not sleep at all, not even with an empty battery." }
        guard let since else { return "The Mac sleeps as usual." }
        return "Awake for \(Fmt.age(Date().timeIntervalSince(since))), \(reason)." + (lidToo ? " You can close the lid." : lidMustStayOpen ? lidNote : "")
    }

    /// You had the panel open, so you know.
    func readNews() { if news != nil { news = nil } }
}

/// The calls to macOS behind it. They go to other programs, which can take their time on a busy Mac, so they all run on
/// one background queue.
private final class PowerLocks {
    struct Plan {
        var on: Bool, screen: Bool, lid: Bool, byAI: Bool
        var onBattery: Bool, charge: Double, heat: Int, body: Double
    }

    struct Result {
        var on: Bool, lid: Bool, closed: Bool, sleepIsOff: Bool
        /// Just now it let the Mac sleep with the lid closed, for this reason.
        var stopped: Stop?
    }

    /// In a closed bag nobody notices an empty or a hot battery, so there sleep wins. Without internet AI can't work anyway.
    enum Stop {
        case battery, heat, internet
        var text: String {
            switch self {
            case .battery: "the battery was at 20%."
            case .heat: "the Mac got too hot."
            case .internet: "no internet for 5 minutes. Connect the Mac to your phone's hotspot before you leave."
            }
        }
    }

    private var idle: IOPMAssertionID = 0, screen: IOPMAssertionID = 0, adapter: IOPMAssertionID = 0
    /// We flipped the lid switch, now or in an earlier life, and still have to flip it back.
    private lazy var lidIsOff = LidSleep.isOwed
    private var sentAt: TimeInterval = 0, checkedAt: TimeInterval = 0, changedAt: TimeInterval = 0
    private var surroundings: [Bool] = []
    private var wasClosed = false
    /// One line for each change, for the day somebody says "it slept anyway":
    /// log show --last 1d --predicate 'subsystem == "app.diferent.Vitals" && category == "awake"'
    private static let log = Logger(subsystem: "app.diferent.Vitals", category: "awake")
    private var logged = ""
    /// Gave up with the lid closed. It stays that way until you open it, so nothing flips on and off in a bag.
    private var gaveUp = false
    private let internet = Internet()

    func apply(_ plan: Plan) -> Result {
        set(&idle, kIOPMAssertionTypePreventUserIdleSystemSleep, "Vitals keeps the Mac awake", plan.on)
        set(&screen, kIOPMAssertionTypePreventUserIdleDisplaySleep, "Vitals keeps the screen on", plan.on && plan.screen)
        let on = idle != 0, now = secondsWithSleep()
        let closed = LidSleep.isClosed ?? false, otherScreen = LidSleep.hasOtherScreen
        let away = closed && plan.onBattery                 // maybe in a bag
        if !closed { gaveUp = false }
        internet.watch(lidIsOff && away && plan.byAI)

        var stop: Stop?
        if plan.onBattery, plan.charge <= 20 { stop = .battery }
        else if plan.heat >= 3 || (closed && plan.body >= 45) || (away && plan.body <= 0) { stop = .heat }      // no reading: no risk
        else if internet.missing >= 5 * 60 { stop = .internet }

        // macOS flips the same switch when the charger, the lid or a screen changes, about a second later.
        if surroundings != [closed, plan.onBattery, otherScreen] || now - checkedAt > 15 { changedAt = now }
        (surroundings, checkedAt) = ([closed, plan.onBattery, otherScreen], now)

        var stopped: Stop?
        // Only AI at work is worth a running Mac in a closed bag. For everything else it needs the charger.
        let wanted = on && plan.lid && stop == nil && !gaveUp && (plan.byAI || !plan.onBattery)
        if wanted {
            // Half awake with the screen off, macOS is about to sleep again. Too late to change its mind.
            if lidIsOff ? now - sentAt >= 9.9 || now - changedAt < 10 : !LidSleep.isDarkWake {
                lidIsOff = LidSleep.stop()
                sentAt = now
            }
            // Covers the moment macOS flips the switch back. Only while closed, so Sleep in the Apple menu keeps working.
            set(&adapter, kIOPMAssertNetworkClientActive, "Vitals keeps the closed Mac awake", lidIsOff && closed)
            // macOS doesn't lock a Mac that stays awake when it closes. With the screen off it does.
            if lidIsOff, closed, !wasClosed, !otherScreen { LidSleep.screenOff() }
        } else if lidIsOff {
            set(&adapter, kIOPMAssertNetworkClientActive, "", false)
            // With another screen connected the switch may be macOS's own by now: that is how a closed Mac works at a desk.
            // Then it waits until the screen is gone, unless the closed Mac gets too hot or too empty.
            if !otherScreen || (away && (stop == .battery || stop == .heat)) {
                if closed, on, plan.lid, let stop {
                    gaveUp = true
                    if !LidSleep.isOffForAll { stopped = stop }     // another app keeps it awake all the same
                }
                LidSleep.restore()                          // closed: the Mac goes to sleep now
                lidIsOff = false
            } else {
                Guard.need(.lid, false)                     // it could not do more about it either
            }
        }
        wasClosed = closed
        Guard.beat()
        let line = "awake: \(on), lid: \(closed ? "closed" : "open"), may close: \(wanted && lidIsOff), AI at work: \(plan.byAI), "
            + "power: \(plan.onBattery ? "battery" : "charger"), other screen: \(otherScreen), stop: \(stop.map { "\($0)" } ?? "none")"
        if line != logged {
            logged = line
            Self.log.notice("\(line, privacy: .public), macOS says closing sleeps: \(LidSleep.causesSleep)")
        }
        return Result(on: on, lid: wanted && lidIsOff, closed: closed, sleepIsOff: LidSleep.isOffForAll, stopped: stopped)
    }

    private func set(_ id: inout IOPMAssertionID, _ type: String, _ name: String, _ on: Bool) {
        if on, id == 0 {
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &id) != kIOReturnSuccess { id = 0 }
        } else if !on, id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }
}

/// How long the internet has been gone. Only watched while that matters.
private final class Internet {
    private var monitor: NWPathMonitor?
    private let lock = NSLock()
    private var lostAt: Date?

    var missing: TimeInterval { lock.withLock { lostAt.map { Date().timeIntervalSince($0) } ?? 0 } }

    func watch(_ on: Bool) {
        if on, monitor == nil {
            let m = NWPathMonitor()
            m.pathUpdateHandler = { [weak self] path in
                guard let self else { return }
                self.lock.withLock { self.lostAt = path.status == .satisfied ? nil : self.lostAt ?? Date() }
            }
            m.start(queue: DispatchQueue(label: "vitals.internet", qos: .utility))
            monitor = m
        } else if !on, monitor != nil {
            monitor?.cancel()
            monitor = nil
            lock.withLock { lostAt = nil }
        }
    }
}

/// The switch that decides if closing the lid puts the Mac to sleep.
///
/// It lives in the kernel, any app you run may flip it, and it stays the way it was left, even when that app is gone. So
/// Vitals always puts it back: when the reason ends, when it quits, at the next start, and, should Vitals crash, hang or be
/// killed, through the guard.
enum LidSleep {
    private static let key = "lidSleepStopped"

    /// We flipped it and did not flip it back yet.
    static var isOwed: Bool { UserDefaults.standard.bool(forKey: key) }

    /// Closing the lid no longer puts the Mac to sleep.
    static func stop() -> Bool {
        if !isOwed { UserDefaults.standard.set(true, forKey: key) }     // written down before, so it can't be forgotten
        guard Guard.start(.lid), send(true) else { restore(); return false }
        return true
    }

    /// Closing the lid puts the Mac to sleep again. If it is closed already, that happens now.
    static func restore() {
        if isOwed {
            _ = send(false)
            UserDefaults.standard.removeObject(forKey: key)
        }
        Guard.need(.lid, false)
    }

    /// At the next start, and in the guard: whatever was left behind. Not while another screen is connected (see above).
    static func restoreLeftovers() { if isOwed, !hasOtherScreen { restore() } }

    private static func send(_ stopped: Bool) -> Bool {
        let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard port != 0 else { return false }
        defer { IOServiceClose(port) }
        var value: UInt64 = stopped ? 1 : 0
        return IOConnectCallScalarMethod(port, UInt32(kPMSetClamshellSleepState), &value, 1, nil, nil) == kIOReturnSuccess
    }

    // MARK: What the Mac says

    /// nil on a Mac without a lid.
    static var isClosed: Bool? { value("AppleClamshellState") as? Bool }
    static let hasLid = isClosed != nil
    /// What closing the lid would do. macOS only works this out again when the lid or the charger moves.
    static var causesSleep: Bool { value("AppleClamshellCausesSleep") as? Bool ?? false }
    /// Another app has switched off all sleep, also the one that saves an empty battery.
    static var isOffForAll: Bool { value("SleepDisabled") as? Bool ?? false }
    /// Awake for a moment with screen and sound off, the way a sleeping Mac looks for mail.
    static var isDarkWake: Bool { ((value("System Capabilities") as? NSNumber)?.intValue ?? 15) & 2 == 0 }

    static var hasOtherScreen: Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    static func screenOff() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        p.standardOutput = FileHandle.nullDevice
        try? p.run()
    }

    private static func value(_ key: String) -> Any? {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IOPower:/IOPowerConnection/IOPMrootDomain")
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return property(root, key)
    }

    /// `--lid-test`: flips the switch for a few seconds and shows what macOS answers.
    static func test() {
        func state(_ when: String) { print(when, "closed:", isClosed as Any, "closing sleeps:", value("AppleClamshellCausesSleep") as Any, "all sleep off:", isOffForAll, "dark wake:", isDarkWake, "other screen:", hasOtherScreen) }
        state("before")
        print("switch off:", send(true) ? "accepted" : "refused")
        Thread.sleep(forTimeInterval: 3)
        state("during")
        print("switch on:", send(false) ? "accepted" : "refused")
        state("after ")
    }
}

/// The bottom line of the panel: the choice, and what is true right now.
struct AwakeRow: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject private var awake = KeepAwake.shared

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Keep awake").font(Theme.strong)
                Text(awake.status).font(Theme.note).foregroundStyle(Theme.dim)
            }
            .lineLimit(1)
            .help(awake.details)
            Spacer(minLength: 0)
            Words(options: AwakeMode.allCases.map { ($0.rawValue, $0.title) }, selection: $prefs.awakeMode)
        }
        .frame(width: Theme.width, height: 48)
    }
}

/// The rest of keep awake, in the settings.
struct AwakeSettings: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject private var awake = KeepAwake.shared

    var body: some View {
        VStack(spacing: 0) {
            SectionHead(title: "Keep awake") {
                Text(AwakeMode(rawValue: prefs.awakeMode)?.title ?? "")
            }
            if awake.news != nil || awake.sleepIsOff || awake.refused { note(awake.details, color: Theme.paper) }
            if LidSleep.hasLid {
                Line(title: "Also with the lid closed") { Switch(label: "Also with the lid closed", isOn: $prefs.awakeLid) }
                note(prefs.awakeMode == AwakeMode.off.rawValue && prefs.awakeApps.isEmpty
                    ? "Keep awake is off, so this does nothing yet. Choose “\(AwakeMode.working.title)” on the first page."
                    : "AI goes on after you close the Mac. It still sleeps when it gets too hot, and on battery at 20% or after 5 minutes without internet. Don't put it in a bag while it works."
                    + (prefs.awakeMode == AwakeMode.always.rawValue || !prefs.awakeApps.isEmpty ? " When no AI is working, this needs the charger." : ""))
            }
            Line(title: "Keep the screen on too") { Switch(label: "Keep the screen on too", isOn: $prefs.awakeScreen) }
            Line(title: "Also while an app is open") { word("Add app", addApp) }
            ForEach(prefs.awakeApps.sorted(), id: \.self) { path in
                Line(title: FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""), strong: true) {
                    word("Remove") { prefs.awakeApps.remove(path) }
                }
            }
        }
    }

    private func note(_ text: String, color: Color = Theme.dim) -> some View {
        VStack(spacing: 0) {
            Text(text).font(Theme.note).foregroundStyle(color).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .frame(width: Theme.width, alignment: .leading)
                .padding(.vertical, 7)
            Rule(color: Theme.line)
        }
        .frame(width: Theme.width)
    }

    private func word(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Theme.smallStrong).frame(height: 20) }.buttonStyle(Acts())
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard PanelController.run(panel) == .OK else { return }
        panel.urls.forEach { prefs.awakeApps.insert($0.path) }
    }
}
