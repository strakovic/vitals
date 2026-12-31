import Darwin
import Foundation

enum Memory {
    /// Hands freed memory back to macOS now instead of keeping it around for later. Not on a Mac that is short of memory:
    /// this looks at everything we have, and what was moved to the disk would have to come back first.
    static func giveBack() {
        guard sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1 < 2 else { return }
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}

/// The system values of one moment, in a fixed 64 bytes instead of a dictionary (about 900 bytes).
/// Thousands of these stay in memory, so the size matters. Saved as the same JSON object as before.
struct Values: Codable, Sequence {
    /// At most 16, one per slot, and all of them are taken. "minutes" is only in hour points: how many minutes of that hour
    /// were measured.
    private static let keys = ["cpu", "gpu", "ram", "ramUsed", "swap", "temp", "power", "battery",
                               "netIn", "netOut", "diskRead", "diskWrite", "claude", "lost", "body", "minutes"]
    private static let index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
    private var slots = SIMD16<Float>(repeating: .nan)

    init(_ values: [String: Double]) {
        for (key, value) in values { if let i = Self.index[key] { slots[i] = Float(value) } }
    }

    init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode([String: Double].self))
    }

    func encode(to encoder: Encoder) throws {
        var out: [String: Float] = [:]
        for (i, key) in Self.keys.enumerated() where !slots[i].isNaN { out[key] = slots[i] }
        var container = encoder.singleValueContainer()
        try container.encode(out)
    }

    subscript(key: String) -> Double? {
        guard let i = Self.index[key], !slots[i].isNaN else { return nil }
        return Double(slots[i])
    }

    func makeIterator() -> AnyIterator<(key: String, value: Double)> {
        var i = 0
        return AnyIterator {
            while i < Self.keys.count {
                defer { i += 1 }
                if !slots[i].isNaN { return (Self.keys[i], Double(slots[i])) }
            }
            return nil
        }
    }
}

/// One moment in the history: every system value, plus (for minute points) who was using the most.
struct HistoryPoint: Codable {
    var t: Double                       // seconds since 1970
    var v: Values
    var top: [String: [TopUser]]? = nil // keyed by TopKind
}

struct TopUser: Codable, Hashable {
    var n: String   // app or session name
    var v: Double   // its value at the time (CPU %, GPU %, bytes, watts)
}

/// Which list of top users a chart shows.
enum TopKind: String {
    case cpu, gpu, memory, energy
    /// How many names are kept. The page shows four. An app that is not among the names counts as nothing, and for memory
    /// that would be wrong, because it was still there. So there it is twice as many.
    var kept: Int { self == .memory ? 8 : 4 }
}

/// Keeps a fine history (every sample, last 15 minutes), a minute-by-minute history for the last
/// 24 hours, and one point per hour kept for good. Saved to disk so it survives restarts. Small: about 1,440 minute points
/// plus the hours of the last month. Older hours are in a file for each month (~5 MB a year).
final class HistoryStore {
    private(set) var fine: [HistoryPoint] = []
    private(set) var minutes: [HistoryPoint] = []
    private(set) var hours: [HistoryPoint] = []
    private var hourBucket: [HistoryPoint] = []
    private var bucket: [String: (sum: Double, count: Int)] = [:]
    private var bucketMinute: Int = 0
    private var latestTop: [String: [TopUser]] = [:]
    private var lastSave: Double = 0
    /// The Mac is slow right now (set by Monitor).
    var struggling = false
    private let disk = DispatchQueue(label: "vitals.history", qos: .utility)

    static let fineSpan: Double = 15 * 60
    static let keep: Double = 24 * 3600
    /// ~/Library/Application Support/Vitals, where everything Vitals keeps lives.
    static let folder: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Vitals")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private let file = HistoryStore.folder.appendingPathComponent("history.json")
    private lazy var hoursFile = file.deletingLastPathComponent().appendingPathComponent("history-hours.json")

