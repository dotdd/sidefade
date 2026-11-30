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

/// Automatic changes follow the primary; explicit changes on a sensor-free follower
/// can update the primary once the previous match has been confirmed.
@MainActor public final class BrightnessSyncController {
    public private(set) var status = "Brightness sync off"
    public private(set) var pending: [SavedAmbientSetting]
    private let driver: BrightnessDriving
    private let store: BrightnessRecoveryStoring
    private var sourceUUID: String?
    private var followerUUID: String?
    private var previousSource: Float?
    private var confirmedMatch = false
    private var pendingManual: (value: Float, retries: Int)?
    public var isSupported: Bool { driver.isSupported }
    public static let tolerance: Float = 0.002
    public static let pollingInterval: TimeInterval = 0.1

    public init(driver: BrightnessDriving, store: BrightnessRecoveryStoring) throws {
        self.driver = driver
        self.store = store
        pending = try store.load()
    }

    public func update(enabled: Bool, displays: [Display], preferredUUID: String?, paused: Bool = false) throws {
        do {
            if !enabled {
                try stop(displays: displays)
                return
            }
            if paused { resetTracking(); status = "Brightness sync paused · Display off"; return }
            guard driver.isSupported else {
                throw SidefadeError.message("Native brightness control is unavailable on this Mac.")
            }
            let source = displays.first(where: \.isMain)
            let target = DisplayPolicy.target(in: displays, preferredUUID: preferredUUID)
            let eligible = target.flatMap { display in
                (try? DisplayPolicy.validate(display, among: displays)) != nil ? display : nil
            }
            // If the previous follower becomes the primary, restore its sensor FIRST.
            try restoreSensors(displays: displays, keeping: eligible?.uuid)
            guard let source, let target = eligible, source.uuid != target.uuid else {
                resetTracking()
                status = "Brightness sync waiting for two displays"
                return
            }
            if sourceUUID != source.uuid || followerUUID != target.uuid {
                resetTracking()
                sourceUUID = source.uuid
                followerUUID = target.uuid
            }
            let value = try driver.brightness(of: source)
            let current = try driver.brightness(of: target)
            guard value.isFinite, (0...1).contains(value), current.isFinite, (0...1).contains(current) else {
                throw SidefadeError.message("A display returned an invalid brightness value.")
            }
            var sensorWasEnabled = false
            if let automatic = try driver.automaticBrightness(of: target) {
                sensorWasEnabled = automatic
                if !pending.contains(where: { $0.uuid == target.uuid }) {
                    let updated = pending + [SavedAmbientSetting(uuid: target.uuid, enabled: automatic)]
                    // Never disable a sensor unless its original setting is recoverable.
                    try store.save(updated)
                    pending = updated
                }
                if automatic { try driver.setAutomaticBrightness(false, on: target) }
            }
            if sensorWasEnabled { confirmedMatch = false; pendingManual = nil }
            // The follower has no active sensor. Once a match is confirmed, a new
            // follower value is an external/manual adjustment, not ambient adaptation.
            if let pending = pendingManual {
                if abs(current - pending.value) > Self.tolerance {
                    // Continue a slider drag while the previous write is still settling.
                    try sendManual(current, source: source, sourceValue: value)
                    return
                }
                if abs(value - pending.value) <= Self.tolerance {
                    pendingManual = nil
                } else if pending.retries > 0 {
                    pendingManual = (pending.value, pending.retries - 1)
                    status = "Waiting for main display to confirm manual brightness"
                    return
                } else {
                    pendingManual = nil
                    throw SidefadeError.message("The main display did not confirm the manual brightness change.")
                }
            }
            let sourceChanged = previousSource.map { abs($0 - value) > Self.tolerance } ?? true
            if confirmedMatch && !sourceChanged && !sensorWasEnabled && abs(current - value) > Self.tolerance {
                try sendManual(current, source: source, sourceValue: value)
                return
            }
            previousSource = value
            let percent = Int((value * 100).rounded())
            // Compare actual values every time, even if the primary hasn't moved.
            if abs(current - value) > Self.tolerance {
                try driver.setBrightness(value, on: target)
                confirmedMatch = false
                status = "Matching main brightness · \(percent)%"
            } else {
                confirmedMatch = true
                status = "Brightness matched · \(percent)%"
            }
        } catch {
            status = "Brightness sync: \(error.localizedDescription)"
            throw error
        }
    }

    public func stop(displays: [Display]) throws {
        resetTracking()
        try restoreSensors(displays: displays, keeping: nil)
        status = pending.isEmpty ? "Brightness sync off" : "Sync off · Sensor restoration pending"
    }

    public func resetTracking() {
        driver.cancelBrightnessTransitions()
        sourceUUID = nil
        followerUUID = nil
        previousSource = nil
        confirmedMatch = false
        pendingManual = nil
    }

    private func sendManual(_ value: Float, source: Display, sourceValue: Float) throws {
        try driver.forwardManualBrightness(value, to: source)
        if abs(try driver.brightness(of: source) - value) <= Self.tolerance {
            pendingManual = nil
            previousSource = value
            confirmedMatch = true
            status = "Brightness matched · \(Int((value * 100).rounded()))%"
            return
        }
        pendingManual = (value, Int(3 / Self.pollingInterval))
        previousSource = sourceValue
        confirmedMatch = false
        status = "Syncing manual brightness · \(Int((value * 100).rounded()))%"
    }

    private func restoreSensors(displays: [Display], keeping uuid: String?) throws {
        for saved in pending where saved.uuid != uuid {
            guard let display = displays.first(where: { $0.uuid == saved.uuid }) else { continue }
            guard let current = try driver.automaticBrightness(of: display) else {
                throw SidefadeError.message("Could not restore automatic brightness on \(display.name).")
            }
            if current != saved.enabled { try driver.setAutomaticBrightness(saved.enabled, on: display) }
            let updated = pending.filter { $0.uuid != saved.uuid }
            try store.save(updated)
            pending = updated
        }
    }
}
