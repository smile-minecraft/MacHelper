import Foundation
import Testing
@testable import Permissions

// MARK: - Seeded generation

/// SplitMix64. Every run can be replayed: a failure prints its seed, and
/// `PERMISSION_STATE_MACHINE_SEED=<seed> swift test --filter PermissionsTests` repeats it exactly.
private struct PermissionStateMachineRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private extension RandomNumberGenerator {
    mutating func permissionPick<Element>(_ values: [Element]) -> Element {
        values[Int.random(in: 0..<values.count, using: &self)]
    }

    mutating func permissionMaybe<Element>(_ values: [Element]) -> Element? {
        Bool.random(using: &self) ? permissionPick(values) : nil
    }

    mutating func permissionBool() -> Bool {
        Bool.random(using: &self)
    }

    /// One to four events: a state machine is about sequences, and a shorter sequence is the more
    /// useful counterexample.
    mutating func permissionEventCount() -> Int {
        Int.random(in: 1...4, using: &self)
    }
}

/// Seeds, iteration counts and the shrinker the property tests share.
private enum PermissionStateMachineProperty {
    /// Reusable default; `PERMISSION_STATE_MACHINE_SEED` overrides it to replay one run.
    static var defaultSeed: UInt64 {
        ProcessInfo.processInfo.environment["PERMISSION_STATE_MACHINE_SEED"].flatMap(UInt64.init)
            ?? 0x5EED_1D25_D538
    }

    /// Cheap enough to be a real property run; `PERMISSION_STATE_MACHINE_ITERATIONS` raises it.
    static var defaultIterations: Int {
        ProcessInfo.processInfo.environment["PERMISSION_STATE_MACHINE_ITERATIONS"].flatMap(Int.init) ?? 250
    }

    /// Runs `makeSequence` `iterations` times over one seed. The first sequence that breaks
    /// `violation` is shrunk one event at a time until nothing shorter still breaks it, and then
    /// recorded with the seed and the reason.
    static func check<Sequence: Collection & CustomStringConvertible>(_ label: String,
                                                                    seed: UInt64 = defaultSeed,
                                                                    iterations: Int = defaultIterations,
                                                                    makeSequence: (inout PermissionStateMachineRandom) -> Sequence,
                                                                    shrink: (Sequence) -> [Sequence],
                                                                    violation: (Sequence) -> String?) {
        var random = PermissionStateMachineRandom(seed: seed)
        var recorded = 0
        for _ in 0..<iterations {
            let sequence = makeSequence(&random)
            guard let reason = violation(sequence) else { continue }
            let smallest = shrinkToSmallest(sequence, shrink: shrink, violation: violation)
            Issue.record("""
                \(label) failed: \(reason)
                seed: \(seed) — replay with PERMISSION_STATE_MACHINE_SEED=\(seed)
                smallest failing sequence: \(smallest)
                """)
            recorded += 1
            // Three failures already say what a property is about; the log should stay readable.
            if recorded == 3 { return }
        }
    }

    /// Drops one event at a time while the sequence still fails.
    static func shrinkToSmallest<Sequence: Collection>(_ start: Sequence,
                                                       shrink: (Sequence) -> [Sequence],
                                                       violation: (Sequence) -> String?) -> Sequence {
        var smallest = start
        var changed = true
        while changed {
            changed = false
            for candidate in shrink(smallest) where violation(candidate) != nil {
                smallest = candidate
                changed = true
                break
            }
        }
        return smallest
    }

    static func removingOne<Element>(_ events: [Element]) -> [[Element]] {
        events.indices.map { Array(events[..<$0]) + Array(events[($0 + 1)...]) }
    }
}

// MARK: - PermissionOrder

/// The order a permission list is shown in: rank first, `PermissionID` declaration order second.
@Suite struct PermissionOrderPropertyTests {
    private struct Row: CustomStringConvertible {
        let id: PermissionID
        let isRequired: Bool
        let state: PermissionState

        var description: String { "\(id.rawValue){required=\(isRequired), state=\(state.rawValue)}" }
    }

    /// One row per permission, in a random order: duplicates cannot come out of `apply`.
    private func makeRows(_ random: inout PermissionStateMachineRandom) -> [Row] {
        var ids = PermissionID.allCases.shuffled(using: &random)
        if random.permissionBool(), ids.count > 1 {
            ids = Array(ids.prefix(Int.random(in: 1...ids.count, using: &random)))
        }
        return ids.map { id in
            Row(id: id,
                isRequired: random.permissionBool(),
                state: random.permissionPick(PermissionState.allCases))
        }
    }