    init() {
        autoreleasepool { (minutes, hours) = (Self.read(file), Self.read(hoursFile)) }
        Memory.giveBack()
        // Minutes newer than the last hour point: finished hours become hour points now,
        // the current hour waits in the bucket.
        let lastHour = hours.last.map { Int($0.t / 3600) } ?? Int.min
        let pending = minutes.filter { Int($0.t / 3600) > lastHour }
        let grouped = Dictionary(grouping: pending) { Int($0.t / 3600) }
        let now = Date().timeIntervalSince1970, current = Int(now / 3600)
        for hour in grouped.keys.sorted() {
            if hour < current { hours.append(Self.merge(grouped[hour]!, hour: hour)) } else { hourBucket = grouped[hour]! }
        }
        if grouped.keys.contains(where: { $0 < current }) { saveHours() }
        minutes.removeAll { $0.t < now - Self.keep }        // only now: the last hour before a weekend off is made of old ones
    }

    /// One point that can't be read costs only itself.
    private struct Maybe: Decodable {
        var point: HistoryPoint?
        init(from decoder: Decoder) { point = try? HistoryPoint(from: decoder) }
    }

    private static func read(_ file: URL) -> [HistoryPoint] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        if let data = try? Data(contentsOf: file), let points = try? JSONDecoder().decode([Maybe].self, from: data) { return points.compactMap(\.point) }
        // Damaged. The next save would write over it, so it is put aside: maybe it can be repaired by hand.
        let name = file.deletingPathExtension().lastPathComponent + "-damaged-\(Int(Date().timeIntervalSince1970)).json"
        try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent(name))
        return []
    }

    /// The last minutes from before a restart.
    func resume(_ points: [HistoryPoint], now: Double) { fine = points.filter { $0.t <= now && now - $0.t <= Self.fineSpan } }

    /// Average of every value over the points that have it. Not every moment has a temperature or a power reading. An hour
    /// counts for as long as it was measured.
    private static func average(_ points: some Sequence<HistoryPoint>) -> [String: Double] {
        var sums: [String: (sum: Double, weight: Double)] = [:]
        for point in points {
            let weight = point.v["minutes"] ?? 1
            for (key, value) in point.v {
                let s = sums[key] ?? (0, 0)
                sums[key] = (s.sum + value * weight, s.weight + weight)
            }
        }
        return sums.mapValues { $0.sum / $0.weight }
    }

    /// One hour point from its minute points: averaged values, and the names that used the most.
    private static func merge(_ points: [HistoryPoint], hour: Int) -> HistoryPoint {
        var avg = average(points).mapValues { ($0 * 100).rounded() / 100 }
        avg["minutes"] = Double(points.count)
        var top: [String: [TopUser]] = [:]
        for kind in [TopKind.cpu, .gpu, .memory, .energy] {
            var totals: [String: Double] = [:]
            var samples = 0
            for p in points { if let list = p.top?[kind.rawValue] { samples += 1; for u in list { totals[u.n, default: 0] += u.v } } }
            if samples > 0 {
                top[kind.rawValue] = totals.map { TopUser(n: $0.key, v: ($0.value / Double(samples) * 10).rounded() / 10) }
                    .sorted { $0.v > $1.v }.prefix(kind.kept).map { $0 }
            }
        }
        return HistoryPoint(t: Double(hour) * 3600 + 1800, v: Values(avg), top: top.isEmpty ? nil : top)
    }

    /// Saves the last day. Quitting waits for it; otherwise it happens in the background, because on a Mac that is busy
    /// swapping one write can take seconds and the menu bar item must not hang in the meantime.
    func save(wait: Bool = true) { write(minutes, to: file, wait: wait) }

    private func saveHours() { write(hours, to: hoursFile, wait: false) }

    /// The pages go back a month. What is older moves into a file for each month that only the export reads, so what stays in
    /// memory and is saved every hour doesn't grow for years.
    private static let kept: Double = 35 * 86400

    private func putAway(now: Double) {
        guard let first = hours.first, now - first.t > Self.kept + 7 * 86400 else { return }         // once a week is enough
        let old = hours.prefix { now - $0.t > Self.kept }
        guard let last = old.last?.t else { return }
        let months = Dictionary(grouping: old) { Date(timeIntervalSince1970: $0.t).formatted(.iso8601.year().month()) }
        disk.async { [weak self, folder = file.deletingLastPathComponent()] in
            for (month, points) in months {
                let file = folder.appendingPathComponent("history-\(month).json")
                let known = Self.read(file), times = Set(known.map(\.t))
                let all = known + points.filter { !times.contains($0.t) }
                guard let data = try? JSONEncoder().encode(all), (try? data.write(to: file, options: .atomic)) != nil else { return }      // then they stay here
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.hours.removeAll { $0.t <= last }
                self.saveHours()
            }
        }
    }

    /// The hours that were put away, the oldest first.
    private func oldHours() -> [HistoryPoint] {
        let folder = file.deletingLastPathComponent(), first = hours.first?.t ?? .infinity
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.range(of: "^history-[0-9]{4}-[0-9]{2}\\.json$", options: .regularExpression) != nil }
        return names.flatMap { Self.read(folder.appendingPathComponent($0)) }.filter { $0.t < first }.sorted { $0.t < $1.t }
    }

    private func write(_ points: [HistoryPoint], to url: URL, wait: Bool) {
        let work = {
            autoreleasepool {
                guard let data = try? JSONEncoder().encode(points) else { return }
                try? data.write(to: url, options: .atomic)
            }
            Memory.giveBack()
        }
        if wait { disk.sync(execute: work) } else { disk.async(execute: work) }
    }

    func add(_ values: [String: Double], at time: Double) {
        fine.append(HistoryPoint(t: time, v: Values(values)))
        if let first = fine.first, time - first.t > Self.fineSpan + 60 {
            fine.removeAll { time - $0.t > Self.fineSpan }
        }

        let minute = Int(time / 60)
        if minute != bucketMinute, !bucket.isEmpty {
            let averaged = bucket.mapValues { $0.sum / Double(max(1, $0.count)) }
            let point = HistoryPoint(t: Double(bucketMinute) * 60 + 30, v: Values(averaged), top: latestTop.isEmpty ? nil : latestTop)
            minutes.append(point)
            let hour = Int(point.t / 3600)
            if let first = hourBucket.first, Int(first.t / 3600) != hour {
                hours.append(Self.merge(hourBucket, hour: Int(first.t / 3600)))
                hourBucket.removeAll()
                saveHours()
                putAway(now: time)
            }
            hourBucket.append(point)
            bucket.removeAll()
            // The minutes of an hour that is not put together yet stay, also after a day of sleep.
            let cutoff = min(time - Self.keep, hourBucket.first?.t ?? time)
            if let first = minutes.first, first.t < cutoff { minutes.removeAll { $0.t < cutoff } }
        }
        bucketMinute = minute
        for (key, value) in values {
            let current = bucket[key] ?? (0, 0)
            bucket[key] = (current.sum + value, current.count + 1)
        }
        // Quitting saves too, so this only guards against a crash or power cut. A struggling Mac is more likely to end
        // that way, and those are the minutes you want to look at afterwards, so then it saves more often.
        if lastSave == 0 { lastSave = time }
        if time - lastSave > (struggling ? 120 : 600), !minutes.isEmpty { save(wait: false); lastSave = time }
    }

    /// The top users from the latest app scan, stored with the next minute point.
    func setTop(apps: [AppUsage]) {
        guard apps.contains(where: { $0.cpu > 0 }) else { return }          // the first look has nothing to compare with
        func top(_ kind: TopKind, _ value: (AppUsage) -> Double) {
            latestTop[kind.rawValue] = apps.map { TopUser(n: $0.name, v: value($0)) }.filter { $0.v > 0 }.sorted { $0.v > $1.v }
                .prefix(kind.kept).map { TopUser(n: $0.n, v: ($0.v * 10).rounded() / 10) }
        }
        top(.cpu) { $0.cpu }
        top(.gpu) { $0.gpu }
        top(.memory) { Double($0.memory) }
        top(.energy) { $0.watts }
    }

    /// Everything recorded, as CSV: one row per point, oldest first. Hourly points for the long run,
    /// then every minute of the last day, then the last minutes' samples. Top users go in the last
    /// column as "name value; name value".
    func exportCSV() -> String {
        let columns = ["cpu", "gpu", "ram", "ramUsed", "swap", "temp", "power", "battery", "netIn", "netOut", "diskRead", "diskWrite", "claude", "lost", "body"]
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        var lines = ["time,resolution," + columns.joined(separator: ",") + ",top_cpu,top_memory"]
        func row(_ p: HistoryPoint, _ resolution: String) -> String {
            let values = columns.map { key in p.v[key].map { String(format: $0.rounded() == $0 ? "%.0f" : "%.2f", $0) } ?? "" }
            func top(_ kind: TopKind) -> String {
                let list = p.top?[kind.rawValue]?.map { "\($0.n) \(kind == .memory ? Fmt.bytes(UInt64(max(0, $0.v))) : String(format: "%.1f", $0.v))" } ?? []
                return "\"" + list.joined(separator: "; ").replacingOccurrences(of: "\"", with: "'") + "\""
            }
            return ([iso.string(from: Date(timeIntervalSince1970: p.t)), resolution] + values + [top(.cpu), top(.memory)]).joined(separator: ",")
        }
        let firstMinute = minutes.first?.t ?? .infinity
        (oldHours() + hours).filter { $0.t < firstMinute }.forEach { lines.append(row($0, "hour")) }
        minutes.forEach { lines.append(row($0, "minute")) }
        let lastMinute = minutes.last?.t ?? 0
        fine.filter { $0.t > lastMinute }.forEach { lines.append(row($0, "sample")) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A believable day of history for demo screenshots.
    func loadDemo(now: Double) {
        func value(_ i: Double, _ base: Double, _ swing: Double, _ seed: Double) -> Double {
            max(0, base + swing * (sin(i / 40 + seed) * 0.55 + sin(i / 9 + seed * 2) * 0.3 + sin(i / 2.7 + seed * 3) * 0.15))
        }
        let top: [String: [TopUser]] = [
            TopKind.cpu.rawValue: [TopUser(n: "Claude Code", v: 11.9), TopUser(n: "Xcode", v: 7.6), TopUser(n: "Figma", v: 4.1), TopUser(n: "Safari", v: 2.8)],
            TopKind.gpu.rawValue: [TopUser(n: "Figma", v: 12), TopUser(n: "Safari", v: 4), TopUser(n: "Xcode", v: 3)],
            TopKind.memory.rawValue: [TopUser(n: "Xcode", v: 3.3e9), TopUser(n: "Docker", v: 2.4e9), TopUser(n: "Safari", v: 2e9), TopUser(n: "macOS", v: 1.9e9)],
            TopKind.energy.rawValue: [TopUser(n: "Xcode", v: 1.4), TopUser(n: "Claude Code", v: 1), TopUser(n: "Figma", v: 0.5)],
        ]
        // The last minutes have more life in them, for the chart on the first page.
        func lively(_ x: Double, _ base: Double, _ swing: Double, _ seed: Double) -> Double {
            base + swing * (sin(x / 7 + seed) * 0.6 + sin(x / 2.3 + seed * 2) * 0.25 + sin(x / 1.1 + seed * 3) * 0.15)
        }
        // With VITALS_HOT the Mac got hot in the last half hour, and lost speed.
        let hot = ProcessInfo.processInfo.environment["VITALS_HOT"] != nil
        func toward(_ end: Double, _ v: Double, _ t: Double) -> Double {
            let x = hot ? max(0, 1 - (now - t) / 1800) : 0
            return v + (end - v) * x * x * (3 - 2 * x)
        }
        func point(_ t: Double, _ i: Double, _ x: Double? = nil) -> HistoryPoint {
            HistoryPoint(t: t, v: Values([
                "cpu": x.map { lively($0, 32, 16, 1) } ?? value(i, 30, 16, 1), "gpu": x.map { lively($0, 24, 12, 2) } ?? value(i, 22, 12, 2),
                "ram": x.map { lively($0, 68, 2.5, 3) } ?? value(i, 68, 4, 3), "temp": toward(91, value(i, 56, 5, 4), t),
                "power": value(i, 12, 5, 5), "netIn": value(i, 1.6e6, 1.2e6, 6), "netOut": value(i, 2e5, 1.5e5, 7),
                "diskRead": value(i, 1e7, 8e6, 8), "diskWrite": value(i, 5e6, 4e6, 9), "battery": 80, "claude": value(i, 2, 1, 10).rounded(),
                "body": toward(39, value(i, 33, 2, 11), t), "lost": toward(30, max(0, value(i, 6, 30, 12) - 14), t),
            ]), top: top)
        }
        // These places in the waves end close to what the demo shows as "now".
        minutes = (0..<1440).map { point(now - Double(1440 - $0) * 60, 3624 + Double($0)) }
        hours = (0..<(24 * 30)).map { point(now - Double(24 * 30 - $0) * 3600, Double($0) * 3) }
        fine = (0..<300).map { point(now - Double(299 - $0) * 2, 5064 - Double(299 - $0) / 30, 1686 + Double($0)) }
    }

    /// Points covering the last `span` seconds: fine samples for short ranges, minutes beyond that. For a chart, a long list
    /// is thinned out by averaging neighbours.
    func points(span: Double, now: Double, thin: Bool = true) -> [HistoryPoint] {
        if span <= Self.fineSpan {
            return fine.filter { now - $0.t <= span }
        }
        if span > Self.keep {
            // Weeks and months: hour points, then this hour's minutes up to now.
            var result = hours.filter { now - $0.t <= span }
            let last = result.last?.t ?? 0, rest = minutes.filter { $0.t > last + 1800 }
            result += thin ? Self.unfinished(rest, after: last, step: 3600) : rest
            return thin ? downsample(result, to: 360, step: 3600) : result
        }
        var result = minutes.filter { now - $0.t <= span }
        // Bring the chart up to the present with the newest samples.
        let last = result.last?.t ?? 0, rest = fine.filter { $0.t > last + 30 }
        result += thin ? Self.unfinished(rest, after: last, step: 60) : rest
        return thin && span > 6 * 3600 ? downsample(result, to: 360, step: 60) : result
    }

    /// The minute or hour that is not over yet is one point too. With every single reading, each line would end in a flicker.
    private static func unfinished(_ points: [HistoryPoint], after last: Double, step: Double) -> [HistoryPoint] {
        guard let first = points.first, let end = points.last, first.t - last < 2 * step else { return points }
        var v = average(points)
        if step == 3600 { v["minutes"] = Double(points.count) }         // so that ten minutes don't count like an hour
        return [HistoryPoint(t: end.t, v: Values(v), top: end.top)]
    }

    /// A value added up over time (bytes per second become bytes), and how long it was measured. Every point counts for as
    /// long as it stands for: a few seconds, a minute, or the part of an hour that was measured.
    func total(_ key: String, span: Double, now: Double) -> (sum: Double, time: Double) {
        let lastHour = span > Self.keep ? hours.last?.t ?? 0 : 0, lastMinute = span > Self.fineSpan ? minutes.last?.t ?? 0 : 0
        var sum = 0.0, time = 0.0, next = now
        for point in points(span: span, now: now, thin: false).reversed() {
            let part = point.t <= lastHour ? 60 * (point.v["minutes"] ?? 60) : point.t <= lastMinute ? 60
                : min(max(0, next - point.t), 15)                     // a longer gap means nobody was measuring
            next = point.t
            if let value = point.v[key] { sum += value * part; time += part }
        }
        return (sum, time)
    }

    func average(_ key: String, span: Double, now: Double) -> Double? {
        let all = total(key, span: span, now: now)
        return all.time > 0 ? all.sum / all.time : nil
    }

    /// The lowest and the highest value, and how long it was like that: a moment (0), a minute or an hour. Weeks and months
    /// only have whole hours. Mixing them with the minutes of today would make today look special.
    struct Extremes {
        var least: (t: Double, v: Double), most: (t: Double, v: Double)
        var seconds: Double
    }

    func extremes(_ key: String, span: Double, now: Double) -> Extremes? {
        let lists: [(points: [HistoryPoint], seconds: Double)] = span <= Self.fineSpan ? [(fine, 0)] : span <= Self.keep ? [(minutes, 60), (fine, 0)]
            : [(hours, 3600), (minutes, 60), (fine, 0)]
        for (i, list) in lists.enumerated() {                          // on the first day there are no hours yet
            // An hour the Mac slept through except for a minute is no hour.
            let all = list.points.filter { now - $0.t <= span && $0.v[key] != nil }, whole = all.filter { ($0.v["minutes"] ?? 60) >= 36 }
            var known = (whole.isEmpty ? all : whole).map { (t: $0.t, v: $0.v[key]!) }
            // The minute or hour that is not over yet: the last sixty seconds or minutes up to now.
            if i + 1 < lists.count {
                let recent = lists[i + 1].points.reversed().prefix { now - $0.t <= list.seconds }, values = recent.compactMap { $0.v[key] }
                let isEnough = list.seconds < 3600 ? !values.isEmpty : values.count >= 36         // the same rule as for whole hours
                if let oldest = recent.last, now - oldest.t >= list.seconds * 0.6, isEnough { known.append((now - list.seconds / 2, values.reduce(0, +) / Double(values.count))) }
            }
            if let least = known.min(by: { $0.v < $1.v }), let most = known.max(by: { $0.v < $1.v }) { return Extremes(least: least, most: most, seconds: list.seconds) }
        }
        return nil
    }

    /// Averages neighbours, but never across a time when nobody was measuring. `step`: how far apart they usually are.
    private func downsample(_ points: [HistoryPoint], to count: Int, step: Double) -> [HistoryPoint] {
        guard points.count > count else { return points }
        let size = Int(ceil(Double(points.count) / Double(count)))
        var result: [HistoryPoint] = [], start = 0
        for i in points.indices where i == points.count - 1 || i - start + 1 == size || points[i + 1].t - points[i].t > step * 1.5 {
            let slice = points[start...i]
            result.append(HistoryPoint(t: slice.map(\.t).reduce(0, +) / Double(slice.count), v: Values(Self.average(slice)), top: slice.last?.top))
            start = i + 1
        }
        return result
    }

    /// The least memory an app needed in any whole hour since then.
    func least(memoryOf name: String, since start: Double) -> Double? {
        hours.lazy.filter { $0.t >= start }.compactMap { $0.top?[TopKind.memory.rawValue]?.first { $0.n == name }?.v }.min()
    }

    /// Who used the most over a range: the average of each name over all the time that was measured.
    func topOver(span: Double, now: Double, kind: TopKind) -> [TopUser] {
        let relevant = (span > Self.keep ? hours : minutes).filter { now - $0.t <= span }
        var totals: [String: Double] = [:]
        var time = 0.0
        for point in relevant {
            guard let list = point.top?[kind.rawValue] else { continue }
            let minutes = point.v["minutes"] ?? (span > Self.keep ? 60 : 1)
            time += minutes
            for user in list { totals[user.n, default: 0] += user.v * minutes }
        }
        if time == 0 { return latestTop[kind.rawValue] ?? [] }
        return totals.map { TopUser(n: $0.key, v: $0.value / time) }.sorted { $0.v > $1.v }.prefix(6).map { $0 }
    }
}
