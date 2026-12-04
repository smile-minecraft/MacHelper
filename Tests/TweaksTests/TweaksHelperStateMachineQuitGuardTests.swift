import CoreGraphics
import Foundation
import Testing
@testable import Tweaks

/// The quit guard sits in front of ⌘Q / ⌘W for every app on the Mac, so a wrong answer either loses a
/// person's unsaved work (a quit it should have held) or makes quitting impossible (a quit it never
/// lets through).
@Suite struct TweaksHelperStateMachineQuitGuardTests {
    private typealias Machine = QuitGuardMachine
    private let own = "com.machelper.MacHelper"

    private func config(doublePress: Bool = false, guardCloseWindow: Bool = false,
                        excluded: [String] = [], frontmost: String? = "com.apple.Safari") -> Machine.Config {
        Machine.Config(enabled: true, doublePress: doublePress, holdSeconds: 0.6,
                       guardCloseWindow: guardCloseWindow, excludedApps: excluded,
                       frontmostBundleID: frontmost, ownBundleID: own)
    }

    /// Feeds `inputs` to a machine and returns the outputs.
    private func replay(_ inputs: [Machine.Input], config: Machine.Config,
                        start: Date = Date(timeIntervalSince1970: 1_000_000)) -> [Machine.Output] {
        var machine = Machine(config: config)
        var now = start
        var outputs: [Machine.Output] = []
        for input in inputs {
            switch input {
            case .holdElapsed: now = now.addingTimeInterval(0.5)
            case .keyDown, .keyUp: now = now.addingTimeInterval(0.1)
            default: break
            }
            outputs.append(machine.handle(input, at: now))
        }
        return outputs
    }

    // MARK: - Hold mode

