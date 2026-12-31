import AppKit
import SwiftUI

struct PanelView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: PanelState

    var body: some View {
        Group {
            switch state.screen {
            case .main: MainScreen(monitor: monitor, prefs: prefs, state: state)
            case .history(let metric): HistoryScreen(metric: metric, monitor: monitor, prefs: prefs, state: state)
            case .boost: BoostScreen(monitor: monitor, prefs: prefs, state: state)
            case .settings: SettingsScreen(monitor: monitor, prefs: prefs, state: state)
            }
        }
        .id(state.visit)
        .frame(width: PanelController.size.width)
        // On a small screen the window is lower. Then the lists get shorter and the top stays, with the way back.
        .frame(minHeight: 0, idealHeight: PanelController.size.height, maxHeight: PanelController.size.height, alignment: .top)
        .foregroundStyle(Theme.paper)
        .background(Theme.ink)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}

/// The first page: three numbers, one chart, everything that runs, and keep awake at the bottom. Every part has a fixed
/// height, so nothing moves when numbers change or the white label comes up.
private struct MainScreen: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: PanelState
    @ObservedObject private var help = Help.shared
    @ObservedObject private var keeper = PauseKeeper.shared
    /// The pointer is on the chart: this many readings back.
    @State private var back: Int?
    /// The big row under the pointer; its line stays bright.
    @State private var focus: Metric?

    var body: some View {
        VStack(spacing: 0) {
            TitleLine(title: "Vitals", rule: help.message == nil) {
                HStack(spacing: 16) {
                    Button { state.screen = .settings } label: { Text("Settings").font(Theme.small).frame(height: 26) }
                        .buttonStyle(Opens(rest: Theme.dim))
                        .keyboardShortcut(",")
                    Button { state.screen = .boost } label: { Text("Boost").font(Theme.smallStrong).frame(width: 58, height: 26) }
                        .buttonStyle(Acts(look: .outline))
                        .keyboardShortcut("b")
                        .help("Close what you don't need")
                }
            }
            if let message = help.message {
                HelpLabel(message: message)
                shortNumbers
            } else {
                numbers
                let recent = monitor.recent
                LineChart(times: recent.map(\.t), series: [
                    line(.gpu, recent, color: Theme.faint), line(.ram, recent, color: Theme.paper), line(.cpu, recent, color: Theme.pulse),
                ], span: monitor.recentSpan, gap: 3 * prefs.interval + 4, back: $back)
                    .frame(width: Theme.width, height: 40)
                    .padding(.top, 12)
                timeLine
            }
            Rule(height: 2).padding(.horizontal, Theme.margin)
            AppList(monitor: monitor, state: state)
            Rule(height: 2).padding(.horizontal, Theme.margin)
            quietValues
            AwakeRow(prefs: prefs)
        }
    }

    // MARK: Numbers and chart

    private func line(_ metric: Metric, _ recent: [HistoryPoint], color: Color) -> LineChart.Series {
        LineChart.Series(values: recent.map { ($0.v[metric.rawValue] ?? 0) / 100 }, color: color, faded: focus != nil && focus != metric)
    }

    /// The moment under the pointer, and how long ago it was.
    private var moment: (point: HistoryPoint, ago: Double)? {
        guard let back, case let recent = monitor.recent, recent.count > back else { return nil }
        let point = recent[recent.count - 1 - back]
        return (point, recent[recent.count - 1].t - point.t)
    }

    /// The value now, or at that moment.
    private func share(_ metric: Metric) -> Double { (moment?.point.v[metric.rawValue]).map { $0 / 100 } ?? monitor.level(metric) }

    private var numbers: some View {
        let s = monitor.system
        let loss = back == nil ? s.heat.loss : nil
        return VStack(spacing: 0) {
            big(.cpu, "CPU", note: loss.map { "about \(Fmt.rough($0)) slower from heat" }, color: Theme.pulse)
            big(.gpu, "GPU", color: Theme.faint)
            big(.ram, "Memory", caption: back == nil ? Fmt.memory(s.memory) : nil)
        }
    }

    private func big(_ metric: Metric, _ name: String, caption: String? = nil, note: String? = nil, color: Color = Theme.paper) -> some View {
        Button { state.screen = .history(metric) } label: {
            BigRow(name: name, caption: caption, note: note, value: Fmt.percent(share(metric)), share: share(metric), color: color)
        }
        .buttonStyle(Opens())
        .onHover { focus = $0 ? metric : focus == metric ? nil : focus }
        .accessibilityHint("Opens the history")
    }

    /// While the white label covers the chart: the same three numbers in one line.
    private var shortNumbers: some View {
        HStack(spacing: 20) {
            ForEach([Metric.cpu, .gpu, .ram]) { metric in
                Button { state.screen = .history(metric) } label: {
                    HStack {
                        Text(metric.title).font(Theme.small).foregroundStyle(Theme.dim)
                        Spacer(minLength: 4)
                        Text(Fmt.percent(monitor.level(metric))).font(Theme.strong)
                    }
                    .frame(width: 104, height: 36)
                }
                .buttonStyle(Opens())
            }
        }
        .frame(height: 36)
    }

    /// What the chart covers, or how long ago the moment under the pointer was. On the right, paused work, so it is never forgotten.
    private var timeLine: some View {
        HStack(spacing: 8) {
            if let moment { Text(Ago.text(moment.ago)).font(Theme.head) }
            else { Text(Ago.span(monitor.recentSpan)).foregroundStyle(Theme.dim) }
            Spacer(minLength: 8)
            if let first = keeper.pauses.first {
                Text(verbatim: keeper.pauses.count == 1 ? "1 chat is paused" : "\(keeper.pauses.count) chats are paused").foregroundStyle(Theme.dim)
                Button { keeper.resumeAll(); monitor.tick(forceScan: true) } label: { Text("Continue").font(Theme.head).frame(height: 16) }
                    .buttonStyle(Acts())
                    .keyboardShortcut("z")
                    .help("Goes on by itself in \(first.left)")
            } else {
                Text("now").foregroundStyle(Theme.dim)
            }
        }
        .font(Theme.note)
        .frame(width: Theme.width, height: 16)
        .padding(.bottom, 10)
    }

    // MARK: Quiet values

    /// Four things that are usually fine. A word is added only when there is something to say.
    private var quietValues: some View {
        let s = monitor.system, p = s.power
        let hot = s.heat.loss != nil || s.heat.level >= 2
        let battery = "\(Int(p.batteryPercent))%"
        return VStack(spacing: 0) {
            HStack(spacing: 24) {
                quiet(.temp, "Temperature", s.temperature > 0 ? "\(Int(s.temperature.rounded()))°" + (hot ? ", hot" : "") : nil, strong: hot)
                quiet(.power, "Power", p.systemWatts > 0 ? Fmt.power(p.systemWatts) : nil)
            }
            HStack(spacing: 24) {
                quiet(.net, "Network", Fmt.speed(s.netIn + s.netOut))
                if !p.hasBattery {
                    quiet(.disk, "Disk", Fmt.speed(s.diskRead + s.diskWrite))       // an iMac or a Mac mini
                } else if !p.pluggedIn, p.batteryPercent <= 15 {
                    quiet(.battery, "Battery", battery + ", low", strong: true)
                } else {
                    quiet(.battery, "Battery", battery + (p.charging ? ", charging" : ""))
                }
            }
        }
    }

    private func quiet(_ metric: Metric, _ name: String, _ value: String?, strong: Bool = false) -> some View {
        Button { state.screen = .history(metric) } label: {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(name).font(Theme.small).foregroundStyle(Theme.dim)
                    Spacer(minLength: 0)
                    Text(value ?? "no reading").font(strong ? Theme.smallStrong : Theme.small).foregroundStyle(value == nil ? Theme.faint : Theme.paper)
                }
                .lineLimit(1)
                .frame(height: 25)
                Rule(color: Theme.line)
            }
            .frame(width: 164, height: 26)
        }
        .buttonStyle(Opens(inset: 6))
    }
}

