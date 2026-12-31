import AppKit
import SwiftUI

/// Boost: one click to close what you don't need while you work, so your chats and builds get the memory. Apps you have not
/// used for a while have a tick already. What you tick yourself, or untick, Vitals remembers.
struct BoostScreen: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var prefs: Prefs
    @ObservedObject var state: PanelState
    @ObservedObject private var tidy = Tidy.shared

    /// The rows keep their places while the pointer is on them, so a click can't tick another app.
    @State private var order = StableOrder<Candidate>()
    @State private var holding = false
    @State private var phase: Phase = .ready
    private enum Phase: Equatable { case ready, closing, done(freed: Int64) }
    /// What you clicked since the page opened. Nothing Vitals finds out later changes that.
    @State private var chosen: [String: Bool] = [:]
    /// The text above the rows and the apps below them. Like the rows, they change only while the pointer is somewhere else.
    @State private var grown: String?
    @State private var closed: [Tidy.Closed] = []

    private struct Candidate: Identifiable {
        var id: String          // where the app is, or the key of a group
        var name: String
        var app: AppUsage?
        var memory: UInt64
        init(id: String, name: String, app: AppUsage? = nil, memory: UInt64? = nil) { (self.id, self.name, self.app, self.memory) = (id, name, app, memory ?? app?.memory ?? 0) }
    }
    private static let helpersKey = "idle-helpers"

    /// Apps that are open but not the one you're using, and running simulators. The biggest first.
    private var candidates: [Candidate] {
        let usage = Dictionary(monitor.apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let front = NSWorkspace.shared.menuBarOwningApplication?.bundleURL?.path
        var seen = Set<String>()
        var list = monitor.isDemo ? monitor.apps.filter(Killer.canSuggest).map { Candidate(id: $0.id, name: $0.name, app: $0) } : []
        for running in monitor.isDemo ? [] : Tidy.open() {
            guard let path = running.bundleURL?.path, path != front, seen.insert(path).inserted, monitor.chats(inApp: path) == 0 else { continue }
            let app = usage[path]
            if let app, !Killer.canQuit(app) { continue }
            list.append(Candidate(id: path, name: running.localizedName ?? (path as NSString).lastPathComponent, app: app))
        }
        if let simulators = usage[ProcessScanner.simulatorsKey], simulators.memory > 0 {
            list.append(Candidate(id: simulators.id, name: "iOS Simulators", app: simulators))
        }
        if !tidy.helpers.isEmpty { list.append(Candidate(id: Self.helpersKey, name: "Idle helpers", memory: tidy.helpers.reduce(0) { $0 + $1.memory })) }
        return list.sorted { $0.memory > $1.memory }
    }

    /// Why it is open, in a few words.
    private func reason(_ id: String) -> String? {
        guard id == Self.helpersKey else { return tidy.judgements[id]?.reason }
        // The apps are closed, only their widgets are still there.
        let names = Set(tidy.helpers.map(\.name)).sorted()
        return names.count <= 3 ? names.joined(separator: ", ") : names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
    }

    /// The biggest app, when it needs far more memory than it did since it was opened. Some apps never give anything back.
    private func findGrown() -> String? {
        guard !monitor.isDemo, let app = monitor.apps.filter({ $0.id.hasSuffix(".app") && !$0.isSystem }).max(by: { $0.memory < $1.memory }),
              app.memory >= monitor.system.memory.total / 5,
              let start = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == app.id })?.launchDate,
              let least = monitor.store.least(memoryOf: app.name, since: start.timeIntervalSince1970), least > 0, Double(app.memory) >= 3 * least else { return nil }
        return "\(app.name) grew from \(Fmt.bytes(UInt64(least))) to \(Fmt.bytes(app.memory)). "
            + (monitor.chats(in: app) > 0 ? "When its chats are done, quit it and open it again." : "Quit it and open it again to get most of that back.")
    }

    private func arrange(force: Bool = false) {
        let force = force || monitor.isSettling(underPointer: holding)
        order.update(candidates, frozen: holding, every: 3, force: force)
        if force || !holding { (grown, closed) = (findGrown(), tidy.closed) }
    }

    private func isTicked(_ id: String) -> Bool {
        if id == ProcessScanner.simulatorsKey { return prefs.boostSimulators }
        if let choice = chosen[id] { return choice }
        if id == Self.helpersKey { return true }
        // An app you ticked once keeps its tick, but not while it plays, is in a call or holds your work. One that was just
        // opened has no numbers yet, and nobody knows what it does.
        guard !prefs.keepApps.contains(id), monitor.apps.contains(where: { $0.id == id }), let judgement = tidy.judgements[id], judgement.answer != .needed else { return false }
        return prefs.boostApps.contains(id) || judgement.answer == .unused
    }

    private func toggle(_ id: String) {
        if id == ProcessScanner.simulatorsKey { return prefs.boostSimulators.toggle() }
        let on = !isTicked(id)
        chosen[id] = on
        if id == Self.helpersKey { return }
        if on { prefs.keepApps.remove(id); prefs.boostApps.insert(id) } else { prefs.boostApps.remove(id); prefs.keepApps.insert(id) }
    }

    var body: some View {
        let open = candidates
        let list = order.rows(open, now: open, frozen: holding), ticked = list.filter { !$0.isGone && isTicked($0.id) }.map(\.item)
        let bytes = ticked.reduce(UInt64(0)) { $0 + $1.memory }
        let s = monitor.system, ram = Double(max(1, s.memory.total))
        VStack(spacing: 0) {
            TitleLine(title: "Boost") { state.back() }
            VStack(spacing: 0) {
                bar("CPU", share: s.cpu, freeing: ticked.reduce(0) { $0 + ($1.app?.cpu ?? 0) } / 100, color: Theme.pulse)
                bar("GPU", share: s.gpu, freeing: ticked.reduce(0) { $0 + ($1.app?.gpu ?? 0) } / 100, color: Theme.faint)
                bar("Memory", caption: bytes > 0 ? "\(Fmt.bytes(bytes)) comes back" : Fmt.memory(s.memory), share: s.memory.share, freeing: Double(bytes) / ram)
            }
            .padding(.bottom, 12)
            Rule(height: 2).padding(.horizontal, Theme.margin)
            SectionHead(title: "Apps in the background") { Text("Memory") }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    if let grown {
                        Text(grown).font(Theme.small).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                            .frame(width: Theme.width, alignment: .leading).padding(.vertical, 6)
                    }
                    ForEach(list) { one in
                        Button { toggle(one.id) } label: { row(one.item, isGone: one.isGone, ram: ram) }.buttonStyle(Opens()).disabled(one.isGone)
                            .accessibilityAddTraits(!one.isGone && isTicked(one.id) ? .isSelected : [])
                    }
                    if list.isEmpty { Text("Nothing else is open").font(Theme.small).foregroundStyle(Theme.dim).frame(width: Theme.width, height: 28, alignment: .leading) }
                    if !closed.isEmpty {
                        SectionHead(title: "Closed by Vitals").padding(.top, 12)
                        ForEach(closed) { one in
                            Line(title: one.name, caption: "at " + one.at.formatted(date: .omitted, time: .shortened)) {
                                if tidy.closed.contains(one) {
                                    Button { tidy.openAgain(one) } label: { Text("Open").font(Theme.smallStrong).frame(height: 20) }.buttonStyle(Acts())
                                } else {
                                    Text("Opened").font(Theme.small).foregroundStyle(Theme.dim)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(minHeight: 100, idealHeight: 304, maxHeight: 304)
            .fadesOut()
            .onHover { isOver in
                if isOver, !holding { order.hold(candidates) }
                holding = isOver
            }
            Line(title: "Close apps you don't use") { Switch(label: "Close apps you don't use", isOn: $prefs.autoTidy) }
                .help("An app without a window, or one you ticked, after you worked an hour without it. It is a normal Quit, so it can save first. You find it here")
            Line(title: "Close simulators when AI is quiet") { Switch(label: "Close simulators when AI is quiet", isOn: $prefs.autoSimulators) }
                .help("Ten minutes after the last chat stopped working, and never while you use them yourself")
            Button { boost(ticked) } label: {
                Text(title(bytes)).font(Theme.strong).frame(width: Theme.width, height: 40)
            }
            .buttonStyle(Acts(look: phase == .ready && ticked.isEmpty ? .outline : .solid))
            .disabled(phase != .ready || ticked.isEmpty)
            .padding(.top, 12)
            Spacer(minLength: 0)
        }
        .onAppear { arrange(force: true); tidy.look(monitor, first: true) }
        .onChange(of: monitor.scans) { arrange(); tidy.look(monitor) }
    }

    private func title(_ bytes: UInt64) -> String {
        switch phase {
        case .ready: bytes > 0 ? "Free \(Fmt.bytes(bytes))" : "Tick what to close"
        case .closing: "Closing"
        case .done(let freed): freed > 50 << 20 ? "\(Fmt.bytes(UInt64(freed))) is free again" : "Done"
        }
    }

    /// A name, a number, and a thick bar. The dashed part is what Boost gives back.
    private func bar(_ name: String, caption: String? = nil, share: Double, freeing: Double, color: Color = Theme.paper) -> some View {
        let used = min(1, max(0, share)), free = min(used, max(0, freeing))
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).font(Theme.name)
                if let caption { Text(caption).font(Theme.small).foregroundStyle(Theme.dim) }
                Spacer(minLength: 8)
                Text(Fmt.percent(share)).font(Theme.number)
            }
            .lineLimit(1)
            .frame(height: 36)
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(Theme.line).frame(width: Theme.width, height: 1)
                HStack(spacing: 0) {
                    Rectangle().fill(color).frame(width: Theme.width * (used - free), height: 8)
                    Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: Theme.width * free, y: 4)) }
                        .stroke(color, style: StrokeStyle(lineWidth: 8, dash: [3, 2]))
                        .frame(width: Theme.width * free, height: 8)
                }
            }
            .frame(width: Theme.width, height: 8, alignment: .bottomLeading)
        }
        .frame(width: Theme.width, height: 44)
        .accessibilityElement(children: .combine)
    }

    private func row(_ item: Candidate, isGone: Bool, ram: Double) -> some View {
        let ticked = !isGone && isTicked(item.id)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: ticked ? "checkmark.square.fill" : "square").font(.system(size: 14))
                    .foregroundStyle(ticked ? Theme.paper : Theme.outline)
                    .frame(width: 14)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.name).font(Theme.strong)
                    if !isGone, let reason = reason(item.id) { Text(reason).font(Theme.small).foregroundStyle(Theme.dim) }
                }
                Spacer(minLength: 8)
                Text(isGone ? (isOpen(item.id) ? "In use" : "Closed") : item.memory > 0 ? Fmt.bytes(item.memory) : "").font(Theme.small)
            }
            .lineLimit(1)
            .frame(height: 26)
            BarRule(share: isGone ? 0 : Double(item.memory) / ram)
        }
        .frame(width: Theme.width, height: 28)
        .opacity(isGone ? 0.48 : 1)
    }

    /// An app also leaves the list when you go to it or a chat begins in it.
    private func isOpen(_ id: String) -> Bool { NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == id } }

    private func boost(_ ticked: [Candidate]) {
        let before = monitor.system.memory.used + monitor.system.memory.swap
        phase = .closing
        for item in ticked {
            if item.id == ProcessScanner.simulatorsKey { SimulatorJanitor.shared.shutdownAll() }
            else if item.id == Self.helpersKey { tidy.endHelpers(monitor) }
            else { NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == item.id }.forEach { $0.terminate() } }
        }
        // Give the apps time to save and quit, then see what came back.
        for delay in [2.0, 5.0, 8.0] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { monitor.tick(forceScan: true) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.6) {
            phase = .done(freed: Int64(before) - Int64(monitor.system.memory.used + monitor.system.memory.swap))
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if case .done = phase { phase = .ready } }
        }
    }
}
