import Foundation
import ServiceManagement
import SidefadeCore

@MainActor enum LaunchAtLogin {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isRegistered: Bool { status == .enabled || status == .requiresApproval }
    static var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var description: String {
        switch status {
        case .enabled: return "Launch at Login: enabled"
        case .notRegistered: return "Launch at Login: disabled"
        case .requiresApproval: return "Launch at Login: awaiting approval in System Settings → General → Login Items"
        case .notFound: return "Launch at Login: app service not found"
        @unknown default: return "Launch at Login: unknown macOS status"
        }
    }

    static func setEnabled(_ enabled: Bool) async throws {
        guard isAppBundle else {
            throw SidefadeError.message("Configure Launch at Login from the built Sidefade.app, rather than a standalone executable.")
        }
        if enabled {
            if !isRegistered { try SMAppService.mainApp.register() }
            guard isRegistered else {
                throw SidefadeError.message("macOS did not register Sidefade for launch at login.")
            }
        } else if isRegistered {
            try await SMAppService.mainApp.unregister()
            guard !isRegistered else {
                throw SidefadeError.message("macOS did not remove Sidefade from launch at login.")
            }
        }
    }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
