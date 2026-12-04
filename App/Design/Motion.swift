import AppKit
import SwiftUI

/// One set of timing curves for the whole interface, so every movement feels like the same app.
///
/// - `standard`: a page or a section changes what it shows (scan → results, a page switch).
/// - `snappy`: a selection moves (tabs, chips, a sliding highlight).
/// - `fade`: one version of an area replacing another in place.
/// - `hover` / `press`: pointer feedback; short enough that it never trails the pointer.
/// - `meter`: gauges gliding to a new reading.
///
/// With Reduce Motion everything that moves or scales is dropped; plain fades stay (they carry no
/// motion), so hover feedback still reads.
enum Motion {
    /// Semantic description of a transition so unit tests can assert Reduce Motion contracts
    /// without inspecting opaque `AnyTransition` internals.
    enum TransitionKind: Equatable {
        case opacityOnly
        case moveFromBottom
        case verticalRise(CGFloat)
        case pageIn(CGFloat)
        case identity

        var anyTransition: AnyTransition {
            switch self {
            case .opacityOnly:
                .opacity
            case .moveFromBottom:
                .move(edge: .bottom).combined(with: .opacity)
            case .verticalRise(let offset):
                .asymmetric(insertion: .opacity.combined(with: .offset(y: offset)), removal: .opacity)
            case .pageIn(let offset):
                // Opaque from the first frame: fading in from zero would show one empty frame
                // between the old page leaving and the new one arriving. Only the position moves,
                // and the old page leaves at once so two heavy trees are never composited.
                .asymmetric(insertion: .offset(y: offset), removal: .identity)
            case .identity:
                .identity
            }
        }

        /// Whether the incoming view already has its final opacity on the first frame. Page
        /// replacements must satisfy this; a row that fades in from zero is fine, a page is not.
        var insertionBeginsVisible: Bool {
            switch self {
            case .identity, .pageIn: true
            case .opacityOnly, .moveFromBottom, .verticalRise: false
            }
        }
    }

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Content swaps: critically damped, so nothing overshoots.
    static var standard: Animation? { standard(reduced: reduced) }
    static func standard(reduced: Bool) -> Animation? { reduced ? nil : .smooth(duration: 0.34) }

    /// Selection highlights: quick with a hint of follow-through.
    static var snappy: Animation? { snappy(reduced: reduced) }
    static func snappy(reduced: Bool) -> Animation? { reduced ? nil : .snappy(duration: 0.28, extraBounce: 0.04) }

    /// Cross-fades between two versions of the same area (another app picked, another chart
    /// type). Kept with Reduce Motion: nothing moves.
    static let fade: Animation = .easeInOut(duration: 0.2)

    /// A caption or row that appears, disappears or changes text because an option changed.
    /// Reduce Motion still fades; it only removes the movement.
    static var stateChange: Animation { stateChange(reduced: reduced) }
    static func stateChange(reduced: Bool) -> Animation { reduced ? fade : .smooth(duration: 0.34) }

    /// A footer bar that enters from the edge when a result list becomes actionable.
    static var bottomBar: AnyTransition { bottomBarKind(reduced: reduced).anyTransition }
    static func bottomBarKind(reduced: Bool) -> TransitionKind {
        reduced ? .opacityOnly : .moveFromBottom
    }

    /// The main window's page replacement: the old page leaves at once, the new one slides in
    /// already opaque, so no frame shows an empty detail column. With Reduce Motion the switch is a
    /// hard cut: a short fade here would still read as movement across two whole pages, and the
    /// page is already fully opaque on its first frame.
    static var pageSwitch: Animation? { pageSwitch(reduced: reduced) }
    static func pageSwitch(reduced: Bool) -> Animation? {
        reduced ? nil : .smooth(duration: 0.32)
    }

    /// A repeating placeholder shimmer. Callers pass Reduce Motion through so it stops when the
    /// setting changes while the placeholder is on screen.
    static func shimmer(duration: Double) -> Animation {
        .easeInOut(duration: duration).repeatForever(autoreverses: true)
    }
    static func shimmer(duration: Double, reduced: Bool) -> Animation? {
        reduced ? nil : shimmer(duration: duration)
    }
    /// A staggered first appearance. Callers skip it entirely with Reduce Motion.
    static func entrance(delay: Double) -> Animation { .smooth(duration: 0.4).delay(delay) }
    /// Gentle vertical bob for scanning art, driven by the render server. Never used with Reduce Motion.
    static func bob(reduced: Bool) -> Animation? {
        reduced ? nil : .easeInOut(duration: 0.6).repeatForever(autoreverses: true)
    }
    /// Color and opacity on hover. Kept with Reduce Motion: it is a fade, not a movement.
    static let hover: Animation = .easeOut(duration: 0.16)

