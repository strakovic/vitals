import AppKit
import SwiftUI
import UserNotifications

/// Talks to macOS's own charge limit, the same one System Settings > Battery changes, through
/// PowerUI's PowerUISmartChargeClient (manual charge limit, "MCL"). No admin rights needed and
/// nothing below macOS is touched: powerd keeps doing the actual charging control.
///
/// Every question goes to another process, which on a busy Mac can take its time to answer. So nothing here is called
/// while drawing: the sampler asks for the limit (`PowerInfo.limit`), and changes are sent in the background.
enum ChargeControl {
    private static let queue = DispatchQueue(label: "vitals.charge", qos: .userInitiated)

    private static let client: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI", RTLD_NOW) != nil,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type,
              let made = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              made.responds(to: NSSelectorFromString("initWithClientName:")) else { return nil }
        return made.perform(NSSelectorFromString("initWithClientName:"), with: "Vitals")?.takeUnretainedValue() as? NSObject
    }()

    private typealias GetByte = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt8
    private typealias SetByte = @convention(c) (NSObject, Selector, UInt8, UnsafeMutablePointer<NSError?>?) -> Bool
    private typealias GetObject = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>?) -> Unmanaged<AnyObject>?
    private typealias Enable = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool

    private static var cached: (at: Date, limit: Int?) = (.distantPast, nil)

    /// This Mac lets apps change the limit. Known after the first reading.
    private(set) static var isAvailable = false
    /// The steps macOS accepts, like 80, 85, 90, 95, 100.
    private(set) static var choices = [80, 85, 90, 95, 100]

    /// The limit in percent (100 means no limit), asked for at most every 10 s. Waits for the answer.
    static func limit() -> Int? {
        queue.sync {
            if Date().timeIntervalSince(cached.at) < 10 { return cached.limit }
            var value: Int?
            if let client, let sel = selector("getMCLLimitWithError:", on: client) {
                var error: NSError?
                let raw = unsafeBitCast(client.method(for: sel), to: GetByte.self)(client, sel, &error)
                if error == nil, raw > 0 { value = Int(raw) }
            }
            if cached.at == .distantPast { learn() }
            cached = (Date(), value ?? cached.limit)       // no answer this time: what it said before
            return cached.limit
        }
    }

    /// Once: is there anything to control, and in which steps.
    private static func learn() {
        guard let client else { return }
        var steps: [Int] = []
        if let sel = selector("availableChargeLimitsWithError:", on: client) {
            var error: NSError?
            let list = unsafeBitCast(client.method(for: sel), to: GetObject.self)(client, sel, &error)?.takeUnretainedValue() as? [NSNumber]
            steps = list?.map(\.intValue).filter { $0 > 0 && $0 <= 100 } ?? []
        }
        let canSet = selector("setMCLLimit:error:", on: client) != nil
        DispatchQueue.main.async {
            isAvailable = canSet
            if !steps.isEmpty { choices = steps }
        }
    }

    /// Sets the limit; 100 switches it off. `done` comes back on the main thread.
    static func setLimit(_ percent: Int, done: @escaping () -> Void) {
        queue.async {
            if let client, let sel = selector("setMCLLimit:error:", on: client) {
                var error: NSError?
                if percent < 100, let enable = selector("enableMCL:", on: client) {
                    _ = unsafeBitCast(client.method(for: enable), to: Enable.self)(client, enable, &error)
                }
                _ = unsafeBitCast(client.method(for: sel), to: SetByte.self)(client, sel, UInt8(min(100, max(50, percent))), &error)
            }
            cached.at = Date(timeIntervalSince1970: 0)     // ask again at the next reading
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Lets it charge to 100% this one time. macOS drops the limit until six in the morning, also when you unplug it in
    /// between. When the charger goes in or out for the first time after that, it puts the old limit back.
    static func chargeToFullOnce(done: @escaping (Bool) -> Void) {
        queue.async {
            var ok = false
            if let client, let sel = selector("temporarilyOverrideMCLTargetSoC:error:", on: client) {
                var error: NSError?
                ok = unsafeBitCast(client.method(for: sel), to: SetByte.self)(client, sel, 100, &error) && error == nil
            }
            cached.at = Date(timeIntervalSince1970: 0)
            DispatchQueue.main.async { done(ok) }
        }
    }

    private static func selector(_ name: String, on client: NSObject) -> Selector? {
        let sel = NSSelectorFromString(name)
        return client.responds(to: sel) ? sel : nil
    }
}

/// Watches battery heat, the thing that wears a battery fastest after sitting at 100%.
/// When it stays hot for a minute it sends one notification naming the busiest app, then
/// waits half an hour before it would say so again.
final class BatteryGuard {
    static let shared = BatteryGuard()
    static let hot: Double = 38

    private var hotSince: Date?
    private var lastAlert: Date = .distantPast
    /// "Charge to 100% once" was started just now, and macOS may still give the old limit.
    private var fullOnceSince: TimeInterval = -.infinity
    /// The next six in the morning.
    var fullOnceEnds: Date?

    func startFullOnce(limit: Int) {
        ChargeControl.chargeToFullOnce { [self] ok in
            guard ok else { return }
            (fullOnceSince, fullOnceEnds) = (ProcessInfo.processInfo.systemUptime, nil)
            Prefs.shared.fullOnce = limit
        }
    }

    func check(system: SystemSnapshot, apps: [AppUsage], sessions: [ClaudeSession]) {
        let p = system.power
        if Prefs.shared.fullOnce > 0 {
            let ends = fullOnceEnds ?? Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 6), matchingPolicy: .nextTime) ?? .distantFuture
            fullOnceEnds = ends
            // There is a limit again, the old one or a new one: the one time is over. It is over too when macOS should have
            // brought the old one back and there is none: then somebody switched it off.
            let isOver = p.limit != nil ? ProcessInfo.processInfo.systemUptime - fullOnceSince > 30 : p.hasBattery && !p.pluggedIn && Date() > ends
            if isOver { (Prefs.shared.fullOnce, fullOnceEnds) = (0, nil) }
        }
        let temp = p.batteryTemp > 0 ? p.batteryTemp : system.batteryTemp
        guard Prefs.shared.heatAlerts, p.hasBattery, temp >= Self.hot else { hotSince = nil; return }
        let since = hotSince ?? Date()
        hotSince = since
        guard Date().timeIntervalSince(since) >= 60, Date().timeIntervalSince(lastAlert) >= 30 * 60 else { return }
        lastAlert = Date()
        let app = apps.max { $0.cpu + $0.gpu < $1.cpu + $1.gpu }
        let chat = app?.isAgent == true ? sessions.filter { $0.tool == app?.tool }.max { $0.cpu + $0.gpu < $1.cpu + $1.gpu } : nil
        let busiest = chat.map { (name: "The chat “\($0.name)”", cpu: $0.cpu) } ?? app.map { (name: $0.name, cpu: $0.cpu) }
        let content = UNMutableNotificationContent()
        content.title = "Battery is hot: \(Int(temp.rounded())) °C"
        content.body = (busiest.map { "\($0.name) is working hardest (\(Int($0.cpu.rounded()))% CPU). " } ?? "")
            + "Heat wears the battery fastest; close what you don't need or give the Mac some air."
        // The first time there is something to say, macOS asks if Vitals may say it.
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { isAllowed, _ in
            if isAllowed { center.add(UNNotificationRequest(identifier: "battery-heat", content: content, trigger: nil)) }
        }
    }

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }
}

