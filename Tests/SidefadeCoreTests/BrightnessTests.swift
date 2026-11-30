import Foundation
import SidefadeCore

@MainActor private final class FakeBrightnessDriver: BrightnessDriving {
    var isSupported = true
    var values: [UInt32: Float] = [1: 0.6, 2: 0.35]
    var automatic: [UInt32: Bool] = [1: true, 2: true]
    var writes: [(UInt32, Float)] = []
    var sensorWrites: [(UInt32, Bool)] = []
    var failWrite = false
    var failingDisplayIDs: Set<UInt32> = []
    var failRestore = false
    var manualWrites: [(UInt32, Float)] = []
    var deferManualWrite = false
    var deferFollowerWrite = false
    var events: [String] = []
    var sourceOverride: UInt32?
    func brightness(of display: Display) throws -> Float {
        events.append("read-\(display.id)")
        guard let value = values[display.id] else { throw SidefadeError.message("Missing brightness") }
        return value
    }
    func setBrightness(_ value: Float, on display: Display) throws {
        if sourceOverride.map({ display.id == $0 }) ?? display.isMain { fail("Never match brightness on the source") }
        if failWrite || failingDisplayIDs.contains(display.id) { throw SidefadeError.message("Write failed") }
        writes.append((display.id, value))
        if !deferFollowerWrite { values[display.id] = value }
    }
    func automaticBrightness(of display: Display) throws -> Bool? { automatic[display.id] }
    func forwardManualBrightness(_ value: Float, to source: Display) throws {
        if !(sourceOverride.map({ source.id == $0 }) ?? source.isMain) { fail("Forward manual brightness to the source") }
        manualWrites.append((source.id, value))
        if !deferManualWrite { values[source.id] = value }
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

    func testMultipleFollowersPropagateManualChangesAndLeaveUnselectedDisplayAlone() throws {
        let driver = FakeBrightnessDriver()
        driver.values[3] = 0.4
        driver.values[4] = 0.9
        driver.automatic[3] = true
        driver.automatic[4] = true
        let attached = displays + [screen(3), screen(4)]
        let selected: Set<String> = ["screen-2", "screen-3"]
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        for _ in 0..<2 { try sync.update(enabled: true, displays: attached, followerUUIDs: selected) }
        expectEqual(driver.values[2], 0.6)
        expectEqual(driver.values[3], 0.6)
        expectEqual(driver.automatic[2], false)
        expectEqual(driver.automatic[3], false)

        driver.values[3] = 0.3
        try sync.update(enabled: true, displays: attached, followerUUIDs: selected)
        expectEqual(driver.values[1], 0.3)
        expectEqual(driver.values[2], 0.3)
        expectEqual(driver.values[4], 0.9)
        expectEqual(driver.automatic[4], true)
        expectEqual(driver.manualWrites.count, 1)
    }

    func testOfflineFollowerDoesNotPauseRemainingDisplay() throws {
        let driver = FakeBrightnessDriver()
        driver.values[3] = 0.4
        driver.automatic[3] = true
        let selected: Set<String> = ["screen-2", "screen-3"]
        let other = screen(3)
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays + [other], followerUUIDs: selected)
        driver.values[1] = 0.8
        try sync.update(enabled: true, displays: [displays[0], other], followerUUIDs: selected)
        expectEqual(driver.values[2], 0.6)
        expectEqual(driver.values[3], 0.8)
        expectEqual(Set(sync.pending.map(\.uuid)), selected)
        try sync.update(enabled: true, displays: displays + [other], followerUUIDs: selected)
        expectEqual(driver.values[2], 0.8)
    }

    func testSmallPrimaryChangesAreNotMistakenForManualFollowerInput() throws {
        let driver = FakeBrightnessDriver()
        driver.values[2] = 0.6
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        for level: Float in [0.601, 0.602, 0.603, 0.604] {
            driver.values[1] = level
            try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        }
        expectEqual(driver.manualWrites.count, 0)
        expectEqual(driver.values[1], 0.604)
        expectEqual(abs((driver.values[2] ?? 0) - 0.604) <= BrightnessSyncController.tolerance, true)
    }

