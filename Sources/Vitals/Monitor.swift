import AppKit
import Combine
import Foundation

/// Everything the menu bar can show.
enum Metric: String, CaseIterable, Codable, Identifiable {
    case cpu, gpu, ram, temp, power, net, disk, battery, claude
    var id: String { rawValue }

    var label: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .ram: "RAM"
        case .temp: "TEMP"
        case .power: "PWR"
        case .net: "NET"
        case .disk: "DISK"
        case .battery: "BAT"
        case .claude: "AI"
        }
    }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .ram: "Memory"
        case .temp: "Temperature"
        case .power: "Power"
        case .net: "Network"
        case .disk: "Disk"
        case .battery: "Battery"
        case .claude: "Working chats"
        }
    }

    /// For a row of all of them.
    var short: String { self == .temp ? "Temp" : title }
}

struct SystemSnapshot {
    var cpu = 0.0
    var cores: [Double] = []
    var gpu = 0.0
    var memory = MemoryInfo()
    var cpuTemp = 0.0
    var batteryTemp = 0.0
    /// How warm the Mac itself is: measured at the battery, in the middle of its body. The chip can't tell. It jumps by ten
    /// degrees with every bit of work, and gets hotter when cooler air lets it run faster. A Mac without a battery has only the chip.
    var temperature: Double { batteryTemp > 0 ? batteryTemp : cpuTemp }
    var power = PowerInfo()
    var netIn = 0.0, netOut = 0.0       // bytes per second
    var diskRead = 0.0, diskWrite = 0.0 // bytes per second
    var heat = HeatInfo()
    /// Seconds macOS took to answer a small question, the way you would feel it. Only asked while the Mac has a lot to do.
    var reaction = 0.0
}

/// Samples the machine on a background queue and publishes the results on the main thread.
/// The per-process scan (the only part that touches every process) runs every tick while the
/// panel is open and every few ticks otherwise, so there is always a fresh baseline.
final class Monitor: ObservableObject {
    // Not @Published: changes are announced only while the panel is open. Closed, nobody is looking, and the panel that
    // is kept ready must not redraw behind the scenes.
    private(set) var system = SystemSnapshot()
    private(set) var apps: [AppUsage] = []
    private(set) var sessions: [ClaudeSession] = []
    /// Widgets and other small parts of apps that are closed.
    private(set) var parts: [AppPart] = []
    /// Goes up with every look at the processes, so lists know when to rank again.
    private(set) var scans = 0

    var onUpdate: (() -> Void)?
    /// Made-up numbers, for public pictures.
    private(set) var isDemo = false
    let store = HistoryStore()
    var panelOpen = false {
        didSet {
            guard panelOpen != oldValue else { return }
            let open = panelOpen
            queue.async { self.openFlag = open }
            settledBy = open ? .max : 0
            openedAt = ProcessInfo.processInfo.systemUptime
            if open { objectWillChange.send() }                      // what we already know, at once
            start(interval: chosenInterval, after: chosenInterval)   // same rhythm, other priority
            guard open else { return }
            tick(forceScan: true)                                    // and fresh numbers right after
            // Those say what every program did since the last look, up to a minute ago. A second look tells what it does now.
            queue.asyncAfter(deadline: .now() + 0.45, qos: .userInitiated, flags: .enforceQoS) { [weak self] in
                if let self, self.openFlag { self.sample(forceScan: true, isSecond: true) }
            }
        }
    }
    private var openedAt: TimeInterval = 0
    /// The look that brought the numbers of now, counted like `scans`.
    private var settledBy = 0
    /// The panel opens with an order that can be a minute old. Until the numbers of now are in, the lists sort themselves at
    /// every look, unless the pointer has been on a row for long enough to click it.
    func isSettling(underPointer: Bool) -> Bool {
        scans <= settledBy && (!underPointer || ProcessInfo.processInfo.systemUptime - openedAt < 0.7)
    }
    private var openFlag = false            // panelOpen, for the sampler's queue
    /// What the menu bar shows. With the panel closed, readings nobody can see are taken less often.
    var barMetrics: [Metric] = [] { didSet { let now = Set(barMetrics); queue.async { self.barSet = now } } }
    private var barSet: Set<Metric> = []