/// Under the battery's history: is it protected, where charging stops, and how worn it is.
struct BatteryCare: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var prefs: Prefs
    /// The limit you just chose. macOS needs a moment to say the same.
    @State private var chosen: Int?

    var body: some View {
        let p = monitor.system.power
        let temp = p.batteryTemp > 0 ? p.batteryTemp : monitor.system.batteryTemp
        let once = prefs.fullOnce >= 50, limit = chosen ?? (once ? prefs.fullOnce : p.limit ?? 100)
        VStack(spacing: 0) {
            Text(sentence(limit: limit, temp: temp, once: once ? p : nil)).font(Theme.sentence).lineSpacing(2).lineLimit(2)
                .frame(width: Theme.width, height: 56, alignment: .leading)
            Rule(color: Theme.line).frame(width: Theme.width)
            if ChargeControl.isAvailable {
                Line(title: "Stop charging at") {
                    Words(options: ChargeControl.choices.map { ($0, $0 >= 100 ? "Off" : "\($0)%") }, selection: Binding(get: { limit }, set: choose), spacing: 12)
                }
                if limit < 100 {
                    Line(title: "Charge to 100% once") {
                        if once { word("Cancel") { choose(limit) } }
                        else { word("Start") { BatteryGuard.shared.startFullOnce(limit: limit) } }
                    }
                    .help("For a long day away from power. After six the next morning, macOS brings the limit back when you unplug")
                }
            } else {
                Line(title: "Stop charging early") {
                    word("Battery settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { PanelController.leave(for: url) }
                    }
                }
            }
            Line(title: "Tell me when it gets hot", caption: "from \(Int(BatteryGuard.hot)) °C") {
                Switch(label: "Tell me when it gets hot", isOn: Binding(get: { prefs.heatAlerts }, set: { on in
                    prefs.heatAlerts = on
                    if on { BatteryGuard.requestPermission() }
                }))
            }
            Line(title: "Health", caption: p.capacityDesign > 0 ? "\(p.capacityNow) of \(p.capacityDesign) mAh" : nil, share: p.health) {
                Text(p.health > 0 ? Fmt.percent(p.health) : "no reading").font(Theme.strong)
            }
            Line(title: "Charge cycles", caption: "of 1,000", share: Double(p.cycleCount) / 1000) {
                Text(verbatim: p.cycleCount > 0 ? "\(p.cycleCount)" : "no reading").font(Theme.strong)
            }
        }
        .onChange(of: p.limit) { chosen = nil }
    }

    private func sentence(limit: Int, temp: Double, once: PowerInfo?) -> String {
        if let once {
            return (once.batteryPercent >= 99 ? "Full this once." : once.pluggedIn ? "Charging to 100% this once." : "It can charge to 100% this once.")
                + " After that it stops at \(limit)% again."
        }
        if temp >= 35 { return "It is \(Int(temp.rounded())) °C warm, and heat wears it. Close heavy apps or give your Mac some air." }
        return limit < 100 ? "Protected. It stops charging at \(limit)% and stays cool." : "It charges to 100%. A limit makes it last longer."
    }

    private func choose(_ percent: Int) {
        chosen = percent
        prefs.fullOnce = 0
        ChargeControl.setLimit(percent) {
            monitor.tick(forceScan: false)
            // Should macOS not have taken it, the page must not go on saying so.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if chosen == percent { chosen = nil } }
        }
    }

    private func word(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Theme.smallStrong).frame(height: 20) }.buttonStyle(Acts())
    }
}
