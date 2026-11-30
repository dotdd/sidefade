import Foundation
import SidefadeCore

@MainActor private final class FakeBrightnessDriver: BrightnessDriving {
    var isSupported = true
    var values: [UInt32: Float] = [1: 0.6, 2: 0.35]
    var automatic: [UInt32: Bool] = [1: true, 2: true]
    var writes: [(UInt32, Float)] = []
    var sensorWrites: [(UInt32, Bool)] = []
    var failWrite = false
    var failRestore = false
    var manualWrites: [(UInt32, Float)] = []
    var deferManualWrite = false
    var deferFollowerWrite = false
    var events: [String] = []
    func brightness(of display: Display) throws -> Float {
        events.append("read-\(display.id)")
        guard let value = values[display.id] else { throw SidefadeError.message("Missing brightness") }
        return value
    }
    func setBrightness(_ value: Float, on display: Display) throws {
        if display.isMain { fail("Never write primary brightness") }
        if failWrite { throw SidefadeError.message("Write failed") }
        writes.append((display.id, value))
        if !deferFollowerWrite { values[display.id] = value }
    }
    func automaticBrightness(of display: Display) throws -> Bool? { automatic[display.id] }
    func forwardManualBrightness(_ value: Float, to primary: Display) throws {
        if !primary.isMain { fail("Manual brightness must be forwarded to the primary") }
        manualWrites.append((primary.id, value))
        if !deferManualWrite { values[primary.id] = value }
    }
    func setAutomaticBrightness(_ enabled: Bool, on display: Display) throws {
        if failRestore && enabled { throw SidefadeError.message("Sensor restoration failed") }
        events.append("auto-\(display.id)-\(enabled)")
        sensorWrites.append((display.id, enabled))
        automatic[display.id] = enabled
    }
}

private final class MemoryBrightnessStore: BrightnessRecoveryStoring {
    var settings: [SavedAmbientSetting] = []
    var failSave = false
    func load() throws -> [SavedAmbientSetting] { settings }
    func save(_ settings: [SavedAmbientSetting]) throws {
        if failSave { throw SidefadeError.message("Cannot save sensor settings") }
        self.settings = settings
    }
}

@MainActor final class BrightnessTests {
    private func screen(_ id: UInt32, main: Bool = false, mirrored: Bool = false) -> Display {
        Display(id: id, uuid: "screen-\(id)", name: "Studio Display", isMain: main,
                isBuiltIn: false, isPortrait: !main, isMirrored: mirrored)
    }
    private var displays: [Display] { [screen(1, main: true), screen(2)] }