    private let queue = DispatchQueue(label: "vitals.sampler", qos: .utility, autoreleaseFrequency: .workItem)
    private var timer: DispatchSourceTimer?
    private let cpuReader = CPUReader()
    private let thermal = ThermalReader()
    private let heatReader = HeatReader()
    private let reactionProbe = ReactionProbe()
    private var lastReaction = 0.0
    private let scanner = ProcessScanner()
    private var network = NetworkReader()
    private var lastNetRead: TimeInterval = 0
    private var lastDisk: (UInt64, UInt64, TimeInterval)?
    private var netRate = (0.0, 0.0)
    private var diskRate = (0.0, 0.0)
    private var tickCount = 0
    private var chosenInterval: TimeInterval = 2
    private var currentInterval: TimeInterval = 2       // the same, for the sampler's queue
    private var lastSampleAt: TimeInterval = 0, lastClock: TimeInterval = 0
    private var lastPower = PowerInfo()
    private var lastPowerRead: TimeInterval = 0
    /// The processor's share since the last look at the processes, to tell how much the kernel itself used.
    private var cpuSinceScan = (sum: 0.0, count: 0)
    private var lastTempRead: TimeInterval = 0
    private var lastTemps: (cpu: Double, battery: Double) = (0, 0)
    private var chipAt: TimeInterval = 0, bodyAt: TimeInterval = 0      // when each of them last answered

    /// The readings of the last few minutes, for the chart on the first page.
    var recent: [HistoryPoint] {
        guard let end = store.fine.last?.t else { return [] }
        return store.fine.suffix(from: store.fine.lastIndex { end - $0.t > recentSpan }.map { $0 + 1 } ?? 0).map { $0 }
    }
    /// Three minutes, if you did not choose another rhythm.
    var recentSpan: Double { 90 * chosenInterval }

    init() { restoreRecent() }

    // MARK: Demo data (for screenshots and the website, `--snapshot <dir> --demo`)

