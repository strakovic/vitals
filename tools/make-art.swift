// Draws the pictures in the README and the one that X, Slack and iMessage show for a link, from the app's own screens
// with sample data. Run it in the project's folder:
//
//   .build/release/Vitals --snapshot build/shots --demo
//   VITALS_HOT=1 .build/release/Vitals --snapshot build/shots-hot --demo
//   swift tools/make-art.swift
import AppKit
import SwiftUI

let ink = Color(red: 17 / 255, green: 17 / 255, blue: 16 / 255)
let paper = Color(red: 245 / 255, green: 245 / 255, blue: 241 / 255)
let pulse = Color(red: 98 / 255, green: 210 / 255, blue: 111 / 255)
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let out = root.appendingPathComponent("docs/art")

func shot(_ name: String, hot: Bool = false) -> NSImage {
    let file = root.appendingPathComponent("build/\(hot ? "shots-hot" : "shots")/\(name).png")
    guard let image = NSImage(contentsOf: file) else { fatalError("Missing \(file.path). Make the snapshots first.") }
    return image
}

/// The app's own heavy serif.
func serif(_ size: CGFloat, _ weight: NSFont.Weight = .black) -> Font {
    let plain = NSFont.systemFont(ofSize: size, weight: weight)
    guard let design = plain.fontDescriptor.withDesign(.serif) else { return .system(size: size, design: .serif) }
    let optical = NSFontDescriptor.AttributeName(rawValue: kCTFontOpticalSizeAttribute as String)
    return Font((NSFont(descriptor: design.addingAttributes([optical: 14]), size: size) ?? plain) as CTFont)
}

struct Headline: View {
    var text: String
    var size: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(text.components(separatedBy: "\n"), id: \.self) { line in
                Text(line).font(serif(size)).kerning(-size * 0.03).foregroundStyle(paper).fixedSize().frame(height: size * 0.94)
            }
        }
    }
}

struct Words: View {
    var text: String
    var size: CGFloat = 36
    var body: some View {
        Text(text).font(serif(size, .regular)).lineSpacing(size * 0.16).foregroundStyle(paper.opacity(0.72))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A screen of the app, a little bigger than on the Mac.
struct Screen: View {
    var image: NSImage
    var width: CGFloat
    var body: some View {
        let height = width * image.size.height / image.size.width
        Image(nsImage: image).resizable().interpolation(.high).frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: width * 0.031, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: width * 0.031, style: .continuous).strokeBorder(paper.opacity(0.2), lineWidth: 1.5))
    }
}

/// The thick rule, with one heartbeat in it.
struct Beat: View {
    var width: CGFloat
    var height: CGFloat
    var body: some View {
        let at = { (x: CGFloat, y: CGFloat) in CGPoint(x: width * (0.3 + x * 0.6), y: height * (0.68 - y * 0.62)) }
        let line = Path { p in
            p.move(to: CGPoint(x: 0, y: height * 0.68))
            p.addLine(to: at(0.04, 0))
            p.addCurve(to: at(0.09, 0.1), control1: at(0.065, 0), control2: at(0.07, 0.1))
            p.addCurve(to: at(0.14, 0), control1: at(0.11, 0.1), control2: at(0.115, 0))
            for (x, y) in [(0.17, 0), (0.195, -0.14), (0.235, 1), (0.275, -0.42), (0.3, 0), (0.33, 0)] as [(CGFloat, CGFloat)] { p.addLine(to: at(x, y)) }
            p.addCurve(to: at(0.41, 0.2), control1: at(0.37, 0), control2: at(0.38, 0.2))
            p.addCurve(to: at(0.49, 0), control1: at(0.44, 0.2), control2: at(0.45, 0))
            p.addLine(to: CGPoint(x: width, y: height * 0.68))
        }
        line.stroke(LinearGradient(stops: [.init(color: paper, location: 0.3), .init(color: pulse, location: 0.38), .init(color: pulse, location: 0.5), .init(color: paper, location: 0.6)],
                                   startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: 7, lineCap: .butt, lineJoin: .round))
            .frame(width: width, height: height)
    }
}