    /// Press-down scale on buttons and tiles.
    static var press: Animation? { press(reduced: reduced) }
    static func press(reduced: Bool) -> Animation? { reduced ? nil : .spring(duration: 0.22, bounce: 0.2) }

    /// Pixel controls drop and rise with a hard, short curve and no bounce; no movement at all
    /// with Reduce Motion. Kept here rather than in the view so no timing is written twice.
    static var pixelPress: Animation? { pixelPress(reduced: reduced) }
    static func pixelPress(reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.06) }

    /// Gauges glide to a new value in the standard look, jump in the pixel look (it is drawn in
    /// whole blocks), and stand still with Reduce Motion.
    static func meter(_ duration: Double) -> Animation? {
        meter(duration, reduced: reduced, isPixel: ThemeStore.shared.isPixel)
    }
    static func meter(_ duration: Double, reduced: Bool, isPixel: Bool) -> Animation? {
        reduced || isPixel ? nil : .smooth(duration: duration)
    }

    /// One small piece of a page replacing another in place (a row, a caption, a tile): both
    /// versions cross-fade, the new one settling up a few points.
    ///
    /// Deliberately no scale. A scale re-rasterizes the whole subtree at a fractional size on
    /// every frame of the fade, and text drawn that way shimmers for as long as the animation
    /// runs. A whole page's states use `pageIn` instead.
    static var swap: AnyTransition { swapKind(reduced: reduced).anyTransition }
    static func swapKind(reduced: Bool) -> TransitionKind {
        reduced ? .opacityOnly : .verticalRise(6)
    }

    /// One conditional row or caption in a settings form. Short enough that the form never looks
    /// like it is sliding; Reduce Motion gets a plain cross-fade.
    static var stateSwap: AnyTransition { stateSwapKind(reduced: reduced).anyTransition }
    static func stateSwapKind(reduced: Bool) -> TransitionKind {
        reduced ? .opacityOnly : .verticalRise(4)
    }

    /// A whole page's content coming in: the window's page switch, and a page's own state swap
    /// (one-click start → scanning → results). The incoming page is already opaque and rises a few
    /// points into place; the old state leaves at once, so two heavy states (lists, charts, scroll
    /// views) are never composited on top of each other mid-transition. With Reduce Motion the page
    /// changes in one step: no fade from zero, no movement, no empty frame.
    static var pageIn: AnyTransition { pageInKind(reduced: reduced).anyTransition }
    static func pageInKind(reduced: Bool) -> TransitionKind {
        reduced ? .identity : .pageIn(10)
    }
}

extension EnvironmentValues {
    /// Whether gauges glide to new readings. The menu bar panel turns it off: its readings arrive
    /// every second, and redrawing a popover for half of every second cost about 30 % CPU with
    /// three rings on the CPU page (measured on a Release build). Gauges there jump instead.
    @Entry var animatesReadings = true
}

extension View {
    /// Animates whatever this view shows when `value` changes, with the shared content curve.
    /// Pair with `.transition(Motion.swap)` on the views that come and go.
    func animatesStates<V: Equatable>(_ value: V) -> some View {
        animation(Motion.standard, value: value)
    }

    /// Conditional settings rows and captions. Unlike `animatesStates`, this keeps a plain fade
    /// with Reduce Motion instead of turning the change into a hard cut.
    func animatesStateChanges<V: Equatable>(_ value: V) -> some View {
        animation(Motion.stateChange, value: value)
    }

    /// A caption whose wording changes with a setting: cross-fade the glyphs in place. Text identity
    /// must stay stable here, so this avoids `.id` / `.transition` (a replaced view cannot animate
    /// its own removal inside a Form row).
    func animatesTextChanges<V: Equatable>(_ value: V) -> some View {
        contentTransition(.opacity)
        .animation(Motion.stateChange, value: value)
    }
}
