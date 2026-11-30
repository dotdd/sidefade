import Foundation
@testable import SidefadeCore

@MainActor private final class RampDriver: BrightnessDriving {
    let isSupported = true
    var values: [UInt32: Float] = [1: 0.8, 2: 0.8]
    var writes: [Float] = []
    var manualWrites: [Float] = []
    var failWrite = false
    func brightness(of display: Display) throws -> Float { values[display.id]! }
    func setBrightness(_ value: Float, on display: Display) throws {
        if failWrite { throw SidefadeError.message("Display disconnected") }
        writes.append(value)
        values[display.id] = value
    }
    func forwardManualBrightness(_ value: Float, to primary: Display) throws {
        manualWrites.append(value)
        values[primary.id] = value
    }
    func automaticBrightness(of display: Display) throws -> Bool? { nil }
    func setAutomaticBrightness(_ enabled: Bool, on display: Display) throws {}
}

@MainActor final class SmoothingTests {
    private var follower: Display {
        Display(id: 2, uuid: "portrait", name: "Studio Display", isMain: false,
                isBuiltIn: false, isPortrait: true, isMirrored: false)
    }

    func testBrightnessEasesMonotonicallyAndSettlesExactly() throws {
        let hardware = RampDriver()
        var time: TimeInterval = 0
        let driver = SmoothedBrightnessDriver(driver: hardware, automaticallySchedule: false, clock: { time })
        try driver.setBrightness(0.2, on: follower)
        expectEqual(hardware.values[2], 0.8) // Enqueueing must not jump to the goal.
        for _ in 0..<50 { time += 0.02; driver.advanceTransitions() }
        expectEqual(hardware.values[2], 0.2)
        expectNotNil(hardware.writes.first)
        expectEqual((hardware.writes.first ?? 0) > 0.2, true)
        expectEqual((hardware.writes.first ?? 1) < 0.8, true)
        expectEqual(zip(hardware.writes, hardware.writes.dropFirst()).allSatisfy { $1 <= $0 }, true)
        let count = hardware.writes.count
        for _ in 0..<50 { time += 0.02; driver.advanceTransitions() }
        expectEqual(hardware.writes.count, count) // No timer work after settling.
    }

    func testChangingGoalRetargetsWithoutJumpOrOldQueuedWrites() throws {
        let hardware = RampDriver()
        var time: TimeInterval = 0
        let driver = SmoothedBrightnessDriver(driver: hardware, automaticallySchedule: false, clock: { time })
        try driver.setBrightness(0.2, on: follower)
        for _ in 0..<4 { time += 0.02; driver.advanceTransitions() }
        let before = hardware.values[2]!
        try driver.setBrightness(0.9, on: follower)
        expectEqual(hardware.values[2], before)
        time += 0.02
        driver.advanceTransitions()
        expectEqual(hardware.values[2]! > before, true)
        expectEqual(hardware.values[2]! < 0.9, true)
        for _ in 0..<50 { time += 0.02; driver.advanceTransitions() }
        expectEqual(hardware.values[2], 0.9)
    }

    func testRepeatedGoalDoesNotRestartAndCancellationStopsWrites() throws {
        let hardware = RampDriver()
        var time: TimeInterval = 0
        let driver = SmoothedBrightnessDriver(driver: hardware, automaticallySchedule: false, clock: { time })
        for _ in 0..<50 {
            try driver.setBrightness(0.2, on: follower)
            time += 0.02
            driver.advanceTransitions()
        }
        expectEqual(hardware.values[2], 0.2)
        try driver.setBrightness(0.8, on: follower)
        time += 0.02
        driver.advanceTransitions()
        driver.cancelBrightnessTransitions()
        let count = hardware.writes.count
        for _ in 0..<50 { time += 0.02; driver.advanceTransitions() }
        expectEqual(hardware.writes.count, count)
    }

    func testManualPrimaryChangesUseTheManualWritePath() throws {
        let hardware = RampDriver()
        let time: TimeInterval = 0
        let driver = SmoothedBrightnessDriver(driver: hardware, automaticallySchedule: false, clock: { time })
        let primary = Display(id: 1, uuid: "main", name: "Studio Display", isMain: true,
                              isBuiltIn: false, isPortrait: false, isMirrored: false)
        try driver.forwardManualBrightness(0.3, to: primary)
        expectEqual(hardware.values[1], 0.3)
        expectEqual(hardware.writes.count, 0)
        expectEqual(hardware.manualWrites.count, 1)
    }

    func testFailedAnimationStopsAndSurfacesItsError() throws {
        let hardware = RampDriver()
        var time: TimeInterval = 0
        let driver = SmoothedBrightnessDriver(driver: hardware, automaticallySchedule: false, clock: { time })
        try driver.setBrightness(0.2, on: follower)
        hardware.failWrite = true
        time += 0.02
        driver.advanceTransitions()
        do { _ = try driver.brightness(of: follower); fail("Expected the write error") } catch {}
        expectEqual(hardware.values[2], 0.8)
        driver.cancelBrightnessTransitions()
        expectEqual(try driver.brightness(of: follower), 0.8)
    }
}
