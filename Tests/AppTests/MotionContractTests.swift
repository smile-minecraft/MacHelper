import SwiftUI
import Testing
@testable import MacHelper

/// Verifies MacHelper's motion design contracts across normal mode, Reduce Motion, and the Pixel theme.
@Suite("Motion contracts")
@MainActor
struct MotionContractTests {
    @Test func normalModeEnablesAllMovementCurvesAndTransitions() {
        #expect(Motion.standard(reduced: false) != nil)
        #expect(Motion.snappy(reduced: false) != nil)
        #expect(Motion.press(reduced: false) != nil)
        #expect(Motion.meter(0.4, reduced: false, isPixel: false) != nil)

        #expect(Motion.bottomBarKind(reduced: false) == .moveFromBottom)
        #expect(Motion.swapKind(reduced: false) == .verticalRise(6))
        #expect(Motion.stateSwapKind(reduced: false) == .verticalRise(4))
        #expect(Motion.pageInKind(reduced: false) == .pageIn(10))
    }

    @Test func reduceMotionDropsAllMovementWhileKeepingFades() {
        #expect(Motion.standard(reduced: true) == nil)
        #expect(Motion.snappy(reduced: true) == nil)
        #expect(Motion.press(reduced: true) == nil)
        #expect(Motion.meter(0.4, reduced: true, isPixel: false) == nil)
        #expect(Motion.meter(0.4, reduced: true, isPixel: true) == nil)

        // Plain opacity fades remain active so hover and state changes still read clearly.
        #expect(Motion.stateChange(reduced: true) == Motion.fade)
        #expect(Motion.pageSwitch(reduced: true) == .easeOut(duration: 0.15))

        // Every transition degrades to opacity-only (no translation or slide).
        #expect(Motion.bottomBarKind(reduced: true) == .opacityOnly)
        #expect(Motion.swapKind(reduced: true) == .opacityOnly)
        #expect(Motion.stateSwapKind(reduced: true) == .opacityOnly)
        #expect(Motion.pageInKind(reduced: true) == .opacityOnly)
    }

    @Test func pixelThemeDisablesMeterInterpolationEvenWithoutReduceMotion() {
        #expect(Motion.meter(0.35, reduced: false, isPixel: true) == nil)
        #expect(Motion.meter(0.5, reduced: false, isPixel: true) == nil)
        #expect(Motion.meter(0.5, reduced: false, isPixel: false) != nil)
    }

    @Test func environmentAnimatesReadingsDefaultsToTrue() {
        let env = EnvironmentValues()
        #expect(env.animatesReadings)
    }
}
