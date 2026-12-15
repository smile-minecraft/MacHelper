import CoreGraphics
import Foundation
import Testing
@testable import Tweaks

/// The event tap is one session-wide Mach port in front of every key and mouse event, so the only
/// thing that matters about its lifecycle is that it exists exactly while the engine wants it.
///
/// Two failure modes are silent and expensive:
/// - a port adopted after the engine tore the tap down keeps swallowing events with nobody asking;
/// - a port that macOS disabled (slow callback, secure input) staying disabled loses the guard.
@Suite struct TweaksHelperStateMachineEventTapTests {
    private enum Event: Equatable {
        /// The engine asks for a tap (a mask stands for "some set of behaviours is on").
        case want(Int)
        /// The engine stops wanting a tap.
        case stop
        /// The tap thread finished creating a port.
        case created(UInt64)
        /// The tap thread could not create a port.
        case createFailed(UInt64)
        /// macOS disabled the port: a callback was too slow, or secure input began.
        case systemDisabled
        /// The port's run loop ended on its own.
        case runLoopEnded(UInt64)
    }

    /// Whether a mask is key events (1), clicks (2) or both (3).
    private func mask(_ value: Int) -> CGEventMask { CGEventMask(value) }

    /// Replays the events and returns the invariant that broke, if one did.
    private func violation(_ events: [Event]) -> String? {
        var lifecycle = EventTapLifecycle()
        /// Ports the tap thread would hold right now, with the generation that created them.
        var ports: [UInt64: Bool] = [:]      // generation → enabled
        var stoppedGenerations: Set<UInt64> = []


        for event in events {
            switch event {
            case .want(let value):
                for step in lifecycle.request(mask(value)) {
                    switch step {
                    case .create:
                        // The port is not adopted until the tap thread reports it.
                        break
                    case .stop(let generation):
                        // A stop only ever names a port that exists; a request that was still being
                        // created is cancelled by its generation instead of by a stop step.
                        ports[generation] = nil
                        stoppedGenerations.insert(generation)
                    case .enable(let generation):
                        // Re-enabling is only legal for a port that exists.
                        guard ports[generation] != nil else {
                            return "enable(generation: \(generation)) without a port"
                        }
                        ports[generation] = true
                    case .retryEnable(let generation, _):
                        guard ports[generation] != nil else {
                            return "retryEnable(generation: \(generation)) without a port"
                        }
                    }
                }
            case .stop:
                for step in lifecycle.teardown() {
                    guard case .stop(let generation) = step else { return "teardown produced \(step)" }
                    ports[generation] = nil
                    stoppedGenerations.insert(generation)
                }
            case .created(let generation):
                let adopted = lifecycle.adopt(generation: generation)
                if adopted {
                    if ports[generation] != nil { return "generation \(generation) adopted twice" }
                    if stoppedGenerations.contains(generation) { return "adopted cancelled generation \(generation)" }
                    guard lifecycle.isRunning else { return "adopt left the lifecycle not running" }
                    ports[generation] = true
                }
                // A refused answer is the correct outcome for a stale or duplicate port: the caller
                // discards it, so nothing needs to be checked here.
            case .createFailed(let generation):
                lifecycle.createFailed(generation: generation)
            case .systemDisabled:
                for step in lifecycle.tapDisabled() {
                    guard case .enable(let generation) = step else { return "tapDisabled produced \(step)" }
                    guard ports[generation] != nil else { return "re-enabled missing port \(generation)" }
                    ports[generation] = true
                }
                if lifecycle.isRunning, ports[lifecycle.generation] == false {
                    return "port left disabled while the engine still wants it"
                }
            case .runLoopEnded(let generation):
                lifecycle.portDidStop(generation: generation)
                ports[generation] = nil
            }
        }

        // The whole point: no port may outlive the request that created it.
        if !lifecycle.isRunning {
            if let stale = ports.keys.first { return "port \(stale) alive after teardown" }
        }
        // And a running lifecycle must have exactly one port.
        if lifecycle.isRunning {
            guard ports[lifecycle.generation] != nil else {
                return "running without a port for generation \(lifecycle.generation)"
            }
            if ports.count != 1 { return "running with \(ports.count) ports" }
        }
        if lifecycle.isRunning, !stoppedGenerations.contains(lifecycle.generation),
           ports[lifecycle.generation] == nil {
            return "running generation \(lifecycle.generation) has no port and was never stopped"
        }
        return nil
    }