    @Test func theSortedListIsATotalOrderOfEveryRow() {
        PermissionStateMachineProperty.check("permission order",
                                             makeSequence: { random in self.makeRows(&random) },
                                             shrink: { PermissionStateMachineProperty.removingOne($0) },
                                             violation: { rows in
            let sorted = PermissionOrder.sorted(rows.map { ($0.id, $0.isRequired, $0.state) })
            guard sorted.count == rows.count else {
                return "sorted() returned \(sorted.count) rows for \(rows.count)"
            }
            guard Set(sorted) == Set(rows.map(\.id)) else {
                return "sorted() is not a permutation of the rows"
            }
            let declaration = Dictionary(uniqueKeysWithValues: PermissionID.allCases.enumerated().map { ($1, $0) })
            let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            guard byID.count == rows.count else { return "the input has a duplicate permission" }
            for (earlier, later) in zip(sorted, sorted.dropFirst()) {
                let a = byID[earlier]!
                let b = byID[later]!
                let rankA = PermissionOrder.rank(isRequired: a.isRequired, state: a.state)
                let rankB = PermissionOrder.rank(isRequired: b.isRequired, state: b.state)
                if rankA > rankB {
                    return "\(earlier.rawValue) (rank \(rankA)) came before \(later.rawValue) (rank \(rankB))"
                }
                if rankA == rankB, declaration[earlier]! > declaration[later]! {
                    return "\(earlier.rawValue) came before \(later.rawValue) at rank \(rankA)"
                }
            }
            // The same rows in another order are the same list: the sort is a function of the rows.
            let secondPass = PermissionOrder.sorted(rows.reversed().map { ($0.id, $0.isRequired, $0.state) })
            guard secondPass == sorted else { return "sorted() depends on the input order" }
            return nil
        })
    }

    @Test func aGrantTheSetupNeedsAndLacksComesFirst() {
        struct Ranked: CustomStringConvertible {
            let isRequired: Bool
            let state: PermissionState
            var description: String { "required=\(isRequired), state=\(state.rawValue)" }
        }
        func expectedRank(_ row: Ranked) -> Int {
            if row.isRequired { return row.state == .granted ? 1 : 0 }
            switch row.state {
            case .denied, .needsApproval: return 2
            case .checking: return 3
            case .granted, .notRequested, .notApplicable: return 4
            }
        }
        PermissionStateMachineProperty.check("rank", makeSequence: { random in
            (0..<random.permissionEventCount()).map { _ in
                Ranked(isRequired: random.permissionBool(),
                       state: random.permissionPick(PermissionState.allCases))
            }
        }, shrink: { PermissionStateMachineProperty.removingOne($0) }, violation: { rows in
            for row in rows {
                let rank = PermissionOrder.rank(isRequired: row.isRequired, state: row.state)
                if rank != expectedRank(row) {
                    return "\(row) ranked \(rank), expected \(expectedRank(row))"
                }
            }
            return nil
        })
    }
}

// MARK: - PermissionResolver

/// The translation from what a source answered to what a row shows.
@Suite struct PermissionResolverPropertyTests {
    private struct Event: CustomStringConvertible {
        let id: PermissionID
        let snapshot: PermissionSnapshot
        let requirements: PermissionRequirements
        var description: String { "\(id.rawValue) / \(requirements) / \(snapshot)" }
    }

    private func randomSnapshot(_ random: inout PermissionStateMachineRandom) -> PermissionSnapshot {
        var snapshot = PermissionSnapshot()
        snapshot.helper = random.permissionMaybe([.notConfigured, .running, .waitingForApproval,
                                                  .repairing, .needsRepair])
        snapshot.fullDiskAccess = random.permissionMaybe([true, false])
        snapshot.accessibility = random.permissionMaybe([.granted, .restartRequired, .notGranted])
        snapshot.finderAutomation = random.permissionMaybe([.granted, .denied, .undetermined, .unavailable])
        snapshot.finderExtension = random.permissionMaybe([.enabled, .disabled, .unknown])
        snapshot.notifications = random.permissionMaybe([.notDetermined, .denied, .authorized,
                                                         .provisional, .ephemeral])
        snapshot.backgroundRecording = random.permissionMaybe([.notRegistered, .requiresApproval, .enabled, .notFound])
        snapshot.autoCleanSchedule = random.permissionMaybe([.notRegistered, .requiresApproval, .enabled, .notFound])
        snapshot.openAtLogin = random.permissionMaybe([.notRegistered, .requiresApproval, .enabled, .notFound])
        return snapshot
    }