    func loadDemo() {
        var s = SystemSnapshot()
        s.cores = [0.42, 0.38, 0.47, 0.35, 0.71, 0.64, 0.22, 0.12]
        s.cpu = 0.34
        s.gpu = 0.27
        s.memory = MemoryInfo(used: 11_600_000_000, total: 17_179_869_184, swap: 0, pressure: 1)
        s.cpuTemp = 58
        s.batteryTemp = 32
        s.heat = HeatInfo(level: 0, loss: nil, canMeasure: true)
        if ProcessInfo.processInfo.environment["VITALS_HOT"] != nil {          // preview a Mac that heat slows down
            (s.cpuTemp, s.batteryTemp) = (91, 39)
            s.heat = HeatInfo(level: 2, loss: 0.3, canMeasure: true)
        }
        s.power = PowerInfo(systemWatts: 14.2, batteryPercent: 80, charging: false, pluggedIn: true, hasBattery: true,
                            cycleCount: 212, health: 0.93, batteryTemp: 32, capacityNow: 5360, capacityDesign: 5760, limit: 80)
        if ProcessInfo.processInfo.environment["VITALS_DESKTOP"] != nil { (s.power, s.batteryTemp) = (PowerInfo(), 0) }   // preview a Mac without a battery
        s.netIn = 2_400_000
        s.netOut = 310_000
        s.diskRead = 18_000_000
        s.diskWrite = 6_500_000
        system = s
        func app(_ path: String, _ name: String, cpu: Double, gpu: Double, gb: Double, tool: AITool? = nil) -> AppUsage {
            AppUsage(id: path, name: name, cpu: cpu, gpu: gpu, memory: UInt64(gb * 1_073_741_824), watts: cpu / 8, own: [ProcessRef(pid: 1, start: 0)], tool: tool)
        }
        apps = [
            app("claude-code", "Claude Code", cpu: 11.9, gpu: 0, gb: 1.6, tool: .claudeCode),
            app("/Applications/Xcode.app", "Xcode", cpu: 7.6, gpu: 3, gb: 3.1),
            app("/Applications/Figma.app", "Figma", cpu: 4.1, gpu: 12, gb: 1.4),
            app("agent:codex", "Codex", cpu: 3.4, gpu: 0, gb: 0.2, tool: .codex),
            app("/Applications/Safari.app", "Safari", cpu: 2.8, gpu: 4, gb: 1.9),
            app(ProcessScanner.systemKey, "macOS", cpu: 2.1, gpu: 5, gb: 1.8),
            app("/Applications/Docker.app", "Docker", cpu: 1.2, gpu: 0, gb: 2.2),
            app("/Applications/Spotify.app", "Spotify", cpu: 0.7, gpu: 1, gb: 0.4),
            app("/System/Applications/Mail.app", "Mail", cpu: 0.2, gpu: 0, gb: 0.3),
        ]
        let now = Date()
        func task(_ pid: pid_t, _ command: String, cpu: Double, mb: Double, age: TimeInterval, helper: Bool = false) -> ClaudeTask {
            ClaudeTask(pid: pid, command: command, cpu: cpu, memory: UInt64(mb * 1_000_000), age: age, isHelper: helper)
        }
        // Totals are the agent's own process plus everything it started, as in a real scan.
        func session(_ pid: pid_t, _ name: String, _ status: String, _ folder: String, started: TimeInterval,
                     cpu: Double, mb: Double, tasks: [ClaudeTask] = [], tool: AITool = .claudeCode) -> ClaudeSession {
            var s = ClaudeSession(pid: pid, name: name, status: status, folder: folder,
                                  startedAt: now.addingTimeInterval(-started), tasks: tasks, tool: tool)
            s.cpu = cpu + tasks.reduce(0) { $0 + $1.cpu }
            s.memory = UInt64(mb * 1_000_000) + tasks.reduce(0) { $0 + $1.memory }
            return s
        }
        sessions = [
            session(90001, "Ship the onboarding flow", "busy", "~/code/atlas", started: 5400, cpu: 0.6, mb: 312, tasks: [
                task(90011, "swift build -c release", cpu: 7.4, mb: 486, age: 41),
                task(90013, "npx -y @playwright/mcp", cpu: 0.1, mb: 96, age: 5300, helper: true),
            ]),
            session(90002, "Fix flaky checkout tests", "busy", "~/code/shop", started: 2700, cpu: 0.4, mb: 268, tasks: [
                task(90021, "pytest tests/checkout -x", cpu: 3.4, mb: 142, age: 12),
            ]),
            session(90003, "Write the release notes", "idle", "~/code/atlas", started: 9800, cpu: 0, mb: 240, tasks: [
                task(90031, "uvx mcp-server-fetch", cpu: 0, mb: 58, age: 9700, helper: true),
            ]),
            session(90005, "Plan the pricing page", "idle", "~/code/site", started: 12800, cpu: 0, mb: 210),
            session(90004, "api-server", "busy", "~/code/api-server", started: 1300, cpu: 0.3, mb: 96, tasks: [
                task(90041, "cargo test", cpu: 3.1, mb: 144, age: 25),
            ], tool: .codex),
        ]
        isDemo = true
        Tidy.shared.pretend()
        _ = ChargeControl.limit()
        store.loadDemo(now: now.timeIntervalSince1970)
        KeepAwake.shared.pretending = true
        KeepAwake.shared.check(sessions: sessions, system: s)
        KeepAwake.shared.backdate(72 * 60)
    }

    // MARK: Recent history across restarts

    private static let recentFile = HistoryStore.folder.appendingPathComponent("recent.json")

    /// Saves the last few minutes (a few KB), so a restart doesn't blank the chart.
    func saveRecent() { try? JSONEncoder().encode(recent).write(to: Self.recentFile, options: .atomic) }

    private func restoreRecent() {
        guard let data = try? Data(contentsOf: Self.recentFile), let points = try? JSONDecoder().decode([HistoryPoint].self, from: data) else { return }
        store.resume(points, now: Date().timeIntervalSince1970)
    }