    private func events(_ generator: inout TweaksStateMachineFuzz.SeededGenerator) -> [Event] {
        var log: [Event] = []
        // The generator follows the same lifecycle so it only answers creates the engine asked for;
        // it still replays stale answers on purpose, which is the case the invariant is about.
        var model = EventTapLifecycle()
        var pending: [UInt64] = []
        var answered: [UInt64] = []
        var retired: [UInt64] = []

        for _ in 0..<(4 + generator.int(below: 12)) {
            switch generator.int(below: 10) {
            case 0, 1, 2:
                let value = 1 + generator.int(below: 3)
                log.append(.want(value))
                for step in model.request(CGEventMask(value)) {
                    if case .create(_, let generation) = step { pending.append(generation) }
                    if case .stop(let generation) = step { retired.append(generation) }
                }
            case 3:
                log.append(.stop)
                for step in model.teardown() {
                    if case .stop(let generation) = step { retired.append(generation) }
                }
                pending.removeAll()
            case 4, 5:
                guard !pending.isEmpty else { continue }
                let generation = pending.removeFirst()
                log.append(.created(generation))
                _ = model.adopt(generation: generation)
                answered.append(generation)
            case 6:
                // A stale answer: a create that was cancelled or already answered.
                let stale = (retired + answered + pending).first ?? model.generation
                log.append(.created(stale))
            case 7:
                guard !pending.isEmpty else { continue }
                log.append(.createFailed(pending.removeLast()))
            case 8:
                log.append(.systemDisabled)
                _ = model.tapDisabled()
            default:
                let candidates = answered.isEmpty ? [model.generation] : answered
                let generation = candidates[generator.int(below: candidates.count)]
                log.append(.runLoopEnded(generation))
                model.portDidStop(generation: generation)
                answered.removeAll { $0 == generation }
            }
        }
        return log
    }

    @Test func noPortOutlivesTheRequestAndNoneStaysDisabled() {
        TweaksStateMachineFuzz.check(events, violation)
    }

    /// The mask that is already in place is not rebuilt: rebuilding would put a fresh port in front
    /// of every event on the Mac for a settings change that did not alter what the tap listens to.
    @Test func askingForTheSameMaskAgainChangesNothing() {
        var lifecycle = EventTapLifecycle()
        let steps = lifecycle.request(mask(3))
        #expect(steps.count == 1)          // nothing to stop yet, one create
        let adopted = lifecycle.adopt(generation: lifecycle.generation)
        #expect(adopted)
        #expect(lifecycle.request(mask(3)).isEmpty)
        #expect(lifecycle.isRunning)
    }

    /// A teardown while the port is still being created must make the late answer unusable: this is
    /// what stops a tap from being adopted after the engine already removed it.
    @Test func anAnswerThatArrivesAfterTeardownIsDiscarded() {
        var lifecycle = EventTapLifecycle()
        let steps = lifecycle.request(mask(1))
        guard case .create(_, let generation) = steps.last else {
            Issue.record("request did not ask for a create")
            return
        }
        #expect(lifecycle.teardown().count == 1)   // cancels the pending create
        let adopted = lifecycle.adopt(generation: generation)
        #expect(!adopted)
        #expect(!lifecycle.isRunning)
        #expect(lifecycle.phase == .idle)
    }

    /// A second request while the first is still starting replaces it, and the first answer is
    /// refused: two ports in front of every event would double-swallow presses.
    @Test func aReplacedRequestCannotAdoptTheOldPort() {
        var lifecycle = EventTapLifecycle()
        let first = lifecycle.request(mask(1))
        guard case .create(_, let firstGeneration) = first.last else {
            Issue.record("request did not ask for a create")
            return
        }
        let second = lifecycle.request(mask(2))
        guard case .create(let mask, let secondGeneration) = second.last else {
            Issue.record("second request did not ask for a create")
            return
        }
        #expect(mask == self.mask(2))
        let staleAdopted = lifecycle.adopt(generation: firstGeneration)
        #expect(!staleAdopted)
        let adopted = lifecycle.adopt(generation: secondGeneration)
        #expect(adopted)
        #expect(lifecycle.mask == self.mask(2))
    }

    /// macOS disabling the port re-enables the port that exists; it never creates another.
    @Test func aSystemDisabledTapIsReEnabledNotRebuilt() {
        var lifecycle = EventTapLifecycle()
        _ = lifecycle.request(mask(1))
        let adopted = lifecycle.adopt(generation: lifecycle.generation)
        #expect(adopted)
        let generation = lifecycle.generation
        let steps = lifecycle.tapDisabled()
        #expect(steps == [.enable(generation: generation)])
        #expect(lifecycle.isRunning)
        #expect(lifecycle.generation == generation)
        // Disabled while nothing runs: nothing to do, and nothing is created.
        var idle = EventTapLifecycle()
        #expect(idle.tapDisabled().isEmpty)
        #expect(idle.phase == .idle)
    }

