import AppKit
import SwiftUI

/// What Vitals says when the Mac is slow, what it offers to do about it, and what came of that. The same words are on the
/// white label in the panel and in the small window that comes up by itself.
final class Help: ObservableObject {
    static let shared = Help()

    struct Choice {
        var title: String
        var look: Acts.Look = .solid
        var run: () -> Void
    }

    struct Message {
        var headline: String
        var text: String
        var main: Choice?
        var quiet: Choice?
    }

    @Published private(set) var message: Message?

    /// The pointer is on the label. Nothing changes under it by itself.
    var isHovered = false
    weak var monitor: Monitor?
    /// Shows the panel on one of its screens.
    var open: (PanelState.Screen) -> Void = { _ in }

    private enum Step {
        case idle
        case offering(Lag)
        case told(until: TimeInterval)      // you pressed the button; this says what happened
    }
    private var step = Step.idle
    private var shownAt: TimeInterval = 0
    /// After "Not now" the same kind of slow is not brought up again for ten minutes, and not before it was over once.
    private var muted: [Lag.Cause: (until: TimeInterval, calm: Bool)] = [:]
    /// These three read the same: "Your Mac is slow."
    private func kind(_ cause: Lag.Cause) -> Lag.Cause { cause == .graphics || cause == .unknown ? .processor : cause }
    /// You already did something about this one.
    private var helped = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Coming and going

    /// After every reading.
    func check(_ lag: Lag?) {
        for (one, mute) in muted where lag.map({ kind($0.cause) }) != one { muted[one] = (mute.until, true) }
        if lag == nil { helped = false }
        guard !isHovered || message == nil else { return }
        if case .told(let until) = step {
            guard now >= until else { return }
            step = .idle
        }
        guard let lag, muted[kind(lag.cause)].map({ $0.calm && now >= $0.until }) ?? true else {
            step = .idle
            if message != nil { message = nil }
            return
        }
        // The numbers move all the time. Only say it again when it reads differently.
        let next = words(lag)
        var isSame = false
        if case .offering(let last) = step { isSame = message?.main?.title == next.main?.title && last.cause == lag.cause && last.culprit == lag.culprit }
        if isSame, message?.text == next.text { return }
        step = .offering(lag)
        if !isSame { shownAt = now }                // the button does something else now
        message = next
    }

    /// Clicks made before the label was there were meant for something else. What counts is when you clicked, not when a
    /// busy Mac gets around to it.
    func press(_ choice: Choice?) {
        let click = NSApp.currentEvent.flatMap { $0.type == .leftMouseUp ? $0.timestamp : nil }
        guard let choice, (click ?? now) - shownAt > 0.4 else { return }
        choice.run()
    }

    /// The label is on screen from now on, also when what it says is older.
    func appeared() { shownAt = max(shownAt, now) }

    /// What came of it. The new button is in the place of the old one, so the second half of a double click must not press it.
    private func tell(_ headline: String, _ text: String, main: Choice? = nil, quiet: Choice? = nil, for seconds: TimeInterval = 10) {
        step = .told(until: now + seconds)
        helped = true
        shownAt = now + 0.4
        message = Message(headline: headline, text: text, main: main, quiet: quiet)
    }

    /// The panel closed or the label is gone: the pointer can't be on it any more.
    func leave() { isHovered = false }

    func dismiss() {
        var cause = LagWatch.shared.lag?.cause
        if case .offering(let lag) = step { cause = lag.cause }
        if let cause { muted[kind(cause)] = (now + 600, false) }
        step = .idle
        message = nil
    }

    // MARK: Words

