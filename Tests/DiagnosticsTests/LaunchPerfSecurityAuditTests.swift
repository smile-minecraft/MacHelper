import Foundation
import Testing
@testable import Diagnostics

/// The security audit's reader against real, short-lived commands. The tests call the shipped
/// `tool(_:_:timeout:)` itself: a fake process or a frozen clock cannot show whether a read waits
/// for an end-of-file that never comes, and that wait is what held a launch.
@Suite struct LaunchPerfSecurityAuditTests {
    @Test func aToolReturnsWhatItPrints() {
        #expect(SecurityAudit.tool("/bin/echo", ["hello"]) == "hello\n")
    }

    @Test func aToolThatPrintsNothingReturnsNil() {
        #expect(SecurityAudit.tool("/usr/bin/true", []) == nil)
    }

    @Test func aMissingToolReturnsNil() {
        #expect(SecurityAudit.tool("/nonexistent/machelper-audit-tool", []) == nil)
    }

    @Test func aToolThatNeverEndsIsStoppedAtItsTimeout() {
        let started = Date()
        #expect(SecurityAudit.tool("/bin/sleep", ["5"], timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(started) < 2, "the timeout must end the read as well")
    }

    /// The tool answers and then keeps running. Half a reading is not a reading: the audit cannot
    /// tell it from a whole one, so a timed-out check reports nothing at all.
    @Test func aPartialReadingIsNotASuccess() {
        #expect(SecurityAudit.tool("/bin/sh", ["-c", "echo 'assessments enabled'; sleep 5"], timeout: 0.3) == nil)
    }

    /// A tool that ignores SIGTERM still ends: the watchdog escalates to SIGKILL.
    @Test func aToolThatIgnoresSIGTERMStillEnds() {
        let started = Date()
        #expect(SecurityAudit.tool("/bin/sh", ["-c", "trap '' TERM; sleep 5"], timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    /// `sleep 3 &` inherits the pipe's write end and outlives the shell that started it. Reading
    /// until that pipe reports its end would make the check pay for the helper's whole lifetime.
    @Test func theReadStopsWithTheToolNotWithAHelperHoldingThePipe() {
        let started = Date()
        #expect(SecurityAudit.tool("/bin/sh", ["-c", "sleep 3 &"], timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(started) < 1)
    }

    // MARK: - The scheduler `run()` itself uses

    @Test func checksComeBackInJobOrderEvenWhenALaterJobFinishesFirst() {
        let jobs = [
            SecurityAudit.Job(id: "sip") {
                Thread.sleep(forTimeInterval: 0.05)
                return SecurityAudit.sip("System Integrity Protection status: enabled.")
            },
            SecurityAudit.Job(id: "filevault") {
                SecurityAudit.fileVault("FileVault is Off.")
            },
        ]
        let checks = SecurityAudit.run(jobs: jobs, timeout: 2)
        #expect(checks.map(\.id) == ["sip", "filevault"])
        #expect(checks.map(\.state) == [.on, .off])
    }

    @Test func aJobThatCannotAnswerInTimeDoesNotReplaceItsNeighbours() {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let jobs = [
            SecurityAudit.Job(id: "gatekeeper") {
                SecurityAudit.gatekeeper("assessments enabled")
            },
            SecurityAudit.Job(id: "filevault") {
                release.wait()
                return SecurityAudit.fileVault("FileVault is On.")
            },
            SecurityAudit.Job(id: "xprotect") {
                SecurityAudit.xprotect(nil, bundleVersion: nil)
            },
        ]
        let checks = SecurityAudit.run(jobs: jobs, timeout: 0.2)
        #expect(checks.map(\.id) == ["gatekeeper", "filevault", "xprotect"])
        #expect(checks[0].state == .on)
        #expect(checks[1] == .init(id: "filevault", state: .unknown, detail: "timed out"))
        #expect(checks[2].state == .unknown)
    }

    /// The audit on this Mac answers for every id in `SecurityAudit.ids`, automatic updates
    /// included. That check reads a plist instead of running a tool, so a missing job is only
    /// visible as the placeholder `ordered` fills in for it.
    @Test func theAuditCoversEverySettingIncludingUpdates() {
        let checks = SecurityAudit.run()
        #expect(checks.map(\.id) == SecurityAudit.ids)
        #expect(checks.first { $0.id == "updates" }?.detail != "timed out")
    }
}
