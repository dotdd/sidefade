import Foundation
import SidefadeCore

private func screen(_ id: UInt32, main: Bool = false, portrait: Bool = false,
                    builtin: Bool = false, mirrored: Bool = false) -> Display {
    Display(id: id, uuid: "display-\(id)", name: "Studio Display", isMain: main,
            isBuiltIn: builtin, isPortrait: portrait, isMirrored: mirrored)
}

@MainActor final class DisplayPolicyTests {
    func testRecoveryFileRoundTripAndCorruption() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("recovery.json")
        let store = FileRecoveryStore(url: file)
        expectNil(try store.load())
        let targets = [screen(2, portrait: true), screen(3)]
        let record = RecoveryRecord(targets: targets, layout: [screen(1, main: true)] + targets, bootSession: "boot")
        try store.save(record)
        expectEqual(try store.load(), record)
        try Data("invalid json".utf8).write(to: file)
        do { _ = try store.load(); fail("Corrupt journal should fail closed") } catch { }
        try store.clear()
        expectNil(try store.load())
        try store.clear()
    }

    func testReadLegacySingleDisplayRecovery() throws {
        struct LegacyRecord: Encodable {
            let target: Display
            let layout: [Display]
            let bootSession: String
        }
        let target = screen(2)
        let layout = [screen(1, main: true), target]
        let data = try JSONEncoder().encode(LegacyRecord(target: target, layout: layout, bootSession: "boot"))
        let record = try JSONDecoder().decode(RecoveryRecord.self, from: data)
        expectEqual(record, RecoveryRecord(targets: [target], layout: layout, bootSession: "boot"))
    }

    func testDetectsSingleExternalDisplayRegardlessOfOrientation() {
        let primary = screen(1, main: true)
        let builtIn = screen(3, builtin: true)
        for portrait in [false, true] {
            let external = screen(2, portrait: portrait)
            expectEqual(DisplayPolicy.shortcutTargets(in: [primary, external], selection: .automatic), [external])
            expectEqual(DisplayPolicy.shortcutTargets(in: [primary, builtIn, external], selection: .automatic), [external])
        }
        expectEqual(DisplayPolicy.shortcutTargets(in: [primary, builtIn], selection: .automatic), [])
    }

    func testMissingSavedDisplayNeverFallsBackToAnotherMonitor() {
        let displays = [screen(1, main: true), screen(2)]
        expectEqual(DisplayPolicy.shortcutTargets(in: displays, selection: .selected(["unplugged"])), [])
        expectEqual(DisplayPolicy.shortcutTargets(in: displays, selection: .selected([])), [])
    }

    func testMultipleExternalDisplaysUseDynamicAllOrCustomSelection() {
        let primary = screen(1, main: true)
        let portrait = screen(2, portrait: true)
        let landscape = screen(3)
        let builtIn = screen(4, builtin: true)
        let displays = [primary, portrait, landscape, builtIn]
        let selection = ShortcutDisplaySelection.selected([portrait.uuid, landscape.uuid, primary.uuid, builtIn.uuid])
        expectEqual(DisplayPolicy.shortcutTargets(in: displays, selection: .automatic), [])
        expectEqual(DisplayPolicy.shortcutTargets(in: displays, selection: selection), [portrait, landscape])
        let replacement = screen(5)
        let newSetup = [primary, portrait, builtIn, replacement]
        expectEqual(DisplayPolicy.shortcutTargets(in: newSetup, selection: selection), [portrait])
        expectEqual(DisplayPolicy.shortcutTargets(in: newSetup, selection: .all), [portrait, replacement])
        let newPrimary = screen(2, main: true)
        expectEqual(DisplayPolicy.shortcutTargets(in: [newPrimary, landscape, builtIn], selection: selection), [landscape])
    }

    func testMainBuiltInOnlyAndMirroredDisplaysAreProtected() {
        let main = screen(1, main: true)
        let secondary = screen(2, portrait: true)
        expectThrows(try DisplayPolicy.validate(main, among: [main, secondary]))
        expectThrows(try DisplayPolicy.validate(secondary, among: [secondary]))
        let builtin = screen(3, builtin: true)
        expectThrows(try DisplayPolicy.validate(builtin, among: [main, builtin]))
        let mirrored = screen(2, mirrored: true)
        expectThrows(try DisplayPolicy.validate(mirrored, among: [main, mirrored]))
        expectThrows(try DisplayPolicy.validate(secondary, among: [main]))
        expectNoThrow(try DisplayPolicy.validate(secondary, among: [main, secondary]))
    }
}

private final class MemoryStore: RecoveryStoring {
    var record: RecoveryRecord?
    var failSave = false
    var failClear = false
    func load() throws -> RecoveryRecord? { record }
    func save(_ record: RecoveryRecord) throws {
        if failSave { throw SidefadeError.message("Disk full") }
        self.record = record
    }
    func clear() throws {
        if failClear { throw SidefadeError.message("Disk unavailable") }
        record = nil
    }
}