/// "now", "40 s ago", "2 min 10 s ago" for a reading some time back.
enum Ago {
    static func text(_ ago: Double) -> String {
        let seconds = Int(ago.rounded())
        if seconds < 2 { return "Now" }
        if seconds < 60 { return "\(seconds) s ago" }
        return seconds % 60 == 0 ? "\(seconds / 60) min ago" : "\(seconds / 60) min \(seconds % 60) s ago"
    }

    static func span(_ seconds: Double) -> String { seconds < 120 ? "Last \(Int(seconds)) seconds" : "Last \(Int(seconds / 60)) minutes" }
}

// MARK: - Everything that runs

/// All apps, the busiest first. A coding agent is split up into its chats, right under its row.
private struct AppList: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var state: PanelState
    @ObservedObject private var keeper = PauseKeeper.shared
    @State private var apps = StableOrder<AppUsage>()
    @State private var chats = StableOrder<ClaudeSession>()
    /// Chats with a row of their own; the others share one line.
    @State private var lively = Set<pid_t>()
    /// The pointer is on the list. Nothing changes places, comes or goes, so a click can't land on another row.
    @State private var holding = false
    /// Agents whose resting chats are shown too. (Demo pictures can open one.)
    @State private var unfolded: Set<String> = Set([ProcessInfo.processInfo.environment["VITALS_EXPAND"]].compactMap { $0 })

    /// With memory full, memory is what the list is about.
    private var byMemory: Bool { LagWatch.shared.lag?.cause == .memory }

    var body: some View {
        VStack(spacing: 0) {
            SectionHead(title: "Apps") {
                HStack(spacing: 0) {
                    Text("Memory").font(byMemory ? Theme.head : Theme.note).foregroundStyle(byMemory ? Theme.paper : Theme.dim).frame(width: Column.memory, alignment: .trailing)
                    Text("GPU").frame(width: Column.gpu, alignment: .trailing)
                    Text("CPU").font(byMemory ? Theme.note : Theme.head).foregroundStyle(byMemory ? Theme.dim : Theme.paper).frame(width: Column.cpu, alignment: .trailing)
                }
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    if monitor.apps.isEmpty { Text("Measuring").font(Theme.small).foregroundStyle(Theme.faint).frame(width: Theme.width, height: 28, alignment: .leading) }
                    let all = apps.rows(rankedApps, now: monitor.apps, frozen: holding)
                    let shown = all.indices.filter { $0 < Self.most || all[$0].item.isAgent }.map { all[$0] }
                    ForEach(shown) { row in
                        let app = row.item
                        AppRow(app: app, isGone: row.isGone, share: byMemory ? Double(app.memory) / ram : app.cpu / 100, chatsInside: monitor.chats(in: app), refresh: refresh)
                        if app.isAgent { rows(of: app) }
                    }
                    if all.count > shown.count {
                        Text(verbatim: "\(all.count - shown.count) more, small and quiet").font(Theme.small).foregroundStyle(Theme.faint).frame(width: Theme.width, height: 28, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(minHeight: 100, idealHeight: 286, maxHeight: 286)
            .fadesOut()
            .onHover { isOver in
                if isOver, !holding { apps.hold(monitor.apps); chats.hold(monitor.sessions) }
                holding = isOver
            }
        }
        .onAppear { rank(force: true) }
        .onChange(of: monitor.scans) { rank() }
    }

    private var ram: Double { Double(max(1, monitor.system.memory.total)) }
    /// More rows than this only make the page heavy. Agents are always there, because of their chats.
    private static let most = 40

    @ViewBuilder private func rows(of app: AppUsage) -> some View {
        let all = chats.rows(rankedChats, now: monitor.sessions, frozen: holding).filter { $0.item.tool == app.tool }
        let active = all.filter { lively.contains($0.id) }, resting = all.count - active.count
        let open = unfolded.contains(app.id) || resting == 1
        ForEach(open ? all : active) { row in
            let chat = row.item
            ChatRow(chat: chat, isGone: row.isGone, share: byMemory ? Double(chat.memory) / ram : chat.cpu / 100, byMemory: byMemory, pause: keeper.pause(of: chat), refresh: refresh)
        }
        if resting > 1 {
            Button { if open { unfolded.remove(app.id) } else { unfolded.insert(app.id) } } label: {
                Text(verbatim: open ? "Show fewer" : active.isEmpty ? "\(resting) quiet chats" : "\(resting) more chats")
                    .font(Theme.small)
                    .frame(width: Theme.width - 16, height: 24, alignment: .leading)
            }
            .buttonStyle(Opens(rest: Theme.faint))
            .padding(.leading, 16)
        }
    }

    private func isActive(_ chat: ClaudeSession) -> Bool {
        chat.isBusy || chat.cpu >= 0.5 || chat.gpu >= 0.5 || keeper.pause(of: chat) != nil || (byMemory && chat.memory >= 500 << 20)
    }

    // MARK: Order

    /// By the number you see. Between equal ones the bigger load wins, so the order makes sense and stays put.
    private var rankedApps: [AppUsage] {
        let ram = ram, byMemory = byMemory
        func weight(_ app: AppUsage) -> Double { app.cpu + app.gpu * 0.6 + Double(app.memory) / ram * 40 }
        var list = monitor.apps.sorted {
            if byMemory { return $0.memory > $1.memory }
            let a = $0.cpu.rounded(), b = $1.cpu.rounded()
            return a == b ? weight($0) > weight($1) : a > b
        }
        // Chats that are working are what you came to see: never further down than third.
        let working = Set(monitor.sessions.filter(isActive).map(\.tool))
        if let i = list.firstIndex(where: { $0.tool.map(working.contains) ?? false }), i > 2 { list.insert(list.remove(at: i), at: 2) }
        return list
    }

    private var rankedChats: [ClaudeSession] {
        monitor.sessions.sorted {
            if byMemory { return $0.memory > $1.memory }
            let a = $0.cpu.rounded(), b = $1.cpu.rounded()
            if a != b { return a > b }
            return ($0.isBusy ? 1 : 0, $0.memory) > ($1.isBusy ? 1 : 0, $1.memory)
        }
    }

    private func rank(force: Bool = false) {
        guard !monitor.apps.isEmpty else { return }          // nothing measured yet
        let force = force || monitor.isSettling(underPointer: holding)
        apps.update(rankedApps, frozen: holding, every: 3, force: force)
        chats.update(rankedChats, frozen: holding, every: 3, force: force)
        if force || !holding { lively = Set(monitor.sessions.filter(isActive).map(\.pid)) }
    }

    private func refresh() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { monitor.tick(forceScan: true) } }
}

private enum Column {
    static let memory: CGFloat = 60, gpu: CGFloat = 52, cpu: CGFloat = 56
}

/// How a row's "Quit" or "End" is going.
enum StopState {
    case none, stopping, stuck
    /// Seconds an app gets to save its work before you can force it. A slow Mac needs them.
    static let patience: TimeInterval = 10
}

/// Under the pointer a row gets a soft band and its words: Quit, Pause, End.
private struct RowBand: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        content.background(Rectangle().fill(on ? Theme.band : .clear).padding(.horizontal, -8))
    }
}

