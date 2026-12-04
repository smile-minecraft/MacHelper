import CoreGraphics
import Foundation
import Testing
@testable import Tweaks

/// The engine's public contract, as invariant tests over random settings and permission sequences.
///
/// `TweakActivation` is the single decision of what runs. Before it existed, the engine reached the
/// same answers through several separate reads (settings, grant, Finder status, the switcher's hot
/// key), and the order of those reads decided the answer. The properties here are the rules that must
/// hold whatever order the events arrive in.
@Suite struct TweaksHelperStateMachineActivationTests {
    private static let accessibilityTweaks: [TweakID] = TweakCatalog.all
        .filter { $0.permissions.contains(.accessibility) }.map(\.id)

    private func activation(_ settings: TweakSettings, _ permission: TweakActivation.Permission,
                            finder: TweakActivation.FinderStatus = .init(),
                            switcherProblem: String? = nil) -> TweakActivation {
        TweakActivation(settings: settings, permission: permission, finder: finder,
                        switcherHotKeyProblem: switcherProblem)
    }

    /// Nothing that reads input may run without the grant, and the tap may not exist for a set of
    /// tweaks that reads no input.
    @Test func theEventTapExistsExactlyWhileAGrantedTweakReadsInput() {
        TweaksStateMachineFuzz.check({ generator in
            (0..<8).map { _ in
                var settings = TweakSettings()
                for id in TweakID.allCases where generator.chance(45) {
                    settings.setEnabled(id, true)
                }
                let permission: TweakActivation.Permission = switch generator.int(below: 3) {
                case 0: .granted
                case 1: .restartRequired
                default: .notGranted
                }
                return (settings, permission)
            }
        }, { cases in
            for (settings, permission) in cases {
                let activation = activation(settings, permission)
                if activation.wantsEventTap {
                    if !activation.accessibilityGranted { return "tap wanted without the grant" }
                    if !activation.wantsKeyEvents && !activation.wantsClickEvents {
                        return "tap wanted for tweaks that read nothing"
                    }
                } else if activation.accessibilityGranted, activation.wantsKeyEvents || activation.wantsClickEvents {
                    return "tap refused for granted tweaks that read input"
                }
                // The mask must cover exactly the event kinds the enabled behaviours read.
                if activation.wantsKeyEvents {
                    let keyDown = CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue)
                    if activation.eventTapMask & keyDown == 0 { return "key tweak on but mask has no keyDown" }
                }
                if activation.wantsClickEvents {
                    let mouseDown = CGEventMask(1) << CGEventMask(CGEventType.leftMouseDown.rawValue)
                    if activation.eventTapMask & mouseDown == 0 { return "click tweak on but mask has no leftMouseDown" }
                }
                if !activation.wantsKeyEvents, activation.eventTapMask != TweakActivation.eventMask(keys: false, clicks: true),
                   activation.eventTapMask != 0 {
                    // Only the click bits may remain.
                    let keyUp = CGEventMask(1) << CGEventMask(CGEventType.keyUp.rawValue)
                    if activation.eventTapMask & keyUp != 0 { return "no key tweak on but mask listens for keys" }
                }
            }
            return nil
        })
    }

    /// A tweak reports `active` only when every permission it declares is in place. The converse is
    /// just as important: a tweak whose permissions are satisfied must not report a permission
    /// problem.
    @Test func aTweakIsActiveOnlyWhenItsPermissionsAreInPlace() {
        TweaksStateMachineFuzz.check({ generator in
            (0..<8).map { _ in
                var settings = TweakSettings()
                for id in TweakID.allCases where generator.chance(50) { settings.setEnabled(id, true) }
                let permission: TweakActivation.Permission = [.granted, .restartRequired, .notGranted][generator.int(below: 3)]
                let finder = TweakActivation.FinderStatus(
                    automationDenied: generator.chance(30),
                    extensionEnabled: [nil, true, false][generator.int(below: 3)])
                return (settings, permission, finder)
            }
        }, { cases in
            for (settings, permission, finder) in cases {
                let activation = activation(settings, permission, finder: finder)
                for definition in TweakCatalog.all {
                    let state = activation.state(for: definition.id)
                    let enabled = settings.isEnabled(definition.id)
                    if !definition.implemented {
                        if state.kind != .unavailable { return "\(definition.id) not implemented but reports \(state.kind)" }
                        continue
                    }
                    if !enabled {
                        if state.kind != .off { return "\(definition.id) off but reports \(state.kind)" }
                        continue
                    }
                    if definition.permissions.contains(.accessibility), permission != .granted {
                        if state.kind != .needsPermission { return "\(definition.id) without the grant reports \(state.kind)" }
                        continue
                    }
                    if definition.id == .finderNewFile, finder.automationDenied {
                        if state.kind != .needsPermission { return "\(definition.id) without automation reports \(state.kind)" }
                        continue
                    }
                    if definition.id == .finderContextMenu, finder.extensionEnabled == false {
                        if state.kind != .needsPermission { return "\(definition.id) without the extension reports \(state.kind)" }
                        continue
                    }
                    if state.kind == .needsPermission || state.kind == .off {
                        return "\(definition.id) has every permission but reports \(state.kind)"
                    }
                }
            }
            return nil
        })
    }

    /// Every tweak the catalog lists appears in the status file, so the CLI can never print "pending"
    /// for a tweak the app forgot to publish.
    @Test func theStatusFileCoversEveryTweakExactlyOnce() {
        let activation = activation(TweakSettings(), .granted)
        #expect(Set(activation.states.keys) == Set(TweakID.allCases.map(\.rawValue)))
        #expect(activation.states.count == TweakCatalog.all.count)
    }

    /// System Settings state is read only while a Finder tweak needs it: the extension check runs
    /// `pluginkit`, and the probe starts a process.
    @Test func systemSettingsAreOnlyReadWhileAFinderTweakNeedsThem() {
        TweaksStateMachineFuzz.check({ generator in
            (0..<10).map { _ in
                var settings = TweakSettings()
                for id in TweakID.allCases where generator.chance(40) { settings.setEnabled(id, true) }
                return settings
            }
        }, { allSettings in
            for settings in allSettings {
                let activation = activation(settings, .notGranted)
                let finderNeeded = settings.isEnabled(.finderNewFile) || settings.isEnabled(.finderContextMenu)
                if activation.wantsFinderStatus != finderNeeded {
                    return "wantsFinderStatus=\(activation.wantsFinderStatus) with finderNewFile=\(settings.isEnabled(.finderNewFile)) finderContextMenu=\(settings.isEnabled(.finderContextMenu))"
                }
                let accessibilityNeeded = Self.accessibilityTweaks.contains { settings.isEnabled($0) }
                if activation.hasEnabledTweakNeedingAccessibility != accessibilityNeeded {
                    return "hasEnabledTweakNeedingAccessibility disagrees with the enabled tweaks"
                }
            }
            return nil
        })
    }

    /// A grant made while the app runs (macOS 27) reports "restart required" with the right System
    /// Settings list name, and switching macOS versions only changes the list's name.
    @Test func anInProcessGrantThatOnlyANewProcessSeesAsksForARestart() {
        let restart = activation(TweakSettings(), .restartRequired)
        let granted = activation(TweakSettings(), .granted)
        var settings = TweakSettings()
        settings.setEnabled(.dockClickAction, true)
        let waiting = activation(settings, .restartRequired)
        #expect(waiting.state(for: .dockClickAction).kind == .needsPermission)
        #expect(waiting.state(for: .dockClickAction).reason?.contains("Restart MacHelper") == true)
        #expect(waiting.state(for: .dockClickAction).reason?.contains(AccessibilityGrant.settingsListName) == true)
        #expect(!restart.wantsEventTap)
        #expect(granted.wantsEventTap == false)   // nothing enabled yet
        #expect(AccessibilityGrant.settingsListName(macOSMajorVersion: 26) == "Accessibility")
        #expect(AccessibilityGrant.settingsListName(macOSMajorVersion: 27) == "Device Control and Data Access")
        // A refused shortcut leaves the switcher usable; its reason names the shortcut.
        var switcherOn = TweakSettings()
        switcherOn.setEnabled(.windowSwitcherMenu, true)
        switcherOn.setValue("hotkey", for: .windowSwitcherMenu, to: .string("ctrl+opt+w"))
        let refused = activation(switcherOn, .granted, switcherProblem: "global shortcut unavailable")
        #expect(refused.state(for: .windowSwitcherMenu).kind == .active)
        #expect(refused.state(for: .windowSwitcherMenu).reason == "global shortcut unavailable")
    }

    /// `AccessibilityGrant` is a total function of two booleans, and `restartRequired` is exactly the
    /// case where the grant exists but this process cannot use it.
    @Test func theGrantSplitsIntoTheThreeStatesANewProcessExplains() {
        for inProcess in [true, false] {
            for fresh in [true, false, nil] as [Bool?] {
                let grant = AccessibilityGrant(inProcess: inProcess, freshProcess: fresh)
                let expected: AccessibilityGrant = inProcess ? .granted : (fresh == true ? .restartRequired : .notGranted)
                #expect(grant == expected, "inProcess=\(inProcess) fresh=\(String(describing: fresh))")
                // The activation's permission follows the same split.
                #expect(TweakActivation.Permission(grant) == (inProcess ? .granted : (fresh == true ? .restartRequired : .notGranted)))
            }
        }
    }
}