    func testFailedFollowerDoesNotPreventOtherWritesAndDeselectRestoresItsSensor() throws {
        let driver = FakeBrightnessDriver()
        driver.values[3] = 0.4
        driver.automatic[3] = true
        driver.failingDisplayIDs = [2]
        let attached = displays + [screen(3)]
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        expectThrows(try sync.update(enabled: true, displays: attached, followerUUIDs: ["screen-2", "screen-3"]))
        expectEqual(driver.values[3], 0.6)
        expectEqual(driver.automatic[2], false)
        driver.values[1] = 0.7
        try sync.update(enabled: true, displays: attached, followerUUIDs: ["screen-3"])
        expectEqual(driver.automatic[2], true)
        expectEqual(driver.automatic[3], false)
        expectEqual(driver.values[3], 0.7)
        expectEqual(sync.pending.map(\.uuid), ["screen-3"])
    }

    func testSavedShortcutAndBrightnessSelectionsAreIndependent() throws {
        let domain = "sidefade.checks.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: domain) else {
            throw SidefadeError.message("Could not create test preferences")
        }
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("screen-2", forKey: "targetDisplayUUID")
        let settings = DisplayPreferences(defaults: defaults)
        let attached = displays + [screen(3)]
        settings.migrateDisplaySelections()
        expectEqual(settings.shortcutSelection, .selected(["screen-2"]))
        expectEqual(settings.brightnessSelection(in: attached), BrightnessSelection(followerUUIDs: ["screen-2"]))
        settings.shortcutSelection = .all
        settings.migrateDisplaySelections()
        expectEqual(settings.brightnessSelection(in: attached), BrightnessSelection(followerUUIDs: ["screen-2"]))
        expectEqual(settings.shortcutSelection, .all)
        settings.shortcutSelection = .selected(["screen-2", "screen-3"])
        settings.setBrightnessSelection(BrightnessSelection(followerUUIDs: []))
        expectEqual(settings.brightnessSelection(in: displays), BrightnessSelection(followerUUIDs: []))
        expectEqual(settings.shortcutSelection, .selected(["screen-2", "screen-3"]))
    }

    func testChangingSourceKeepsSavedGroupAcrossRelaunch() throws {
        let domain = "sidefade.checks.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: domain) else {
            throw SidefadeError.message("Could not create test preferences")
        }
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(["screen-2", "offline"], forKey: "brightnessDisplayUUIDs")
        let settings = DisplayPreferences(defaults: defaults)
        var selection = settings.brightnessSelection(in: displays)
        expectEqual(selection, BrightnessSelection(followerUUIDs: ["screen-2", "offline"]))
        selection.selectSource("screen-2", in: displays)
        settings.setBrightnessSelection(selection)
        let relaunched = DisplayPreferences(defaults: defaults)
        var saved = relaunched.brightnessSelection(in: displays)
        expectEqual(saved, BrightnessSelection(sourceUUID: "screen-2", followerUUIDs: ["screen-1", "offline"]))
        saved.selectSource(nil, in: displays)
        expectEqual(saved, BrightnessSelection(followerUUIDs: ["screen-2", "offline"]))
    }

    func testSwitchToExternalSourceWithMainDisplayStillFollowing() throws {
        let driver = FakeBrightnessDriver()
        driver.values[3] = 0.45
        driver.automatic[3] = true
        let attached = displays + [screen(3)]
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        var selection = BrightnessSelection(followerUUIDs: ["screen-2", "screen-3"])
        try sync.update(enabled: true, displays: attached, followerUUIDs: selection.followerUUIDs)
        expectEqual(driver.automatic[2], false)

        selection.selectSource("screen-2", in: attached)
        driver.events = []
        driver.values[2] = 0.74
        driver.sourceOverride = 2
        try sync.update(enabled: true, displays: attached, followerUUIDs: selection.followerUUIDs, sourceUUID: selection.sourceUUID)
        expectEqual(driver.events.first, "auto-2-true")
        expectEqual(driver.automatic, [1: false, 2: true, 3: false])
        expectEqual(driver.values, [1: 0.74, 2: 0.74, 3: 0.74])

        try sync.update(enabled: true, displays: attached, followerUUIDs: selection.followerUUIDs, sourceUUID: selection.sourceUUID)
        driver.values[1] = 0.51
        try sync.update(enabled: true, displays: attached, followerUUIDs: selection.followerUUIDs, sourceUUID: selection.sourceUUID)
        expectEqual(driver.manualWrites.last?.0, 2)
        expectEqual(driver.values, [1: 0.51, 2: 0.51, 3: 0.51])
        try sync.stop(displays: attached)
        expectEqual(driver.automatic, [1: true, 2: true, 3: true])
    }

    func testSourceRequiresSensorSupportEvenWhenAutomaticBrightnessIsOff() throws {
        let driver = FakeBrightnessDriver()
        driver.automatic[2] = false
        let attached = displays + [screen(3)]
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        expectEqual(sync.sourceDisplays(in: attached).map(\.uuid), ["screen-1", "screen-2"])
        try sync.update(enabled: true, displays: attached, followerUUIDs: ["screen-2"], sourceUUID: "screen-3")
        expectEqual(sync.status, "Paused · Source display unavailable")
        expectEqual(driver.writes.count, 0)
    }

    func testUnavailableSourcePausesAndResumesWithoutFallingBack() throws {
        let driver = FakeBrightnessDriver()
        driver.sourceOverride = 2
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-1"], sourceUUID: "screen-2")
        expectEqual(driver.automatic[1], false)
        driver.writes = []
        try sync.update(enabled: true, displays: [displays[0]], followerUUIDs: ["screen-1"], sourceUUID: "screen-2")
        expectEqual(sync.status, "Paused · Source display unavailable")
        expectEqual(driver.writes.count, 0)
        expectEqual(driver.automatic[1], true)

        driver.values[2] = 0.81
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-1"], sourceUUID: "screen-2")
        expectEqual(driver.values[1], 0.81)
        expectEqual(driver.automatic[1], false)
    }

    func testAbsoluteMatchingAndDriftCorrection() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.6)
        driver.values[2] = 0.4 // Follower drifts while primary hasn't changed.
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.6)
        driver.values[1] = 0.8 // Primary sensor or brightness key changes the source.
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.8)
        expectEqual(driver.writes.map { $0.0 }, [2, 2, 2])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.writes.count, 3) // No redundant writes once matched.
    }

    func testOnlyFollowerSensorDisabledAndOriginalSettingRestored() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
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
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"]) // Confirm own write.
        driver.values[2] = 0.3
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[1], 0.3)
        expectEqual(driver.values[2], 0.3)
        expectEqual(driver.manualWrites.count, 1)
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.manualWrites.count, 1) // No feedback loop.
        expectEqual(driver.automatic[1], true)
        expectEqual(driver.automatic[2], false)
        driver.values[1] = 0.7 // Primary sensor still controls automatic changes.
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.7)
    }

    func testDelayedManualAcknowledgementDoesNotUndoAdjustmentOrEcho() throws {
        let driver = FakeBrightnessDriver()
        driver.deferManualWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        driver.values[2] = 0.3
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.3)
        expectEqual(driver.manualWrites.count, 1)
        driver.values[2] = 0.4 // Continue dragging before the main display acknowledges.
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.manualWrites.last?.1, 0.4)
        driver.values[1] = 0.3 // Late acknowledgement of the earlier slider position.
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.4)
        driver.values[1] = 0.4
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.4)
        expectEqual(driver.manualWrites.count, 2)
    }

    func testUnconfirmedFollowerWriteIsNotMistakenForManualInput() throws {
        let driver = FakeBrightnessDriver()
        driver.deferFollowerWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        for _ in 0..<4 { try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"]) }
        expectEqual(driver.values[1], 0.6)
        expectEqual(driver.values[2], 0.35)
        expectEqual(driver.manualWrites.count, 0)
        driver.values[2] = 0.6
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.manualWrites.count, 0)
    }

    func testAnimatedFollowerReadbacksNeverEchoToPrimary() throws {
        let driver = FakeBrightnessDriver()
        driver.deferFollowerWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        // Intermediate values from our own animation must not become manual inputs.
        for value: Float in [0.4, 0.45, 0.5, 0.55, 0.6] {
            driver.values[2] = value
            try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        }
        expectEqual(driver.manualWrites.count, 0)
        expectEqual(driver.values[1], 0.6)
        driver.values[2] = 0.58 // A real manual change after the animation is confirmed.
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.manualWrites.last?.1, 0.58)
    }

    func testFasterPollingStillAllowsDelayedManualAcknowledgement() throws {
        let driver = FakeBrightnessDriver()
        driver.deferManualWrite = true
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        driver.values[2] = 0.3
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        for _ in 0..<15 { try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"]) }
        expectEqual(driver.values[2], 0.3)
        expectEqual(driver.manualWrites.count, 1)
        driver.values[1] = 0.3
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.values[2], 0.3)
    }

    func testReenabledFollowerSensorIsNeverForwardedAsManualInput() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        driver.automatic[2] = true
        driver.values[2] = 0.2
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.manualWrites.count, 0)
        expectEqual(driver.values[1], 0.6)
        expectEqual(driver.values[2], 0.6)
    }

    func testOriginallyDisabledSensorStaysDisabledAfterStopping() throws {
        let driver = FakeBrightnessDriver()
        driver.automatic[2] = false
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        try sync.stop(displays: displays)
        expectEqual(driver.automatic[2], false)
        expectEqual(driver.sensorWrites.count, 0)
    }

    func testJournalFailurePreventsSensorAndBrightnessWrites() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        store.failSave = true
        let sync = try BrightnessSyncController(driver: driver, store: store)
        expectThrows(try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"]))
        expectEqual(driver.writes.count, 0)
        expectEqual(driver.sensorWrites.count, 0)
    }

    func testInvalidSourceLeavesFollowerBrightnessAlone() throws {
        for value: Float in [.nan, .infinity, -1, 2] {
            let driver = FakeBrightnessDriver()
            driver.values[1] = value
            let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
            expectThrows(try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"]))
            expectEqual(driver.writes.count, 0)
            expectEqual(driver.sensorWrites.count, 0)
        }
    }

    func testPausedAndMissingFollowerNeverReceiveWrites() throws {
        let driver = FakeBrightnessDriver()
        let sync = try BrightnessSyncController(driver: driver, store: MemoryBrightnessStore())
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"], paused: true)
        try sync.update(enabled: true, displays: [displays[0]], followerUUIDs: ["screen-2"])
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["unplugged"])
        try sync.update(enabled: true, displays: [screen(1, main: true, mirrored: true), screen(2)], followerUUIDs: ["screen-2"])
        expectEqual(driver.writes.count, 0)
        expectEqual(driver.sensorWrites.count, 0)
    }

    func testRelaunchKeepsOriginalSensorSnapshot() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        let relaunched = try BrightnessSyncController(driver: driver, store: store)
        try relaunched.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(store.settings.first?.enabled, true) // Don't overwrite with current false.
        try relaunched.update(enabled: false, displays: displays, followerUUIDs: ["screen-2"])
        expectEqual(driver.automatic[2], true)
        expectEqual(store.settings, [])
    }

    func testReconnectRestoresSensorByUUIDWithNewDisplayID() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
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
        try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"])
        driver.events = []
        driver.values[2] = 0.75
        let changed = [screen(1), screen(2, main: true)]
        try sync.update(enabled: true, displays: changed, followerUUIDs: ["screen-1"])
        expectEqual(driver.events.first, "auto-2-true")
        expectEqual(driver.writes.last?.0, 1)
        expectEqual(driver.automatic[2], true)
    }

    func testWriteAndRestorationFailuresPreserveRecovery() throws {
        let driver = FakeBrightnessDriver()
        let store = MemoryBrightnessStore()
        let sync = try BrightnessSyncController(driver: driver, store: store)
        driver.failWrite = true
        expectThrows(try sync.update(enabled: true, displays: displays, followerUUIDs: ["screen-2"]))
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
