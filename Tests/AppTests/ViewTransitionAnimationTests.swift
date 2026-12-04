import AppKit
@testable import CleanEngine
import Foundation
@testable import MacHelper
import Observation
import os
import QuartzCore
import SwiftUI
import Testing

/// Offscreen transition stability, zero-blank-frame, and deterministic Core Animation sampling tests.
@Suite("View transition & layer animations", .serialized)
@MainActor
struct ViewTransitionAnimationTests {
    @Test func uninstallSelectionTransitionNeverRendersBlankIntermediateFrame() async {
        let appA = makeApp(name: "Alpha", bundleID: "com.example.alpha", path: "/Applications/Alpha.app")
        let appB = makeApp(name: "Beta", bundleID: "com.example.beta", path: "/Applications/Beta.app")
        let releasePlan = DispatchSemaphore(value: 0)
        let loaderEntered = OSAllocatedUnfairLock(initialState: false)

        let model = UninstallModel(
            installedAppsLoader: { [appA, appB] },
            planLoader: { app, _, _ in
                loaderEntered.withLock { $0 = true }
                _ = releasePlan.wait(timeout: .now() + 2)
                return UninstallPlan(
                    schemaVersion: 1,
                    app: app,
                    items: [
                        UninstallItem(
                            path: app.path,
                            kind: .appBundle,
                            size: app.size,
                            selected: true,
                            evidence: .bundleID
                        ),
                    ],
                    systemItems: [],
                    kept: []
                )
            },
            helperStatusProvider: { false }
        )

        await model.loadApps()
        let host = OffscreenWindowHost(rootView: UninstallView(model: model), width: 960, height: 680)
        let initialPixels = host.distinctForegroundPixelCount()
        #expect(initialPixels > 50, "loaded UninstallView must render visible content (\(initialPixels) pixels)")

        // Trigger selection: loading must enter synchronously and never flash a blank frame.
        model.selectedAppID = appA.id
        #expect(model.loadingPlan)
        let loadingPixels = host.distinctForegroundPixelCount()
        #expect(loadingPixels > 50, "UninstallView must not drop into a blank frame while loading (\(loadingPixels) pixels)")
        #expect(!host.containsView(NSSplitView.self))

        #expect(await eventually { loaderEntered.withLock { $0 } })
        releasePlan.signal()
        #expect(await eventually { !model.loadingPlan && model.plan?.app.id == appA.id })

        let loadedPixels = host.distinctForegroundPixelCount()
        #expect(loadedPixels > 50, "UninstallView must remain visible after plan finishes loading (\(loadedPixels) pixels)")
        #expect(!host.containsView(NSSplitView.self))
    }

    @Test func pageInsertionKeepsContentVisibleOnTheFirstFrame() {
        let state = PageSwapProbeState()
        let host = OffscreenWindowHost(rootView: PageSwapProbe(state: state), width: 260, height: 180)
        let backgroundPixels = host.distinctForegroundPixelCount()
        #expect(backgroundPixels == 0, "probe background must be uniform before insertion (\(backgroundPixels))")

        state.show = true
        host.layout()
        let insertedPixels = host.distinctForegroundPixelCount()
        #expect(insertedPixels > 300,
                "a newly inserted page must be visible at once, not start from an empty frame (\(insertedPixels))")
    }

    @Test func optimizeViewIdleEntryRendersVisibleContentWithoutScrollView() {
        let model = OptimizeModel()
        let autoClean = AutoCleanModel(
            agent: TransitionStubAutoCleanAgent(),
            configURL: FileManager.default.temporaryDirectory.appending(path: "transition-opt-\(UUID().uuidString).json"),
            defaults: TestHost.defaults
        )
        let host = OffscreenWindowHost(rootView: OptimizeView(model: model, autoClean: autoClean), width: 960, height: 780)
        let pixels = host.distinctForegroundPixelCount()
        #expect(pixels > 50, "OptimizeView idle start screen must render visible content (\(pixels) pixels)")
        #expect(!host.containsView(NSScrollView.self),
                "tall OptimizeView start screen must not create an NSScrollView during page-in")
    }

    @Test func diskAnalysisViewIdleEntryRendersVisibleContent() {
        let model = DiskAnalysisModel()
        let host = OffscreenWindowHost(rootView: DiskAnalysisView(model: model), width: 960, height: 720)
        let pixels = host.distinctForegroundPixelCount()
        #expect(pixels > 50, "DiskAnalysisView idle screen must render visible content (\(pixels) pixels)")
        #expect(!host.containsView(NSSplitView.self))
    }

    @Test func coreAnimationDeterministicTimeOffsetSamplesProgressAndConvergence() throws {
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        view.wantsLayer = true
        window.contentView = view
        window.layoutIfNeeded()

        let layer = try #require(view.layer)
        layer.opacity = 1
        layer.speed = 0
        layer.timeOffset = 0

        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = Float(0)
        anim.toValue = Float(1)
        anim.duration = 0.2
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.beginTime = 0
        anim.fillMode = .both
        anim.isRemovedOnCompletion = false
        layer.add(anim, forKey: "fadeIn")

        #expect(layer.animationKeys()?.contains("fadeIn") == true)

        func opacity(at offset: CFTimeInterval) -> Float {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.timeOffset = offset
            CATransaction.commit()
            CATransaction.flush()
            return layer.presentation()?.opacity ?? layer.opacity
        }

        let start = opacity(at: 0.0)
        let mid = opacity(at: 0.1)
        let end = opacity(at: 0.2)

        #expect(abs(start - 0.0) < 0.02, "expected opacity ~0.0 at t=0, got \(start)")
        #expect(abs(mid - 0.5) < 0.05, "expected opacity ~0.5 at t=0.1, got \(mid)")
        #expect(abs(end - 1.0) < 0.02, "expected opacity ~1.0 at t=0.2, got \(end)")
        #expect(start < mid && mid < end, "linear fade-in must progress monotonically")
    }

    @Test func nsAnimationContextDrivesAlphaToTarget() throws {
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 420, height: 52),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 52))
        view.wantsLayer = true
        view.alphaValue = 0
        window.contentView = view
        window.layoutIfNeeded()

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.14
        view.animator().alphaValue = 1
        NSAnimationContext.endGrouping()

        #expect(view.alphaValue == 1, "model alphaValue must converge to target immediately")
        let layer = try #require(view.layer)
        #expect(layer.opacity == 1)
    }

    // MARK: - Helpers

    private func makeApp(name: String, bundleID: String, path: String) -> InstalledApp {
        InstalledApp(
            name: name,
            bundleID: bundleID,
            version: "1.0",
            path: path,
            size: 10_000_000,
            isAppStore: false,
            lastUsed: nil,
            isRunning: false,
            teamID: nil,
            protectedReason: nil
        )
    }
}

private struct TransitionStubAutoCleanAgent: AutoCleanAgentServicing {
    var status: AutoCleanAgentStatus { .notRegistered }
    func register() throws {}
    func unregister() async throws {}
}

/// A minimal page swap with the same transition and curve as the main window's detail column.
@MainActor
@Observable
private final class PageSwapProbeState {
    var show = false
}

private struct PageSwapProbe: View {
    @Bindable var state: PageSwapProbeState

    var body: some View {
        ZStack {
            if state.show {
                Rectangle().fill(Color.red)
                    .frame(width: 180, height: 110)
                    .transition(Motion.pageIn)
            }
        }
        .frame(width: 260, height: 180)
        .background(Color.blue)
        .animation(Motion.pageSwitch, value: state.show)
    }
}
