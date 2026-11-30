import Foundation

@MainActor public protocol BrightnessDriving: AnyObject {
    var isSupported: Bool { get }
    func brightness(of display: Display) throws -> Float
    func setBrightness(_ value: Float, on display: Display) throws
    func forwardManualBrightness(_ value: Float, to primary: Display) throws
    func cancelBrightnessTransitions()
    /// nil means the display has no ambient-light control.
    func automaticBrightness(of display: Display) throws -> Bool?
    func setAutomaticBrightness(_ enabled: Bool, on display: Display) throws
}

public extension BrightnessDriving {
    func cancelBrightnessTransitions() {}
}

public struct SavedAmbientSetting: Codable, Equatable {
    public let uuid: String
    public let enabled: Bool
    public init(uuid: String, enabled: Bool) { self.uuid = uuid; self.enabled = enabled }
}

public protocol BrightnessRecoveryStoring: AnyObject {
    func load() throws -> [SavedAmbientSetting]
    func save(_ settings: [SavedAmbientSetting]) throws
}

public final class FileBrightnessRecoveryStore: BrightnessRecoveryStoring {
    private let url: URL
    public init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidefade/brightness-recovery.json")
    }
    public func load() throws -> [SavedAmbientSetting] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([SavedAmbientSetting].self, from: Data(contentsOf: url))
    }
    public func save(_ settings: [SavedAmbientSetting]) throws {
        if settings.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(settings).write(to: url, options: .atomic)
        }
    }
}

/// Syncs selected non-primary external displays to the main display's brightness. After a follower
/// matches, a manual change on it can set a new brightness for the whole group.
@MainActor public final class BrightnessSyncController {
    private struct PendingManualChange {
        let originUUID: String
        let value: Float
        var retries: Int
    }

    public private(set) var status = "Brightness sync off"
    public private(set) var pending: [SavedAmbientSetting]
    private let driver: BrightnessDriving
    private let store: BrightnessRecoveryStoring
    private var sourceIdentity: (uuid: String, id: UInt32)?
    private var followerIDs: [String: UInt32] = [:]
    private var previousSource: Float?
    private var confirmedValues: [String: Float] = [:]
    private var pendingManual: PendingManualChange?
    public var isSupported: Bool { driver.isSupported }
    public static let tolerance: Float = 0.002
    public static let pollingInterval: TimeInterval = 0.1

    public init(driver: BrightnessDriving, store: BrightnessRecoveryStoring) throws {
        self.driver = driver
        self.store = store
        pending = try store.load()
    }

