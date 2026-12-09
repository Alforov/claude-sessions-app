import Foundation
import ServiceManagement

/// Launch at login via SMAppService. Ad-hoc signed apps can be refused or need
/// approval; callers show a hint pointing at System Settings in that case.
enum LoginItem {
    enum Outcome {
        case ok
        case needsApproval
        case failed(String)
    }

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var needsApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    static func set(enabled: Bool) -> Outcome {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            if enabled && SMAppService.mainApp.status == .requiresApproval { return .needsApproval }
            return .failed(error.localizedDescription)
        }
        if enabled && SMAppService.mainApp.status == .requiresApproval { return .needsApproval }
        return .ok
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
