import SwiftUI

enum ChartRange: Double, CaseIterable {
    case quarter = 900, hour = 3600, six = 21600, day = 86400, week = 604800, month = 2_592_000

    var title: String {
        switch self {
        case .quarter: "15 min"
        case .hour: "1 hour"
        case .six: "6 hours"
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        }
    }

    /// "Apps, last hour".
    var last: String {
        switch self {
        case .quarter: "last 15 minutes"
        case .hour: "last hour"
        case .six: "last 6 hours"
        case .day: "last day"
        case .week: "last week"
        case .month: "last month"
        }
    }
}

/// What a metric's history draws and how its numbers read.
private struct ChartSpec {
    struct Series { var key: String; var name: String; var color: Color }
    enum Unit { case percent, celsius, watts, rate }

    var series: [Series]
    var unit: Unit
    var top: TopKind?

    init(_ metric: Metric, hasBattery: Bool = true) {
        func line(_ key: String, _ name: String, _ color: Color = Theme.paper) -> Series { Series(key: key, name: name, color: color) }
        switch metric {
        case .cpu, .claude: (series, unit, top) = ([line("cpu", "CPU", Theme.pulse)], .percent, .cpu)      // chats have no page
        case .gpu: (series, unit, top) = ([line("gpu", "GPU")], .percent, .gpu)
        case .ram: (series, unit, top) = ([line("ram", "Memory")], .percent, .memory)
        case .temp: (series, unit, top) = (hasBattery ? [line("body", "Mac"), line("temp", "Chip", Theme.faint)] : [line("temp", "Chip")], .celsius, nil)
        case .power: (series, unit, top) = ([line("power", "Power")], .watts, .energy)
        case .net: (series, unit, top) = ([line("netIn", "Download"), line("netOut", "Upload", Theme.faint)], .rate, nil)
        case .disk: (series, unit, top) = ([line("diskRead", "Read"), line("diskWrite", "Written", Theme.faint)], .rate, nil)
        case .battery: (series, unit, top) = ([line("battery", "Battery")], .percent, nil)
        }
    }

    func format(_ value: Double) -> String {
        switch unit {
        case .percent: "\(Int(value.rounded()))%"
        case .celsius: "\(Int(value.rounded()))°"
        case .watts: Fmt.power(value)
        case .rate: Fmt.speed(value)
        }
    }

    func formatTop(_ value: Double) -> String {
        switch top {
        case .memory: Fmt.bytes(UInt64(max(0, value)))
        case .energy: Fmt.power(value)
        default: "\(Int(value.rounded()))%"
        }
    }

    /// The bottom and the top of the chart.
    func scale(_ points: [HistoryPoint]) -> ClosedRange<Double> {
        let most = points.lazy.flatMap { point in series.compactMap { point.v[$0.key] } }.max() ?? 0
        switch unit {
        case .percent: return 0...100
        case .celsius: return 20...max(100, (most / 10).rounded(.up) * 10)
        case .watts: return 0...max(10, (most / 10).rounded(.up) * 10)
        case .rate: return 0...max(100 * 1024, most * 1.1)
        }
    }
}

/// One number over time: now, the chart, and who was behind it.
struct HistoryScreen: View {
    var metric: Metric
    @ObservedObject var monitor: Monitor
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: PanelState
    @State private var range: ChartRange = .hour
    /// The moment under the pointer.
    @State private var hover: HistoryPoint?

    var body: some View {
        let spec = ChartSpec(metric, hasBattery: monitor.system.batteryTemp > 0), now = Date().timeIntervalSince1970
        let points = monitor.store.points(span: range.rawValue, now: now)
        VStack(spacing: 0) {
            TitleLine(title: metric.title) { state.back() }
            Words(options: metrics.map { ($0, $0.short) }, selection: Binding(get: { metric }, set: { state.screen = .history($0); hover = nil }), spacing: nil)
                .frame(width: Theme.width, height: 34)
            ForEach(spec.series, id: \.key) { series in
                readout(series, spec, now: now)
            }
            HistoryChart(points: points, spec: spec, range: range.rawValue, now: now, limit: metric == .battery ? monitor.system.power.limit : nil, hover: $hover)
                .frame(width: Theme.width, height: metric == .battery ? 104 : 140)
                .padding(.top, 12)
            HStack {
                Text(Self.clock(now - range.rawValue, range))
                Spacer()
                Text("now").padding(.trailing, HistoryChart.gutter)
            }
            .font(Theme.note).foregroundStyle(Theme.dim)
            .frame(width: Theme.width, height: 18)
            Words(options: ChartRange.allCases.map { ($0, $0.title) }, selection: $range, spacing: nil)
                .frame(width: Theme.width, height: 34)
            Rule(height: 2).padding(.horizontal, Theme.margin)
            switch metric {
            case .battery: BatteryCare(monitor: monitor, prefs: prefs)
            case .temp: HeatCare(monitor: monitor, range: range)
            default:
                stats(spec, now: now)
                behind(spec, now: now)
            }
            Spacer(minLength: 0)
        }
    }