    /// Secure input disables the tap by user input. Re-enabling inside the callback would spin
    /// enable/disable for as long as secure input is up, so the lifecycle asks for a delayed
    /// retry with exponential backoff instead; a delivered event resets the schedule.
    @Test func userInputDisablesBackOffInsteadOfSpinning() {
        var lifecycle = EventTapLifecycle()
        _ = lifecycle.request(mask(1))
        let adopted = lifecycle.adopt(generation: lifecycle.generation)
        #expect(adopted)
        let generation = lifecycle.generation
        let first = lifecycle.tapDisabled(byUserInput: true)
        #expect(first == [.retryEnable(generation: generation, delay: 0.5)])
        let second = lifecycle.tapDisabled(byUserInput: true)
        #expect(second == [.retryEnable(generation: generation, delay: 1)])
        let third = lifecycle.tapDisabled(byUserInput: true)
        #expect(third == [.retryEnable(generation: generation, delay: 2)])
        #expect(lifecycle.isRunning)
        // A real event means secure input ended: the next disable starts the schedule over.
        lifecycle.tapDeliveredEvent()
        let reset = lifecycle.tapDisabled(byUserInput: true)
        #expect(reset == [.retryEnable(generation: generation, delay: 0.5)])
        // A timeout disable stays an immediate re-enable and does not advance the schedule.
        let timeoutAction = lifecycle.tapDisabled()
        #expect(timeoutAction == [.enable(generation: generation)])
        // Teardown resets the counter as well; nothing is scheduled for a dead generation.
        _ = lifecycle.teardown()
        #expect(lifecycle.consecutiveUserInputDisables == 0)
        let afterTeardown = lifecycle.tapDisabled(byUserInput: true)
        #expect(afterTeardown.isEmpty)
        // The schedule itself: exponential from 0.5 s, capped at 30 s, never below the floor.
        #expect(EventTapLifecycle.backoffDelay(attempt: 0) == 0.5)
        #expect(EventTapLifecycle.backoffDelay(attempt: 1) == 0.5)
        #expect(EventTapLifecycle.backoffDelay(attempt: 2) == 1)
        #expect(EventTapLifecycle.backoffDelay(attempt: 3) == 2)
        #expect(EventTapLifecycle.backoffDelay(attempt: 100) == EventTapLifecycle.maxRetryDelay)
    }

    /// A run loop ending on its own only clears the phase of its own generation.
    @Test func anOldRunLoopEndingDoesNotClearANewerPort() {
        var lifecycle = EventTapLifecycle()
        _ = lifecycle.request(mask(1))
        let firstAdopted = lifecycle.adopt(generation: lifecycle.generation)
        #expect(firstAdopted)
        let old = lifecycle.generation
        _ = lifecycle.request(mask(2))
        let secondAdopted = lifecycle.adopt(generation: lifecycle.generation)
        #expect(secondAdopted)
        let new = lifecycle.generation
        lifecycle.portDidStop(generation: old)
        #expect(lifecycle.isRunning)
        #expect(lifecycle.generation == new)
        lifecycle.portDidStop(generation: new)
        #expect(!lifecycle.isRunning)
    }

    // MARK: - The port slot

    private enum PortEvent: Equatable {
        case adopt(UInt64)
        case stop(UInt64)
    }

    /// `CFRunLoopStop` returns before the run loop stops, and a teardown may run on another thread
    /// than the install, so a stop of an old generation can arrive after the next port is installed.
    /// Only the generation that installed the port may stop it; anything else must be ignored.
    @Test func aLateStopOfAnOldGenerationLeavesTheNewPortAlone() {
        var ports = EventTapPorts()
        ports.adopt(generation: 1)
        // The engine asked for a new mask and the new port is already installed when the old stop
        // finally runs.
        ports.adopt(generation: 2)
        let stoppedOld = ports.release(generation: 1)
        #expect(!stoppedOld)
        #expect(ports.owns(generation: 2))
        let stoppedNew = ports.release(generation: 2)
        #expect(stoppedNew)
        #expect(ports.isEmpty)
    }

    /// A stop that names a generation which never installed a port changes nothing.
    @Test func aStopWithoutAnInstalledPortChangesNothing() {
        var ports = EventTapPorts()
        let stoppedNothing = ports.release(generation: 7)
        #expect(!stoppedNothing)
        #expect(ports.isEmpty)
        ports.adopt(generation: 3)
        let stoppedOther = ports.release(generation: 4)
        #expect(!stoppedOther)
        #expect(ports.owns(generation: 3))
    }

    /// Replaying interleaved installs and stops: a stop is only ever carried out for the generation
    /// that installed the port at that moment, and the slot always matches what the caller believes.
    @Test func onlyTheInstallingGenerationMayStopThePort() {
        func events(_ generator: inout TweaksStateMachineFuzz.SeededGenerator) -> [PortEvent] {
            var result: [PortEvent] = []
            for _ in 0..<(4 + generator.int(below: 10)) {
                let generation = UInt64(generator.int(below: 6) + 1)
                if generator.chance(45) {
                    result.append(.adopt(UInt64(generator.int(below: 4) + 1)))
                } else {
                    result.append(.stop(generation))
                }
            }
            return result
        }
        TweaksStateMachineFuzz.check(events, { events in
            var ports = EventTapPorts()
            var installed: UInt64?
            for event in events {
                switch event {
                case .adopt(let generation):
                    ports.adopt(generation: generation)
                    installed = generation
                case .stop(let generation):
                    let released = ports.release(generation: generation)
                    if released != (installed == generation) {
                        let held = installed.map(String.init) ?? "none"
                        return "release(\(generation)) reported \(released) while \(held) was installed"
                    }
                    if released { installed = nil }
                }
            }
            return ports.generation == installed ? nil : "the slot and the caller disagree"
        })
    }
}