    func testAbsoluteMatchingAndDriftCorrection() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.6)
        driver.values[2] = 0.4 // Follower drifts while primary hasn't changed.
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.6)
        driver.values[1] = 0.8 // Primary sensor or brightness key changes the source.
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.8)
        expectEqual(driver.writes.map { $0.0 }, [2, 2, 2])
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.writes.count, 3) // No redundant writes once matched.
    }

    func testOnlyFollowerSensorDisabledAndOriginalSettingRestored() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.automatic[1], true)
        expectEqual(driver.automatic[2], false)
        expectEqual(store.settings, [SavedAmbientSetting(uuid: "screen-2", enabled: true)])
        try sync.stop(displays: displays)
        expectEqual(driver.automatic[2], true)
        expectEqual(driver.sensorWrites.map { $0.0 }, [2, 2])
        expectEqual(store.settings, [])
    }

    func testManualFollowerAdjustmentUpdatesPrimaryWithoutChangingSensors() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil) // Confirm own write.
        driver.values[2] = 0.3
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[1], 0.3)
        expectEqual(driver.values[2], 0.3)
        expectEqual(driver.manualWrites.count, 1)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.manualWrites.count, 1) // No feedback loop.
        expectEqual(driver.automatic[1], true)
        expectEqual(driver.automatic[2], false)
        driver.values[1] = 0.7 // Primary sensor still controls automatic changes.
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.7)
    }

    func testDelayedManualAcknowledgementDoesNotUndoAdjustmentOrEcho() throws {
        let driver = FakeBrightnessDriver()
        driver.deferManualWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        driver.values[2] = 0.3
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.3)
        expectEqual(driver.manualWrites.count, 1)
        driver.values[2] = 0.4 // Continue dragging before the main display acknowledges.
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.manualWrites.last?.1, 0.4)
        driver.values[1] = 0.3 // Late acknowledgement of the earlier slider position.
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.4)
        driver.values[1] = 0.4
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.4)
        expectEqual(driver.manualWrites.count, 2)
    }

    func testUnconfirmedFollowerWriteIsNotMistakenForManualInput() throws {
        let driver = FakeBrightnessDriver()
        driver.deferFollowerWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        for _ in 0..<4 { try sync.update(enabled: true, displays: displays, preferredUUID: nil) }
        expectEqual(driver.values[1], 0.6)
        expectEqual(driver.values[2], 0.35)
        expectEqual(driver.manualWrites.count, 0)
        driver.values[2] = 0.6
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.manualWrites.count, 0)
    }

    func testAnimatedFollowerReadbacksNeverEchoToPrimary() throws {
        let driver = FakeBrightnessDriver()
        driver.deferFollowerWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        // Intermediate values from our own animation must not become manual inputs.
        for value: Float in [0.4, 0.45, 0.5, 0.55, 0.6] {
            driver.values[2] = value
            try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        }
        expectEqual(driver.manualWrites.count, 0)
        expectEqual(driver.values[1], 0.6)
        driver.values[2] = 0.58 // A real manual change after the animation is confirmed.
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.manualWrites.last?.1, 0.58)
    }

    func testFasterPollingStillAllowsDelayedManualAcknowledgement() throws {
        let driver = FakeBrightnessDriver()
        driver.deferManualWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        driver.values[2] = 0.3
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        for _ in 0..<15 { try sync.update(enabled: true, displays: displays, preferredUUID: nil) }
        expectEqual(driver.values[2], 0.3)
        expectEqual(driver.manualWrites.count, 1)
        driver.values[1] = 0.3
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.values[2], 0.3)
    }

    func testReenabledFollowerSensorIsNeverForwardedAsManualInput() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        driver.automatic[2] = true
        driver.values[2] = 0.2
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(driver.manualWrites.count, 0)
        expectEqual(driver.values[1], 0.6)
        expectEqual(driver.values[2], 0.6)
    }

    func testOriginallyDisabledSensorStaysDisabledAfterStopping() throws {
        let driver = FakeBrightnessDriver()
        driver.automatic[2] = false
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.stop(displays: displays)
        expectEqual(driver.automatic[2], false)
        expectEqual(driver.sensorWrites.count, 0)
    }

    func testJournalFailurePreventsSensorAndBrightnessWrites() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        store.failSave = true
        let sync = try BrightnessSyncController(driver: driver, store: store)
        expectThrows(try sync.update(enabled: true, displays: displays, preferredUUID: nil))
        expectEqual(driver.writes.count, 0)
        expectEqual(driver.sensorWrites.count, 0)
    }

    func testInvalidSourceLeavesFollowerBrightnessAlone() throws {
        for value: Float in [.nan, .infinity, -1, 2] {
            let driver = FakeBrightnessDriver()
            driver.values[1] = value
            let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
            expectThrows(try sync.update(enabled: true, displays: displays, preferredUUID: nil))
            expectEqual(driver.writes.count, 0)
            expectEqual(driver.sensorWrites.count, 0)
        }
    }

    func testPausedAndMissingFollowerNeverReceiveWrites() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil, paused: true)
        try sync.update(enabled: true, displays: [displays[0]], preferredUUID: nil)
        try sync.update(enabled: true, displays: displays, preferredUUID: "unplugged")
        try sync.update(enabled: true, displays: [screen(1, main: true, mirrored: true), screen(2)], preferredUUID: nil)
        expectEqual(driver.writes.count, 0)
        expectEqual(driver.sensorWrites.count, 0)
    }

    func testRelaunchKeepsOriginalSensorSnapshot() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        let relaunched = try BrightnessSyncController(driver: driver, store: store)
        try relaunched.update(enabled: true, displays: displays, preferredUUID: nil)
        expectEqual(store.settings.first?.enabled, true) // Don't overwrite with current false.
        try relaunched.update(enabled: false, displays: displays, preferredUUID: nil)
        expectEqual(driver.automatic[2], true)
        expectEqual(store.settings, [])
    }

    func testReconnectRestoresSensorByUUIDWithNewDisplayID() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        try sync.stop(displays: [displays[0]]) // Unplugged monitor remains recoverable.
        expectEqual(store.settings.count, 1)
        let reconnected = Display(id: 9, uuid: "screen-2", name: "Studio Display", isMain: false,
                                  isBuiltIn: false, isPortrait: true, isMirrored: false)
        driver.automatic[9] = false
        try sync.stop(displays: [displays[0], reconnected])
        expectEqual(driver.automatic[9], true)
        expectEqual(store.settings.count, 0)
    }

    func testPrimaryChangeRestoresNewPrimarySensorBeforeReadingIt() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, preferredUUID: nil)
        driver.events = []
        driver.values[2] = 0.75
        let changed = [screen(1), screen(2, main: true)]
        try sync.update(enabled: true, displays: changed, preferredUUID: "screen-1")
        expectEqual(driver.events.first, "auto-2-true")
        expectEqual(driver.writes.last?.0, 1)
        expectEqual(driver.automatic[2], true)
    }

    func testWriteAndRestorationFailuresPreserveRecovery() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        driver.failWrite = true
        expectThrows(try sync.update(enabled: true, displays: displays, preferredUUID: nil))
        expectEqual(store.settings.count, 1)
        driver.failRestore = true
        expectThrows(try sync.stop(displays: displays))
        expectEqual(store.settings.count, 1)
        driver.failRestore = false
        try sync.stop(displays: displays)
        expectEqual(store.settings.count, 0)
    }

    func testFileRecoveryRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileBrightnessRecoveryStore(url: directory.appendingPathComponent("brightness.json"))
        expectEqual(try store.load(), [])
        let settings = [SavedAmbientSetting(uuid: "screen-2", enabled: true)]
        try store.save(settings)
        expectEqual(try store.load(), settings)
        try store.save([])
        expectEqual(try store.load(), [])
    }
}
