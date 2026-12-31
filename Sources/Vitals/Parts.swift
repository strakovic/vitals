import Darwin
import Foundation

/// A small part of an app that macOS starts on its own while the app is closed: a widget, a helper for the search. When it is
/// done, macOS freezes it and leaves it there for days.
struct AppPart: Identifiable {
    var id: ProcessRef { process }
    var process: ProcessRef
    var app: String              // where the app is
    var name: String             // what the app is called
    var path: String             // the program itself, inside a bundle that ends in .appex
    var work: UInt64             // processor time since it started, in nanoseconds
    var memory: UInt64

    /// The kinds that macOS starts again by itself when it needs one. All others stay, also those nobody knows: a VPN, a
    /// disk, a keyboard and the sync of a cloud folder can be such a part too.
    private static let harmless: Set<String> = [
        "com.apple.widgetkit-extension",            // widgets and controls
        "com.apple.intents-service",                // Siri and the settings of widgets
        "com.apple.appintents-extension",           // Shortcuts
        "com.apple.spotlight.index",                // the search
        "com.apple.spotlight.import",
        "com.apple.quicklook.thumbnail",            // small pictures of files
        "com.apple.quicklook.thumbnail.secure",
        "com.apple.quicklook.thumbnail.highmemory",
        "com.apple.usernotifications.service",      // prepares a notification that comes while the app is closed
    ]

    private static var points: [String: String] = [:]

    /// What a part is for, from its own Info.plist: "com.apple.widgetkit-extension" for a widget. Main thread; read once.
    static func point(of bundle: String) -> String {
        if let known = points[bundle] { return known }
        let info = NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist") ?? NSDictionary(contentsOfFile: bundle + "/Info.plist")
        let point = (info?["EXAppExtensionAttributes"] as? NSDictionary)?["EXExtensionPointIdentifier"] as? String
            ?? (info?["NSExtension"] as? NSDictionary)?["NSExtensionPointIdentifier"] as? String ?? ""
        points[bundle] = point
        return point
    }

    /// Nobody needs it now: a harmless kind that sits in an app, frozen by macOS, and it ends the moment it is told to.
    var canGo: Bool { isInApp && Self.harmless.contains(Self.point(of: bundle)) && isFrozen && endsAtOnce }

    private var bundle: String { path.range(of: ".appex/").map { String(path[..<$0.lowerBound]) + ".appex" } ?? path }

    /// Not a loose part of macOS, a driver or something of a simulator.
    private var isInApp: Bool {
        let inside = path.dropFirst(app.count)
        return ["/Contents/PlugIns/", "/Contents/Extensions/", "/Wrapper/"].contains(where: inside.hasPrefix)
            && ["/Applications/", NSHomeDirectory() + "/Applications/", "/System/Applications/", "/System/Library/CoreServices/"].contains(where: app.hasPrefix)
    }

    /// macOS freezes a part as soon as nobody asks it for anything.
    private var isFrozen: Bool {
        var task = mach_port_name_t(MACH_PORT_NULL)
        guard task_name_for_pid(mach_task_self_, process.pid, &task) == KERN_SUCCESS else { return false }
        defer { mach_port_deallocate(mach_task_self_, task) }
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(task, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return ok == KERN_SUCCESS && info.suspend_count > 0
    }

    /// One that wants to clean up first can't do that while it is frozen. It would be hit later, in the middle of its work.
    private var endsAtOnce: Bool {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process.pid]
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return (info.kp_proc.p_sigcatch | info.kp_proc.p_sigignore) & (1 << (UInt32(SIGTERM) - 1)) == 0
    }
}

/// Ends the parts of closed apps that nobody needs. A part that comes back again and again is wanted, so it is left alone.
final class Sweeper {
    private struct Past { var at: TimeInterval; var returns = 0; var isBack = false }

    private var quiet: [ProcessRef: (work: UInt64, since: TimeInterval)] = [:]
    private var past: [String: Past] = [:]          // by program
    var canGo: (AppPart) -> Bool = \.canGo

    /// After every look at the processes. `now` stands still while the Mac sleeps, so a night is no time without work.
    func note(_ parts: [AppPart], now: TimeInterval) {
        let back = parts.filter { quiet[$0.process] == nil && past[$0.path]?.isBack == false }
        for part in back {
            let gone = now - past[part.path]!.at
            past[part.path]!.isBack = true
            // Many at once is somebody who looks at the list of all widgets. That says nothing about a single one.
            if back.count < 4 { past[part.path]!.returns = gone < 7200 ? past[part.path]!.returns + 1 : 0 }
        }
        var next: [ProcessRef: (work: UInt64, since: TimeInterval)] = [:]
        for part in parts {
            // A few milliseconds of work are nothing.
            if let old = quiet[part.process], part.work < old.work + 20_000_000 { next[part.process] = old } else { next[part.process] = (part.work, now) }
        }
        quiet = next
    }

    /// Without work for ten minutes, and not one that just comes back.
    func unused(_ parts: [AppPart], now: TimeInterval) -> [AppPart] {
        parts.filter { part in
            guard let since = quiet[part.process]?.since, now - since >= 600 else { return false }
            if let past = past[part.path], past.returns >= 2, now - past.at < 7 * 86400 { return false }
            return canGo(part)
        }
    }

    func end(_ parts: [AppPart], now: TimeInterval) {
        for part in parts {
            Killer.end([part.process])
            past[part.path] = Past(at: now, returns: past[part.path]?.returns ?? 0)
        }
    }
}
