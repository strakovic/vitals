import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings: keep awake, what the menu bar shows, and a few general options.
struct SettingsScreen: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: PanelState
    /// Everything the menu bar can show, the ones that are on first. Stays the way it was when the page opened, so a switch
    /// never jumps away from the pointer.
    @State private var order = Prefs.shared.bar + Metric.allCases.filter { !Prefs.shared.bar.contains($0) }

    var body: some View {
        VStack(spacing: 0) {
            TitleLine(title: "Settings") { state.back() }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    AwakeSettings(prefs: prefs)
                    Rule(height: 2).frame(width: Theme.width)
                    SectionHead(title: "Menu bar")
                    ForEach(order.filter { $0 != .battery || monitor.system.power.hasBattery }) { MenuBarLine(metric: $0, order: $order, monitor: monitor, prefs: prefs) }
                    Rule(height: 2).frame(width: Theme.width)
                    SectionHead(title: "General")
                    LoginLine()
                    toggle("Warning colors in the menu bar", $prefs.colorAlerts)
                    toggle("Show help when the Mac is slow", $prefs.lagHelp)
                    toggle("Open with ⌃⌥⌘V from any app", $prefs.shortcut)
                    Line(title: "Update every") { Words(options: [(1.0, "1 s"), (2.0, "2 s"), (5.0, "5 s")], selection: $prefs.interval) }
                    ExportLine(monitor: monitor)
                    Line(title: "Activity Monitor") {
                        word("Open") { PanelController.leave(for: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) }
                    }
                    Line(title: "Vitals \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") {
                        word("Quit") { NSApp.terminate(nil) }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
            }
            .fadesOut()
        }
    }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View { Line(title: title) { Switch(label: title, isOn: value) } }

    private func word(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Theme.smallStrong).frame(height: 20) }.buttonStyle(Acts())
    }
}

/// One value of the menu bar. The arrows that move it only show under the pointer.
private struct MenuBarLine: View {
    let metric: Metric
    @Binding var order: [Metric]
    @ObservedObject var monitor: Monitor
    @ObservedObject var prefs: Prefs
    @State private var hovering = false

    var body: some View {
        let index = prefs.bar.firstIndex(of: metric)
        Line(title: metric.title) {
            HStack(spacing: 10) {
                if hovering, let index, prefs.bar.count > 1 {
                    arrow("chevron.up", "Move \(metric.title) to the left", index > 0) { move(to: index - 1) }
                    arrow("chevron.down", "Move \(metric.title) to the right", index < prefs.bar.count - 1) { move(to: index + 1) }
                }
                Text(monitor.barValue(metric)).font(Theme.small).foregroundStyle(Theme.dim)
                Switch(label: metric.title, isOn: Binding(get: { index != nil }, set: { on in
                    let bar = prefs.bar
                    prefs.bar = order.filter { $0 == metric ? on : bar.contains($0) }
                }))
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    /// Changes places with the value that is there in the menu bar.
    private func move(to place: Int) {
        let bar = prefs.bar
        guard bar.indices.contains(place), let a = order.firstIndex(of: metric), let b = order.firstIndex(of: bar[place]) else { return }
        order.swapAt(a, b)
        prefs.bar = order.filter(bar.contains)
    }

    private func arrow(_ symbol: String, _ label: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 9, weight: .bold)).frame(width: 14, height: 20) }
            .buttonStyle(Acts())
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.3)
            .accessibilityLabel(label)
            .help(label)
    }
}

/// "Open at login", with the state macOS actually has.
private struct LoginLine: View {
    @State private var on = false

    var body: some View {
        Line(title: "Open at login") {
            Switch(label: "Open at login", isOn: Binding(get: { on }, set: { value in
                on = value
                ask { LoginItem.set(value) }
            }))
        }
        .onAppear { ask {} }
    }

    /// launchctl is a separate program: ask it in the background, never while drawing.
    private func ask(first change: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            change()
            let now = LoginItem.isOn
            DispatchQueue.main.async { on = now }
        }
    }
}

/// Saves everything Vitals has recorded as a CSV file.
private struct ExportLine: View {
    var monitor: Monitor
    @State private var result: String?

    var body: some View {
        Line(title: "Everything Vitals recorded", caption: result) {
            Button(action: export) { Text("Export").font(Theme.smallStrong).frame(height: 20) }.buttonStyle(Acts())
                .help("As a CSV file, for Numbers or Excel")
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Vitals history \(Date().formatted(.iso8601.year().month().day())).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        guard PanelController.run(panel) == .OK, let url = panel.url else { return }
        do {
            try monitor.store.exportCSV().write(to: url, atomically: true, encoding: .utf8)
            result = "saved"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            result = "could not be saved"
        }
    }
}
