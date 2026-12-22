import Dispatch
import Foundation
import Testing
@testable import CleanEngine

/// Proof that a subprocess run releases itself once its tool has ended. A run holds the watchdog
/// and SIGKILL work items, and both items hold the run, so a run that only cancels them on exit
/// keeps that cycle alive: one object leaked per execution. These tests never hold the run
/// themselves, only a weak reference, so a leaked run stays observable.
@Suite struct SubprocessRunnerLifetimeTests {
    /// A weak reference to one run, reachable from outside the scope that owned it.
    private final class WeakRun: @unchecked Sendable {
        private let lock = NSLock()
        private weak var stored: SubprocessRun?

        func store(_ run: SubprocessRun) {
            lock.lock()
            stored = run
            lock.unlock()
        }

        var value: SubprocessRun? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    @Test func exitedRunReleasesTheWorkItemsThatHoldIt() {
        let box = WeakRun()
        do {
            let run = SubprocessRun(pid: 0)
            box.store(run)
            // Both items capture the run, exactly like the real watchdog and its SIGKILL
            // follow-up. Neither is ever executed here: they are only stored and then cancelled.
            let watchdog = DispatchWorkItem { _ = run.hasExited }
            let killer = DispatchWorkItem { _ = run.hasExited }
            run.store(watchdog: watchdog)
            run.store(killer: killer)
            #expect(run.hasExited == false)
            run.markExited()
            #expect(run.hasExited)
        }
        #expect(box.value == nil, "the run outlived its exit: markExited kept the work-item cycle")
    }

    @Test func aWorkItemStoredAfterTheExitIsRefused() {
        let box = WeakRun()
        do {
            let run = SubprocessRun(pid: 0)
            box.store(run)
            run.markExited()
            // A watchdog that fires after the exit must not be able to store its follow-up on the
            // run (and so must not keep it alive, or signal a pid that is already reaped).
            run.store(killer: DispatchWorkItem { _ = run.hasExited })
        }
        #expect(box.value == nil, "a work item stored after the exit kept the run alive")
    }

    @Test func finishedRunIsReleasedAfterTheToolEnds() async throws {
        let box = WeakRun()
        let result = SubprocessRunner.run(["/bin/echo", "done"], timeout: 1) { box.store($0) }
        #expect(result.launchError == nil)
        #expect(!result.timedOut)
        #expect(result.succeeded)
        #expect(String(decoding: result.stdout, as: UTF8.self).contains("done"))

        // The queues keep their copy of the watchdog until its deadline (one second here) and
        // drop it once it fires. Wait bounded for the run to go with it: a run that leaked stays
        // for the life of the process, so the wait never hides it, it only lets the timer fire.
        var waited = 0.0
        while box.value != nil, waited < 10 {
            try await Task.sleep(nanoseconds: 25_000_000)
            waited += 0.025
        }
        #expect(box.value == nil, "the run outlived the tool by \(waited)s: it is never released")
    }
}