    private func words(_ lag: Lag) -> Message {
        let memory = lag.cause == .memory
        let total = Int((Double(monitor?.system.memory.total ?? 0) / 1_073_741_824).rounded())
        let used = lag.amount / 1_073_741_824
        // macOS counts what it moved to the disk too, so it can be more than there is.
        let gb = used < Double(total) ? String(format: "%.1f of your %d GB", used, total) : String(format: "%.1f GB, more than your Mac has", used)
        let share = "\(Int(lag.amount.rounded()))% of the \(lag.cause == .graphics ? "GPU" : "CPU")"
        // The label covers the place where this is said otherwise.
        let heat = lag.heat < 0.05 || memory ? "" : lag.cause == .heat ? "Heat takes about \(Fmt.rough(lag.heat)) of its speed. " : "About \(Fmt.rough(lag.heat)) slower from heat. "

        let headline: String
        switch lag.cause {
        case .memory: headline = helped ? "Memory is still full." : "Memory is almost full."
        case .heat: headline = helped ? "Your Mac is still too hot." : "Your Mac is too hot."
        case .processor, .graphics, .unknown: headline = helped ? "Your Mac is still slow." : "Your Mac is slow."
        }

        // A commit that runs tests first can't wait (see PauseKeeper), and a chat that waits already can't wait more. If a pause
        // would not give back a good part of the load, you see the chats and can end one.
        let show = Choice(title: "Show the chats") { [weak self] in self?.dismiss(); self?.open(.main) }
        func canPause(_ pids: [pid_t]) -> Bool {
            let all = chats(pids), free = all.filter { PauseKeeper.shared.pause(of: $0) == nil }
            // The graphics chip is only known for a chat as a whole.
            return all.isEmpty || (lag.cause == .graphics ? free.contains(where: PauseKeeper.canPause) : free.reduce(0) { $0 + PauseKeeper.gain($1) } >= max(0.1, lag.amount / 3))
        }

        var text: String, main: Choice
        switch lag.culprit {
        case .chat(let pid, let name)?:
            let chat = "“\(QuickMenu.short(name, 22))”"          // longer ones push the end of the sentence out
            if memory {
                text = "The work of the chat \(chat) is using \(gb)."
                main = Choice(title: "Stop its work") { [weak self] in self?.stopWork([pid]) }
            } else {
                text = heat + "The chat \(chat) " + (lag.cause == .heat ? "works the hardest." : "is using \(share).")
                main = canPause([pid]) ? Choice(title: "Pause its work") { [weak self] in self?.pause([pid]) } : show
            }
        case .chats(let pids)?:
            if memory {
                text = "The work of \(pids.count) chats is using \(gb)."
                main = show
            } else {
                text = heat + "\(pids.count) chats " + (lag.cause == .heat ? "work the hardest." : "together are using \(share).")
                main = canPause(pids) ? Choice(title: "Pause their work") { [weak self] in self?.pause(pids) } : show
            }
        case .app(let id, let name)?:
            let app = QuickMenu.short(name, 22)
            text = heat + app + (memory ? " is using \(gb)." : lag.cause == .heat ? " works the hardest." : " is using \(share).")
            main = Choice(title: (id.hasSuffix(".app") ? "Quit " : "Stop ") + app) { [weak self] in self?.quit(id) }
        case .simulators?:
            text = heat + "The iOS Simulators are using \(memory ? gb : share)."
            main = Choice(title: "Shut them down") { [weak self] in self?.shutSimulators() }
        case .system?:
            text = heat + "macOS is busy with its own work. This should end soon."
            main = Choice(title: "Open Boost") { [weak self] in self?.dismiss(); self?.open(.boost) }
        case nil:
            text = heat + (lag.cause == .heat ? "Some air, or closing a heavy app, helps." : "No single app is the cause. Closing a few will help.")
            main = Choice(title: "Open Boost") { [weak self] in self?.dismiss(); self?.open(.boost) }
        }
        return Message(headline: headline, text: text, main: main, quiet: Choice(title: "Not now") { [weak self] in self?.dismiss() })
    }

    // MARK: Doing it

    private func chats(_ pids: [pid_t]) -> [ClaudeSession] { monitor?.sessions.filter { pids.contains($0.pid) } ?? [] }