    private func randomRequirements(_ random: inout PermissionStateMachineRandom) -> PermissionRequirements {
        PermissionRequirements(
            fansModuleEnabled: random.permissionBool(),
            optimizeModuleEnabled: random.permissionBool(),
            startupModuleEnabled: random.permissionBool(),
            uninstallModuleEnabled: random.permissionBool(),
            diskModuleEnabled: random.permissionBool(),
            accessibilityTweaksEnabled: random.permissionBool(),
            finderAutomationTweakEnabled: random.permissionBool(),
            finderExtensionTweakEnabled: random.permissionBool(),
            alertNotificationsEnabled: random.permissionBool(),
            monitorModuleEnabled: random.permissionBool(),
            backgroundRecordingIntent: random.permissionBool(),
            autoCleanEnabled: random.permissionBool())
    }

    /// The switches of `on` with some turned off again: every flag of the result is also set in `on`.
    private func fewerSwitches(_ random: inout PermissionStateMachineRandom,
                               than on: PermissionRequirements) -> PermissionRequirements {
        func keep(_ flag: Bool) -> Bool { flag && random.permissionBool() }
        return PermissionRequirements(
            fansModuleEnabled: keep(on.fansModuleEnabled),
            optimizeModuleEnabled: keep(on.optimizeModuleEnabled),
            startupModuleEnabled: keep(on.startupModuleEnabled),
            uninstallModuleEnabled: keep(on.uninstallModuleEnabled),
            diskModuleEnabled: keep(on.diskModuleEnabled),
            accessibilityTweaksEnabled: keep(on.accessibilityTweaksEnabled),
            finderAutomationTweakEnabled: keep(on.finderAutomationTweakEnabled),
            finderExtensionTweakEnabled: keep(on.finderExtensionTweakEnabled),
            alertNotificationsEnabled: keep(on.alertNotificationsEnabled),
            monitorModuleEnabled: keep(on.monitorModuleEnabled),
            backgroundRecordingIntent: keep(on.backgroundRecordingIntent),
            autoCleanEnabled: keep(on.autoCleanEnabled))
    }

    @Test func aRowIsCheckingOnlyWhileItsSourceHasNotAnswered() {
        PermissionStateMachineProperty.check("resolver", makeSequence: { random in
            (0..<random.permissionEventCount()).map { _ in
                Event(id: random.permissionPick(PermissionID.allCases),
                      snapshot: self.randomSnapshot(&random),
                      requirements: self.randomRequirements(&random))
            }
        }, shrink: { PermissionStateMachineProperty.removingOne($0) }, violation: { events in
            for event in events {
                let raw = PermissionResolver.rawState(for: event.id, snapshot: event.snapshot)
                let state = PermissionResolver.state(for: event.id,
                                                     snapshot: event.snapshot,
                                                     requirements: event.requirements)
                // A source that answered with a real state never turns into "Checking…", and a source
                // that said nothing always does.
                switch raw {
                case .none:
                    if state != .checking { return "an unanswered source showed \(state.rawValue)" }
                case .checking:
                    if state != .checking { return "a checking source showed \(state.rawValue)" }
                case .notRequested, .notApplicable:
                    let required = PermissionResolver.isRequired(event.id, requirements: event.requirements)
                    let expected: PermissionState = required ? .notRequested : .notApplicable
                    if state != expected {
                        return "an unasked grant showed \(state.rawValue), expected \(expected.rawValue)"
                    }
                case .granted, .denied, .needsApproval:
                    if state != raw { return "a \(raw!.rawValue) answer showed \(state.rawValue)" }
                }
            }
            return nil
        })
    }

    @Test func onlyAccessibilityAsksForARelaunch() {
        PermissionStateMachineProperty.check("relaunch", makeSequence: { random in
            (0..<random.permissionEventCount()).map { _ in
                Event(id: random.permissionPick(PermissionID.allCases),
                      snapshot: self.randomSnapshot(&random),
                      requirements: self.randomRequirements(&random))
            }
        }, shrink: { PermissionStateMachineProperty.removingOne($0) }, violation: { events in
            for event in events {
                let asks = PermissionResolver.requiresRelaunch(for: event.id, snapshot: event.snapshot)
                let expected = event.id == .accessibility && event.snapshot.accessibility == .restartRequired
                if asks != expected {
                    return "\(event.id.rawValue) asked for a relaunch: \(asks), expected \(expected)"
                }
            }
            return nil
        })
    }