    /// A guarded key-down is always swallowed; the app only ever sees it after the hold completed.
    @Test func aGuardedPressOnlyReachesTheAppAfterTheHold() {
        let config = self.config()
        var machine = Machine(config: config)
        let down = machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: false),
                                  at: Date())
        #expect(down == .suppress(hint: nil))
        guard let token = machine.holding?.token else {
            Issue.record("the press was not held")
            return
        }
        // Releasing early never reaches the app, and says how to quit.
        #expect(machine.handle(.keyUp(keyCode: TweakRules.keyQ), at: Date()) == .suppress(hint: .holdToQuit))
        // The timer that was started for that press arrives late: it must do nothing at all.
        #expect(machine.handle(.holdElapsed(token: token), at: Date()) == .pass)

        // A fresh press whose hold completes is reposted exactly once.
        let second = machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: false),
                                    at: Date())
        #expect(second == .suppress(hint: nil))
        guard let heldToken = machine.holding?.token else {
            Issue.record("the second press was not held")
            return
        }
        #expect(machine.handle(.holdElapsed(token: heldToken), at: Date()) == .repost(token: heldToken))
        #expect(machine.handle(.holdElapsed(token: heldToken), at: Date()) == .pass)
        #expect(machine.holding == nil)
    }

    /// A sky is only held for a chord that is still the guarded shortcut: letting go of ⌘ cancels it.
    @Test func leavingTheGuardedChordCancelsTheHold() {
        var machine = Machine(config: config())
        _ = machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: false), at: Date())
        _ = machine.handle(.flagsChanged(flags: 0), at: Date())
        #expect(machine.holding == nil)
        // And the release that follows is an ordinary release: the app never saw the down, so there is
        // no hint to show.
        #expect(machine.handle(.keyUp(keyCode: TweakRules.keyQ), at: Date()) == .pass)
    }

    /// Auto-repeat is not a deliberate press: holding the keys down must not complete a hold early or
    /// count as a second press.
    @Test func autorepeatNeitherQuitsNorCountsTwice() {
        var machine = Machine(config: config(doublePress: true))
        #expect(machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: false),
                               at: Date()) == .suppress(hint: .pressTwiceToQuit))
        for _ in 0..<5 {
            #expect(machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: true),
                                   at: Date()) == .suppress(hint: nil))
        }
        #expect(machine.lastPress != nil)
    }

    // MARK: - Invariants

    /// Whatever the sequence, the guard never:
    /// - passes a plain guarded key-down while auto-repeat is off unless that press is the deliberate
    ///   second one or the hold completed;
    /// - lets a hold complete after it was cancelled;
    /// - shows a hint for a key it never held.
    @Test func theGuardOnlyActsOnPressesItActuallyGuarded() {
        // The event alphabet: guarded and unguarded chords, in guarded and unguarded apps.
        enum Chord: CaseIterable {
            case q, w, shiftQ, optionQ, command, plainLetter
        }
        func input(_ chord: Chord, down: Bool, autorepeat: Bool = false) -> Machine.Input {
            switch chord {
            case .q: return down ? .keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: autorepeat)
                                 : .keyUp(keyCode: TweakRules.keyQ)
            case .w: return down ? .keyDown(keyCode: TweakRules.keyW, flags: TweakRules.commandFlag, autorepeat: autorepeat)
                                 : .keyUp(keyCode: TweakRules.keyW)
            case .shiftQ: return down
                ? .keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag | TweakRules.shiftFlag, autorepeat: autorepeat)
                : .keyUp(keyCode: TweakRules.keyQ)
            case .optionQ: return down
                ? .keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag | TweakRules.alternateFlag, autorepeat: autorepeat)
                : .keyUp(keyCode: TweakRules.keyQ)
            case .command: return .flagsChanged(flags: TweakRules.commandFlag)
            case .plainLetter: return down ? .keyDown(keyCode: 0, flags: 0, autorepeat: autorepeat) : .keyUp(keyCode: 0)
            }
        }

        TweaksStateMachineFuzz.check({ generator in
            (0..<6).map { _ in
                let doublePress = generator.chance(50)
                let guardCloseWindow = generator.chance(50)
                let frontmost: [String?] = ["com.apple.Safari", "com.other.app", self.own, nil]
                let config = Machine.Config(enabled: true, doublePress: doublePress, holdSeconds: 0.6,
                                            guardCloseWindow: guardCloseWindow,
                                            excludedApps: ["com.other.app"],
                                            frontmostBundleID: frontmost[generator.int(below: frontmost.count)],
                                            ownBundleID: self.own)
                var inputs: [Machine.Input] = []
                for _ in 0..<(4 + generator.int(below: 14)) {
                    switch generator.int(below: 10) {
                    case 0, 1, 2, 3:
                        inputs.append(input(Chord.allCases[generator.int(below: Chord.allCases.count)],
                                            down: generator.chance(60), autorepeat: generator.chance(15)))
                    case 4: inputs.append(.flagsChanged(flags: [0, TweakRules.commandFlag,
                                                                TweakRules.commandFlag | TweakRules.shiftFlag][generator.int(below: 3)]))
                    case 5: inputs.append(.holdElapsed(token: UInt64(generator.int(below: 4))))
                    case 6:
                        let bundle = frontmost[generator.int(below: frontmost.count)]
                        inputs.append(.frontmostChanged(bundleID: bundle, pid: pid_t(10 + generator.int(below: 2))))
                    default: inputs.append(input(.q, down: true))
                    }
                }
                return (config, inputs)
            }
        }, { cases in
            for (config, inputs) in cases {
                var machine = Machine(config: config)
                var pendingToken: UInt64?
                var now = Date(timeIntervalSince1970: 2_000_000)
                for input in inputs {
                    switch input {
                    case .holdElapsed: now = now.addingTimeInterval(0.5)
                    case .keyDown, .keyUp: now = now.addingTimeInterval(0.05)
                    default: break
                    }
                    let heldBefore = machine.holding?.token
                    let output = machine.handle(input, at: now)
                    switch output {
                    case .repost(let token):
                        guard token == heldBefore else {
                            return "reposted token \(token) but was holding \(String(describing: heldBefore))"
                        }
                        if pendingToken == token, machine.holding == nil {
                            // A second repost of the same token would quit twice.
                            return "token \(token) was reposted twice"
                        }
                        pendingToken = token
                    case .suppress(let hint):
                        // A hint is only shown for a key the guard is holding or just released.
                        if hint != nil, heldBefore == nil, case .keyUp = input {
                            return "showed \(String(describing: hint)) on a release the guard never held"
                        }
                    case .pass:
                        break
                    }
                }
            }
            return nil
        })
    }

    /// Two plain presses in a guarded app quit; nothing else does. A modified variant of the shortcut
    /// is a different command (⇧⌘Q logs out), so it is not one half of the double press.
    @Test func onlyTwoDeliberatePressesCountAsADoublePress() {
        let config = config(doublePress: true)
        func press(_ flags: UInt64, at seconds: TimeInterval, machine: inout Machine) -> Machine.Output {
            machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: flags, autorepeat: false),
                           at: Date(timeIntervalSince1970: 3_000_000 + seconds))
        }
        // Two plain presses 0.3 s apart: the second one quits.
        var machine = Machine(config: config)
        #expect(press(TweakRules.commandFlag, at: 0, machine: &machine) == .suppress(hint: .pressTwiceToQuit))
        #expect(press(TweakRules.commandFlag, at: 0.3, machine: &machine) == .pass)

        // A plain press, then ⇧⌘Q, then a plain press: only one deliberate ⌘Q happened, so nothing
        // quits. (Log Out is a system command, not a half-way quit.)
        var mixed = Machine(config: config)
        #expect(press(TweakRules.commandFlag, at: 0, machine: &mixed) == .suppress(hint: .pressTwiceToQuit))
        #expect(press(TweakRules.commandFlag | TweakRules.shiftFlag, at: 0.15, machine: &mixed) == .pass)
        #expect(press(TweakRules.commandFlag, at: 0.3, machine: &mixed) == .suppress(hint: .pressTwiceToQuit),
                "⇧⌘Q between two ⌘Q presses must not make the pair deliberate")

        // The same for ⌥⌘Q, which several apps use to quit and keep their windows.
        var alternate = Machine(config: config)
        _ = press(TweakRules.commandFlag, at: 0, machine: &alternate)
        _ = press(TweakRules.commandFlag | TweakRules.alternateFlag, at: 0.15, machine: &alternate)
        #expect(press(TweakRules.commandFlag, at: 0.3, machine: &alternate) == .suppress(hint: .pressTwiceToQuit))

        // Two plain presses further apart than the interval do not pair either.
        var slow = Machine(config: config)
        _ = press(TweakRules.commandFlag, at: 0, machine: &slow)
        #expect(press(TweakRules.commandFlag, at: 1.0, machine: &slow) == .suppress(hint: .pressTwiceToQuit))
    }

    /// An excluded app and MacHelper itself are never guarded, and a press there is not half of a
    /// double press either.
    @Test func anUnguardedAppNeverCountsAsHalfADoublePress() {
        func press(_ flags: UInt64, at seconds: TimeInterval, machine: inout Machine) -> Machine.Output {
            machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: flags, autorepeat: false),
                           at: Date(timeIntervalSince1970: 4_000_000 + seconds))
        }
        for frontmost in ["com.other.app", own] {
            var machine = Machine(config: config(doublePress: true, excluded: ["com.other.app"], frontmost: "com.apple.Safari"))
            _ = press(TweakRules.commandFlag, at: 0, machine: &machine)
            _ = machine.handle(.frontmostChanged(bundleID: frontmost, pid: 99), at: Date(timeIntervalSince1970: 4_000_000.1))
            #expect(press(TweakRules.commandFlag, at: 0.3, machine: &machine) == .pass,
                    "\(frontmost) is not guarded, but its press completed a double press")
            // And the press in the unguarded app left nothing behind: back in a guarded app, the next
            // press is the first one again.
            _ = machine.handle(.frontmostChanged(bundleID: "com.apple.Safari", pid: 10),
                               at: Date(timeIntervalSince1970: 4_000_000.4))
            #expect(press(TweakRules.commandFlag, at: 0.5, machine: &machine) == .suppress(hint: .pressTwiceToQuit))
        }
    }

    /// Switching apps drops a pending hold: a hold that started in one app never completes in another.
    @Test func aHoldNeverCompletesInAnotherApp() {
        var machine = Machine(config: config())
        _ = machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: false), at: Date())
        guard let token = machine.holding?.token else {
            Issue.record("the press was not held")
            return
        }
        _ = machine.handle(.frontmostChanged(bundleID: "com.other.app", pid: 42), at: Date())
        #expect(machine.holding == nil)
        #expect(machine.handle(.holdElapsed(token: token), at: Date()) == .pass)
    }

    /// ⌘W is only guarded when the setting asks for it, and the hint names the right action.
    @Test func closingAWindowIsGuardedOnlyWhenTheSettingAsks() {
        var notGuardW = Machine(config: config())
        #expect(notGuardW.handle(.keyDown(keyCode: TweakRules.keyW, flags: TweakRules.commandFlag, autorepeat: false),
                                 at: Date()) == .pass)
        var guardW = Machine(config: config(guardCloseWindow: true))
        #expect(guardW.handle(.keyDown(keyCode: TweakRules.keyW, flags: TweakRules.commandFlag, autorepeat: false),
                              at: Date()) == .suppress(hint: nil))
        #expect(guardW.handle(.keyUp(keyCode: TweakRules.keyW), at: Date()) == .suppress(hint: .holdToClose))
    }

    /// Turning the guard off while a hold is pending cancels it: the app must not quit after the person
    /// turned the guard off, and turning it back on does not resume the old press.
    @Test func turningTheGuardOffCancelsEverythingItRemembered() {
        var machine = Machine(config: config(doublePress: true))
        _ = machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: false), at: Date())
        var off = config(doublePress: true)
        off.enabled = false
        machine.configure(off)
        #expect(machine.holding == nil)
        #expect(machine.lastPress == nil)
        #expect(machine.handle(.keyDown(keyCode: TweakRules.keyQ, flags: TweakRules.commandFlag, autorepeat: false),
                               at: Date()) == .pass)
    }

    /// The machine reads the same settings the tweak page writes.
    @Test func theMachineReadsTheSettingsTheTweakPageStores() {
        var settings = TweakSettings()
        settings.setValue("mode", for: .inputQuitGuard, to: .string("doublePress"))
        settings.setValue("holdSeconds", for: .inputQuitGuard, to: .double(1.5))
        settings.setValue("guardCloseWindow", for: .inputQuitGuard, to: .bool(true))
        settings.setValue("excludedApps", for: .inputQuitGuard, to: .stringList(["com.apple.Terminal"]))
        let config = Machine.Config(enabled: true, settings: settings, frontmostBundleID: "com.apple.Safari",
                                    ownBundleID: own)
        #expect(config.doublePress)
        #expect(config.holdSeconds == 1.5)
        #expect(config.guardCloseWindow)
        #expect(config.excludedApps == ["com.apple.Terminal"])
        // A hold shorter than the floor is raised: a 0.05 s guard would let every accidental tap through.
        var quick = Machine.Config(enabled: true, holdSeconds: 0.05)
        quick.holdSeconds = 0.05
        #expect(Machine(config: quick).holdDelay == Machine.minimumHold)
        // The stored default is longer than the floor.
        #expect(Machine(config: Machine.Config(enabled: true, holdSeconds: 0.6)).holdDelay == 0.6)
    }
}
