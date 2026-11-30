import AppKit
import SidefadeCore

@main struct SidefadeMain {
    @MainActor static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.contains("--help") {
            print("""
            Use Brightness Sync to match selected displays to a sensor-equipped display’s brightness.
            Use Shortcut Displays to choose which non-primary external displays to switch off together.

            Open Sidefade.app for the menu bar app.
            ⌃⌘B turns shortcut displays off or back on. ⌃⌘R restores them.

            --list        List active displays (read-only).
            --diagnose    Check private API availability and list displays (read-only).
            --brightness  Read native brightness and automatic-brightness settings.
            --restore     Restore displays and brightness settings after an abnormal exit.
            --smoke-test  Launch, inspect menu state, and quit without switching displays.
            --login-item status|on|off  Read or configure launch at login.
            --help        Show this help.
            """)
            return
        }
        let app = NSApplication.shared
        let driver = MacDisplayDriver()
        let brightnessDriver = MacBrightnessDriver()
        do {
            if arguments.first == "--login-item" {
                guard arguments.count == 2, ["status", "on", "off"].contains(arguments[1]) else {
                    throw SidefadeError.message("Usage: Sidefade --login-item status|on|off")
                }
                if arguments[1] != "status" { try await LaunchAtLogin.setEnabled(arguments[1] == "on") }
                print(LaunchAtLogin.description)
                print("App: \(Bundle.main.bundleURL.path)")
                return
            }
            if arguments == ["--brightness"] {
                print("Native brightness API: \(brightnessDriver.isSupported ? "available" : "unavailable")")
                print("Brightness sync transitions: software ramp")
                let displays = try driver.activeDisplays()
                guard !displays.isEmpty else { throw SidefadeError.message("No active displays are accessible outside the desktop session.") }
                for display in displays {
                    let value = try brightnessDriver.brightness(of: display)
                    let automatic = try brightnessDriver.automaticBrightness(of: display)
                    print("\(display.label): \(String(format: "%.2f", value * 100))% · Auto brightness: \(automatic.map { $0 ? "on" : "off" } ?? "unsupported")")
                }
                if NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "MonitorControl" }) {
                    print("MonitorControl is running. Disable its brightness syncing while Sidefade syncs your displays.")
                }
                return
            }
            if arguments == ["--list"] || arguments == ["--diagnose"] {
                if arguments == ["--diagnose"] {
                    print("Display switching API: \(driver.isSupported ? "available" : "unavailable")")
                }
                let displays = try driver.activeDisplays()
                guard !displays.isEmpty else {
                    throw SidefadeError.message("No active displays are accessible. Run this command from your logged-in desktop session outside a sandbox.")
                }
                for display in displays {
                    print("\(display.label)\n  UUID: \(display.uuid)  ID: \(display.id)  Origin: (\(display.x), \(display.y))")
                }
                return
            }
            if arguments == ["--restore"] {
                // Close the GUI first so it cannot race this recovery process.
                let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: "local.sidefade.app")
                    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                for running in runningApps { running.terminate() }
                for _ in 0..<60 {
                    if runningApps.allSatisfy(\.isTerminated) { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                guard runningApps.allSatisfy(\.isTerminated) else {
                    throw SidefadeError.message("Sidefade is still running. Use Restore Displays in its menu, then quit it before running --restore.")
                }
                let controller = try DisplaySwitchController(driver: driver, store: FileRecoveryStore())
                if controller.recovery != nil {
                    try await controller.restore()
                    print("Displays restored.")
                }
                let brightnessSync = try BrightnessSyncController(driver: brightnessDriver, store: FileBrightnessRecoveryStore())
                try brightnessSync.stop(displays: driver.activeDisplays())
                print(brightnessSync.pending.isEmpty ? "Display and sensor recovery complete." : "Sensor recovery pending for an unplugged display.")
                return
            }
            // Foundation also reads -AppleLanguages from the arguments for language-specific checks.
            let smokeTest = arguments == ["--smoke-test"]
                || (arguments.count == 3 && Array(arguments.prefix(2)) == ["--smoke-test", "-AppleLanguages"])
            guard arguments.isEmpty || smokeTest else { throw SidefadeError.message("Unknown argument. Run Sidefade --help.") }
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "local.sidefade.app")
                .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if let existing, !smokeTest { existing.activate(); return }
            // Smoke testing never loads real recovery state and cannot restore a real display.
            let store = smokeTest ? FileRecoveryStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("sidefade-smoke-\(UUID().uuidString)/recovery.json")) : FileRecoveryStore()
            let controller = try DisplaySwitchController(driver: driver, store: store)
            let brightnessStore = smokeTest ? FileBrightnessRecoveryStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("sidefade-smoke-\(UUID().uuidString)/brightness.json")) : FileBrightnessRecoveryStore()
            let brightnessSync = try BrightnessSyncController(driver: SmoothedBrightnessDriver(driver: brightnessDriver), store: brightnessStore)
            let delegate = AppDelegate(controller: controller, brightnessSync: brightnessSync, smokeTest: smokeTest)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        } catch {
            if arguments.isEmpty {
                let alert = NSAlert(error: error)
                alert.runModal()
            } else {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            }
            exit(1)
        }
    }
}
