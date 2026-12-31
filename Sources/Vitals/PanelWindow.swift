import AppKit
import os
import SwiftUI

/// Where you are in the panel. Kept outside the views, so the panel can be put back to its first screen when it closes.
final class PanelState: ObservableObject {
    enum Screen: Equatable { case main, history(Metric), boost, settings }

    @Published var screen: Screen
    /// Goes up each time the panel closes. The views are rebuilt then, in peace, so the next click only has to show them.
    @Published private(set) var visit = 0

    init(_ screen: Screen = .main) { self.screen = screen }

    func back() { screen = .main }

    func reset() {
        screen = .main
        visit += 1
    }
}

/// A window that takes clicks and keys without bringing Vitals to the front.
private final class FloatingWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    convenience init(size: NSSize, content: some View) {
        self.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Vitals"
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        allowsToolTipsWhenApplicationIsInactive = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        let host = FirstClickHost(rootView: AnyView(content))
        host.sizingOptions = []
        contentView = host
        host.layoutSubtreeIfNeeded()
    }

    /// On screen now, not at the end of whatever else is waiting.
    func showNow() {
        contentView?.layoutSubtreeIfNeeded()
        orderFrontRegardless()
        displayIfNeeded()
        CATransaction.flush()
    }
}

/// The first click on a button counts, also while another app is in front.
private final class FirstClickHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// macOS sends two messages for one press on our item, in no fixed order: what the whole system saw, with the true time,
/// and what the item passes on to us, stamped when it does so, which on a busy Mac can be long after the press.
struct Presses {
    private var seen: [TimeInterval] = []         // the item's message is still to come
    private var early: [TimeInterval] = []        // the item's message came first

    /// The whole system saw a press on the item.
    mutating func saw(_ time: TimeInterval) {
        if let i = early.firstIndex(where: { $0 >= time }) { early.removeFirst(i + 1) } else { seen.append(time) }
    }

    /// The item's message: when was the mouse really pressed?
    mutating func time(of stamp: TimeInterval) -> TimeInterval {
        seen.removeAll { stamp - $0 > 10 }
        early.removeAll { stamp - $0 > 10 }
        if let i = seen.lastIndex(where: { $0 <= stamp }) { return seen.remove(at: i) }
        early.append(stamp)
        return stamp
    }
}

/// Shows the panel under the menu bar item.
///
/// It used to be a popover. A popover brings its app to the front first, which on a busy Mac can take seconds, and it
/// closes again when any other app comes forward, which on a busy Mac happens by itself right after opening. This is a
/// plain window instead: it opens without touching the app you are in, it is built ahead of time and kept ready, and it
/// closes only on a click outside, Escape, or the menu bar item.
final class PanelController {
    static let size = NSSize(width: 392, height: 668)
    private static weak var shared: PanelController?
    /// Why it opened and closed, for the day somebody says "it closed by itself":
    /// log show --last 1h --predicate 'subsystem == "app.diferent.Vitals" && category == "panel"'
    static let log = Logger(subsystem: "app.diferent.Vitals", category: "panel")

    let state = PanelState()
    private(set) var isOpen = false
    var opened: () -> Void = {}
    var closed: () -> Void = {}

    private let monitor: Monitor
    private let prefs: Prefs
    private var window: FloatingWindow?
    private weak var button: NSStatusBarButton?
    private var watchers: [Any] = []

    /// When the panel was really on screen, on the same clock as mouse events.
    private var shownAt: TimeInterval = 0
    /// A press made before this moment belongs to the one that opened or closed the panel: you pressed again because
    /// nothing seemed to happen. The slower the Mac, the longer you may still be clicking.
    private var settled: TimeInterval = 0
    private var presses = Presses(), rightPresses = Presses()
    private var menuClosedAt: TimeInterval = 0
    private var lastStamp: TimeInterval = 0
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(monitor: Monitor, prefs: Prefs) {
        self.monitor = monitor
        self.prefs = prefs
        Self.shared = self
    }

    /// Builds the panel without showing it.
    @discardableResult
    func prepare() -> NSWindow { ready() }

    private func ready() -> FloatingWindow {
        if let window { return window }
        let window = FloatingWindow(size: Self.size, content: PanelView(monitor: monitor, prefs: prefs, state: state))
        self.window = window
        return window
    }

    // MARK: Open and close