    private var metrics: [Metric] { [.cpu, .gpu, .ram, .temp, .power, .net, .disk] + (monitor.system.power.hasBattery ? [.battery] : []) }

    /// "Now 34%", or the time under the pointer and the number it had then.
    private func readout(_ series: ChartSpec.Series, _ spec: ChartSpec, now: Double) -> some View {
        let value = hover.map { $0.v[series.key] } ?? live(series.key)
        let when = hover.map { Self.clock($0.t, range) } ?? "Now"
        return BigRow(name: spec.series.count > 1 ? series.name : when, caption: spec.series.count > 1 ? when : hover.flatMap(busiest),
                      value: value.map(spec.format) ?? "no reading", share: spec.unit == .percent ? (value ?? 0) / 100 : 0, color: series.color)
    }

    private func live(_ key: String) -> Double? {
        let s = monitor.system
        switch key {
        case "cpu": return s.cpu * 100
        case "gpu": return s.gpu * 100
        case "ram": return s.memory.share * 100
        case "temp": return s.cpuTemp > 0 ? s.cpuTemp : nil
        case "body": return s.batteryTemp > 0 ? s.batteryTemp : nil
        case "power": return s.power.systemWatts > 0 ? s.power.systemWatts : nil
        case "netIn": return s.netIn
        case "netOut": return s.netOut
        case "diskRead": return s.diskRead
        case "diskWrite": return s.diskWrite
        case "battery": return s.power.batteryPercent
        default: return nil
        }
    }

    // MARK: Under the chart

    /// With two lines in the chart, these are about the first one, and say so.
    private func stats(_ spec: ChartSpec, now: Double) -> some View {
        let first = spec.series[0], what = spec.series.count > 1 ? " " + first.name.lowercased() : ""
        let ends = monitor.store.extremes(first.key, span: range.rawValue, now: now)
        return VStack(spacing: 0) {
            stat("Average" + what, monitor.store.average(first.key, span: range.rawValue, now: now), spec)
            let each = ends.map { Self.each($0.seconds) } ?? ""
            stat("Highest" + each + (each.isEmpty ? what : what.isEmpty ? "" : "," + what), ends?.most.v, spec, when: ends.map { Self.when($0.most.t, $0.seconds, range) })
            stat("Lowest" + each + (each.isEmpty ? what : what.isEmpty ? "" : "," + what), ends?.least.v, spec, when: ends.map { Self.when($0.least.t, $0.seconds, range) })
        }
    }

    private func stat(_ name: String, _ value: Double?, _ spec: ChartSpec, when: String? = nil) -> some View {
        Line(title: name, caption: when) { Text(value.map(spec.format) ?? "nothing yet").font(Theme.strong) }
    }

    /// The apps behind it, or for network and disk how much moved in all.
    @ViewBuilder private func behind(_ spec: ChartSpec, now: Double) -> some View {
        Rule(height: 2).padding(.horizontal, Theme.margin)
        if let kind = spec.top {
            let users = monitor.store.topOver(span: range.rawValue, now: now, kind: kind).prefix(4)
            SectionHead(title: "Apps, " + range.last) { Text("on average") }
            if users.isEmpty { Line(title: "Nothing yet") { EmptyView() } }
            let whole = kind == .memory ? Double(max(1, monitor.system.memory.total)) : kind == .energy ? max(users.first?.v ?? 1, 0.1) : 100
            ForEach(Array(users), id: \.n) { user in
                Line(title: user.n, strong: true, share: user.v / whole) { Text(spec.formatTop(user.v)).font(Theme.small) }
            }
        } else {
            SectionHead(title: "In all, " + range.last)
            ForEach(spec.series, id: \.key) { series in
                Line(title: series.name) { Text(Fmt.bytes(UInt64(monitor.store.total(series.key, span: range.rawValue, now: now).sum))).font(Theme.strong) }
            }
        }
    }

