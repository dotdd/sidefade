import AppKit
import SidefadeCore

/// Explicit, opt-in hardware check. Temporarily changes brightness by five percentage
/// points, verifies the RUNNING app handles both directions, then restores the source.
@main struct BrightnessLiveChecks {
    @MainActor static func main() async {
        _ = NSApplication.shared
        let displayDriver = MacDisplayDriver()
        let brightness = MacBrightnessDriver()
        var restore: (Display, Display, Float)?
        var failure: Error?
        do {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: "local.sidefade.app")
                .contains(where: { $0.bundleURL != nil }) else {
                throw SidefadeError.message("Launch Sidefade with brightness sync enabled before this live check.")
            }
            let displays = try displayDriver.activeDisplays()
            guard displays.count == 2, let defaults = UserDefaults(suiteName: "local.sidefade.app") else {
                throw SidefadeError.message("This hardware check requires exactly two active displays.")
            }
            let selection = DisplayPreferences(defaults: defaults).brightnessSelection(in: displays, rememberDefault: false)
            guard let source = DisplayPolicy.brightnessSource(in: displays, preferredUUID: selection.sourceUUID),
                  let follower = displays.first(where: { $0.uuid != source.uuid && selection.followerUUIDs.contains($0.uuid) }) else {
                throw SidefadeError.message("Choose a source and check the other display in Sidefade’s Brightness Sync menu before running this check.")
            }
            let original = try brightness.brightness(of: source)
            guard try brightness.automaticBrightness(of: source) == true,
                  try brightness.automaticBrightness(of: follower) == false else {
                throw SidefadeError.message("Expected automatic brightness on for the source and off for the synced display.")
            }
            try await waitForMatch(original, source: source, follower: follower, driver: brightness)
            restore = (source, follower, original)
            let requested = original >= 0.1 ? original - 0.05 : original + 0.05
            print("Adjusting the synced display’s brightness from \(original * 100)% to \(requested * 100)%")
            try brightness.setBrightness(requested, on: follower)
            try await waitForMatch(requested, source: source, follower: follower, driver: brightness)
            print("PASS: the synced display’s adjustment reached the source and both brightness values match.")
        } catch { failure = error }

        if let (source, follower, original) = restore {
            do {
                try brightness.forwardManualBrightness(original, to: source)
                try await waitForMatch(original, source: source, follower: follower, driver: brightness, traceTransition: true)
                print("PASS: the synced display followed the source back to its starting brightness.")
                guard try brightness.automaticBrightness(of: source) == true,
                      try brightness.automaticBrightness(of: follower) == false else {
                    throw SidefadeError.message("Sensor ownership changed during the check.")
                }
                print("PASS: only the source uses automatic brightness.")
            } catch {
                if let failure { print("Initial failure: \(failure.localizedDescription)") }
                failure = error
            }
        }
        if let failure {
            print("FAIL: \(failure.localizedDescription)")
            exit(1)
        }
    }

    @MainActor private static func waitForMatch(_ value: Float, source: Display, follower: Display,
                                               driver: MacBrightnessDriver, traceTransition: Bool = false) async throws {
        var matched = 0
        var lastSource: Float = .nan
        var lastFollower: Float = .nan
        var followerSamples: [Float] = []
        for _ in 0..<300 {
            lastSource = try driver.brightness(of: source)
            lastFollower = try driver.brightness(of: follower)
            if followerSamples.last.map({ abs($0 - lastFollower) > 0.0001 }) ?? true {
                followerSamples.append(lastFollower)
            }
            if abs(lastSource - value) <= BrightnessSyncController.tolerance,
               abs(lastFollower - value) <= BrightnessSyncController.tolerance {
                matched += 1
                if matched >= 3 {
                    if traceTransition {
                        let levels = followerSamples.prefix(20).map { String(format: "%.2f", $0 * 100) }.joined(separator: ", ")
                        print("Follower brightness readbacks while settling (%): \(levels)")
                        guard followerSamples.count >= 3 else {
                            throw SidefadeError.message("The follower did not expose a gradual brightness transition.")
                        }
                        print("PASS: follower readbacks include intermediate brightness levels.")
                    }
                    return
                }
            } else { matched = 0 }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw SidefadeError.message("Expected both displays at \(value * 100)%. The source read \(lastSource * 100)% and the synced display read \(lastFollower * 100)%.")
    }
}
