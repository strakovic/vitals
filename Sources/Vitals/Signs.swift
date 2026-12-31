import AppKit
import CoreAudio
import IOKit.pwr_mgt

/// What can be seen from outside of an open app without asking you for any permission: does it play or listen, does it hold
/// the Mac awake, can you see a window of it, what does macOS think of it. Takes up to a tenth of a second, so it is only read
/// when an app has not been used for a while, and never on the main thread.
struct Signs {
    /// Without the windows nobody can say that an app has none.
    var isComplete = false
    /// Windows of a process that you would miss: on any desktop, also minimized ones and those of a hidden app. A window that was
    /// closed does not count, although many apps keep it for the next time.
    var windows: [pid_t: Int] = [:]
    /// Processes with a window you can see right now, at least a twentieth of it.
    var seen: Set<pid_t> = []
    var playing: Set<pid_t> = []
    var listening: Set<pid_t> = []
    /// Processes that keep the Mac or its screen awake: a film, a call, a download, a presentation.
    var awake: Set<pid_t> = []
    /// Someone keeps the screen on. Not the moment for an app to come up with a question.
    var isPresenting = false
    /// Would it quit without a question? No means that something is not saved, or that a window can't come back. An app that
    /// never had a window has no answer. macOS keeps this up to date while an app is used, not always behind that.
    var quietly: [pid_t: Bool] = [:]
    /// Programs that wait for others to connect, like a server for a local AI model.
    var serving: Set<pid_t> = []

    /// `apps` are the open apps, `all` also everything they run.
    static func read(apps: [pid_t], all: Set<pid_t>) -> Signs {
        var signs = Signs()
        signs.readWindows()
        signs.readSound()
        signs.readAwake()
        apps.forEach { signs.readOpinion(of: $0) }
        signs.serving = all.filter(isServing)
        return signs
    }

    // MARK: Windows

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias DisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias WindowTags = @convention(c) (Int32, UInt32, UnsafeMutablePointer<UInt64>, Int32) -> Int32

    /// The part of the window system that knows about desktops.
    private struct Desktops {
        private let connection: Int32, spacesForWindows: SpacesForWindows, displaySpaces: DisplaySpaces, windowTags: WindowTags

        init?() {
            let all = UnsafeMutableRawPointer(bitPattern: -2)
            guard let main = dlsym(all, "SLSMainConnectionID"), let spaces = dlsym(all, "SLSCopySpacesForWindows"),
                  let displays = dlsym(all, "SLSCopyManagedDisplaySpaces"), let tags = dlsym(all, "SLSGetWindowTags") else { return nil }
            connection = unsafeBitCast(main, to: MainConnection.self)()
            (spacesForWindows, displaySpaces, windowTags) = (unsafeBitCast(spaces, to: SpacesForWindows.self), unsafeBitCast(displays, to: DisplaySpaces.self), unsafeBitCast(tags, to: WindowTags.self))
        }

