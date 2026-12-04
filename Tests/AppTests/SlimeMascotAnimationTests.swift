import SwiftUI
import Testing
@testable import MacHelper

/// Deterministic frame-by-frame animation verification for `SlimeMascot`:
/// every reaction, mood, hop cycle, priority tie-break, and Reduce Motion freeze
/// is checked against grid bounds and pixel invariants without wall-clock sleeps.
@Suite("SlimeMascot animations")
@MainActor
struct SlimeMascotAnimationTests {
    @Test func hopFramesStartWithCrouchReachApexAndReturnToRest() {
        for height in [2, 3] {
            let frames = SlimePose.hopFrames(height: height)
            #expect(frames.count >= 5)
            #expect(frames.first?.jump == 0 && frames.first?.squash == 1,
                    "hop(height: \(height)) must anticipate with a crouch")
            #expect(frames.map(\.jump).max() == height,
                    "hop(height: \(height)) must reach its target apex")
            #expect(frames.last?.jump == 0 && frames.last?.squash == 0,
                    "hop(height: \(height)) must settle cleanly on the ground")
            #expect(SlimePose.hop(-1, height: height) == (0, 0))
            #expect(SlimePose.hop(frames.count + 5, height: height) == (0, 0))
        }
    }

    @Test func everyReactionRendersWithinGridBoundsAndNeverDropsBody() {
        for reaction in MascotReaction.allCases {
            let totalFrames = reaction.durationFrames + 4
            for frame in 0..<totalFrames {
                let mood = SlimeMascot.Mood(level: .good, reaction: reaction)
                let pose = SlimePose.make(mood: mood, frame: frame, tappedAt: nil, frequency: .normal, reduceMotion: false)
                assertValidRender(pose, context: "system reaction \(reaction.rawValue) frame \(frame)")
            }

            // Also test as a finite user interaction starting at frame 4 and expiring cleanly.
            let interaction = MascotInteraction(reaction: reaction, startedAt: 4, shift: 2, look: 1)
            for frame in 4..<(4 + reaction.durationFrames) {
                let pose = SlimePose.make(mood: .init(), frame: frame, tappedAt: nil, interaction: interaction, frequency: .normal, reduceMotion: false)
                assertValidRender(pose, context: "interaction \(reaction.rawValue) frame \(frame)")
            }
            let expiredFrame = 4 + reaction.durationFrames
            let expiredPose = SlimePose.make(mood: .init(), frame: expiredFrame, tappedAt: nil, interaction: interaction, frequency: .normal, reduceMotion: false)
            let baselinePose = SlimePose.make(mood: .init(), frame: expiredFrame, tappedAt: nil, interaction: nil, frequency: .normal, reduceMotion: false)
            #expect(expiredPose == baselinePose,
                    "interaction \(reaction.rawValue) must return to baseline pose once durationFrames elapses")
        }
    }

    @Test func everyBaselineMoodAndSignAnimationRendersCleanly() {
        let moods: [SlimeMascot.Mood] = [
            .init(level: .good, holdsSign: false, sleepy: false),
            .init(level: .good, holdsSign: false, sleepy: true),
            .init(level: .attention, holdsSign: false, sleepy: false),
            .init(level: .attention, holdsSign: true, sleepy: false),
            .init(level: .critical, holdsSign: false, sleepy: false),
            .init(level: .critical, holdsSign: true, sleepy: false),
        ]
        for mood in moods {
            for frame in [0, 1, 5, 16, 35, 60, 79] {
                let pose = SlimePose.make(mood: mood, frame: frame, tappedAt: nil, frequency: .normal, reduceMotion: false)
                assertValidRender(pose, context: "mood \(mood) frame \(frame)")
                if mood.holdsSign {
                    #expect(pose.sign != nil, "holdsSign mood must keep the sign attached at frame \(frame)")
                }
            }
        }
    }

    @Test func mascotSkipsFrameWorkWhenItCannotBeSeenChanging() {
        #expect(SlimeView.shouldRedraw(reduceMotion: false, isVisible: true, isOccluded: false))
        #expect(!SlimeView.shouldRedraw(reduceMotion: true, isVisible: true, isOccluded: false))
        #expect(!SlimeView.shouldRedraw(reduceMotion: false, isVisible: false, isOccluded: false))
        #expect(!SlimeView.shouldRedraw(reduceMotion: false, isVisible: true, isOccluded: true))
    }

    @Test func reactionPriorityResolvesDeterministically() {
        // High-priority system event (helperDisconnected: 90) overrides low-priority interaction (hovered: 30).
        let systemWins = SlimePose.make(
            mood: .init(level: .critical, reaction: .helperDisconnected),
            frame: 10,
            tappedAt: nil,
            interaction: MascotInteraction(reaction: .hovered, startedAt: 8, look: 1),
            reduceMotion: false
        )
        #expect(systemWins.eyes == .dizzy)
        #expect(systemWins.sweat != nil)

        // High-priority interaction (doubleTap: 65) overrides low-priority system event (cleanupFinished: 25).
        let interactionWins = SlimePose.make(
            mood: .init(level: .good, reaction: .cleanupFinished),
            frame: 10,
            tappedAt: nil,
            interaction: MascotInteraction(reaction: .doubleTap, startedAt: 8),
            reduceMotion: false
        )
        #expect(interactionWins.eyes == .wide)
    }

    @Test func reduceMotionFreezesDisplacementAndFrameVariance() {
        let sampleFrames = [0, 3, 7, 15, 23]

        for reaction in MascotReaction.allCases {
            let mood = SlimeMascot.Mood(level: .good, reaction: reaction)
            let poses = sampleFrames.map {
                SlimePose.make(mood: mood, frame: $0, tappedAt: nil, frequency: .lively, reduceMotion: true)
            }
            for pose in poses {
                #expect(pose.jump == 0, "Reduce Motion must freeze jump for \(reaction.rawValue)")
                #expect(pose.shift == 0, "Reduce Motion must freeze shift for \(reaction.rawValue)")
            }
            #expect(Set(poses).count == 1,
                    "Reduce Motion must keep \(reaction.rawValue) static across frames")
        }

        let baselineMoods: [SlimeMascot.Mood] = [
            .init(level: .good),
            .init(level: .good, sleepy: true),
            .init(level: .attention, holdsSign: true),
            .init(level: .critical),
        ]
        for mood in baselineMoods {
            let poses = sampleFrames.map {
                SlimePose.make(mood: mood, frame: $0, tappedAt: nil, frequency: .lively, reduceMotion: true)
            }
            #expect(Set(poses).count == 1,
                    "Reduce Motion must keep baseline mood \(mood) static across frames")
        }
    }

    // MARK: - Helpers

    private func assertValidRender(_ pose: SlimePose, context: String) {
        var pixelCount = 0
        SlimeRenderer.paint(pose) { x, y, _ in
            #expect(x >= 0 && x < SlimeMascot.columns, "\(context): x=\(x) out of bounds")
            #expect(y >= 0 && y < SlimeMascot.rows, "\(context): y=\(y) out of bounds")
            pixelCount += 1
        }
        #expect(pixelCount >= 80, "\(context): rendered too few cells (\(pixelCount))")
    }
}
