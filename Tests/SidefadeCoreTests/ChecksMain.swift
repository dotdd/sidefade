import Foundation

// A dependency-free runner: XCTest isn't bundled with the standalone Command Line Tools.
@MainActor private var failures = 0
@MainActor func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
    failures += 1
    print("FAIL \(file):\(line): \(message)")
}
@MainActor func expectEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
    if actual != expected { fail("Expected \(expected), got \(actual)", file: file, line: line) }
}
@MainActor func expectNil<T>(_ actual: T?, file: StaticString = #filePath, line: UInt = #line) {
    if actual != nil { fail("Expected nil", file: file, line: line) }
}
@MainActor func expectNotNil<T>(_ actual: T?, file: StaticString = #filePath, line: UInt = #line) {
    if actual == nil { fail("Expected a value", file: file, line: line) }
}
@MainActor func expectFalse(_ actual: Bool, file: StaticString = #filePath, line: UInt = #line) {
    expectEqual(actual, false, file: file, line: line)
}
@MainActor func expectThrows(_ operation: @autoclosure () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
    do { try operation(); fail("Expected an error", file: file, line: line) } catch { }
}
@MainActor func expectNoThrow(_ operation: @autoclosure () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
    do { try operation() } catch { fail(error.localizedDescription, file: file, line: line) }
}

@main struct ChecksMain {
    @MainActor static func main() async {
        let policy = DisplayPolicyTests()
        let controller = ControllerTests()
        let brightness = BrightnessTests()
        let smoothing = SmoothingTests()
        let checks: [(String, @MainActor () async throws -> Void)] = [
            ("Persist recovery files and reject corrupt records", policy.testRecoveryFileRoundTripAndCorruption),
            ("Automatically choose one non-primary external display in either orientation", { policy.testDetectsOnlySecondaryExternalDisplayRegardlessOfOrientation() }),
            ("Never fall back from a missing saved target", { policy.testMissingSavedDisplayNeverFallsBackToAnotherMonitor() }),
            ("Require a shortcut choice when multiple non-primary external displays are connected", { policy.testMultipleSecondaryDisplaysRequireExplicitSelection() }),
            ("Protect main, built-in, last, missing and mirrored displays", { policy.testMainBuiltInOnlyAndMirroredDisplaysAreProtected() }),
            ("Journal before disable and clear after restore", controller.testJournalWrittenBeforeDisplayChangesAndRemovedAfterRestore),
            ("Do not disable when journal cannot be saved", controller.testCannotDisableIfRecoveryCannotBeSaved),
            ("Roll back a partially applied change", controller.testPartialDisableFailureRollsBack),
            ("Recover after failed rollback and relaunch", controller.testFailedRollbackRetainsRecoveryForRelaunch),
            ("Prevent a second disable while recovery is pending", controller.testPendingRecoveryPreventsTurningOffAnotherDisplay),
            ("Leave hardware untouched when API is unsupported", controller.testUnsupportedAPILeavesHardwareAndJournalUntouched),
            ("Keep recovery retryable after journal cleanup failure", controller.testFailedJournalClearKeepsRecoveryRetryable),
            ("Match absolute brightness and correct follower drift", brightness.testAbsoluteMatchingAndDriftCorrection),
            ("Sync manual changes across selected followers only", brightness.testMultipleFollowersPropagateManualChangesAndLeaveUnselectedDisplayAlone),
            ("Sync the remaining follower while one display is offline", brightness.testOfflineFollowerDoesNotPauseRemainingDisplay),
            ("Follow small changes to the primary without writing back to it", brightness.testSmallPrimaryChangesAreNotMistakenForManualFollowerInput),
            ("Keep other followers syncing and restore a deselected sensor", brightness.testFailedFollowerDoesNotPreventOtherWritesAndDeselectRestoresItsSensor),
            ("Migrate saved preferences and keep the display choices independent", brightness.testSavedShortcutAndBrightnessSelectionsAreIndependent),
            ("Use only the primary sensor and restore follower settings", brightness.testOnlyFollowerSensorDisabledAndOriginalSettingRestored),
            ("Preserve an originally disabled follower sensor", brightness.testOriginallyDisabledSensorStaysDisabledAfterStopping),
            ("Don't change brightness without a saved sensor setting", brightness.testJournalFailurePreventsSensorAndBrightnessWrites),
            ("Reject invalid source brightness without writing zero", brightness.testInvalidSourceLeavesFollowerBrightnessAlone),
            ("Pause while a display is off, unplugged or mirrored", brightness.testPausedAndMissingFollowerNeverReceiveWrites),
            ("Preserve sensor recovery across relaunch", brightness.testRelaunchKeepsOriginalSensorSnapshot),
            ("Recover sensor settings after display IDs change", brightness.testReconnectRestoresSensorByUUIDWithNewDisplayID),
            ("Restore the new primary sensor before following it", brightness.testPrimaryChangeRestoresNewPrimarySensorBeforeReadingIt),
            ("Keep failed brightness and sensor changes recoverable", brightness.testWriteAndRestorationFailuresPreserveRecovery),
            ("Round-trip brightness recovery files", brightness.testFileRecoveryRoundTrip),
            ("Sync manual follower changes without a feedback loop", brightness.testManualFollowerAdjustmentUpdatesPrimaryWithoutChangingSensors),
            ("Handle delayed manual writes and continued slider drags", brightness.testDelayedManualAcknowledgementDoesNotUndoAdjustmentOrEcho),
            ("Don't echo an unconfirmed follower write to the primary", brightness.testUnconfirmedFollowerWriteIsNotMistakenForManualInput),
            ("Don't echo intermediate animation values to the primary", brightness.testAnimatedFollowerReadbacksNeverEchoToPrimary),
            ("Keep the acknowledgement window when polling faster", brightness.testFasterPollingStillAllowsDelayedManualAcknowledgement),
            ("Don't mistake a reenabled sensor for manual input", brightness.testReenabledFollowerSensorIsNeverForwardedAsManualInput),
            ("Ease brightness monotonically and settle exactly", smoothing.testBrightnessEasesMonotonicallyAndSettlesExactly),
            ("Retarget moving brightness goals without jumps", smoothing.testChangingGoalRetargetsWithoutJumpOrOldQueuedWrites),
            ("Don't restart repeated goals; cancel pending writes", smoothing.testRepeatedGoalDoesNotRestartAndCancellationStopsWrites),
            ("Preserve immediate native manual input on the primary", smoothing.testManualPrimaryChangesUseTheManualWritePath),
            ("Surface animation errors and stop writing", smoothing.testFailedAnimationStopsAndSurfacesItsError)
        ]
        for (name, check) in checks {
            let before = failures
            do { try await check() } catch { fail("\(name): \(error.localizedDescription)") }
            if failures == before { print("PASS \(name)") }
        }
        print("\(checks.count) checks, \(failures) failures")
        if failures > 0 { exit(1) }
    }
}
