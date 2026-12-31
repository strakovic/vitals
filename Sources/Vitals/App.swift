import AppKit
import Combine
import SwiftUI

/// One Vitals at a time. Should two start in the same moment (at login, from a login item and by hand), the one that gets
/// this lock stays. macOS opens the lock when its owner ends, in whatever way that happens.
enum OnlyOne {
    static func isMe() -> Bool {
        let file = open(HistoryStore.folder.appendingPathComponent("running").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if file >= 0, flock(file, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { return false }
        // A version from before this lock. One that is only seconds old is the other of the two, and about to end.
        let now = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        return !NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").contains { app in
            app.processIdentifier != getpid() && (ProcessRef.info(of: app.processIdentifier).map { now > ProcessRef.start($0) + 10_000_000 } ?? false)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = Monitor()
    private let prefs = Prefs.shared
    private var statusItem: NSStatusItem!
    private lazy var panel = PanelController(monitor: monitor, prefs: prefs)
    private let helpWindow = HelpWindow()
    private var helpShown = false
    private var subscriptions: Set<AnyCancellable> = []
    private var termSource: DispatchSourceSignal?
    /// What the menu bar item shows now, and since when.
    private var drawn: (picture: BarRenderer.Picture, at: TimeInterval)?
    private var hotKey: HotKey?
    private lazy var menu = QuickMenu(monitor: monitor, prefs: prefs) { [weak self] screen in
        self?.panel.open(under: self?.statusItem.button, at: screen)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Whatever an earlier Vitals could not put back (a crash, a forced quit) is put back now.
        PauseKeeper.shared.resumeLeftovers()
        LidSleep.restoreLeftovers()
        LoginItem.registerOnFirstLaunch()
        // New items land at the far left, which on a full menu bar is under the notch.
        // Start next to the system icons instead; macOS remembers wherever you Cmd-drag it after.
        let positionKey = "NSStatusItem Preferred Position vitals"
        if UserDefaults.standard.object(forKey: positionKey) == nil {
            UserDefaults.standard.set(480, forKey: positionKey)
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "vitals"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(pressed)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])   // on the press, like every menu in the bar
        statusItem.button?.imagePosition = .imageOnly
        panel.opened = { [weak self] in
            self?.helpWindow.hide()                 // the panel says the same, with everything else around it
            self?.helpShown = true
            self?.statusItem.button?.highlight(true)
        }
        panel.closed = { [weak self] in self?.statusItem.button?.highlight(false) }
        panel.watch(statusItem.button)
        // Nobody can see it any more: close it, so it stops measuring at full speed.
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: name).receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.panel.close("screen off") }.store(in: &subscriptions)
        }

