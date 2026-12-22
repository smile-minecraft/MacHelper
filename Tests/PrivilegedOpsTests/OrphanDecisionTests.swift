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