private struct AppRow: View {
    var app: AppUsage
    /// It has ended, but the pointer is on the list, so its row keeps the place.
    var isGone = false
    var share: Double
    var chatsInside = 0
    var refresh: () -> Void
    @State private var hovering = false
    @State private var stop: StopState = ProcessInfo.processInfo.environment["VITALS_STUCK"] != nil ? .stuck : .none     // demo pictures

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(app.name).font(Theme.strong).help(app.name)
                Spacer(minLength: 6)
                if isGone {
                    Text("Closed").font(Theme.small)
                } else {
                    Text(Fmt.bytes(app.memory)).font(Theme.small).foregroundStyle(Theme.dim).frame(width: Column.memory, alignment: .trailing)
                    Group {
                        if stop == .stopping { Text("Closing").font(Theme.small).foregroundStyle(Theme.faint) }
                        else if stop == .stuck { ForceButton(action: press).help("Unsaved work in \(app.name) is lost") }
                        else if hovering, Killer.canQuit(app) { StopWord(title: quit, action: press).help(warning) }
                        else { Text(verbatim: app.gpu >= 0.5 ? "\(Int(app.gpu.rounded()))%" : "").font(Theme.small).foregroundStyle(Theme.dim) }
                    }
                    .frame(width: Column.gpu, alignment: .trailing)
                    Text(verbatim: "\(Int(app.cpu.rounded()))%").font(Theme.strong).foregroundStyle(app.cpu >= 0.5 ? Theme.paper : Theme.faint)
                        .frame(width: Column.cpu, alignment: .trailing)
                }
            }
            .lineLimit(1)
            .frame(height: 26)
            BarRule(share: isGone ? 0 : share)
        }
        .frame(width: Theme.width, height: 28)
        .opacity(stop == .stopping || isGone ? 0.48 : 1)
        .modifier(RowBand(on: hovering && !isGone))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isGone ? "\(app.name), closed" : "\(app.name), CPU \(Int(app.cpu.rounded()))%, memory \(Fmt.bytes(app.memory))")
        .accessibilityActions { if !isGone, Killer.canQuit(app) { Button(quit, action: press) } }
    }

    /// The Claude app or Terminal takes its chats with it. "Quit all" is there to make you look twice.
    private var quit: String { app.isAgent ? "End all" : chatsInside > 0 ? "Quit all" : "Quit" }
    private var warning: String {
        if app.isAgent { return "Ends all its chats and everything they started" }
        return "Quit \(app.name)" + (chatsInside == 0 ? "" : chatsInside == 1 ? ". This also ends the chat in it" : ". This also ends the \(chatsInside) chats in it")
    }

    private func press() {
        guard stop != .stopping else { return }
        if stop == .stuck { Killer.force(app) } else { Killer.quit(app) }
        stop = .stopping
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + StopState.patience) {
            if stop == .stopping { stop = Killer.isOpen(app) ? .stuck : .none }
        }
    }
}