    /// The app that used the most at that moment.
    private func busiest(at point: HistoryPoint) -> String? {
        guard let kind = ChartSpec(metric).top?.rawValue else { return nil }
        if let first = point.top?[kind]?.first { return first.n }
        let near = monitor.store.minutes.min { abs($0.t - point.t) < abs($1.t - point.t) }
        return near.flatMap { abs($0.t - point.t) < 90 ? $0.top?[kind]?.first?.n : nil }
    }

    /// "Highest hour", "Highest minute", or only "Highest" for a moment.
    static func each(_ seconds: Double) -> String { seconds >= 3600 ? " hour" : seconds >= 60 ? " minute" : "" }

    /// "at 1:45 PM", or for an hour when it began: "Dec 29, 3 PM".
    static func when(_ time: Double, _ seconds: Double, _ range: ChartRange) -> String {
        guard seconds >= 3600 else { return "at " + clock(time, range) }
        let start = Date(timeIntervalSince1970: time - 1800)
        return start.formatted(.dateTime.day().month(.abbreviated)) + ", " + start.formatted(.dateTime.hour())
    }

    static func clock(_ time: Double, _ range: ChartRange) -> String {
        let date = Date(timeIntervalSince1970: time)
        if range.rawValue > ChartRange.day.rawValue { return date.formatted(.dateTime.day().month(.abbreviated).hour(.twoDigits(amPM: .abbreviated)).minute()) }
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// One or two lines over real time, with three rules to read them by. Where the Mac was off or asleep, the line stops.
private struct HistoryChart: View {
    /// Room on the right for the numbers of the rules.
    static let gutter: CGFloat = 46

    var points: [HistoryPoint]
    var spec: ChartSpec
    var range: Double
    var now: Double
    var limit: Int?
    @Binding var hover: HistoryPoint?

    var body: some View {
        let scale = spec.scale(points)
        GeometryReader { geo in
            let w = geo.size.width - Self.gutter, h = geo.size.height
            let x = { (time: Double) in w * CGFloat(1 - (now - time) / range) }
            let y = { (value: Double) in h * CGFloat(1 - (min(scale.upperBound, max(scale.lowerBound, value)) - scale.lowerBound) / (scale.upperBound - scale.lowerBound)) }
            ZStack(alignment: .topLeading) {
                ForEach([1, 0.5, 0], id: \.self) { part in
                    let value = scale.lowerBound + (scale.upperBound - scale.lowerBound) * part
                    Rectangle().fill(Theme.line).frame(width: w, height: 1).offset(y: min(h - 1, y(value)))
                    Text(spec.format(value)).font(Theme.note).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: Self.gutter - 6, height: 14, alignment: .trailing)
                        .offset(x: w + 6, y: min(h - 13, max(-1, y(value) - 7)))
                }
                if let limit, limit < 100 {
                    Path { $0.move(to: CGPoint(x: 0, y: y(Double(limit)))); $0.addLine(to: CGPoint(x: w, y: y(Double(limit)))) }
                        .stroke(Theme.outline, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                ForEach(spec.series, id: \.key) { series in
                    line(series.key, x: x, y: y).stroke(series.color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
                if points.count < 2 || now - points[0].t < range / 50 {        // nothing yet, or too short a line to see
                    Text("Vitals is still collecting").font(Theme.small).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 8).background(Theme.ink)              // not on the line in the middle
                        .frame(width: w, height: h)
                }
                if let hover { Rectangle().fill(Theme.outline).frame(width: 1, height: h).offset(x: min(w - 1, max(0, x(hover.t)))) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let spot):
                    let time = now - range * Double(1 - spot.x / w)
                    let near = points.min { abs($0.t - time) < abs($1.t - time) }
                    if near?.t != hover?.t { hover = near }        // still the same moment: nothing to draw
                case .ended: hover = nil
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func line(_ key: String, x: (Double) -> CGFloat, y: (Double) -> CGFloat) -> Path {
        // Points come every 2 seconds, every minute or every hour. A much longer gap means nobody was measuring.
        let gap = max(200, range / 60)
        var path = Path(), last: Double?
        for point in points {
            guard let value = point.v[key] else { last = nil; continue }
            let spot = CGPoint(x: x(point.t), y: y(value))
            if let last, point.t - last < gap { path.addLine(to: spot) } else { path.move(to: spot) }
            last = point.t
        }
        return path
    }
}
