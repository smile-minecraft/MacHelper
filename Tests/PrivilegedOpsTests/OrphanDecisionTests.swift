import Testing
@testable import PrivilegedOps

@Suite struct OrphanDecisionTests {
    /// Five consecutive misses and five minutes, the thresholds the Helper ships with.
    private let thresholds = OrphanDecision.Thresholds(consecutiveMisses: 5, gracePeriod: .seconds(300))

    @Test func defaultsAreFiveMissesAndFiveMinutes() {
        let defaults = OrphanDecision.Thresholds()
        #expect(defaults.consecutiveMisses == 5)
        #expect(defaults.gracePeriod == .seconds(300))
    }

    @Test func shortAbsenceDoesNotTrigger() {
        var decision = OrphanDecision(thresholds: thresholds)
        // Four checks a minute apart: an update swapping the bundle looks exactly like this.
        for minute in 0..<4 {
            #expect(decision.record(present: false, at: .seconds(60 * minute)) == .keepRunning)
        }
        #expect(decision.consecutiveMisses == 4)
        #expect(!decision.isOrphaned)
    }

    @Test func enoughMissesWithoutEnoughTimeDoesNotTrigger() {
        var decision = OrphanDecision(thresholds: thresholds)
        // Six misses one second apart: the count is met, the grace period is not.
        for second in 0..<6 {
            #expect(decision.record(present: false, at: .seconds(second)) == .keepRunning)
        }
        #expect(decision.consecutiveMisses == 6)
        #expect(!decision.isOrphaned)
    }

    @Test func enoughTimeWithoutEnoughMissesDoesNotTrigger() {
        var decision = OrphanDecision(thresholds: thresholds)
        #expect(decision.record(present: false, at: .seconds(0)) == .keepRunning)
        #expect(decision.record(present: false, at: .seconds(600)) == .keepRunning)
        #expect(decision.record(present: false, at: .seconds(1200)) == .keepRunning)
        #expect(decision.consecutiveMisses == 3)
        #expect(!decision.isOrphaned)
    }

    @Test func sustainedAbsenceTriggers() {
        var decision = OrphanDecision(thresholds: thresholds)
        var verdict = OrphanDecision.Verdict.keepRunning
        // The shipped cadence: one check a minute.
        for minute in 0...5 {
            verdict = decision.record(present: false, at: .seconds(60 * minute))
        }
        #expect(verdict == .orphaned)
        #expect(decision.isOrphaned)
    }

    @Test func returningAppResetsStreakAndGracePeriod() {
        var decision = OrphanDecision(thresholds: thresholds)
        for minute in 0...4 {
            #expect(decision.record(present: false, at: .seconds(60 * minute)) == .keepRunning)
        }
        #expect(decision.record(present: true, at: .seconds(300)) == .keepRunning)
        #expect(decision.consecutiveMisses == 0)
        #expect(decision.firstMissAt == nil)

        // A fresh streak starts from zero, so long after the first absence it still needs five
        // misses of its own.
        #expect(decision.record(present: false, at: .seconds(360)) == .keepRunning)
        #expect(decision.consecutiveMisses == 1)
        #expect(decision.record(present: false, at: .seconds(900)) == .keepRunning)
        #expect(!decision.isOrphaned)
    }

    @Test func verdictLatchesOnceTheFansAreGivenBack() {
        var decision = OrphanDecision(thresholds: thresholds)
        for minute in 0...5 {
            decision.record(present: false, at: .seconds(60 * minute))
        }
        #expect(decision.record(present: true, at: .seconds(420)) == .orphaned)
    }

    @Test func clockGoingBackwardsDoesNotSatisfyTheGracePeriod() {
        var decision = OrphanDecision(thresholds: thresholds)
        for _ in 0..<6 {
            #expect(decision.record(present: false, at: .seconds(600)) == .keepRunning)
        }
        // A timestamp below the first miss counts as no elapsed time.
        #expect(decision.record(present: false, at: .seconds(100)) == .keepRunning)
        #expect(!decision.isOrphaned)
    }

    @Test func unmountedExternalVolumeKeepsSettings() {
        let action = OrphanSettingsPolicy.action(appAt: "/Volumes/Samsung T7/MacHelper.app") { _ in false }
        #expect(action == .keep)
    }

    @Test func mountedExternalVolumeRemovesSettings() {
        var asked: [String] = []
        let action = OrphanSettingsPolicy.action(appAt: "/Volumes/Samsung T7/MacHelper.app") { mountPoint in
            asked.append(mountPoint)
            return true
        }
        #expect(action == .remove)
        #expect(asked == ["/Volumes/Samsung T7"])
    }

