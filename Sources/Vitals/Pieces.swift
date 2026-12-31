import AppKit
import SwiftUI

// The few pieces every screen is made of.

/// A line across the page: 4 points under the title, 2 between sections, 1 under a row.
struct Rule: View {
    var height: CGFloat = 1
    var color: Color = Theme.paper
    var body: some View { Rectangle().fill(color).frame(height: height) }
}

/// The thin rule under a row, thick as far as the row's share goes. The rules are the graphs.
struct BarRule: View {
    var share: Double
    var width: CGFloat = Theme.width
    var height: CGFloat = 2
    var color: Color = Theme.paper

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(Theme.line).frame(width: width, height: 1)
            Rectangle().fill(color).frame(width: (width * min(1, max(0, share))).rounded(), height: height)
        }
        .frame(width: width, height: height, alignment: .bottomLeading)
    }
}

/// The top of every page. On all but the first the title is the way back.
struct TitleLine<Trailing: View>: View {
    var title: String
    var rule = true
    var back: (() -> Void)?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let back {
                    Button(action: back) {
                        name.overlay(alignment: .leading) {
                            Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim).offset(x: -13)
                        }
                    }
                    .buttonStyle(Opens(inset: 15))
                    .accessibilityHint("Goes back")
                } else {
                    name.accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 12)
                trailing
            }
            .frame(height: 32)
            .padding(.top, 16).padding(.bottom, 10)
            if rule { Rule(height: 4) }
        }
        .padding(.horizontal, Theme.margin)
    }

    private var name: some View { Text(title).font(Theme.title).tracking(-1).lineLimit(1).fixedSize() }
}

extension TitleLine where Trailing == EmptyView {
    init(title: String, rule: Bool = true, back: (() -> Void)? = nil) { self.init(title: title, rule: rule, back: back) { EmptyView() } }
}

extension View {
    /// The last row of a list fades out instead of being cut in half: there is more below.
    func fadesOut() -> some View {
        mask { VStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16) } }
    }
}

/// A name, a big number and the rule under them.
struct BigRow: View {
    var name: String
    var caption: String?
    var note: String?            // something that matters right now, in full white
    var value: String
    var share: Double
    var color: Color = Theme.paper

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).font(Theme.name)
                if let note { Text(note).font(Theme.smallStrong) }
                else if let caption { Text(caption).font(Theme.small).foregroundStyle(Theme.dim) }
                Spacer(minLength: 8)
                Text(value).font(Theme.number)
            }
            .lineLimit(1)
            .frame(height: 35)
            BarRule(share: share, height: 3, color: color)
        }
        .frame(width: Theme.width, height: 38)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name, value, note ?? caption].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The heading of a section, with its columns or a remark on the right.
struct SectionHead<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(title).font(Theme.head).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing.font(Theme.note).foregroundStyle(Theme.dim)
            }
            .frame(height: 23)
            Rule(color: Theme.line)
        }
        .frame(width: Theme.width, height: 24)
    }
}

extension SectionHead where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// One line of a page: words on the left, a value or a control on the right, a rule or a bar below.
struct Line<Trailing: View>: View {
    var title: String
    var caption: String?
    var strong = false
    var share: Double = 0
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(strong ? Theme.strong : Theme.plain)
                    if let caption { Text(caption).font(Theme.small).foregroundStyle(Theme.dim) }
                }
                Spacer(minLength: 8)
                trailing
            }
            .lineLimit(1)
            .frame(height: 26)
            BarRule(share: share)
        }
        .frame(width: Theme.width, height: 28)
    }
}

/// A choice between a few words. The chosen one is bold and stands on a short rule.
struct Words<Value: Hashable>: View {
    var options: [(Value, String)]
    @Binding var selection: Value
    var spacing: CGFloat? = 16      // nil spreads them over the whole width

    var body: some View {
        HStack(spacing: spacing ?? 0) {
            ForEach(Array(options.enumerated()), id: \.element.0) { i, option in
                if i > 0, spacing == nil { Spacer(minLength: 4) }
                Word(title: option.1, chosen: option.0 == selection) { selection = option.0 }
            }
        }
    }

    private struct Word: View {
        var title: String
        var chosen: Bool
        var action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                ZStack {
                    Text(title).font(Theme.smallStrong).opacity(chosen ? 1 : 0)      // always there, so nothing moves
                    Text(title).font(Theme.small).foregroundStyle(hovering ? Theme.paper : Theme.dim).opacity(chosen ? 0 : 1)
                }
                .overlay(alignment: .bottom) { if chosen { Rule(height: 2).offset(y: 5) } }
                .fixedSize()
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .pointer()
            .accessibilityLabel(title)
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
    }
}

/// On or off.
struct Switch: View {
    var label: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule().fill(isOn ? Theme.paper : Theme.line)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(isOn ? Theme.ink : Theme.dim).frame(width: 12, height: 12).padding(2)
                }
                .frame(width: 28, height: 16)
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// Lines from 0 to 1, the newest value on the right edge, every value where its time is. Under the pointer an upright line
/// marks one moment, and whoever shows the numbers can follow it through `back`.
struct LineChart: View {
    struct Series {
        var values: [Double]
        var color: Color
        var faded = false
    }

    /// When the values were measured, in seconds.
    var times: [Double]
    var series: [Series]
    /// Seconds from the left edge to the right one.
    var span: Double
    /// With more time than this between two values nobody was measuring, and there is no line.
    var gap: Double
    /// Readings back from the newest one that the pointer is on.
    @Binding var back: Int?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                ForEach(Array(series.enumerated()), id: \.offset) { _, line in
                    Path { path in
                        for (i, value) in line.values.enumerated() where i < times.count {
                            let spot = CGPoint(x: w * place(i), y: 1 + (h - 2) * (1 - CGFloat(min(1, max(0, value)))))
                            if i > 0, times[i] - times[i - 1] <= gap { path.addLine(to: spot) } else { path.move(to: spot) }
                        }
                    }
                    .stroke(line.color.opacity(line.faded ? 0.3 : 1), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                if let back, back < times.count {
                    Rectangle().fill(Theme.outline).frame(width: 1, height: h).offset(x: min(w - 1, max(0, w * place(times.count - 1 - back) - 0.5)))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let spot): back = times.indices.min { abs(w * place($0) - spot.x) < abs(w * place($1) - spot.x) }.map { times.count - 1 - $0 }
                case .ended: back = nil
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// From 0 on the left to 1 on the right.
    private func place(_ i: Int) -> CGFloat { CGFloat(1 - (times[times.count - 1] - times[i]) / span) }
}