    /// A press on the menu bar item, or the keyboard shortcut (no event).
    func toggle(under button: NSStatusBarButton?, event: NSEvent? = nil) {
        let pressed = pressTime(event)
        // On a slow Mac you click again because nothing seems to happen. That second click was made before the panel
        // appeared, so it means "open", not "close".
        guard pressed >= settled else {
            Self.log.notice("left as it is: pressed \(self.settled - pressed, format: .fixed(precision: 2)) s too early to mean something new")
            return
        }
        if isOpen { close("item") } else { open(under: button, pressed: pressed, clicked: event != nil) }
    }

    func open(under button: NSStatusBarButton?, at screen: PanelState.Screen = .main, pressed: TimeInterval? = nil, clicked: Bool = false) {
        if state.screen != screen { state.screen = screen }
        let window = ready()
        if isOpen {
            window.showNow()
            window.makeKey()
            return
        }
        isOpen = true
        self.button = button
        place(window, under: button, clicked: clicked)
        opened()
        monitor.panelOpen = true          // puts the latest numbers in, and asks for fresh ones
        window.showNow()
        window.makeKey()
        shownAt = Self.now
        let took = shownAt - (pressed ?? shownAt)
        settled = shownAt + min(1.5, max(0.3, took))
        Self.log.notice("opened \(took * 1000, format: .fixed(precision: 0)) ms after the click")
    }

    func close(_ why: String) {
        guard isOpen else { return }
        isOpen = false
        window?.orderOut(nil)
        settled = Self.now + 0.3          // the press that closed it must not open it again
        monitor.panelOpen = false
        Help.shared.leave()
        if Self.now - shownAt > 2 { KeepAwake.shared.readNews() }
        closed()
        Self.log.notice("closed: \(why, privacy: .public)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.isOpen else { return }
            self.state.reset()
            self.window?.contentView?.layoutSubtreeIfNeeded()
            DispatchQueue.global(qos: .utility).async { Memory.giveBack() }
        }
    }

    /// Runs a file dialog on top of the panel, which stays open behind it.
    static func run(_ dialog: NSSavePanel) -> NSApplication.ModalResponse {
        let window = shared?.window
        window?.level = .floating
        let before = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let answer = dialog.runModal()
        window?.level = .popUpMenu
        // Only the dialog needed Vitals in front. Back to the app you were in, or your typing goes nowhere later.
        if let before, before != .current {
            NSApp.yieldActivation(to: before)
            before.activate()
        }
        if shared?.isOpen == true { window?.makeKeyAndOrderFront(nil) }
        return answer
    }