    @Test func internalDiskRemovesSettings() {
        // The boot disk is always there, so a missing bundle means the app was deleted.
        var asked = 0
        let action = OrphanSettingsPolicy.action(appAt: "/Applications/MacHelper.app") { _ in
            asked += 1
            return false
        }
        #expect(action == .remove)
        #expect(asked == 0, "the boot disk is never asked about")
    }

    @Test func volumeMountPointOnlyForAppsBelowVolumes() {
        #expect(OrphanSettingsPolicy.volumeMountPoint(ofAppAt: "/Volumes/Data/MacHelper.app") == "/Volumes/Data")
        #expect(OrphanSettingsPolicy.volumeMountPoint(ofAppAt: "/Volumes/Data/Apps/MacHelper.app") == "/Volumes/Data")
        #expect(OrphanSettingsPolicy.volumeMountPoint(ofAppAt: "/Volumes/Data") == nil)
        #expect(OrphanSettingsPolicy.volumeMountPoint(ofAppAt: "/Volumes/") == nil)
        #expect(OrphanSettingsPolicy.volumeMountPoint(ofAppAt: "/Volumes//MacHelper.app") == nil)
        #expect(OrphanSettingsPolicy.volumeMountPoint(ofAppAt: "/Applications/MacHelper.app") == nil)
        #expect(OrphanSettingsPolicy.volumeMountPoint(ofAppAt: "MacHelper.app") == nil)
    }
}

/// The check that decides whether the Helper may leave. Every case where the SMC did not plainly
/// say "firmware control" has to come back negative, because a false positive exits with the fans
/// still held.
@Suite struct OrphanFanModesTests {
    @Test func unreadableModeKeyIsNotEvidenceOfHandover() {
        // The bug this exists for: the write was ignored and the read failed. Not a handover.
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [nil]))
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [0, nil]))
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [nil, 0]))
    }

    @Test func fanStillInManualModeFailsTheCheck() {
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [1]))
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [0, 1]))
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [1, 0]))
        // Anything other than a clean 0 is manual, including the odd values some firmware leaves.
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [2]))
    }

    @Test func everyFanReadingZeroConfirmsTheHandover() {
        #expect(OrphanFanModes.allFirmwareControlled(modeValues: [0]))
        #expect(OrphanFanModes.allFirmwareControlled(modeValues: [0, 0]))
        #expect(OrphanFanModes.allFirmwareControlled(modeValues: [0, 0, 0]))
    }

    @Test func noFansMeansNothingLeftToHandBack() {
        // A Mac whose fans cannot be controlled must not sit in the retry loop forever.
        #expect(OrphanFanModes.allFirmwareControlled(modeValues: []))
        #expect(OrphanFanModes.allFirmwareControlled(forceBitmask: nil, fanCount: 0))
        #expect(OrphanFanModes.allFirmwareControlled(forceBitmask: 0, fanCount: 0))
    }

    @Test func bitmaskStillSetFailsTheCheck() {
        #expect(OrphanFanModes.allFirmwareControlled(forceBitmask: 0, fanCount: 1))
        #expect(OrphanFanModes.allFirmwareControlled(forceBitmask: 0, fanCount: 3))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: 1, fanCount: 1))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: 1, fanCount: 3))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: 4, fanCount: 3))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: 0b111, fanCount: 3))
        // Bits above the fans this Mac has belong to no fan and must not keep the Helper alive.
        #expect(OrphanFanModes.allFirmwareControlled(forceBitmask: 0b1000, fanCount: 3))
    }

    @Test func unreadableBitmaskFailsTheCheck() {
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: nil, fanCount: 1))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: nil, fanCount: 4))
        // A mask that is not a whole non-negative number is not a mask.
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: 0.5, fanCount: 2))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: -1, fanCount: 2))
        // More fans than a 64-bit mask can hold cannot be confirmed by one.
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: 0, fanCount: 65))
    }

    @Test func nonFiniteValuesFailTheCheck() {
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [.nan]))
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [0, .nan]))
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [.infinity]))
        #expect(!OrphanFanModes.allFirmwareControlled(modeValues: [-.infinity, 0]))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: .nan, fanCount: 2))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: .infinity, fanCount: 2))
        #expect(!OrphanFanModes.allFirmwareControlled(forceBitmask: 1e300, fanCount: 2))
    }
}