    public func update(enabled: Bool, displays: [Display], followerUUIDs: Set<String>, paused: Bool = false) throws {
        do {
            if !enabled { try stop(displays: displays); return }
            if paused { resetTracking(); status = "Brightness sync paused"; return }
            guard driver.isSupported else {
                throw SidefadeError.message("Native brightness control is unavailable on this Mac.")
            }
            let source = displays.first(where: \.isMain)
            let followers = source == nil ? [] : displays.filter { display in
                followerUUIDs.contains(display.uuid) && (try? DisplayPolicy.validate(display, among: displays)) != nil
            }
            let activeIDs = Dictionary(uniqueKeysWithValues: followers.map { ($0.uuid, $0.id) })
            if sourceIdentity?.uuid != source?.uuid || sourceIdentity?.id != source?.id || followerIDs != activeIDs {
                resetTracking()
                sourceIdentity = source.map { ($0.uuid, $0.id) }
                followerIDs = activeIDs
            }

            // Restore each deselected sensor, especially when a follower becomes the main display.
            let restorationErrors = restoreSensors(displays: displays, keeping: Set(activeIDs.keys))
            if let source, let error = restorationErrors.first(where: { $0.uuid == source.uuid })?.error {
                throw error
            }
            var firstError = restorationErrors.first?.error
            guard let source, !followers.isEmpty else {
                if let firstError { throw firstError }
                status = followerUUIDs.isEmpty ? "Choose displays to sync" : "Waiting for displays to sync"
                return
            }

            let sourceValue = try readBrightness(source)
            var samples: [(display: Display, value: Float)] = []
            for follower in followers.sorted(by: { $0.uuid < $1.uuid }) {
                do {
                    let value = try readBrightness(follower)
                    try prepareSensor(for: follower)
                    samples.append((follower, value))
                } catch {
                    confirmedValues.removeValue(forKey: follower.uuid)
                    if firstError == nil { firstError = error }
                }
            }

            if let goal = try matchingGoal(source: source, current: sourceValue, samples: samples) {
                previousSource = goal
                var changing = false
                for (display, value) in samples {
                    if abs(value - goal) <= Self.tolerance {
                        confirmedValues[display.uuid] = value
                        continue
                    }
                    // A display can only send manual input after its own write has settled.
                    confirmedValues.removeValue(forKey: display.uuid)
                    do {
                        try driver.setBrightness(goal, on: display)
                        changing = true
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
                let percent = Int((goal * 100).rounded())
                let count = samples.count == 1 ? "1 display" : "\(samples.count) displays"
                status = changing ? "Matching brightness · \(count) · \(percent)%" : "Brightness matched · \(count) · \(percent)%"
            }
            if let firstError { throw firstError }
        } catch {
            status = "Brightness sync: \(error.localizedDescription)"
            throw error
        }
    }

    public func stop(displays: [Display]) throws {
        resetTracking()
        if let failure = restoreSensors(displays: displays, keeping: []).first { throw failure.error }
        status = pending.isEmpty ? "Brightness sync off" : "Sync off · Sensor restoration pending"
    }

    public func resetTracking() {
        driver.cancelBrightnessTransitions()
        sourceIdentity = nil
        followerIDs.removeAll()
        previousSource = nil
        confirmedValues.removeAll()
        pendingManual = nil
    }

    private func readBrightness(_ display: Display) throws -> Float {
        let value = try driver.brightness(of: display)
        guard value.isFinite, (0...1).contains(value) else {
            throw SidefadeError.message("\(display.name) returned an invalid brightness value.")
        }
        return value
    }

    private func prepareSensor(for display: Display) throws {
        guard let automatic = try driver.automaticBrightness(of: display) else { return }
        if !pending.contains(where: { $0.uuid == display.uuid }) {
            let updated = pending + [SavedAmbientSetting(uuid: display.uuid, enabled: automatic)]
            // Save the original setting before taking control of automatic brightness.
            try store.save(updated)
            pending = updated
        }
        if automatic {
            confirmedValues.removeValue(forKey: display.uuid)
            if pendingManual?.originUUID == display.uuid { pendingManual = nil }
            try driver.setAutomaticBrightness(false, on: display)
        }
    }

    private func matchingGoal(source: Display, current: Float, samples: [(display: Display, value: Float)]) throws -> Float? {
        if var manual = pendingManual {
            guard let origin = samples.first(where: { $0.display.uuid == manual.originUUID }) else {
                pendingManual = nil
                return current
            }
            if abs(origin.value - manual.value) > Self.tolerance {
                // Continue a slider drag on the initiating display while the primary settles.
                return try forwardManual(origin.value, from: origin.display, to: source)
            }
            if abs(current - manual.value) <= Self.tolerance {
                pendingManual = nil
                return current
            }
            if manual.retries > 0 {
                manual.retries -= 1
                pendingManual = manual
                status = "Waiting for main display to confirm manual brightness"
                return nil
            }
            pendingManual = nil
            throw SidefadeError.message("The main display did not confirm the manual brightness change.")
        }

        // The primary wins if it changed during this sample. Otherwise a previously
        // matched follower can start a new manual change for the group.
        if let previousSource, abs(previousSource - current) <= Self.tolerance,
           let changed = samples.first(where: {
               guard let confirmed = confirmedValues[$0.display.uuid] else { return false }
               return abs($0.value - confirmed) > Self.tolerance && abs($0.value - current) > Self.tolerance
           }) {
            return try forwardManual(changed.value, from: changed.display, to: source)
        }
        return current
    }

    private func forwardManual(_ value: Float, from origin: Display, to source: Display) throws -> Float? {
        confirmedValues.removeValue(forKey: origin.uuid)
        try driver.forwardManualBrightness(value, to: source)
        let actual = try readBrightness(source)
        if abs(actual - value) <= Self.tolerance {
            pendingManual = nil
            return actual
        }
        pendingManual = PendingManualChange(originUUID: origin.uuid, value: value, retries: Int(3 / Self.pollingInterval))
        status = "Syncing manual brightness · \(Int((value * 100).rounded()))%"
        return nil
    }

    private func restoreSensors(displays: [Display], keeping uuids: Set<String>) -> [(uuid: String, error: Error)] {
        var errors: [(String, Error)] = []
        for saved in pending where !uuids.contains(saved.uuid) {
            guard let display = displays.first(where: { $0.uuid == saved.uuid }) else { continue }
            do {
                guard let current = try driver.automaticBrightness(of: display) else {
                    throw SidefadeError.message("Could not restore automatic brightness on \(display.name).")
                }
                if current != saved.enabled { try driver.setAutomaticBrightness(saved.enabled, on: display) }
                let updated = pending.filter { $0.uuid != saved.uuid }
                try store.save(updated)
                pending = updated
            } catch {
                errors.append((saved.uuid, error))
            }
        }
        return errors
    }
}
