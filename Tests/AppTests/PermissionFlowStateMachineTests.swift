import Foundation
import Permissions
import Testing
@testable import MacHelper

/// A source whose reads the test answers one at a time. A read that the test holds open suspends
/// until `releaseNext()`, so the order of two overlapping refreshes is decided by the test instead
/// of by timing, and no test here waits a fixed number of seconds for anything.
@MainActor
private final class ScriptedPermissionSource: PermissionSource {
    private let script: [PermissionSnapshot]
    /// When true every read waits for the test; when false a read answers with `script` at once.
    private let holdsReads: Bool
    private var pending: [(index: Int, continuation: CheckedContinuation<PermissionSnapshot, Never>)] = []
    private var readWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    private(set) var reads = 0
    private(set) var maxConcurrentReads = 0
    private var inFlight = 0

    init(script: [PermissionSnapshot], holdsReads: Bool) {
        self.script = script
        self.holdsReads = holdsReads
    }

    var outstanding: Int { pending.count }

    func read() async -> PermissionSnapshot {
        let index = reads
        reads += 1
        inFlight += 1
        maxConcurrentReads = max(maxConcurrentReads, inFlight)
        // A waiter is only let through once the read is counted, so `waitForReads` never reports a
        // read the source has not started.
        resumeReadWaiters()
        defer { inFlight -= 1 }
        guard holdsReads else { return answer(at: index) }
        return await withCheckedContinuation { pending.append((index, $0)) }
    }

    /// Answers the oldest held read with the snapshot scripted for it.
    func releaseNext() {
        guard !pending.isEmpty else { return }
        let (index, continuation) = pending.removeFirst()
        continuation.resume(returning: answer(at: index))
    }

    func releaseAll() {
        while !pending.isEmpty { releaseNext() }
    }

    /// Suspends until the source has started `count` reads.
    func waitForReads(_ count: Int) async {
        guard reads < count else { return }
        await withCheckedContinuation { readWaiters.append((count, $0)) }
    }

    private func answer(at index: Int) -> PermissionSnapshot {
        script.isEmpty ? .unknown : script[min(index, script.count - 1)]
    }

    private func resumeReadWaiters() {
        var waiting: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in readWaiters {
            if waiter.count <= reads {
                waiter.continuation.resume()
            } else {
                waiting.append(waiter)
            }
        }
        readWaiters = waiting
    }
}

/// Lets every task scheduled on the main actor run to its next suspension point. Used instead of a
/// sleep: the assertions follow from what has run, not from how long the test waited.
private func drainMainActor(_ rounds: Int = 64) async {
    for _ in 0..<rounds { await Task.yield() }
}

// MARK: - Snapshots

private extension PermissionSnapshot {
    /// Everything unasked: the state of a Mac where nothing was granted yet.
    static let nothingAsked = PermissionSnapshot(helper: .notConfigured,
                                                 fullDiskAccess: false,
                                                 accessibility: .notGranted,
                                                 finderAutomation: .undetermined,
                                                 finderExtension: .disabled,
                                                 notifications: .notDetermined,
                                                 backgroundRecording: .notRegistered,
                                                 autoCleanSchedule: .notRegistered,
                                                 openAtLogin: .notRegistered)

    /// Everything granted or approved.
    static let everythingGranted = PermissionSnapshot(helper: .running,
                                                      fullDiskAccess: true,
                                                      accessibility: .granted,
                                                      finderAutomation: .granted,
                                                      finderExtension: .enabled,
                                                      notifications: .authorized,
                                                      backgroundRecording: .enabled,
                                                      autoCleanSchedule: .enabled,
                                                      openAtLogin: .enabled)

    /// Half of the above, so every row has to change on a second read.
    static let mixed = PermissionSnapshot(helper: .waitingForApproval,
                                          fullDiskAccess: false,
                                          accessibility: .restartRequired,
                                          finderAutomation: .denied,
                                          finderExtension: .unknown,
                                          notifications: .denied,
                                          backgroundRecording: .requiresApproval,
                                          autoCleanSchedule: .notFound,
                                          openAtLogin: .notRegistered)
}

/// Everything the app can need, so every row is required on the first read.
private let everySwitchOn = PermissionRequirements(
    fansModuleEnabled: true,
    optimizeModuleEnabled: true,
    startupModuleEnabled: true,
    uninstallModuleEnabled: true,
    diskModuleEnabled: true,
    accessibilityTweaksEnabled: true,
    finderAutomationTweakEnabled: true,
    finderExtensionTweakEnabled: true,
    alertNotificationsEnabled: true,
    monitorModuleEnabled: true,
    backgroundRecordingIntent: true,
    autoCleanEnabled: true)

/// One centre per test, reading from a scripted source and from fixed switches: nothing here reads
/// the real TCC database, `SMAppService`, `FeatureStore` or anyone's `UserDefaults`.
@MainActor
private func makeCenter(source: ScriptedPermissionSource,
                        requirements: PermissionRequirements = everySwitchOn) -> PermissionCenter {
    PermissionCenter(source: source, requirements: { requirements })
}

