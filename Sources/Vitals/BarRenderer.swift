import AppKit

/// Draws the menu bar item as one small image: a few tight columns (name on top, number below),
/// fixed widths so nothing jitters as numbers change.
enum BarRenderer {
    static let height: CGFloat = 22

    /// What the image shows. The same look and the same text: no need to draw it again.
    struct Picture: Equatable {
        var look: String            // columns, colors, and everything that has to be exact
        var text = ""
        var levels: [Double] = []

        static func == (a: Picture, b: Picture) -> Bool { a.look == b.look && a.text == b.text }

        /// Only a number or two moved, by a few points.
        func isClose(to other: Picture) -> Bool { look == other.look && zip(levels, other.levels).allSatisfy { abs($0 - $1) < 0.035 } }
    }

    static func picture(_ monitor: Monitor, prefs: Prefs, dark: Bool, reversed: Bool) -> Picture {
        let ink = dark != reversed ? NSColor.white : NSColor.black
        return (prefs.bar.isEmpty ? [.cpu] : prefs.bar).reduce(into: Picture(look: (dark ? "d" : "l") + (reversed ? "r" : ""))) { picture, metric in
            let tint = color(metric, monitor: monitor, prefs: prefs, ink: ink)
            picture.look += "|\(metric.rawValue) \(tint == ink ? 0 : tint.greenComponent)"
            if let pair = monitor.pair(metric) { picture.look += pair.0 + pair.1 }
            else if metric == .claude { picture.look += monitor.barValue(metric) }
            else {
                picture.text += "|" + monitor.barValue(metric)
                picture.levels.append(monitor.level(metric))
            }
        }
    }

    /// Reversed, a filled block with the numbers cut out of it, means Vitals has something for you.
    static func render(_ monitor: Monitor, prefs: Prefs, dark: Bool, reversed: Bool = false) -> NSImage {
        let ink = dark != reversed ? NSColor.white : NSColor.black
        let metrics = prefs.bar.isEmpty ? [Metric.cpu] : prefs.bar
        let columns = metrics.map { column(for: $0, monitor: monitor, prefs: prefs, ink: ink) }
        let gap: CGFloat = 5
        // Always the same width, reversed or not. A wider item would move its neighbours, and in a full menu bar macOS hides
        // what doesn't fit, just when you need it.
        let edge: CGFloat = 2
        let width = columns.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, columns.count - 1)) + 2 * edge

        let image = NSImage(size: NSSize(width: ceil(width), height: height), flipped: false) { rect in
            var x = edge
            if reversed {
                (dark ? NSColor.white : NSColor.black).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: 0.5), xRadius: 4, yRadius: 4).fill()
            }
            for column in columns {
                column.draw(x)
                x += column.width + gap
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private struct Column {
        var width: CGFloat
        var draw: (CGFloat) -> Void
    }

    // MARK: Widths and colors

    /// The widest a metric's value can get, so the column keeps its width.
    private static func widest(_ metric: Metric) -> String {
        switch metric {
        case .cpu, .gpu, .ram, .battery: "100%"
        case .temp: "100°"
        case .power: "88.8W"
        case .net, .disk: "888K"
        case .claude: "8/8"
        }
    }

    private static func color(_ metric: Metric, monitor: Monitor, prefs: Prefs, ink: NSColor) -> NSColor {
        guard prefs.colorAlerts else { return ink }
        let s = monitor.system
        let red = NSColor(red: 1, green: 0.33, blue: 0.3, alpha: 1)
        let orange = NSColor(red: 1, green: 0.62, blue: 0.2, alpha: 1)
        switch metric {
        case .cpu: return s.cpu > 0.9 ? red : ink
        case .gpu: return s.gpu > 0.9 ? red : ink
        case .ram: return s.memory.pressure >= 4 ? red : s.memory.pressure >= 2 ? orange : ink
        case .temp:
            // Orange means heat costs speed right now, not that some number is high.
            return s.heat.level >= 3 ? red : s.heat.loss != nil || (s.heat.level >= 2 && !s.heat.canMeasure) ? orange : ink
        case .battery: return s.power.hasBattery && !s.power.pluggedIn && s.power.batteryPercent <= 15 ? red : ink
        case .claude:
            // Green while a chat is working (on a dark menu bar, where it reads well).
            let green = NSColor(red: 98 / 255, green: 210 / 255, blue: 111 / 255, alpha: 1)
            return monitor.sessions.contains(where: \.isBusy) && ink == .white ? green : ink
        default: return ink
        }
    }

    private static let label = NSFont.systemFont(ofSize: 7, weight: .bold)
    private static let value = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    private static let small = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)

    /// The name on top, the number below. Network and disk show their two directions instead.
    private static func column(for metric: Metric, monitor: Monitor, prefs: Prefs, ink: NSColor) -> Column {
        let text = monitor.barValue(metric)
        let tint = color(metric, monitor: monitor, prefs: prefs, ink: ink)
        if let pair = monitor.pair(metric) {
            let w = width(of: metric) { size(metric == .disk ? "W 888M" : "↑888M", small).width }
            return Column(width: w) { x in
                drawText(pair.0, small, ink.withAlphaComponent(0.85), x: x, baseline: 12.5, width: w, align: .right)
                drawText(pair.1, small, ink, x: x, baseline: 3.5, width: w, align: .right)
            }
        }
        // Ten chats and more need the room.
        let w = max(size(text, value).width, width(of: metric) { max(size(widest(metric), value).width, size(metric.label, label).width + 0.4 * CGFloat(metric.label.count)) })
        return Column(width: w) { x in
            drawText(metric.label, label, ink.withAlphaComponent(0.6), x: x, baseline: 14, width: w, align: .center, kern: 0.4)
            drawText(text, value, tint, x: x, baseline: 3.5, width: w, align: .center)
        }
    }

    // MARK: Drawing helpers

    /// A column's width never changes, so it is measured once.
    private static var widths: [Metric: CGFloat] = [:]
    private static func width(of metric: Metric, measure: () -> CGFloat) -> CGFloat {
        if let known = widths[metric] { return known }
        let width = measure()
        widths[metric] = width
        return width
    }

    private static func size(_ text: String, _ font: NSFont) -> NSSize {
        (text as NSString).size(withAttributes: [.font: font])
    }

    /// One line of text standing on `baseline`. Placed by its baseline and not by its line box, which is taller than the
    /// letters and used to push the tops of the names out of the picture.
    private static func drawText(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, baseline: CGFloat, width: CGFloat,
                                 align: NSTextAlignment, kern: CGFloat = 0) {
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .kern: kern])
        let w = line.size().width - kern      // the last letter's spacing is not part of the word
        let left = align == .right ? x + width - w : x + (width - w) / 2
        line.draw(with: NSRect(x: left, y: baseline, width: w + kern + 1, height: height), options: [])
    }
}