@MainActor private final class FakeDriver: DisplayDriving {
    var isSupported = true
    let bootSession = "test-boot"
    var displays = [screen(1, main: true), screen(2, portrait: true)]
    var failDisable = false
    var failRestore = false
    var disableCalls = 0
    var restoreCalls = 0
    var beforeDisable: (() -> Void)?
    func activeDisplays() throws -> [Display] { displays }
    func disable(_ targets: [Display]) async throws {
        disableCalls += 1
        beforeDisable?()
        for target in targets {
            displays.removeAll { $0.uuid == target.uuid }
            if failDisable { throw SidefadeError.message("Partially applied change") }
        }
    }
    func restore(_ record: RecoveryRecord) async throws {
        restoreCalls += 1
        if failRestore { throw SidefadeError.message("Reconnect failed") }
        displays = record.layout
    }
}

@MainActor final class ControllerTests {
    @MainActor func testJournalWrittenBeforeDisplayChangesAndRemovedAfterRestore() async throws {
        let driver = FakeDriver()
        driver.displays.append(screen(3))
        let layout = driver.displays
        let store = MemoryStore()
        let controller = try DisplaySwitchController(driver: driver, store: store)
        driver.beforeDisable = { expectEqual(store.record?.targets.map(\.uuid), ["display-2", "display-3"]) }
        try await controller.turnOff(selection: .all)
        expectEqual(driver.disableCalls, 1)
        expectEqual(driver.displays, [screen(1, main: true)])
        try await controller.restore()
        expectNil(store.record)
        expectNil(controller.recovery)
        expectEqual(driver.displays, layout)
    }

    @MainActor func testCannotDisableIfRecoveryCannotBeSaved() async throws {
        let driver = FakeDriver()
        let store = MemoryStore()
        store.failSave = true
        let controller = try DisplaySwitchController(driver: driver, store: store)
        do { try await controller.turnOff(selection: .automatic); fail("Expected error") }
        catch { }
        expectEqual(driver.disableCalls, 0)
        expectNil(controller.recovery)
    }

    @MainActor func testPartialDisableFailureRollsBack() async throws {
        let driver = FakeDriver()
        driver.displays.append(screen(3))
        let layout = driver.displays
        driver.failDisable = true
        let store = MemoryStore()
        let controller = try DisplaySwitchController(driver: driver, store: store)
        do { try await controller.turnOff(selection: .all); fail("Expected error") }
        catch { }
        expectEqual(driver.restoreCalls, 1)
        expectEqual(driver.displays, layout)
        expectNil(store.record)
    }

    @MainActor func testFailedRollbackRetainsRecoveryForRelaunch() async throws {
        let driver = FakeDriver()
        driver.displays.append(screen(3))
        let layout = driver.displays
        driver.failDisable = true
        driver.failRestore = true
        let store = MemoryStore()
        let controller = try DisplaySwitchController(driver: driver, store: store)
        do { try await controller.turnOff(selection: .all); fail("Expected error") }
        catch { }
        expectEqual(store.record?.targets.map(\.uuid), ["display-2", "display-3"])
        expectFalse(controller.isBusy)
        driver.failRestore = false
        let relaunched = try DisplaySwitchController(driver: driver, store: store)
        try await relaunched.restore()
        expectNil(store.record)
        expectEqual(driver.displays, layout)
    }

    @MainActor func testPendingRecoveryPreventsTurningOffAnotherDisplay() async throws {
        let driver = FakeDriver()
        let store = MemoryStore()
        let controller = try DisplaySwitchController(driver: driver, store: store)
        try await controller.turnOff(selection: .automatic)
        do { try await controller.turnOff(selection: .automatic); fail("Expected error") }
        catch { }
        expectEqual(driver.disableCalls, 1)
    }

    @MainActor func testUnsupportedAPILeavesHardwareAndJournalUntouched() async throws {
        let driver = FakeDriver()
        driver.isSupported = false
        let store = MemoryStore()
        let controller = try DisplaySwitchController(driver: driver, store: store)
        do { try await controller.turnOff(selection: .automatic); fail("Expected error") }
        catch { }
        expectEqual(driver.disableCalls, 0)
        expectNil(store.record)
    }

    @MainActor func testFailedJournalClearKeepsRecoveryRetryable() async throws {
        let driver = FakeDriver()
        let store = MemoryStore()
        let controller = try DisplaySwitchController(driver: driver, store: store)
        try await controller.turnOff(selection: .automatic)
        store.failClear = true
        do { try await controller.restore(); fail("Expected error") }
        catch { }
        expectNotNil(controller.recovery)
        expectFalse(controller.isBusy)
        store.failClear = false
        try await controller.restore()
        expectNil(controller.recovery)
    }
}
