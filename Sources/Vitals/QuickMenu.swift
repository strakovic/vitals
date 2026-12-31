import AppKit

/// The menu you get with a right click on the menu bar item: a plain system menu, the lightest thing a Mac can draw.
/// Everything that helps a slow Mac is here in one step, without opening the panel.
final class QuickMenu {
    private let monitor: Monitor
    private let prefs: Prefs
    private let show: (PanelState.Screen) -> Void

    init(monitor: Monitor, prefs: Prefs, show: @escaping (PanelState.Screen) -> Void) {
        self.monitor = monitor
        self.prefs = prefs
        self.show = show
    }

    /// `pressed`: when the mouse went down, on the clock of the events.
    func open(under item: NSStatusItem, press: NSEvent?, pressed: TimeInterval, closed: () -> Void) {
        guard let button = item.button else { return }
        monitor.tick(forceScan: true)
        let menu = build(), start = NSEvent.mouseLocation
        var shown = Self.now
        // On a slow Mac you click again because nothing seems to happen. That click was made before the menu was there, and
        // closes it at once. But it meant "open", so the menu comes back. The slower the Mac, the longer you may still be clicking.
        // (A menu that is closed at once still takes 0.3 seconds to come and go.)
        let patience = min(1.5, max(0.5, shown - pressed))
        for round in 1...3 {
            if let spot = PanelController.otherSpot(than: button) {
                button.highlight(true)
                menu.popUp(positioning: nil, at: NSPoint(x: spot.minX - 12, y: spot.minY - 2), in: nil)
                button.highlight(false)
            } else {
                // For a moment this is an item with a menu, like any other: macOS puts it where menus belong. A menu we place
                // ourselves loses its first line when it starts a point too high.
                item.menu = menu
                button.performClick(nil)
                item.menu = nil
            }
            // Closed on purpose: later, with a key, or by a click on something else.
            let open = Self.now - shown, pointer = NSEvent.mouseLocation, key = [.keyDown, .keyUp].contains(NSApp.currentEvent?.type)
            let isEarly = open < patience && !key && abs(pointer.x - start.x) < 60 && abs(pointer.y - start.y) < 16
            PanelController.log.notice("menu \(round): opened \((shown - pressed) * 1000, format: .fixed(precision: 0)) ms after the click, for \(open, format: .fixed(precision: 2)) s\(isEarly ? ", closed by an early click" : "", privacy: .public)")
            guard isEarly else { break }
            shown = Self.now
        }
        closed()
        // The open menu got the end of the press that opened it. The item still waits for that and would miss your next press.
        if let press, [.leftMouseDown, .rightMouseDown].contains(press.type),
           let end = NSEvent.mouseEvent(with: press.type == .rightMouseDown ? .rightMouseUp : .leftMouseUp, location: press.locationInWindow, modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: press.windowNumber, context: nil, eventNumber: press.eventNumber,
                                        clickCount: 1, pressure: 0) { NSApp.postEvent(end, atStart: false) }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Built new each time, from what Vitals already knows, so it never waits for anything.
    func build() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        for pause in PauseKeeper.shared.pauses {
            menu.addItem(Item("Continue “\(Self.short(pause.name))”") { PauseKeeper.shared.resume(pause.id) })
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }

        let byMemory = LagWatch.shared.lag?.cause == .memory
        menu.addItem(.sectionHeader(title: byMemory ? "Most memory" : "Working hardest, last minute"))
        let heaviest = heaviest(byMemory: byMemory)
        heaviest.forEach(menu.addItem)
        if heaviest.isEmpty { menu.addItem(Item("Nothing much") {}.disabled()) }

        menu.addItem(.separator())
        let awake = NSMenuItem(title: "Keep awake", action: nil, keyEquivalent: "")
        awake.submenu = NSMenu()
        awake.submenu?.autoenablesItems = false
        for mode in AwakeMode.allCases {
            awake.submenu?.addItem(Item(mode.title, on: prefs.awakeMode == mode.rawValue) { [prefs] in prefs.awakeMode = mode.rawValue })
        }
        menu.addItem(awake)
        menu.addItem(Item("Boost…") { [show] in show(.boost) })
        menu.addItem(Item("Settings…") { [show] in show(.settings) })
        menu.addItem(.separator())
        menu.addItem(Item("Open Vitals") { [show] in show(.main) })
        menu.addItem(Item("Quit Vitals") { NSApp.terminate(nil) })
        return menu
    }

    /// The five biggest, chats counted one by one, each with its own ways to stop it.
    private func heaviest(byMemory: Bool) -> [NSMenuItem] {
        var lines: [(amount: Double, item: NSMenuItem)] = []
        func line(_ name: String, cpu: Double, gpu: Double, memory: UInt64, _ actions: [NSMenuItem]) {
            let amount = byMemory ? Double(memory) : max(cpu, gpu)
            guard !actions.isEmpty, amount >= (byMemory ? 200_000_000 : 1) else { return }
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.attributedTitle = Self.row(Self.short(name), byMemory ? Fmt.bytes(memory) : gpu > cpu ? "GPU \(Int(gpu.rounded()))%" : "\(Int(cpu.rounded()))%")
            item.submenu = NSMenu()
            item.submenu?.autoenablesItems = false
            actions.forEach { item.submenu?.addItem($0) }
            lines.append((amount, item))
        }
        let again = { [monitor] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { monitor.tick(forceScan: true) } }
        for chat in monitor.sessions {
            var actions: [NSMenuItem] = []
            if PauseKeeper.shared.pause(of: chat) != nil {
                actions.append(Item("Continue its work") { PauseKeeper.shared.resume(chat.pid); again() })
            } else if PauseKeeper.canPause(chat) {
                actions.append(Item("Pause its work") { PauseKeeper.shared.pause(chat); again() })
            }
            actions.append(Item("End this chat") { Killer.stop(chat); again() })
            line(chat.name, cpu: chat.cpu, gpu: chat.gpu, memory: chat.memory, actions)
        }
        for app in monitor.apps where !app.isAgent && Killer.canQuit(app) {
            let chats = monitor.chats(in: app), too = chats == 0 ? "" : chats == 1 ? " and end its chat" : " and end its \(chats) chats"
            line(app.name, cpu: app.cpu, gpu: app.gpu, memory: app.memory, [
                Item("Quit" + too) { Killer.quit(app); again() },
                Item("Force quit" + too) { Killer.force(app); again() },
            ])
        }
        return lines.sorted { $0.amount > $1.amount }.prefix(5).map(\.item)
    }

    static func short(_ name: String, _ length: Int = 28) -> String {
        name.count <= length ? name : name.prefix(length - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Name on the left, number on the right edge.
    private static func row(_ name: String, _ value: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 250)]
        let text = NSMutableAttributedString(string: name + "\t" + value, attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: style])
        text.addAttributes([.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)],
                           range: NSRange(location: name.utf16.count + 1, length: value.utf16.count))
        return text
    }

    private final class Item: NSMenuItem {
        private let run: () -> Void

        init(_ title: String, on: Bool = false, run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(pick), keyEquivalent: "")
            target = self
            state = on ? .on : .off
        }

        required init(coder: NSCoder) { fatalError("not used") }

        func disabled() -> Item { isEnabled = false; return self }

        @objc private func pick() { run() }
    }
}
