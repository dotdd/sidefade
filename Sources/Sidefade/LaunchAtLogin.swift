import Foundation
import ServiceManagement
import SidefadeCore

@MainActor enum LaunchAtLogin {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isRegistered: Bool { status == .enabled || status == .requiresApproval }
    static var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var description: String {
        switch status {
        case .enabled: return L10n.text("Launch at Login · On")
        case .notRegistered: return L10n.text("Launch at Login · Off")
        case .requiresApproval: return L10n.text("Approve Sidefade in Login Items in System Settings.")
        case .notFound: return L10n.text("macOS could not find the launch at login service.")
        @unknown default: return L10n.text("Launch at Login · Unknown")
        }
    }

    static func setEnabled(_ enabled: Bool) async throws {
        guard isAppBundle else {
            throw SidefadeError.message(L10n.text("Open Sidefade.app to configure launch at login."))
        }
        if enabled {
            if !isRegistered { try SMAppService.mainApp.register() }
            guard isRegistered else {
                throw SidefadeError.message(L10n.text("macOS did not register Sidefade for launch at login."))
            }
        } else if isRegistered {
            try await SMAppService.mainApp.unregister()
            guard !isRegistered else {
                throw SidefadeError.message(L10n.text("macOS did not remove Sidefade from launch at login."))
            }
        }
    }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