    private func scanSoon() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.monitor?.tick(forceScan: true) } }

    private func pause(_ pids: [pid_t]) {
        let chats = chats(pids).filter { PauseKeeper.shared.pause(of: $0) == nil }, before = monitor?.system.cpu ?? 0
        chats.forEach { PauseKeeper.shared.pause($0) }
        let paused = chats.filter { PauseKeeper.shared.pause(of: $0) != nil }
        guard !paused.isEmpty else {                             // its work ended in the meantime, or can't wait any more
            (step, message) = (.idle, nil)
            return scanSoon()
        }
        let minutes = "in \(Int(PauseKeeper.limit / 60)) minutes."
        let text = paused.count == 1 ? "“\(QuickMenu.short(paused[0].name, 22))” waits. It goes on by itself \(minutes)" : "\(paused.count) chats wait. They go on by themselves \(minutes)"
        let go = Choice(title: "Continue", look: .outline) { [weak self] in
            paused.forEach { PauseKeeper.shared.resume($0.pid) }
            self?.dismiss()
        }
        tell("Paused.", text, main: go)
        scanSoon()
        report(text, main: go, headline: "Paused.") { [weak self] in self?.change("CPU", from: before, to: self?.monitor?.system.cpu) }
    }

    /// Ends what the chats are running. A pause would free no memory.
    private func stopWork(_ pids: [pid_t]) {
        let before = monitor?.system.memory.share ?? 0
        chats(pids).forEach(Killer.stopWork)
        let text = "The chat is still open and can run the work again."
        tell("Stopped.", text)
        scanSoon()
        report(text, headline: "Stopped.") { [weak self] in self?.change("Memory", from: before, to: self?.monitor?.system.memory.share) }
    }

    private func quit(_ id: String) {
        guard let app = monitor?.apps.first(where: { $0.id == id }) else { return dismiss() }
        let before = monitor?.system.memory.share ?? 0
        Killer.quit(app)
        tell("Closing.", "\(app.name) has a few seconds to save its work.", for: 20)
        wait(for: app, before: before)
    }

    private func wait(for app: AppUsage, before: Double, tries: Int = Int(StopState.patience)) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            if !Killer.isOpen(app) { return self.closed(app, before: before) }
            if tries > 1 { return self.wait(for: app, before: before, tries: tries - 1) }
            self.stillOpen(app, before: before)
        }
    }

    private func closed(_ app: AppUsage, before: Double) {
        let text = "\(app.name) is closed."
        let again = app.id.hasSuffix(".app") ? Choice(title: "Open it again", look: .outline) { [weak self] in
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.id), configuration: .init())
            self?.dismiss()
        } : nil
        tell("Closed.", text, main: again)
        monitor?.tick(forceScan: true)
        report(text, main: again, headline: "Closed.") { [weak self] in self?.change("Memory", from: before, to: self?.monitor?.system.memory.share) }
    }

    private func stillOpen(_ app: AppUsage, before: Double) {
        let force = Choice(title: "Force quit") { [weak self] in
            self?.tell("Still open.", "If you force it, unsaved work in \(app.name) is lost.", main: Choice(title: "Force quit") {
                Killer.force(app)
                self?.tell("Closing.", "\(app.name) is being closed.", for: 20)
                self?.wait(for: app, before: before)
            }, quiet: Choice(title: "Cancel") { self?.dismiss() }, for: 60)
        }
        guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == app.id }) else {
            return tell("Still open.", "\(app.name) did not stop yet.", main: force, quiet: Choice(title: "Not now") { [weak self] in self?.dismiss() }, for: 60)
        }
        tell("Still open.", "\(app.name) may be asking you to save something.", main: Choice(title: "Show \(QuickMenu.short(app.name, 20))") { [weak self] in
            running.activate()
            self?.dismiss()
        }, quiet: force, for: 60)
    }

    private func shutSimulators() {
        let before = monitor?.system.memory.share ?? 0
        tell("Closing.", "The iOS Simulators are shutting down.", for: 60)
        SimulatorJanitor.shared.shutdownAll { [weak self] in
            self?.tell("Closed.", "The iOS Simulators are closed.")
            self?.monitor?.tick(forceScan: true)
            self?.report("The iOS Simulators are closed.", headline: "Closed.") { self?.change("Memory", from: before, to: self?.monitor?.system.memory.share) }
        }
    }

    /// A few seconds later: did it help, in numbers. Said only while the same message is still there.
    private func report(_ text: String, main: Choice? = nil, headline: String, _ result: @escaping () -> String?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.message?.text == text, let result = result() else { return }
            self.message = Message(headline: headline, text: text + " " + result, main: main)
        }
    }

    private func change(_ what: String, from: Double, to: Double?) -> String? {
        guard let to, from - to >= 0.05 else { return nil }
        return "\(what) went from \(Fmt.percent(from)) to \(Fmt.percent(to))."
    }

    // MARK: Demo pictures

    static let examples: [(name: String, lag: Lag)] = [
        ("chat", Lag(cause: .processor, culprit: .chat(90001, name: "Ship the onboarding flow"), amount: 72, heat: 0.3)),
        ("memory", Lag(cause: .memory, culprit: .app("/Applications/Docker.app", name: "Docker"), amount: 9.8 * 1_073_741_824)),
        ("heat", Lag(cause: .heat, culprit: .chats([90001, 90002]), amount: 61, heat: 0.5)),
    ]

    func pretend(_ lag: Lag?) {
        guard let lag else { step = .idle; message = nil; return }
        message = words(lag)
    }

    func pretendPaused() {
        tell("Paused.", "“Ship the onboarding flow” waits. It goes on by itself in 5 minutes. CPU went from 100% to 23%.",
             main: Choice(title: "Continue", look: .outline) {})
    }
}

