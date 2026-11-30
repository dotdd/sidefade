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
            guard let primary = displays.first(where: \.isMain),
                  let follower = DisplayPolicy.target(in: displays, preferredUUID: nil),
                  let defaults = UserDefaults(suiteName: "local.sidefade.app") else {
                throw SidefadeError.message("This hardware check requires exactly one non-primary external display.")
            }
            let selection = DisplayPreferences(defaults: defaults).brightnessDisplays(in: displays, rememberDefault: false)
            guard selection == [follower.uuid] else {
                throw SidefadeError.message("Select \(follower.name) in Sidefade’s Brightness Sync Displays menu before running this check.")
            }
            let original = try brightness.brightness(of: primary)
            guard try brightness.automaticBrightness(of: primary) == true,
                  try brightness.automaticBrightness(of: follower) == false else {
                throw SidefadeError.message("Expected the primary sensor on and the follower sensor off.")
            }
            try await waitForMatch(original, primary: primary, follower: follower, driver: brightness)
            restore = (primary, follower, original)
            let requested = original >= 0.1 ? original - 0.05 : original + 0.05
            print("Adjusting the synced display’s brightness from \(original * 100)% to \(requested * 100)%")
            try brightness.setBrightness(requested, on: follower)
            try await waitForMatch(requested, primary: primary, follower: follower, driver: brightness)
            print("PASS: the synced display’s adjustment reached the main display and both brightness values match.")
        } catch { failure = error }

        if let (primary, follower, original) = restore {
            do {
                try brightness.forwardManualBrightness(original, to: primary)
                try await waitForMatch(original, primary: primary, follower: follower, driver: brightness, traceTransition: true)
                print("PASS: the synced display followed the main display back to its starting brightness.")
                guard try brightness.automaticBrightness(of: primary) == true,
                      try brightness.automaticBrightness(of: follower) == false else {
                    throw SidefadeError.message("Sensor ownership changed during the check.")
                }
                print("PASS: only the primary sensor remains active.")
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

    @MainActor private static func waitForMatch(_ value: Float, primary: Display, follower: Display,
                                               driver: MacBrightnessDriver, traceTransition: Bool = false) async throws {
        var matched = 0
        var lastPrimary: Float = .nan
        var lastFollower: Float = .nan
        var followerSamples: [Float] = []
        for _ in 0..<300 {
            lastPrimary = try driver.brightness(of: primary)
            lastFollower = try driver.brightness(of: follower)
            if followerSamples.last.map({ abs($0 - lastFollower) > 0.0001 }) ?? true {
                followerSamples.append(lastFollower)
            }
            if abs(lastPrimary - value) <= BrightnessSyncController.tolerance,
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
        throw SidefadeError.message("Expected both displays at \(value * 100)%. The main display read \(lastPrimary * 100)% and the synced display read \(lastFollower * 100)%.")
    }
}
