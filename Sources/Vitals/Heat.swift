import Darwin
import Foundation
import IOKit
import notify
import SwiftUI

/// What heat does to the Mac right now.
struct HeatInfo {
    /// macOS's own heat level: 0 fine, 1 warm, 2 hot, 3 and up critical.
    var level = 0
    /// The share of the processor's speed that heat takes, in steps of a tenth. nil when there is nothing sure to say.
    var loss: Double?
    /// False on chips whose speed can't be read. Then only the level is known.
    var canMeasure = false
    /// The Mac gets cooler, so its chip may work faster again, and a faster chip is a hotter one.
    var isCooling = false
}

/// How much slower the Mac is than the same Mac when it is cool: how fast its cores really run and how many of them macOS
/// still allows. The speed jumps many times a second, so it is always an average over 20 seconds.
final class HeatReader {
    private struct Reading { var at: TimeInterval; var clocks: ChipClocks.Counters; var cpu: Double; var allowed: Double }

    private lazy var clocks = ChipClocks()       // finding the counters takes a moment, so not before the first reading
    private var token: Int32 = 0
    private var readings: [Reading] = []
    private var sum = (cpu: 0.0, allowed: 0.0, count: 0.0)
    private var held: (loss: Double, at: TimeInterval)?
    private var past: [(at: TimeInterval, chip: Double, body: Double, loss: Double)] = []
    private var coolingUntil: TimeInterval = 0
    private let fast = Double(sysctlInt("hw.perflevel0.logicalcpu") ?? 0)
    private let efficient = Double(sysctlInt("hw.perflevel1.logicalcpu") ?? 0)

    /// What a fast core gets done in one tick, next to an efficient one.
    private static let fastCoreWork = 1.9
    /// With all fast cores at work, a cool chip stays below its top step too: at 84 to 94% of it, depending on the chip.
    private static let allCores = 0.88

    init() { notify_register_check("com.apple.system.thermalpressurelevel", &token) }
    deinit { notify_cancel(token) }

    /// Call it on every tick with the load of all cores (0...1) and both temperatures. The speed counters are read once in
    /// `every` seconds.
    func read(cpu: Double, chip: Double, body: Double, now: TimeInterval, every: TimeInterval) -> HeatInfo {
        var state: UInt64 = 0
        let level = notify_get_state(token, &state) == 0 ? Int(min(state, 4)) : 0
        let silent = level == 0 || ProcessInfo.processInfo.isLowPowerModeEnabled
        // Work comes in bursts. After a short pause the last number is still the best one, but not for long.
        if let old = held, silent || now - old.at >= 30 { held = nil }
        sum = (sum.cpu + cpu, sum.allowed + allowedCores(), sum.count + 1)
        // Cool, or slow on purpose: there is nothing to measure.
        if silent { (readings, sum) = ([], (0, 0, 0)) }
        else if readings.last.map({ now - $0.at >= every }) ?? true, let counters = clocks?.read() {
            if let last = readings.last, now - last.at > 30 { readings = [] }
            readings.append(Reading(at: now, clocks: counters, cpu: sum.cpu / sum.count, allowed: sum.allowed / sum.count))
            sum = (0, 0, 0)
            // One reading from before the 20 seconds stays, so the average always covers all of them.
            while readings.count > 2, now - readings[1].at >= 20 { readings.removeFirst() }
            measure(now)
        }
        return HeatInfo(level: level, loss: held?.loss, canMeasure: clocks != nil,
                        isCooling: isCooling(chip: chip, body: body, loss: held?.loss ?? 0, now: now))
    }

    /// Against a minute ago: the body is cooler, the chip hotter, and heat takes less speed. Without the last part, new work
    /// after a rest would look the same.
    private func isCooling(chip: Double, body: Double, loss: Double, now: TimeInterval) -> Bool {
        guard chip > 0, body > 0 else { return false }
        past.append((now, chip, body, loss))
        past.removeAll { now - $0.at > 100 }
        if let old = past.first, now - old.at >= 60, body <= old.body - 0.3, chip >= old.chip + 3, loss < old.loss { coolingUntil = now + 60 }
        return now < coolingUntil
    }

    private func measure(_ now: TimeInterval) {
        guard let clocks, let first = readings.first, let last = readings.last, last.at - first.at >= 7.5 else { return }
        // Fast cores above their all-core speed a moment ago: nothing holds them back any more, so the past doesn't count.
        if let step = clocks.speed(from: readings[readings.count - 2].clocks, to: last.clocks),
           step.busy >= 0.5, step.fast >= Self.allCores * clocks.fastTop {
            readings = [last]
            held = nil
            return
        }
        let new = readings.dropFirst(), cores = fast + efficient
        let cpu = new.reduce(0) { $0 + $1.cpu } / Double(new.count)
        let allowed = new.reduce(0) { $0 + $1.allowed } / Double(new.count)
        let parked = min(fast, cores - allowed)
        // Only when there is enough to do: light work runs slowly on purpose, also on a cool Mac.
        guard let speed = clocks.speed(from: first.clocks, to: last.clocks),
              cpu >= min(0.5, 0.85 * allowed / cores), speed.busy >= 0.9 || parked >= 0.25 else { return }
        let real = Self.fastCoreWork * (fast - parked) * speed.fast + efficient * speed.efficient
        let cool = Self.fastCoreWork * fast * Self.allCores * clocks.fastTop + efficient * clocks.efficientTop
        let loss = 1 - real / cool
        guard loss >= (held == nil ? 0.15 : 0.1) else { held = nil; return }
        // The shown step only changes when the number has clearly moved.
        if let held, abs(loss - held.loss) < 0.07 { self.held = (held.loss, now) } else { held = ((loss * 10).rounded() / 10, now) }
    }