/// The white side of the label: one sentence, one button. As high as what it covers, so nothing below it moves.
struct HelpLabel: View {
    static let height: CGFloat = 160
    var message: Help.Message

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(message.headline).font(Theme.title).tracking(-1).lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 34)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            Text(message.text).font(Theme.sentence).lineSpacing(2).lineLimit(2)
                .frame(width: Theme.width, height: 42, alignment: .topLeading)
                .padding(.top, 4)
            HStack(spacing: 18) {
                if let main = message.main {
                    Button { Help.shared.press(main) } label: {
                        Text(main.title).font(Theme.strong).lineLimit(1).padding(.horizontal, 14).frame(height: 32)
                    }
                    .buttonStyle(Acts(look: main.look, onPaper: true))
                }
                if let quiet = message.quiet {
                    Button { Help.shared.press(quiet) } label: { Text(quiet.title).font(Theme.plain).opacity(0.7).frame(height: 32) }
                        .buttonStyle(Quiet())
                }
            }
            .frame(height: 32)
            .padding(.top, 14)
        }
        .padding(.horizontal, Theme.margin)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .topLeading)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper)
        .onHover { Help.shared.isHovered = $0 }
        .onDisappear { Help.shared.leave() }
    }

    /// "Not now": only underlined under the pointer.
    private struct Quiet: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
        private struct Face: View {
            let configuration: Configuration
            @State private var hovering = false
            var body: some View {
                configuration.label.underline(hovering).opacity(configuration.isPressed ? 0.6 : 1)
                    .contentShape(Rectangle()).onHover { hovering = $0 }.pointer()
            }
        }
    }
}

/// The small window that comes up by itself: the label alone, under the menu bar.
struct HelpCard: View {
    static let size = NSSize(width: 392, height: 58 + HelpLabel.height)
    @ObservedObject var help = Help.shared

    var body: some View {
        VStack(spacing: 0) {
            TitleLine(title: "Vitals", rule: false) {
                Button { help.open(.main) } label: { Text("Open Vitals").font(Theme.small).frame(height: 26) }.buttonStyle(Opens(rest: Theme.dim))
            }
            if let message = help.message { HelpLabel(message: message) }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .foregroundStyle(Theme.paper)
        .background(Theme.ink)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}