/// One chat: its name and its share of the processor, and of the graphics chip if it uses it. Nothing else until you
/// point at it. With memory full it says how much of that it has.
private struct ChatRow: View {
    var chat: ClaudeSession
    /// It has ended, but the pointer is on the list, so its row keeps the place.
    var isGone = false
    var share: Double
    var byMemory: Bool
    var pause: PauseKeeper.Pause?
    var refresh: () -> Void
    @State private var hovering = false
    @State private var stop: StopState = .none

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(chat.name).font(Theme.small).help(chat.name)
                Spacer(minLength: 8)
                if isGone {
                    Text("Ended").font(Theme.small)
                } else if stop == .stopping {
                    Text("Ending").font(Theme.small).foregroundStyle(Theme.faint)
                } else if stop == .stuck {
                    ForceButton(action: end)
                } else if pause != nil {
                    StopWord(title: "Continue", action: resume)
                        .help("Goes on by itself in \(pause?.left ?? "")")
                } else if hovering {
                    if PauseKeeper.canPause(chat) {
                        StopWord(title: "Pause", action: hold)
                            .help("Stops what it is running for up to \(Int(PauseKeeper.limit / 60)) minutes. You can still type")
                            .frame(width: Column.gpu, alignment: .trailing)
                    }
                    StopWord(title: "End", action: end).help("Ends this chat and everything it started")
                        .frame(width: Column.gpu, alignment: .trailing)
                } else {
                    if byMemory { Text(Fmt.bytes(chat.memory)).font(Theme.small).foregroundStyle(Theme.dim).frame(width: Column.memory, alignment: .trailing) }
                    Text(verbatim: chat.gpu >= 0.5 ? "\(Int(chat.gpu.rounded()))%" : "").font(Theme.small).foregroundStyle(Theme.dim).frame(width: Column.gpu, alignment: .trailing)
                }
                if !isGone {
                    Text(verbatim: pause != nil ? "paused" : "\(Int(chat.cpu.rounded()))%").font(Theme.small)
                        .foregroundStyle(pause != nil ? Theme.dim : chat.cpu >= 0.5 ? Theme.paper : Theme.faint)
                        .frame(width: Column.cpu, alignment: .trailing)
                }
            }
            .lineLimit(1)
            .frame(height: 22)
            BarRule(share: isGone ? 0 : share * Theme.width / (Theme.width - 16), width: Theme.width - 16, color: Theme.dim)      // same scale as the apps
        }
        .frame(width: Theme.width - 16, height: 24)
        .opacity(stop == .stopping || isGone ? 0.48 : 1)
        .modifier(RowBand(on: hovering && !isGone))
        .padding(.leading, 16)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(chat.name), " + (isGone ? "ended" : pause != nil ? "paused" : "CPU \(Int(chat.cpu.rounded()))%"))
        .accessibilityActions { if !isGone { actions } }
    }

    @ViewBuilder private var actions: some View {
        if pause != nil { Button("Continue", action: resume) } else if PauseKeeper.canPause(chat) { Button("Pause", action: hold) }
        Button("End", action: end)
    }

    private func hold() { PauseKeeper.shared.pause(chat); refresh() }
    private func resume() { PauseKeeper.shared.resume(chat.pid); refresh() }

    private func end() {
        guard stop != .stopping else { return }
        if stop == .stuck { Killer.forceStop(chat) } else { Killer.stop(chat) }
        stop = .stopping
        refresh()
        let own = Killer.own(chat)
        DispatchQueue.main.asyncAfter(deadline: .now() + StopState.patience) {
            if stop == .stopping { stop = Killer.isAlive(own) ? .stuck : .none }
        }
    }
}

private struct StopWord: View {
    var title: String
    var action: () -> Void
    var body: some View {
        Button(action: action) { Text(title).font(Theme.smallStrong).fixedSize().frame(height: 18) }.buttonStyle(Acts())
    }
}

/// Shown when something is still there after ten seconds.
private struct ForceButton: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) { Text("Force").font(Theme.smallStrong).fixedSize().frame(width: 45, height: 18) }.buttonStyle(Acts(look: .solid))
    }
}
