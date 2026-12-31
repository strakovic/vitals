import AppKit
import SwiftUI

// One hover language for the whole app. What opens something gets a soft band; what does something turns white.
// Nothing grows, bounces or glows: a Mac that is struggling should not spend work on that.

private struct Pointer: ViewModifier {
    @State private var inside = false
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onHover { now in
                    guard now != inside else { return }
                    inside = now
                    if now { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear { if inside { NSCursor.pop(); inside = false } }
        }
    }
}

extension View {
    /// The hand, for everything you can click.
    func pointer() -> some View { modifier(Pointer()) }
}

/// For things that open something: a soft band, a little wider than the words. Words that are quiet at rest light up.
struct Opens: ButtonStyle {
    var rest: Color = Theme.paper
    var inset: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, rest: rest, inset: inset) }

    private struct Face: View {
        let configuration: Configuration
        let rest: Color
        let inset: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? Theme.paper : rest)
                .padding(.horizontal, inset)
                .background(RoundedRectangle(cornerRadius: 4).fill(configuration.isPressed ? Theme.line : hovering ? Theme.band : .clear))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .pointer()
                .animation(.linear(duration: 0.12), value: hovering)
                .padding(.horizontal, -inset)
        }
    }
}

/// For things that do something: black print on white under the pointer.
struct Acts: ButtonStyle {
    enum Look { case word, outline, solid }
    var look: Look = .word
    /// On the white label everything is the other way around.
    var onPaper = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, look: look, onPaper: onPaper) }

    private struct Face: View {
        let configuration: Configuration
        let look: Look
        let onPaper: Bool
        @State private var hovering = false

        var body: some View {
            let print = onPaper ? Theme.ink : Theme.paper, ground = onPaper ? Theme.paper : Theme.ink
            let filled = look == .solid || hovering
            let inset: CGFloat = look == .word ? 6 : 0
            configuration.label
                .foregroundStyle(filled ? ground : print)
                .padding(.horizontal, inset)
                .background(RoundedRectangle(cornerRadius: 4).fill(filled ? print.opacity(configuration.isPressed ? 0.7 : look == .solid && hovering ? 0.85 : 1) : .clear))
                .overlay { if look == .outline, !filled { RoundedRectangle(cornerRadius: 4).strokeBorder(onPaper ? print : Theme.outline, lineWidth: 1) } }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .pointer()
                .animation(.linear(duration: 0.12), value: hovering)
                .padding(.horizontal, -inset)
        }
    }
}
