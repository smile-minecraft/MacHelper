import AppKit
import Foundation
@testable import MacHelper
import SwiftUI
import Testing

/// What the feature pages promise about motion, checked without a window and without waiting.
///
/// Two kinds of check live here.
///
/// **Markers.** Every page transition comes from a `Motion` marker, and each marker is asked both
/// ways. With `reduced: true` the answer must carry no offset at all — a fade moves nothing, which
/// is the whole point of Reduce Motion — and with `reduced: false` it must keep the movement the
/// page was designed with, otherwise the pages lost their transitions instead of fixing them. The
/// flag is a parameter, so nothing here depends on the Reduce Motion setting of the machine that
/// runs the tests, and nothing here samples frames: a `TransitionKind` is what the transition is.
///
/// **Wiring.** The reviews found three shapes where the right marker sat on the wrong view: a
/// transition on a container that is never inserted (so it never plays), and the same change
/// animated twice. Those are properties of the source, so they are read out of the source.
///
/// The measured before/after numbers for the conditional-row shape live in
/// `FeaturePagesMotionBeforeAfterTests`.
@Suite("Feature pages motion", .serialized)
@MainActor
struct FeaturePagesMotionTests {

    // MARK: - Markers

    /// Every transition these pages use drops its offset with Reduce Motion and keeps it without.
    @Test func featurePageTransitionsDropTheirOffsetWithReduceMotion() {
        #expect(StartupView.paneKind(reduced: true) == .identity,
                "a Startup pane is a whole page state: with Reduce Motion it changes in one step, no fade, no rise")
        #expect(StartupView.paneKind(reduced: false) == .pageIn(10))

        #expect(CableSpecStrip.replacesInPlaceKind(reduced: true) == .opacityOnly)
        #expect(CableSpecStrip.replacesInPlaceKind(reduced: false) == .verticalRise(4))