    @Test func aGrantOrARefusalKeepsItsStateWhenAnotherFeatureTurnsOn() {
        struct Event: CustomStringConvertible {
            let id: PermissionID
            let snapshot: PermissionSnapshot
            let fewerSwitches: PermissionRequirements
            let moreSwitches: PermissionRequirements
            var description: String {
                "\(id.rawValue) fewer=\(fewerSwitches) more=\(moreSwitches) / \(snapshot)"
            }
        }
        PermissionStateMachineProperty.check("requirements", makeSequence: { random in
            (0..<random.permissionEventCount()).map { _ in
                let more = self.randomRequirements(&random)
                return Event(id: random.permissionPick(PermissionID.allCases),
                             snapshot: self.randomSnapshot(&random),
                             fewerSwitches: self.fewerSwitches(&random, than: more),
                             moreSwitches: more)
            }
        }, shrink: { PermissionStateMachineProperty.removingOne($0) }, violation: { events in
            for event in events {
                let few = PermissionResolver.state(for: event.id, snapshot: event.snapshot,
                                                   requirements: event.fewerSwitches)
                let many = PermissionResolver.state(for: event.id, snapshot: event.snapshot,
                                                    requirements: event.moreSwitches)
                // A grant, a refusal and a pending approval are facts about macOS: the app's own
                // switches cannot turn them into "not needed".
                if [.granted, .denied, .needsApproval].contains(few), few != many {
                    return "\(event.id.rawValue) showed \(few.rawValue) with fewer switches "
                        + "and \(many.rawValue) with more"
                }
                if few == .notApplicable, many == .checking {
                    return "\(event.id.rawValue) went from not needed back to checking"
                }
                if PermissionResolver.isRequired(event.id, requirements: event.fewerSwitches),
                   !PermissionResolver.isRequired(event.id, requirements: event.moreSwitches) {
                    return "\(event.id.rawValue) stopped being required when switches were turned on"
                }
            }
            return nil
        })
    }
}

// MARK: - FinderAutomationFollowUp

/// What the Automation request does after macOS answered, so the button never ends in silence.
@Suite struct FinderAutomationFollowUpPropertyTests {
    private struct Event: CustomStringConvertible {
        let asked: FinderAutomationStatus
        let before: FinderAutomationStatus
        let recorded: FinderAutomationStatus
        let canLaunchFinder: Bool

        var description: String {
            "asked=\(asked.rawValue) before=\(before.rawValue) recorded=\(recorded.rawValue) "
                + "canLaunchFinder=\(canLaunchFinder)"
        }
    }

    private static let answers: [FinderAutomationStatus] = [.granted, .denied, .undetermined, .unavailable]

    @Test func theFollowUpNeverAsksTwiceWithoutLaunchingFinder() {
        PermissionStateMachineProperty.check("automation follow-up", makeSequence: { random in
            (0..<random.permissionEventCount()).map { _ in
                Event(asked: random.permissionPick(Self.answers),
                      before: random.permissionPick(Self.answers),
                      recorded: random.permissionPick(Self.answers),
                      canLaunchFinder: random.permissionBool())
            }
        }, shrink: { PermissionStateMachineProperty.removingOne($0) }, violation: { events in
            for event in events {
                let followUp = FinderAutomationFollowUp.after(asked: event.asked,
                                                              before: event.before,
                                                              recorded: event.recorded,
                                                              canLaunchFinder: event.canLaunchFinder)
                switch event.asked {
                case .granted:
                    if followUp != .done { return "a grant ended as \(followUp) (\(event))" }
                case .undetermined:
                    if followUp != .promptNotShown { return "an unasked prompt ended as \(followUp) (\(event))" }
                case .unavailable:
                    let expected: FinderAutomationFollowUp = event.canLaunchFinder
                        ? .launchFinderAndRetry : .promptNotShown
                    if followUp != expected {
                        return "a Finder that isn't running ended as \(followUp), expected \(expected) (\(event))"
                    }
                case .denied:
                    let expected: FinderAutomationFollowUp
                    if event.before == .denied {
                        expected = .openSettings
                    } else if event.recorded == .denied {
                        expected = .done
                    } else {
                        expected = .promptNotShown
                    }
                    if followUp != expected {
                        return "a refusal ended as \(followUp), expected \(expected) (\(event))"
                    }
                }
            }
            return nil
        })
    }
}
