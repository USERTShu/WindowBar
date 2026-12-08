import Foundation
import ServiceManagement

enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var enabled: Bool { status == .enabled }

    static func enableOnFirstLaunch() {
        // Register once. Subsequent changes in System Settings are authoritative.
        let key = "InitialLoginItemRegistrationAttempted"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        if status == .notRegistered || status == .notFound {
            do { try setEnabled(true) }
            catch { NSLog("WindowBar login registration: %@", error.localizedDescription) }
        }
    }

    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            else if service.status != .enabled { try service.register() }
        } else if service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
    }
}