        // launchd stops the app with SIGTERM: put everything back and save first.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            self?.goodbye()
            exit(0)
        }
        term.resume()
        termSource = term

        if prefs.heatAlerts { BatteryGuard.requestPermission() }
        monitor.onUpdate = { [weak self] in
            LastUse.shared.tick(front: NSWorkspace.shared.frontmostApplication?.bundleURL?.path)
            self?.offerHelp()
            self?.redraw()
        }
        monitor.barMetrics = prefs.bar
        prefs.$bar.dropFirst().sink { [weak self] in self?.monitor.barMetrics = $0 }.store(in: &subscriptions)
        redraw()                                    // something to click on before the first numbers are in
        monitor.start(interval: prefs.interval)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.panel.prepare()
            self?.helpWindow.prepare()
        }
        LastUse.shared.watch(open: Tidy.open().compactMap { app in app.bundleURL.map { ($0.path, app.launchDate) } })
        Tidy.shared.isLive = true
        Tidy.shared.changed = { [weak self] in self?.monitor.tick(forceScan: true) }
        Help.shared.monitor = monitor
        Help.shared.open = { [weak self] screen in self?.panel.open(under: self?.statusItem.button, at: screen) }
        Help.shared.$message.map { $0 != nil }.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.offerHelp()
            self?.redraw()
        }.store(in: &subscriptions)
        PauseKeeper.shared.$pauses.map(\.isEmpty).removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.redraw() }.store(in: &subscriptions)
        prefs.$shortcut.removeDuplicates().sink { [weak self] on in
            self?.hotKey = on ? HotKey(HotKey.panel) { self?.panel.toggle(under: self?.statusItem.button) } : nil
        }.store(in: &subscriptions)

        prefs.$interval.dropFirst().removeDuplicates().sink { [weak self] value in
            self?.monitor.start(interval: value)
        }.store(in: &subscriptions)
        prefs.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async {
                self?.redraw()
                KeepAwake.shared.recheck()
            }
        }.store(in: &subscriptions)
    }

    func applicationWillTerminate(_ notification: Notification) { goodbye() }

    /// Quick things that matter to the rest of the Mac first, the history last.
    private func goodbye() {
        PauseKeeper.shared.resumeAll()
        KeepAwake.shared.letGo()
        LastUse.shared.save()
        monitor.store.save()
        monitor.saveRecent()
    }

    /// The small window comes up once each time the Mac gets slow, and at most every few minutes. The menu bar item stays
    /// reversed for as long as there is something to say.
    private func offerHelp() {
        guard Help.shared.message != nil else {
            helpWindow.hide()
            helpShown = false
            return
        }
        if panel.isOpen {
            if panel.state.screen == .main { helpShown = true }          // it is said there already
        } else if !helpShown, prefs.lagHelp { helpShown = helpWindow.show() }
    }

    private func redraw() {
        // Nobody sees the menu bar while the display sleeps. The first reading after it wakes draws again.
        guard let button = statusItem.button, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let reversed = prefs.colorAlerts && (Help.shared.message != nil || !PauseKeeper.shared.pauses.isEmpty)
        let next = BarRenderer.picture(monitor, prefs: prefs, dark: dark, reversed: reversed), now = ProcessInfo.processInfo.systemUptime
        // A new picture is most of what a closed Vitals costs: macOS draws it again for every display. A number that moved
        // by a point or two can wait a few seconds for that. While the panel is open, both are exact.
        if let drawn, next == drawn.picture || (!panel.isOpen && now - drawn.at < 9 && next.isClose(to: drawn.picture)) { return }
        drawn = (next, now)
        button.image = BarRenderer.render(monitor, prefs: prefs, dark: dark, reversed: reversed)
    }

    /// Opening Vitals from Applications or Spotlight while it runs shows the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel.open(under: statusItem.button)
        return false
    }

    /// Left click: the panel. Right click, or Control and a click: the quick menu.
    @objc private func pressed() {
        let event = NSApp.currentEvent
        if let event, PanelController.isRight(event) {
            panel.close("quick menu")
            let time = panel.pressTime(event)       // this press is used up
            // After this press, not inside it: the menu bar waits for an answer to each press. And not through the main queue,
            // which would stand still under an open menu.
            RunLoop.main.perform(inModes: [.common]) { [self] in menu.open(under: statusItem, press: event, pressed: time, closed: panel.menuClosed) }
        } else {
            panel.toggle(under: statusItem.button, event: event)
        }
    }
}

import ServiceManagement

/// Starting at login. Downloaded copies use a regular login item (System Settings > General >
/// Login Items); a build installed with ./build.sh install uses its LaunchAgent instead.
enum LoginItem {
    static let label = "app.diferent.Vitals"
    static var hasLaunchAgent: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist")
    }

    /// With the LaunchAgent (./build.sh install) it opens at login unless launchd has it disabled.
    static var isOn: Bool {
        if hasLaunchAgent { return !launchctl(["print-disabled", "gui/\(getuid())"]).contains("\"\(label)\" => disabled") }
        return SMAppService.mainApp.status == .enabled
    }

    static func set(_ on: Bool) {
        if hasLaunchAgent {
            // enable/disable only changes whether it starts at login; the running app keeps running.
            _ = launchctl([on ? "enable" : "disable", "gui/\(getuid())/\(label)"])
        } else if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
    }

    static func registerOnFirstLaunch() {
        let key = "askedLoginItem"
        guard !hasLaunchAgent, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        set(true)
    }

    private static func launchctl(_ args: [String]) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