// MARK: - The read pass

@Suite(.serialized)
@MainActor
struct PermissionFlowStateMachineTests {
    @Test func everyRowStartsAsChecking() {
        let center = makeCenter(source: ScriptedPermissionSource(script: [], holdsReads: false))
        #expect(center.items.map(\.id) == PermissionID.allCases)
        #expect(center.items.allSatisfy { $0.state == .checking })
        #expect(center.items.allSatisfy { !$0.isRequired && !$0.requiresRelaunch })
        #expect(center.lastActionError == nil)
    }

    @Test func overlappingRefreshesShareOneReadPass() async {
        let source = ScriptedPermissionSource(script: [.everythingGranted], holdsReads: true)
        let center = makeCenter(source: source)

        let first = Task { await center.refresh() }
        await source.waitForReads(1)
        // The second refresh arrives while the first read is still open: it must join that pass
        // instead of asking macOS a second time.
        let second = Task { await center.refresh() }
        await drainMainActor()
        #expect(source.reads == 1)
        #expect(source.outstanding == 1)

        source.releaseNext()
        await first.value
        await second.value
        #expect(source.reads == 1)
        #expect(center.items.allSatisfy { $0.state == .granted })
    }

    @Test func aReadPassReplacesEveryRowAtOnce() async {
        let source = ScriptedPermissionSource(script: [.nothingAsked, .everythingGranted, .mixed],
                                              holdsReads: false)
        let requirements = everySwitchOn
        let center = makeCenter(source: source)

        for snapshot in [PermissionSnapshot.nothingAsked, .everythingGranted, .mixed] {
            await center.refresh()
            // Rows change as a set: the whole list is rebuilt from the one snapshot the pass read.
            #expect(center.items.count == PermissionID.allCases.count)
            #expect(Set(center.items.map(\.id)) == Set(PermissionID.allCases))
            for item in center.items {
                #expect(item.state == PermissionResolver.state(for: item.id,
                                                               snapshot: snapshot,
                                                               requirements: requirements),
                        "\(item.id.rawValue) kept a state from another read")
                #expect(item.isRequired == PermissionResolver.isRequired(item.id, requirements: requirements))
                #expect(item.requiresRelaunch == PermissionResolver.requiresRelaunch(for: item.id,
                                                                                     snapshot: snapshot))
            }
            #expect(center.items.map(\.id) == PermissionOrder.sorted(center.items.map {
                ($0.id, $0.isRequired, $0.state)
            }))
        }
        #expect(source.reads == 3)
    }

    // MARK: - lastActionError

    @Test func aPlainReadKeepsTheLastErrorAndAnActionClearsIt() async {
        let source = ScriptedPermissionSource(script: [.nothingAsked], holdsReads: false)
        let center = makeCenter(source: source)
        center.recordActionError("The Helper could not be registered.")

        await center.refresh()
        #expect(center.lastActionError == "The Helper could not be registered.",
                "reading the state is not an action; the failure stays until one starts")

        center.beginAction()
        #expect(center.lastActionError == nil)
    }

    /// Starting an action clears what the previous one failed with. macOS's Accessibility alert is
    /// the one system call an action makes that a test can stand in for, so the Accessibility row is
    /// the one whose action can be run here end to end.
    @Test func startingAnActionClearsThePreviousFailure() {
        let source = ScriptedPermissionSource(script: [.nothingAsked], holdsReads: false)
        var prompts = 0
        let center = PermissionCenter(source: source,
                                      requirements: { .none },
                                      accessibilityPrompt: { prompts += 1 })
        center.recordActionError("The Helper could not be registered.")

        center.requestAccessibility()

        #expect(prompts == 1, "the action still asks macOS for the grant")
        #expect(center.lastActionError == nil, "the failure from the previous action outlived this one")
    }

    // MARK: - watch

    @Test func theLastWatcherLeavingCancelsThePoller() async {
        let source = ScriptedPermissionSource(script: [.mixed, .everythingGranted], holdsReads: true)
        let center = makeCenter(source: source)

        let first = Task { await center.watch(every: .milliseconds(5)) }
        await source.waitForReads(1)
        // A second screen watching reuses the one poller instead of starting another.
        let second = Task { await center.watch(every: .milliseconds(5)) }
        await drainMainActor()
        #expect(source.reads == 1)
        #expect(source.maxConcurrentReads == 1)

        source.releaseNext()
        await source.waitForReads(2)
        #expect(source.maxConcurrentReads == 1, "each watcher started its own read pass")

        first.cancel()
        second.cancel()
        await drainMainActor()
        source.releaseAll()
        await first.value
        await second.value
        await drainMainActor()
        let settled = source.reads
        await drainMainActor(256)
        #expect(source.reads == settled, "the poller kept reading after the last watcher left")
    }
}
