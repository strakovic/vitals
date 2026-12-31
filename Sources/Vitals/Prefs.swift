import Foundation

/// What the menu bar shows and the app's saved settings.
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let defaults = UserDefaults.standard

    /// Metrics shown in the menu bar, in order.
    @Published var bar: [Metric] { didSet { save() } }
    @Published var interval: Double { didSet { save() } }
    @Published var colorAlerts: Bool { didSet { save() } }
    /// Boost: the apps (bundle paths) to quit, and whether to shut down iOS Simulators.
    @Published var boostApps: Set<String> { didSet { save() } }
    @Published var boostSimulators: Bool { didSet { save() } }
    /// Apps that never go by themselves, also when nobody used them for a long time.
    @Published var keepApps: Set<String> { didSet { save() } }
    /// Close unused apps without being asked.
    @Published var autoTidy: Bool { didSet { save() } }
    /// Shut iOS Simulators down by themselves once Claude has been idle for 10 minutes.
    @Published var autoSimulators: Bool { didSet { save() } }
    /// Notify when the battery runs hot, naming the app that's working hardest.
    @Published var heatAlerts: Bool { didSet { save() } }
    /// It charges to 100% this one time, and this is the limit that comes back after that. 0: no. While it lasts, macOS only
    /// says that there is no limit.
    @Published var fullOnce: Int { didSet { save() } }
    /// Keep awake: off, while AI works, or always; plus apps that keep the Mac awake while open.
    @Published var awakeMode: String { didSet { save() } }
    @Published var awakeApps: Set<String> { didSet { save() } }
    /// While keeping awake: also with the lid closed, and also the screen.
    @Published var awakeLid: Bool { didSet { save() } }
    @Published var awakeScreen: Bool { didSet { save() } }
    /// Control, Option, Command and V opens Vitals from any app.
    @Published var shortcut: Bool { didSet { save() } }
    /// A small window with help comes up by itself when the Mac gets slow.
    @Published var lagHelp: Bool { didSet { save() } }

    private init() {
        bar = (defaults.stringArray(forKey: "bar") ?? ["cpu", "gpu", "ram", "temp"]).compactMap(Metric.init(rawValue:))
        interval = defaults.object(forKey: "interval") as? Double ?? 2
        colorAlerts = defaults.object(forKey: "colorAlerts") as? Bool ?? true
        boostApps = Set(defaults.stringArray(forKey: "boostApps") ?? [])
        boostSimulators = defaults.object(forKey: "boostSimulators") as? Bool ?? true
        keepApps = Set(defaults.stringArray(forKey: "keepApps") ?? [])
        autoTidy = defaults.object(forKey: "autoTidy") as? Bool ?? false
        autoSimulators = defaults.object(forKey: "autoSimulators") as? Bool ?? true
        heatAlerts = defaults.object(forKey: "heatAlerts") as? Bool ?? true
        fullOnce = defaults.integer(forKey: "fullOnce")
        awakeMode = defaults.string(forKey: "awakeMode") ?? "off"
        awakeApps = Set(defaults.stringArray(forKey: "awakeApps") ?? [])
        awakeLid = defaults.object(forKey: "awakeLid") as? Bool ?? false
        awakeScreen = defaults.object(forKey: "awakeScreen") as? Bool ?? false
        shortcut = defaults.object(forKey: "shortcut") as? Bool ?? true
        lagHelp = defaults.object(forKey: "lagHelp") as? Bool ?? true
    }

    private func save() {
        defaults.set(bar.map(\.rawValue), forKey: "bar")
        defaults.set(interval, forKey: "interval")
        defaults.set(colorAlerts, forKey: "colorAlerts")
        defaults.set(Array(boostApps), forKey: "boostApps")
        defaults.set(boostSimulators, forKey: "boostSimulators")
        defaults.set(Array(keepApps), forKey: "keepApps")
        defaults.set(autoTidy, forKey: "autoTidy")
        defaults.set(autoSimulators, forKey: "autoSimulators")
        defaults.set(heatAlerts, forKey: "heatAlerts")
        defaults.set(fullOnce, forKey: "fullOnce")
        defaults.set(awakeMode, forKey: "awakeMode")
        defaults.set(Array(awakeApps), forKey: "awakeApps")
        defaults.set(awakeLid, forKey: "awakeLid")
        defaults.set(awakeScreen, forKey: "awakeScreen")
        defaults.set(shortcut, forKey: "shortcut")
        defaults.set(lagHelp, forKey: "lagHelp")
    }
}