    /// Opens another app or a page of the settings, and gets out of its way.
    static func leave(for url: URL) {
        shared?.close("went to another app")
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())      // doesn't wait for the other app
    }

    // MARK: Place

    /// The menu bar item's spot on screen; nil when it can't be seen (hidden menu bar, no room beside the notch).
    static func spot(of button: NSStatusBarButton?) -> NSRect? {
        guard let button, let window = button.window else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return NSScreen.screens.contains { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) } ? rect : nil
    }

    private static func screen(at point: NSPoint) -> NSScreen? { NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } }

    /// The item sits in the menu bar of every display, but only one place is reported. This is the other one, if you clicked there.
    static func otherSpot(than button: NSStatusBarButton?) -> NSRect? {
        let mouse = NSEvent.mouseLocation
        guard let here = screen(at: mouse), mouse.y > here.frame.maxY - 45, spot(of: button).map({ !here.frame.contains($0) }) ?? true else { return nil }
        return NSRect(x: mouse.x, y: here.visibleFrame.maxY, width: 0, height: 0)
    }

    private func place(_ window: NSWindow, under button: NSStatusBarButton?, clicked: Bool) {
        let spot = clicked ? Self.otherSpot(than: button) ?? Self.spot(of: button) : Self.spot(of: button)
        // Hidden item: the top right corner, where the menu bar's own panels open.
        guard let here = spot.flatMap({ Self.screen(at: NSPoint(x: $0.midX, y: $0.minY - 1)) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = here.visibleFrame
        let top = min(spot?.minY ?? area.maxY, area.maxY)
        let size = NSSize(width: Self.size.width, height: min(Self.size.height, top - 6 - here.frame.minY - 6))      // over the Dock if need be
        let x = min(max((spot?.midX ?? area.maxX) - size.width / 2, area.minX + 8), area.maxX - size.width - 8)
        window.setFrame(NSRect(x: x.rounded(), y: (top - 6 - size.height).rounded(), width: size.width, height: size.height), display: false)
    }

    // MARK: Clicks outside

    /// Closes the panel on a click anywhere outside it, or Escape. Installed once: one tiny wake-up per click on the Mac.
    func watch(_ button: NSStatusBarButton?) {
        self.button = button
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            guard let self, NSApp.modalWindow == nil else { return }
            let point = event.locationInWindow         // where on the screen: the event belongs to no window of ours
            // Since macOS 26 another process draws the menu bar, so a press on our own item arrives here too. The item
            // decides what to do; this only remembers when you really clicked.
            if self.isOnItem(event) {
                guard event.timestamp > self.menuClosedAt else { return }
                if Self.isRight(event) { self.rightPresses.saw(event.timestamp) } else { self.presses.saw(event.timestamp) }
                return
            }
            // A click on the panel that the panel did not get was made before it was there.
            guard self.isOpen, event.timestamp > self.settled, self.window?.frame.contains(point) != true else { return }
            self.close("click outside")
        }) { watchers.append(outside) }
        if let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, self.isOpen, event.keyCode == 53, event.window === self.window else { return event }
            if self.state.screen == .main { self.close("Escape") } else { self.state.back() }
            return nil
        }) { watchers.append(escape) }
        // You went to another desktop and the panel stayed behind.
        watchers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isOpen, self.window?.isOnActiveSpace == false else { return }
            self.close("another desktop")
        })
    }

    /// A press on our item, on any display: counted from the right edge, every menu bar looks the same. Not a press below the
    /// bar, and not one with Command, which moves the item: the item says nothing about those.
    private func isOnItem(_ event: NSEvent) -> Bool {
        let point = event.locationInWindow
        guard event.type != .otherMouseDown, !event.modifierFlags.contains(.command), let spot = Self.spot(of: button),
              let home = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: spot.midX, y: spot.midY)) }),
              let here = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }),
              here == home || here.visibleFrame.maxY < here.frame.maxY else { return false }       // no menu bar on that one
        let there = spot.offsetBy(dx: here.frame.maxX - home.frame.maxX, dy: here.frame.maxY - home.frame.maxY)
        return point.x > there.minX - 1 && point.x < there.maxX + 1 && point.y >= min(there.minY, here.visibleFrame.maxY)
    }

    /// When the item was really pressed. The shortcut has no event, and the keyboard or VoiceOver pressing the item comes
    /// with the event from before: both mean now.
    @discardableResult
    func pressTime(_ event: NSEvent?) -> TimeInterval {
        guard let event, [.leftMouseDown, .leftMouseUp, .rightMouseDown].contains(event.type), event.timestamp != lastStamp else { return Self.now }
        lastStamp = event.timestamp
        return Self.isRight(event) ? rightPresses.time(of: event.timestamp) : presses.time(of: event.timestamp)
    }

    /// With Control held, a normal click is a right click.
    static func isRight(_ event: NSEvent) -> Bool { event.type == .rightMouseDown || event.modifierFlags.contains(.control) }

    /// The open menu took every press on the item, so the item will never say anything about those.
    func menuClosed() { (menuClosedAt, presses, rightPresses) = (Self.now, Presses(), Presses()) }
}

/// The small window that comes up by itself when the Mac gets slow. Built at the start and kept ready, because a slow Mac
/// is a bad moment to build one. It never takes the keyboard away from what you are doing.
final class HelpWindow {
    private var window: FloatingWindow?
    private var isShown = false
    private var lastSeen: TimeInterval = -.infinity
    /// A Mac on the edge is slow every other minute. Nobody wants a window that often.
    private static let rest: TimeInterval = 10 * 60

    func prepare() { _ = ready() }

    private func ready() -> FloatingWindow {
        if let window { return window }
        let window = FloatingWindow(size: HelpCard.size, content: HelpCard())
        window.level = .statusBar
        window.becomesKeyOnlyIfNeeded = true         // a click on one of its buttons must not take the keyboard from your app
        self.window = window
        return window
    }

    /// False when this is not the moment for it.
    func show() -> Bool {
        // Not over a film or a game. A click on the menu bar item, or the shortcut, still opens Vitals there.
        guard !isShown, ProcessInfo.processInfo.systemUptime - lastSeen > Self.rest,
              !NSApp.currentSystemPresentationOptions.contains(.fullScreen), let screen = NSScreen.screens.first else { return isShown }
        isShown = true
        let area = screen.visibleFrame, size = HelpCard.size
        let window = ready()
        window.setFrame(NSRect(x: area.maxX - size.width - 12, y: area.maxY - size.height - 8, width: size.width, height: size.height), display: false)
        window.showNow()
        Help.shared.appeared()
        return true
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        lastSeen = ProcessInfo.processInfo.systemUptime
        window?.orderOut(nil)
        Help.shared.leave()
    }
}