/// The engine's Accessibility probe is a process launch, so the rules about when it may run are as
/// important as its answer.
@Suite struct TweaksHelperStateMachineAccessibilityProbeTests {
    private enum Event: Equatable {
        case tick(granted: Bool, needed: Bool)
        case finish(Int)
    }

    private func violation(_ events: [Event]) -> String? {
        var probe = AccessibilityProbe()
        var pending: [UInt64] = []
        for event in events {
            switch event {
            case .tick(let granted, let needed):
                if probe.shouldProbe(granted: granted, needed: needed) {
                    guard let generation = probe.begin() else { return "begin refused after shouldProbe said yes" }
                    pending.append(generation)
                    if pending.count > 1 { return "two probes in flight" }
                }
                if !needed, probe.shouldProbe(granted: granted, needed: needed) {
                    return "probed while no tweak needs the grant"
                }
                if granted, probe.shouldProbe(granted: granted, needed: needed) {
                    return "probed after the grant arrived"
                }
                if granted || !needed {
                    // The engine forgets the answer (and any probe still in flight) once it cannot
                    // matter any more.
                    probe.reset()
                    pending.removeAll()
                }
            case .finish(let answer):
                guard !pending.isEmpty else { continue }
                let generation = pending.removeLast()
                probe.finish(generation: generation, fresh: answer != 0)
                if probe.isProbing { return "still probing after its answer" }
            }
        }
        if probe.isProbing, pending.isEmpty { return "probing with no pending generation" }
        return nil
    }