    /// Starts the rhythm again. Quiet and last in line while the panel is closed; while you look at it the numbers must
    /// keep coming, however busy the Mac is.
    func start(interval: TimeInterval, after delay: TimeInterval = 0) {
        chosenInterval = interval
        timer?.cancel()
        queue.async { self.currentInterval = interval }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + delay, repeating: interval, leeway: .milliseconds(Int(interval * 250)))
        t.setEventHandler(qos: panelOpen ? .userInitiated : .unspecified, flags: panelOpen ? .enforceQoS : []) { [weak self] in
            self?.sample(forceScan: false)
        }
        t.resume()
        timer = t
    }

    func tick(forceScan: Bool) {
        // Someone is looking: don't let a busy Mac push this to the back of the line.
        queue.async(qos: .userInitiated, flags: .enforceQoS) { [weak self] in self?.sample(forceScan: forceScan) }
    }

    /// Runs one sample on the calling thread (used by --dump).
    func sampleNow(scan: Bool) { sample(forceScan: scan) }

    /// `isSecond`: half a second after the look at the moment the panel opened.
    private func sample(forceScan: Bool, isSecond: Bool = false) {
        // Two readings right after each other would measure a few milliseconds, and show 0, 50 or 100 percent.
        let gap = ProcessInfo.processInfo.systemUptime - lastSampleAt
        if gap < 0.3 { Thread.sleep(forTimeInterval: 0.3 - gap) }
        let now = ProcessInfo.processInfo.systemUptime, clock = secondsWithSleep(), taken = Date().timeIntervalSince1970
        // After a sleep the old temperatures say nothing any more.
        if clock - lastClock - (now - lastSampleAt) > 30 { (lastTempRead, lastPowerRead, lastTemps) = (0, 0, (0, 0)) }
        (lastSampleAt, lastClock) = (now, clock)

        tickCount += 1
        let open = openFlag
        // Open panel: apps every 4 s (calm enough to read and click). Closed: once per saved minute, or every 30 s when the
        // menu bar shows the agents.
        let scanEvery = max(2, Int(((barSet.contains(.claude) ? 30 : 60) / currentInterval).rounded()))
        let openEvery = max(1, Int((4 / currentInterval).rounded()))
        let scan = forceScan || (open && tickCount % openEvery == 0) || tickCount % scanEvery == 1

        var s = SystemSnapshot()
        let cpu = cpuReader.read()
        s.cpu = cpu.total
        s.cores = cpu.cores
        let gpu = GPUReader.read(perProcess: scan)
        s.gpu = gpu.utilization
        s.memory = MemoryReader.read()
        // Temperature moves slowly and its sensors are the priciest read: every 4 s with the panel open,
        // 12 s when only the menu bar shows it, 30 s when nothing does.
        if lastTempRead == 0 || now - lastTempRead >= (open ? 3.9 : barSet.contains(.temp) ? 11.9 : 29.9) || (forceScan && !isSecond) {
            var fresh = thermal.read()
            // A sensor can miss a reading. Its last number stays for a minute, or the 33° of the body would turn into the 60° of the chip.
            if fresh.battery > 0 { bodyAt = now } else if now - bodyAt < 60 { fresh.battery = lastTemps.battery }
            if fresh.cpu > 0 { chipAt = now } else if now - chipAt < 60 { fresh.cpu = lastTemps.cpu }
            // The chip jumps by ten degrees within seconds. An average over about ten of them is still quick, and calm.
            if lastTemps.cpu > 0, fresh.cpu > 0 { fresh.cpu = lastTemps.cpu + (fresh.cpu - lastTemps.cpu) * (1 - exp(-(now - lastTempRead) / 10)) }
            lastTemps = fresh
            lastTempRead = now
        }
        s.cpuTemp = lastTemps.cpu
        s.batteryTemp = lastTemps.battery
        s.heat = heatReader.read(cpu: s.cpu, chip: s.cpuTemp, body: s.batteryTemp, now: now, every: 3.9)
        if s.cpu >= 0.5 || s.gpu >= 0.8 || s.memory.pressure >= 2 || lastReaction >= 0.06 { lastReaction = reactionProbe.read() } else { lastReaction = 0 }
        s.reaction = lastReaction
        if open || forceScan || lastPowerRead == 0 || barSet.contains(.power) || barSet.contains(.battery) || now - lastPowerRead >= 9.9 {
            lastPower = PowerReader.read()
            lastPowerRead = now
        }
        s.power = lastPower

        // Both are averages since the last reading, so reading them less often loses no traffic.
        let early = forceScan || tickCount <= 2
        if open || early || barSet.contains(.net) || now - lastNetRead >= 9.9 {
            let net = network.read(), seconds = now - lastNetRead
            if lastNetRead > 0, seconds > 0 { netRate = (Double(net.received) / seconds, Double(net.sent) / seconds) }
            lastNetRead = now
        }
        if open || early || barSet.contains(.disk) || lastDisk == nil || now - lastDisk!.2 >= 9.9 {
            let disk = DiskReader.totals()
            if let last = lastDisk, now > last.2 {
                diskRate = (Self.rate(disk.read, last.0, now - last.2), Self.rate(disk.written, last.1, now - last.2))
            }
            lastDisk = (disk.read, disk.written, now)
        }
        (s.netIn, s.netOut) = netRate
        (s.diskRead, s.diskWrite) = diskRate

        var sessions = ClaudeSessions.read()
        var apps: [AppUsage]?
        var parts: [AppPart] = []
        cpuSinceScan.sum += s.cpu
        cpuSinceScan.count += 1
        if scan {
            let busy = cpuSinceScan.sum / Double(cpuSinceScan.count) * 100
            let result = scanner.scan(gpuTimes: gpu.timeByPid, sessions: sessions, busy: busy)
            apps = result.apps
            parts = scanner.parts
            sessions = result.sessions
            // The kernel and the window system are not in the list of processes, but on a Mac short of memory the kernel
            // works hard (packing and swapping). What is left after everyone else is macOS, so the rows add up.
            let used = result.apps.reduce(0) { $0 + $1.cpu }
            let rest = busy - used
            if used > 0, rest > 0.5, let i = apps?.firstIndex(where: \.isSystem) {
                apps?[i].cpu += rest
            }
            cpuSinceScan = (0, 0)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.panelOpen { self.objectWillChange.send() }
            self.system = s
            if let apps {
                self.scans += 1
                if isSecond { self.settledBy = self.scans }
                self.apps = apps
                self.parts = parts
                self.sessions = sessions
                self.store.setTop(apps: apps)
            } else {
                // Keep the last measured numbers, but take names and busy/idle from the fresh read.
                let previous = Dictionary(uniqueKeysWithValues: self.sessions.map { ($0.pid, $0) })
                self.sessions = sessions.map { fresh in
                    guard var old = previous[fresh.pid] else { return fresh }
                    old.name = fresh.name
                    old.status = fresh.status
                    old.idleSince = fresh.idleSince
                    return old
                } + self.sessions.filter { $0.tool != .claudeCode && Darwin.kill($0.pid, 0) == 0 }
            }
            self.record(s, at: taken)
            SimulatorJanitor.shared.check(sessions: self.sessions, apps: self.apps)
            BatteryGuard.shared.check(system: s, apps: self.apps, sessions: self.sessions)
            KeepAwake.shared.check(sessions: self.sessions, system: s)
            if apps != nil {
                if !isSecond { PauseKeeper.shared.check(sessions: self.sessions) }      // in half a second every small command looks heavy
                Tidy.shared.check(self)
            }
            let lag = LagWatch.shared.check(system: s, apps: self.apps, sessions: self.sessions, now: now, clock: clock) { self.tick(forceScan: true) }
            Help.shared.check(lag)
            self.store.struggling = lag != nil
            self.onUpdate?()
        }
    }

    /// Bytes per second between two counter readings. A counter that restarted, or could not be read, counts as zero.
    private static func rate(_ new: UInt64, _ old: UInt64, _ seconds: TimeInterval) -> Double {
        guard old > 0, new >= old else { return 0 }
        let perSecond = Double(new - old) / seconds
        return perSecond > 1e11 ? 0 : perSecond
    }

    private func record(_ s: SystemSnapshot, at time: Double) {
        var stored: [String: Double] = [
            "cpu": s.cpu * 100, "gpu": s.gpu * 100, "ram": s.memory.share * 100,
            "ramUsed": Double(s.memory.used), "swap": Double(s.memory.swap),
            "netIn": s.netIn, "netOut": s.netOut, "diskRead": s.diskRead, "diskWrite": s.diskWrite,
            "claude": Double(sessions.filter(\.isBusy).count),
        ]
        if s.cpuTemp > 0 { stored["temp"] = s.cpuTemp }
        if s.batteryTemp > 0 { stored["body"] = s.batteryTemp }
        if s.heat.canMeasure { stored["lost"] = (s.heat.loss ?? 0) * 100 }
        if s.power.systemWatts > 0 { stored["power"] = s.power.systemWatts }
        if s.power.hasBattery { stored["battery"] = s.power.batteryPercent }
        // The first sample has no previous reading to compare with, so rates read as zero.
        if s.cores.contains(where: { $0 > 0 }) { store.add(stored, at: time) }
    }

    // MARK: Values for display

    /// Short text for the menu bar: "23%", "48°", "6.2W".
    func barValue(_ metric: Metric) -> String {
        let s = system
        switch metric {
        case .cpu: return Fmt.percent(s.cpu)
        case .gpu: return Fmt.percent(s.gpu)
        case .ram: return Fmt.percent(s.memory.share)
        case .temp: return s.temperature > 0 ? "\(Int(s.temperature.rounded()))°" : "--"
        case .power: return s.power.systemWatts > 0 ? Fmt.watts(s.power.systemWatts) : "--"
        case .net: return Fmt.rate(s.netIn + s.netOut)
        case .disk: return Fmt.rate(s.diskRead + s.diskWrite)
        case .battery: return s.power.hasBattery ? "\(Int(s.power.batteryPercent))%" : "--"
        case .claude:
            let busy = sessions.filter(\.isBusy).count
            return "\(busy)/\(sessions.count)"
        }
    }

    /// 0...1 for gauges and bars in the menu bar.
    func level(_ metric: Metric) -> Double {
        let s = system
        switch metric {
        case .cpu: return s.cpu
        case .gpu: return s.gpu
        case .ram: return s.memory.share
        case .temp: return min(1, max(0, (s.temperature - 30) / 70))
        case .power: return min(1, s.power.systemWatts / 40)
        case .net: return min(1, log10(max(1, s.netIn + s.netOut)) / 8)
        case .disk: return min(1, log10(max(1, s.diskRead + s.diskWrite)) / 9)
        case .battery: return s.power.batteryPercent / 100
        case .claude: return sessions.isEmpty ? 0 : Double(sessions.filter(\.isBusy).count) / Double(sessions.count)
        }
    }

    /// Two short lines for metrics that have two directions (net, disk): up/down, read/write.
    func pair(_ metric: Metric) -> (String, String)? {
        switch metric {
        case .net: return ("↑" + Fmt.rate(system.netOut), "↓" + Fmt.rate(system.netIn))
        case .disk: return ("R " + Fmt.rate(system.diskRead), "W " + Fmt.rate(system.diskWrite))
        default: return nil
        }
    }

    /// How many chats run inside this app. Quitting it would end them.
    func chats(in app: AppUsage) -> Int { chats(inApp: app.id) }
    /// The same for an app by its place on the disk, also when it is so new that there are no numbers for it yet.
    func chats(inApp path: String) -> Int { sessions.reduce(0) { $0 + ($1.host == path ? 1 : 0) } }
}