/// A light Mac screen with the panel hanging from its place in the menu bar.
struct Desk: View {
    var scale: CGFloat
    var body: some View {
        VStack(alignment: .trailing, spacing: 6 * scale) {
            HStack(spacing: 13 * scale) {
                Spacer()
                HStack(spacing: 7 * scale) {
                    ForEach([("CPU", "34%"), ("GPU", "27%"), ("RAM", "68%"), ("TEMP", "32°")], id: \.0) { name, value in
                        VStack(spacing: 0) {
                            Text(name).font(.system(size: 7.5 * scale, weight: .semibold)).kerning(0.5 * scale).opacity(0.62)
                            Text(value).font(.system(size: 11.5 * scale, weight: .semibold)).monospacedDigit()
                        }
                    }
                }
                .padding(.horizontal, 6 * scale).frame(height: 24 * scale)
                .background(RoundedRectangle(cornerRadius: 5 * scale, style: .continuous).fill(ink.opacity(0.16)))
                ForEach(["speaker.wave.2.fill", "wifi", "battery.75percent"], id: \.self) { Image(systemName: $0).font(.system(size: 13 * scale)) }
                Text("Thu 9:41 AM").font(.system(size: 13 * scale))
            }
            .foregroundStyle(ink).padding(.horizontal, 14 * scale).frame(height: 32 * scale).background(.white.opacity(0.34))
            Screen(image: shot("panel-main"), width: 392 * scale).shadow(color: ink.opacity(0.5), radius: 26 * scale, y: 20 * scale)
                .padding(.trailing, 68 * scale)        // centred under its item, as on the Mac
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(LinearGradient(colors: [Color(white: 0.91), Color(red: 0.77, green: 0.77, blue: 0.74)], startPoint: .top, endPoint: .bottom))
    }
}

struct Hero: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            ink
            VStack(alignment: .leading, spacing: 0) {
                Headline(text: "Your Mac's\nvital signs.", size: 178)
                Beat(width: 850, height: 170).padding(.top, 40)
                Words(text: "CPU, GPU, memory, heat and every AI chat\nyou run, in your menu bar. When your Mac\ngets slow, Vitals tells you why.", size: 40).padding(.top, 40)
            }
            .padding(.leading, 90).padding(.top, 250)
            Desk(scale: 1.56).frame(width: 860, height: 1140, alignment: .top)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 20, style: .continuous))
                .offset(x: 1060, y: 60)
        }
        .frame(width: 1920, height: 1200, alignment: .topLeading)
    }
}

struct Slow: View {
    var body: some View {
        HStack(spacing: 90) {
            VStack(alignment: .leading, spacing: 34) {
                Headline(text: "When your\nMac gets slow,\nit says why.", size: 116)
                Words(text: "It names the chat, the app, full memory or heat,\nand one button helps. It does nothing\nbefore you press.")
            }
            Spacer(minLength: 0)
            Screen(image: shot("card-chat"), width: 800)
        }
        .padding(.horizontal, 90)
        .frame(width: 1920, height: 800)
        .background(Color(red: 0.165, green: 0.165, blue: 0.157))
    }
}

struct Tour: View {
    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            ForEach([("Finds what\nyou don't use.", shot("panel-boost")), ("Shows what\nheat costs.", shot("history-temp", hot: true)), ("Stops charging\nat 80%.", shot("history-battery"))], id: \.0) { title, image in
                VStack(alignment: .leading, spacing: 34) {
                    Headline(text: title, size: 66)
                    Screen(image: image, width: 540)
                }
            }
        }
        .padding(.top, 70).padding(.bottom, 90)
        .frame(width: 1920)
        .background(ink)
    }
}

struct Social: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            ink
            VStack(alignment: .leading, spacing: 0) {
                Headline(text: "Your Mac's\nvital signs.", size: 122)
                Beat(width: 580, height: 110).padding(.top, 14)
                Words(text: "In your menu bar. Free and open source.", size: 28).padding(.top, 22)
            }
            .padding(.leading, 64).padding(.top, 118)
            Desk(scale: 1.06).frame(width: 540, height: 640, alignment: .top)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 14, style: .continuous))
                .offset(x: 740, y: 44)
        }
        .frame(width: 1280, height: 640, alignment: .topLeading)
        .clipped()
    }
}

@MainActor func save(_ view: some View, _ name: String, corner: CGFloat = 0) {
    let renderer = ImageRenderer(content: view.clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)).environment(\.colorScheme, .dark))
    renderer.scale = 1
    guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fatalError(name) }
    try! png.write(to: out.appendingPathComponent(name))
    print("docs/art/\(name)  \(image.width) x \(image.height)  \(png.count / 1000) KB")
}

MainActor.assumeIsolated {
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    save(Hero(), "hero.png", corner: 28)
    save(Slow(), "slow.png", corner: 28)
    save(Tour(), "tour.png", corner: 28)
    save(Social(), "social-preview.png")
}