    /// Cores that programs may use at this moment. A Mac that is too hot switches fast cores off for short times.
    private func allowedCores() -> Double {
        var mask: UInt64 = 0, size = MemoryLayout<UInt64>.size
        guard sysctlbyname("kern.sched_recommended_cores", &mask, &size, nil, 0) == 0, mask != 0 else { return fast + efficient }
        return min(fast + efficient, Double(mask.nonzeroBitCount))
    }
}

/// How long the chip ran at each of its speeds, from counters macOS keeps anyway (IOReport). Needs no password.
final class ChipClocks {
    /// Time per state since the start, by kind of cluster. Bigger chips have several clusters of a kind; they are added up.
    typealias Counters = [String: [Int64]]

    var fastTop: Double { fastSteps.last ?? 0 }
    var efficientTop: Double { efficientSteps.last ?? 0 }
    private var fastSteps: [Double] = [], efficientSteps: [Double] = []     // MHz, slowest first

    private typealias CopyGroup = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias Subscribe = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Sample = @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Name = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias StateCount = @convention(c) (CFDictionary) -> Int32
    private typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias StateTime = @convention(c) (CFDictionary, Int32) -> Int64
    private let sample: Sample, name: Name, stateCount: StateCount, stateName: StateName, stateTime: StateTime
    private let subscription: CFTypeRef, channels: CFMutableDictionary

    init?() {
        let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY)
        func find<T>(_ symbol: String, _ type: T.Type) -> T? { library.flatMap { dlsym($0, symbol) }.map { unsafeBitCast($0, to: type) } }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let copyGroup = find("IOReportCopyChannelsInGroup", CopyGroup.self),
              let subscribe = find("IOReportCreateSubscription", Subscribe.self),
              let sample = find("IOReportCreateSamples", Sample.self),
              let name = find("IOReportChannelGetChannelName", Name.self),
              let stateCount = find("IOReportStateGetCount", StateCount.self),
              let stateName = find("IOReportStateGetNameForIndex", StateName.self),
              let stateTime = find("IOReportStateGetResidency", StateTime.self),
              let wanted = copyGroup("CPU Stats" as CFString, "CPU Complex Performance States" as CFString, 0, 0, 0)?.takeRetainedValue(),
              let subscription = subscribe(nil, wanted, &subscribed, 0, nil)?.takeRetainedValue(),
              let channels = subscribed?.takeRetainedValue() else { return nil }
        (self.sample, self.name, self.stateCount, self.stateName, self.stateTime) = (sample, name, stateCount, stateName, stateTime)
        (self.subscription, self.channels) = (subscription, channels)
        (fastSteps, efficientSteps) = (Self.steps("voltage-states5-sram"), Self.steps("voltage-states1-sram"))
        guard fits("PCPU", fastSteps), fits("ECPU", efficientSteps) else { return nil }
    }

    func read() -> Counters? {
        var times: Counters = [:]
        for (title, channel) in current() {
            guard !title.contains("IDLE"), let kind = ["PCPU", "PCPM", "ECPU", "ECPM"].first(where: title.contains) else { continue }
            let new = (0..<stateCount(channel)).map { stateTime(channel, $0) }
            times[kind] = times[kind].map { zip($0, new).map { $0 + $1 } } ?? new
        }
        return times["PCPU"] == nil ? nil : times
    }

    /// Average speeds in MHz while the cores were at work, and the share of the time the fast ones were.
    func speed(from a: Counters, to b: Counters) -> (fast: Double, efficient: Double, busy: Double)? {
        /// `asked` is the speed macOS wants, `real` the one the chip allows. On some chips only the second one shows a limit.
        func average(asked: String, real: String, _ steps: [Double]) -> (mhz: Double, busy: Double)? {
            func passed(_ kind: String) -> [Double]? {
                guard let x = a[kind], let y = b[kind], x.count == y.count, y.count > steps.count else { return nil }
                let time = zip(x, y).map { Double($1 - $0) }
                return time.allSatisfy { $0 >= 0 } ? time : nil
            }
            guard let time = passed(asked) else { return nil }
            let all = time.reduce(0, +), active = time.suffix(steps.count).reduce(0, +)
            var run = Array((passed(real) ?? time).suffix(steps.count))
            run[0] -= min(run[0], max(0, run.reduce(0, +) - active))       // `real` can count idle time as the lowest step
            let total = run.reduce(0, +)
            guard all > 0 else { return nil }
            return (total > 0 ? zip(run, steps).reduce(0) { $0 + $1.0 * $1.1 } / total : 0, active / all)
        }
        guard let fast = average(asked: "PCPU", real: "PCPM", fastSteps), let efficient = average(asked: "ECPU", real: "ECPM", efficientSteps) else { return nil }
        return (fast.mhz, efficient.mhz, fast.busy)
    }

    private func current() -> [(String, CFDictionary)] {
        let all = sample(subscription, channels, nil)?.takeRetainedValue() as NSDictionary?
        return (all?["IOReportChannels"] as? [NSDictionary] ?? []).compactMap { item in
            (name(item)?.takeUnretainedValue() as String?).map { ($0, item) }
        }
    }

    /// The states are idle ones first, then one for each step. Anything else is a chip we don't know: better no number than a wrong one.
    private func fits(_ kind: String, _ steps: [Double]) -> Bool {
        let found = current().filter { $0.0.contains(kind) }
        return !steps.isEmpty && !found.isEmpty && found.allSatisfy { _, channel in
            let idle = stateCount(channel) - Int32(steps.count)
            func isStep(_ i: Int32) -> Bool { (stateName(channel, i)?.takeUnretainedValue() as String?)?.hasPrefix("V") ?? false }
            return idle > 0 && !isStep(idle - 1) && isStep(idle)
        }
    }

    /// The speed table of a cluster: pairs of 32-bit numbers, speed and voltage. Older chips give Hz, newer ones kHz.
    private static func steps(_ key: String) -> [Double] {
        let chip = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("pmgr"))
        guard chip != 0 else { return [] }
        defer { IOObjectRelease(chip) }
        guard let data = property(chip, key) as? Data else { return [] }
        let values = stride(from: 0, to: data.count - 7, by: 8).map { offset in
            Double(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
        }.filter { $0 > 0 }
        return values.map { $0 / ((values.max() ?? 0) >= 100_000_000 ? 1_000_000 : 1000) }
    }
}