        /// The desktops you are looking at, one for each screen.
        func current() -> Set<Int> {
            Set((displaySpaces(connection)?.takeRetainedValue() as? [[String: Any]] ?? []).compactMap { (($0["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.intValue })
        }

        /// The desktops a window is on. Apps keep many windows that were never shown; those are on none.
        func of(_ window: Int) -> Set<Int> {
            Set((spacesForWindows(connection, 7, [NSNumber(value: window)] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []).map(\.intValue))
        }

        /// In the Dock, or hidden together with its app.
        func isPutAway(_ window: Int) -> Bool {
            var tags: UInt64 = 0
            return windowTags(connection, UInt32(window), &tags, 64) != 0 || tags & (1 << 60 | 1 << 39) != 0
        }
    }
    private static let desktops = Desktops()

    /// A window big enough to look at. Also one that floats above the others, like a timer or a teleprompter.
    private struct Window {
        var id: Int, pid: pid_t, rect: CGRect, isOnScreen: Bool
        /// Floating ones can be see-through, so they cover nothing.
        var isSolid: Bool

        init?(_ info: [String: Any]) {
            func number(_ key: CFString) -> Double { (info[key as String] as? NSNumber)?.doubleValue ?? 0 }
            let layer = number(kCGWindowLayer), alpha = number(kCGWindowAlpha)
            guard layer >= 0, layer < 1000, alpha > 0.1, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.width >= 60, rect.height >= 60 else { return nil }
            (id, pid, self.rect, isOnScreen) = (Int(number(kCGWindowNumber)), pid_t(number(kCGWindowOwnerPID)), rect, number(kCGWindowIsOnscreen) == 1)
            isSolid = layer == 0 && alpha > 0.9
        }

        /// Only the ones on screen come sorted, from the front to the back.
        static func list(_ which: CGWindowListOption) -> [Window]? {
            (CGWindowListCopyWindowInfo([which, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]])?.compactMap(Window.init)
        }
    }

    private mutating func readWindows() {
        guard let desktops = Self.desktops, let visible = Window.list(.optionOnScreenOnly), let all = Window.list(.optionAll), !all.isEmpty else { return }
        let screens = Self.screens(), current = desktops.current()
        // Stage Manager puts windows aside in a way of its own, so there every window counts.
        let isSorted = UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
        isComplete = !current.isEmpty
        var front: [CGRect] = []                // what covers the next one
        for window in visible {
            if Self.share(of: window.rect, on: screens, under: front) >= 0.05 { seen.insert(window.pid) }
            if window.isSolid { front.append(window.rect) }
            windows[window.pid, default: 0] += 1
        }
        for window in all where !window.isOnScreen {
            // Not in sight. On a desktop you are looking at, that means closed, or it would be there.
            let places = desktops.of(window.id)
            if !places.isEmpty, isSorted || places.isDisjoint(with: current) || desktops.isPutAway(window.id) { windows[window.pid, default: 0] += 1 }
        }
    }

    /// The screen is locked or dark. Nobody sees anything then, and macOS does not keep the list of windows up to date.
    static var isAway: Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0 || ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
    }

    private static func screens() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// How much of it is on a screen and not covered, looked at in a hundred places.
    static func share(of rect: CGRect, on screens: [CGRect], under front: [CGRect]) -> Double {
        var free = 0
        for x in 0..<10 {
            for y in 0..<10 {
                let point = CGPoint(x: rect.minX + rect.width * (Double(x) + 0.5) / 10, y: rect.minY + rect.height * (Double(y) + 0.5) / 10)
                if screens.contains(where: { $0.contains(point) }), !front.contains(where: { $0.contains(point) }) { free += 1 }
            }
        }
        return Double(free) / 100
    }

    // MARK: What macOS thinks

    private typealias ItemOfProcess = @convention(c) (CFAllocator?, pid_t) -> Unmanaged<CFTypeRef>?
    private typealias Information = @convention(c) (Int32, CFTypeRef, CFArray) -> Unmanaged<CFDictionary>?
    /// The list of open apps, with what each app itself tells macOS about how it can be ended.
    private static let opinion: ((pid_t) -> [String: Any]?)? = {
        let all = UnsafeMutableRawPointer(bitPattern: -2)
        guard let find = dlsym(all, "_LSASNCreateWithPid"), let copy = dlsym(all, "_LSCopyApplicationInformation") else { return nil }
        let item = unsafeBitCast(find, to: ItemOfProcess.self), information = unsafeBitCast(copy, to: Information.self)
        return { pid in item(nil, pid).flatMap { information(-2, $0.takeRetainedValue(), [quietlyKey] as CFArray)?.takeRetainedValue() as? [String: Any] } }
    }()
    private static let quietlyKey = "NSCanQuitQuietlyAndSafelyKey"

    private mutating func readOpinion(of pid: pid_t) {
        quietly[pid] = (Self.opinion?(pid)?[Self.quietlyKey] as? NSNumber)?.boolValue
    }

    private static func isServing(_ pid: pid_t) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        var open = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &open, Int32(open.count * MemoryLayout<proc_fdinfo>.stride))
        return open.prefix(Int(max(0, filled)) / MemoryLayout<proc_fdinfo>.stride).contains { one in
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            return one.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) && proc_pidfdinfo(pid, one.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size
                && socket.psi.soi_kind == Int32(SOCKINFO_TCP) && socket.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN)
        }
    }

    // MARK: Sound

    private mutating func readSound() {
        for object in Self.list(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) {
            let pid = Self.value(object, kAudioProcessPropertyPID)
            guard pid > 0 else { continue }
            if Self.value(object, kAudioProcessPropertyIsRunningOutput) == 1 { playing.insert(pid) }
            if Self.value(object, kAudioProcessPropertyIsRunningInput) == 1 { listening.insert(pid) }
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// A yes, a no or a process number: all of them have four bytes.
    private static func value(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32 {
        var address = address(selector), result: Int32 = 0, size = UInt32(MemoryLayout<Int32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr ? result : 0
    }

    // MARK: Keeping awake

    private mutating func readAwake() {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return }
        let screen: Set<String> = [kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionTypeNoDisplaySleep]
        let system: Set<String> = [kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertionTypePreventSystemSleep, kIOPMAssertionTypeNoIdleSleep]
        for (pid, list) in all where pid.int32Value != getpid() {
            for one in list where (one[kIOPMAssertionLevelKey] as? NSNumber)?.intValue != 0 {
                let type = one[kIOPMAssertionTypeKey] as? String ?? ""
                if screen.contains(type), !Self.isTool(pid.int32Value) { isPresenting = true }
                if screen.contains(type) || system.contains(type) { awake.insert(pid.int32Value) }
            }
        }
    }

    /// Something that is only there to keep the screen on. It says nothing about a film or a call.
    private static func isTool(_ pid: pid_t) -> Bool {
        if let app = NSRunningApplication(processIdentifier: pid) { return app.activationPolicy == .accessory }
        var name = [CChar](repeating: 0, count: 64)
        return proc_name(pid, &name, 64) > 0 && String(cString: name) == "caffeinate"
    }
}