        #expect(Motion.stateSwapKind(reduced: true) == .opacityOnly,
                "the conditional rows of the settings and detail pages must not move")
        #expect(Motion.swapKind(reduced: true) == .opacityOnly)
        #expect(Motion.pageInKind(reduced: true) == .identity,
                "a whole-page entrance is already opaque: with Reduce Motion there is nothing left to animate")
        #expect(Motion.bottomBarKind(reduced: true) == .opacityOnly)
    }

    /// The same markers still move in the standard look: a page that silently degraded to a fade
    /// everywhere would have lost its transitions rather than fixed them.
    @Test func featurePageTransitionsStillMoveWithoutReduceMotion() {
        #expect(Motion.stateSwapKind(reduced: false) == .verticalRise(4))
        #expect(Motion.swapKind(reduced: false) == .verticalRise(6))
        #expect(Motion.pageInKind(reduced: false) == .pageIn(10))
        #expect(Motion.bottomBarKind(reduced: false) == .moveFromBottom)
    }

    /// The horizontal onboarding page change: 36 pt in the reading direction, nothing at all with
    /// Reduce Motion.
    @Test func onboardingPageChangeKeepsItsDirectionOnlyWhenMotionIsAllowed() {
        #expect(OnboardingFlowView.pageChange(reduced: true, forward: true) == .fade)
        #expect(OnboardingFlowView.pageChange(reduced: true, forward: false) == .fade)
        #expect(OnboardingFlowView.pageChange(reduced: false, forward: true) == .slide(forward: true))
        #expect(OnboardingFlowView.pageChange(reduced: false, forward: false) == .slide(forward: false))
    }

    /// The tooltip inside a chart belongs to the pointer, so it takes the shortest curve; the state
    /// curve it uses for its appearance is a fade under Reduce Motion (a fade is not motion).
    @Test func tooltipAndStateCurvesUseTheSharedTokens() {
        #expect(Motion.hover == .easeOut(duration: 0.16))
        #expect(Motion.stateChange(reduced: true) == Motion.fade)
        #expect(Motion.stateChange(reduced: false) != Motion.fade)
    }

    /// A permission row expands on one curve: the chevron and the three facts it reveals must not
    /// be driven by two different animations.
    @Test func permissionRowExpandsOnOneCurve() {
        #expect(PermissionRow.expandAnimation(reduced: true) == Motion.stateChange(reduced: true))
        #expect(PermissionRow.expandAnimation(reduced: false) == Motion.stateChange(reduced: false))
    }

    // MARK: - Wiring

    /// The welcome guide's page change belongs to the view: the model only moves the step, and the
    /// view's `.animatesStateChanges` plays it. A `withAnimation` inside the model added a second
    /// transaction on top of that one.
    @Test func onboardingModelLeavesThePageAnimationToTheView() throws {
        let lines = try FeaturePagesSource.lines(of: "Onboarding/OnboardingFlowModel.swift")
        #expect(!lines.contains { $0.contains("withAnimation(") },
                "OnboardingFlowModel must not animate on its own; OnboardingFlowView owns the page change")
        #expect(FeaturePagesSource.index(of: "func move(to target: OnboardingStep)", in: lines) != nil,
                "the navigation entry point the view animates around moved")
    }

    /// The cable header's three states — refresh spinner, Live pill, nothing — must be three
    /// different values. A merged `refreshing || isMonitoring` keeps its value when the pill
    /// replaces the spinner, so that change was the one that never animated.
    @Test func cableHeaderStatusSeparatesItsThreeStates() {
        let spinner = CableView.statusKey(refreshing: true, isMonitoring: true)
        let live = CableView.statusKey(refreshing: false, isMonitoring: true)
        let idle = CableView.statusKey(refreshing: false, isMonitoring: false)
        #expect(Set([spinner, live, idle]).count == 3,
                "the header must tell the spinner (\(spinner)), the Live pill (\(live)) and neither (\(idle)) apart")
        #expect(CableView.statusKey(refreshing: true, isMonitoring: false) == spinner,
                "a refresh before the port is being watched is the same state: the spinner")
    }

    /// A security row's state word is the only thing that changes: animating the whole row also
    /// cross-faded the title, the guard symbol and the detail line, which read as a double
    /// animation.
    @Test func securityRowAnimatesOnlyItsStateWord() throws {
        let lines = try FeaturePagesSource.lines(of: "Health/SecuritySection.swift")
        let animated = lines.indices.filter { lines[$0].contains(".animatesTextChanges(text.state)") }
        #expect(animated.count == 1, "the state word must be animated once, not \(animated.count) times")
        let stateText = try #require(FeaturePagesSource.index(of: "Text(text.state)", in: lines))
        let detail = try #require(FeaturePagesSource.index(of: "Text(text.detail)", in: lines))
        let target = try #require(animated.first)
        #expect(target > stateText && target < detail,
                "`.animatesTextChanges` must sit on the state Text, not on the row or the summary line")
    }

    /// A transition only plays when it is attached to the view that is inserted. Both places that
    /// were reviewed attached it to the stack that stays on screen, so the card hard-cut instead.
    @Test func recoveryBannerAndTooltipAttachTheirTransitionToTheConditionalView() throws {
        #expect(try FeaturePagesSource.isInside(
            block: "if monitor.shouldShowBanner {",
            needle: ".transition(",
            file: "Shell/HelperRecoveryBanner.swift"
        ), "HelperRecoveryBanner must put its transition on the card, not on the stack that never leaves")

        #expect(try FeaturePagesSource.isInside(
            block: "if let info = model.hover, let p = point {",
            needle: ".transition(",
            file: "Disk/DiskCharts.swift"
        ), "TooltipLayer must put its transition on the tooltip, not on the stack that never leaves")
    }
}

// MARK: - Reading the source

/// Reads the checkout's `App/` sources so a rule about where a modifier sits can be checked
/// instead of described. Only line-level facts are used: no parser, no brace counting.
enum FeaturePagesSource {
    static let app = URL(filePath: #filePath)
        .deletingLastPathComponent()   // Tests/AppTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // repository root
        .appending(path: "App")

    static func lines(of path: String) throws -> [String] {
        try String(contentsOf: app.appending(path: path), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    static func index(of needle: String, in lines: [String], after: Int = 0) -> Int? {
        guard after < lines.count else { return nil }
        return (after..<lines.count).first { lines[$0].contains(needle) }
    }

    /// Whether `needle` is written inside the block `opener` starts: more indented than the opening
    /// line, and before the line that closes it.
    static func isInside(block opener: String, needle: String, file: String) throws -> Bool {
        let lines = try lines(of: file)
        guard let start = index(of: opener, in: lines) else { return false }
        let body = indentation(of: lines[start])
        for position in lines.indices where position > start {
            let line = lines[position]
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(needle) { return true }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "}" && indentation(of: line) == body { return false }
        }
        return false
    }

    static func indentation(of line: String) -> Int {
        line.prefix { $0 == " " }.count
    }
}