    private func events(_ generator: inout TweaksStateMachineFuzz.SeededGenerator) -> [Event] {
        (0..<(4 + generator.int(below: 10))).map { _ in
            generator.chance(65) ? .tick(granted: generator.chance(25), needed: generator.chance(70))
                                 : .finish(Int(generator.int(below: 2)))
        }
    }

    @Test func oneProbeAtATimeAndNoneWhenItCannotMatter() {
        TweaksStateMachineFuzz.check(events, violation)
    }

    /// A stale answer never becomes the published one: the engine reset the probe because the grant
    /// arrived or the tweak was turned off, and a late process must not revive "restart required".
    @Test func aLateAnswerAfterAResetIsDiscarded() {
        var probe = AccessibilityProbe()
        let generation = probe.begin()
        #expect(generation != nil)
        probe.reset()
        let stale = probe.finish(generation: generation ?? 0, fresh: true)
        #expect(!stale)
        #expect(!probe.lastAnswer)
        #expect(!probe.restartRequired(granted: false, needed: true))
    }

    /// The engine re-runs the probe every ten seconds while a tweak waits, and the answer it had must
    /// stay published until the new process answers: flicking "restart required" off and on would
    /// rebuild every tweak state twice a minute and hide the reason the tweak is not running.
    @Test func reProbingKeepsTheLastAnswerUntilTheNewOneArrives() {
        var probe = AccessibilityProbe()
        let first = probe.begin() ?? 0
        probe.finish(generation: first, fresh: true)
        #expect(probe.lastAnswer)
        let second = probe.begin() ?? 0
        #expect(probe.isProbing)
        #expect(probe.lastAnswer)
        #expect(probe.restartRequired(granted: false, needed: true))
        // The new answer replaces the old one when it arrives.
        let applied = probe.finish(generation: second, fresh: false)
        #expect(applied)
        #expect(!probe.lastAnswer)
        #expect(!probe.restartRequired(granted: false, needed: true))
    }

    /// Restart-required is only reported while it still matters, so turning the last tweak off clears
    /// the banner without waiting for another probe.
    @Test func restartRequiredIsOnlyReportedWhileATweakStillWaits() {
        var probe = AccessibilityProbe()
        let generation = probe.begin() ?? 0
        probe.finish(generation: generation, fresh: true)
        #expect(probe.restartRequired(granted: false, needed: true))
        #expect(!probe.restartRequired(granted: true, needed: true))
        #expect(!probe.restartRequired(granted: false, needed: false))
    }
}
