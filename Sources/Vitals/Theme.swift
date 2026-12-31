import AppKit
import SwiftUI

/// Colours and type. A black label with white print: one heavy serif word, thick and thin rules, plain numbers.
/// The only colour is a green, and it only ever means the processor.
enum Theme {
    static let ink = Color(red: 17 / 255, green: 17 / 255, blue: 16 / 255)
    static let paper = Color(red: 245 / 255, green: 245 / 255, blue: 241 / 255)
    static let pulse = Color(red: 98 / 255, green: 210 / 255, blue: 111 / 255)

    // Paper, in steps.
    static let dim = paper.opacity(0.64)        // captions and second numbers
    static let faint = paper.opacity(0.48)      // things at rest
    static let outline = paper.opacity(0.36)    // buttons and empty boxes
    static let line = paper.opacity(0.16)       // thin rules, the empty part of a bar, a pressed row
    static let band = paper.opacity(0.08)       // under the pointer

    // Serif speaks, sans counts.
    /// Page titles and the headline of the white label: New York Black, in its softer cut for small sizes.
    static let title: Font = {
        let plain = NSFont.systemFont(ofSize: 28, weight: .black)
        guard let serif = plain.fontDescriptor.withDesign(.serif) else { return .system(size: 28, weight: .black, design: .serif) }
        let opticalSize = NSFontDescriptor.AttributeName(rawValue: kCTFontOpticalSizeAttribute as String)
        return Font((NSFont(descriptor: serif.addingAttributes([opticalSize: 14]), size: 28) ?? plain) as CTFont)
    }()
    static let sentence = Font.system(size: 15, design: .serif)
    static let number = Font.system(size: 24, weight: .semibold).monospacedDigit()
    static let name = Font.system(size: 15, weight: .semibold)
    static let strong = Font.system(size: 13, weight: .semibold).monospacedDigit()
    static let plain = Font.system(size: 13).monospacedDigit()
    static let small = Font.system(size: 12).monospacedDigit()
    static let smallStrong = Font.system(size: 12, weight: .semibold).monospacedDigit()
    static let note = Font.system(size: 11).monospacedDigit()
    static let head = Font.system(size: 11, weight: .semibold).monospacedDigit()

    static let margin: CGFloat = 20
    /// Between the margins of the panel. One percent is 3.52 points on every bar.
    static let width: CGFloat = 352
}
