import Foundation

enum DockSettings {
    private static let domain = "com.apple.dock" as CFString
    private static let journal = "DockSettingsBeforeTakeover"
    private static let delay = "autohide-delay"
    private static let delayCaptured = "CapturedDockRevealDelay"
    private static let defaults = UserDefaults.standard
    private static let desired: [String: NSObject] = [
        "autohide": NSNumber(value: true), "orientation": "left" as NSString,
        "autohide-delay": NSNumber(value: 86400.0)
    ]
    static var enabled: Bool { defaults.dictionary(forKey: journal) != nil }

    private static func value(_ key: String) -> NSObject? {
        CFPreferencesCopyAppValue(key as CFString, domain) as? NSObject
    }

    static func applyLaunchPreference() -> Bool {
        return BarOption.hideDock.enabled ? hide() : restore()
    }

    static func setPreference(_ hideDock: Bool) -> Bool {
        guard hideDock ? hide() : restore() else { return false }
        defaults.set(hideDock, forKey: BarOption.hideDock.rawValue)
        return true
    }

    private static func hide() -> Bool {
        var saved = defaults.dictionary(forKey: journal) ?? [:]
        if !enabled {
            for key in desired.keys { saved[key] = value(key) }
        } else if !defaults.bool(forKey: delayCaptured) {
            // The previous release journaled orientation and autohide only.
            saved[delay] = value(delay)
        }
        defaults.set(saved, forKey: journal)
        defaults.set(true, forKey: delayCaptured)
        guard defaults.synchronize() else { return false }
        return apply(desired)
    }

    @discardableResult static func restore() -> Bool {
        guard let saved = defaults.dictionary(forKey: journal) else { return true }
        var changes: [String: NSObject?] = [:]
        for (key, target) in desired where value(key) == target {
            if key == delay && !defaults.bool(forKey: delayCaptured) { continue }
            changes.updateValue(saved[key] as? NSObject, forKey: key)
        }
        guard apply(changes) else { return false }
        defaults.removeObject(forKey: journal)
        defaults.removeObject(forKey: delayCaptured)
        return defaults.synchronize()
    }

    private static func apply(_ settings: [String: NSObject?]) -> Bool {
        var changed = false
        for (key, target) in settings where value(key) != target {
            CFPreferencesSetAppValue(key as CFString, target, domain)
            changed = true
        }
        guard CFPreferencesAppSynchronize(domain) else { return false }
        if changed {
            let reload = Process()
            reload.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            reload.arguments = ["-u", NSUserName(), "Dock"]
            do { try reload.run() } catch { return false }
        }
        return true
    }
}