/// Under the history of the temperature: does heat take speed away, and how much.
struct HeatCare: View {
    @ObservedObject var monitor: Monitor
    var range: ChartRange

    var body: some View {
        let heat = monitor.system.heat, now = Date().timeIntervalSince1970
        let average = monitor.store.average("lost", span: range.rawValue, now: now).map { $0 / 100 } ?? heat.loss ?? 0
        let known = monitor.store.extremes("lost", span: range.rawValue, now: now)
            .map { (name: $0.seconds > 0 ? "Worst" + HistoryScreen.each($0.seconds) : "The most", share: $0.most.v / 100, when: HistoryScreen.when($0.most.t, $0.seconds, range)) }
        let most = [known, heat.loss.map { (name: "The most", share: $0, when: "now") }].compactMap { $0 }.max { $0.share < $1.share }
        VStack(spacing: 0) {
            Text(sentence(heat)).font(Theme.sentence).lineSpacing(2).lineLimit(2)
                .frame(width: Theme.width, height: 56, alignment: .leading)
            Rule(color: Theme.line).frame(width: Theme.width)
            if heat.canMeasure {
                SectionHead(title: "Speed lost to heat") { Text("about") }
                line("Now", heat.loss ?? 0)
                line("On average, " + range.last, average)
                line(most?.name ?? "The most", most?.share ?? 0, when: most?.when)
            }
            if monitor.system.batteryTemp > 0 {
                Text("The Mac is measured at its battery, in the middle of its body. Under a fan that number goes down, but the chip can get hotter at first: with cooler air macOS lets it run faster again.")
                    .font(Theme.note).foregroundStyle(Theme.dim).lineSpacing(2)
                    .frame(width: Theme.width, alignment: .leading)
                    .padding(.top, 10)
            }
        }
    }

    private func line(_ title: String, _ share: Double, when: String? = nil) -> some View {
        let real = share >= 0.05
        return Line(title: title, caption: real ? when : nil, share: real ? share : 0) {
            Text(real ? Fmt.rough(share) : "nothing").font(real ? Theme.strong : Theme.small)
        }
    }

    private func sentence(_ heat: HeatInfo) -> String {
        if heat.isCooling { return "Cooling works. The chip runs faster again, so it is hotter." }
        if let loss = heat.loss { return "Heat takes about \(Fmt.rough(loss)) of the speed. Cooler air or less work gives it back." }
        if heat.level == 0 { return "Cool enough. macOS sees no heat problem." }
        if heat.canMeasure { return (heat.level == 1 ? "Warm." : "Hot.") + " No slowdown to see right now." }
        return heat.level == 1 ? "Warm." : "Hot. macOS may slow this Mac down."
    }
}