enum Fmt {
    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    /// "40%" for a share that is only roughly known.
    static func rough(_ share: Double) -> String { "\(Int((share * 10).rounded()) * 10)%" }

    /// "10.8 of 16 GB".
    static func memory(_ m: MemoryInfo) -> String {
        String(format: "%.1f of %.0f GB", Double(m.used) / 1_073_741_824, Double(m.total) / 1_073_741_824)
    }

    /// "2.6 MB/s".
    static func speed(_ bytesPerSecond: Double) -> String {
        let kb = max(0, bytesPerSecond) / 1024
        if kb < 1000 { return "\(Int(kb)) KB/s" }
        let mb = kb / 1024
        if mb < 999.5 { return String(format: mb < 9.95 ? "%.1f MB/s" : "%.0f MB/s", mb) }
        return String(format: "%.1f GB/s", mb / 1024)
    }

    /// "14 W", "6.2 W".
    static func power(_ w: Double) -> String { String(format: w < 10 ? "%.1f W" : "%.0f W", w) }

    static func watts(_ w: Double) -> String { w < 10 ? String(format: "%.1fW", w) : "\(Int(w.rounded()))W" }

    /// Compact bytes per second: 0K, 812K, 1.2M, 34M. Never more than three digits, that is how wide the menu bar is.
    static func rate(_ bytesPerSecond: Double) -> String {
        let b = max(0, bytesPerSecond)
        if b < 1024 { return "0K" }
        if b < 1000 * 1024 { return "\(Int(b / 1024))K" }
        let m = b / 1024 / 1024
        if m < 9.95 { return String(format: "%.1fM", m) }
        if m < 999.5 { return "\(Int(m.rounded()))M" }
        return String(format: m / 1024 < 9.95 ? "%.1fG" : "%.0fG", m / 1024)
    }

    static func bytes(_ value: UInt64) -> String {
        let v = Double(value)
        if v < 1024 * 1024 { return "\(Int(v / 1024)) KB" }
        if v < 1000 * 1024 * 1024 { return "\(Int(v / 1024 / 1024)) MB" }
        return String(format: "%.1f GB", v / 1024 / 1024 / 1024)
    }

    static func age(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        return "\(s / 86400)d"
    }
}
