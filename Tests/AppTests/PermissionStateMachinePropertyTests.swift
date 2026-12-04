import Foundation
import Permissions
import Testing
@testable import MacHelper

// MARK: - Seeded generation

/// SplitMix64: a failure prints its seed and `PERMISSION_STATE_MACHINE_SEED=<seed>` replays it.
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

    mutating func permissionBool() -> Bool {
        Bool.random(using: &self)
    }

    mutating func permissionEventCount() -> Int {
        Int.random(in: 1...4, using: &self)
    }
}

/// The seed, iteration count and shrinker shared by the property tests in this file. Everything
/// here touches `PermissionFlow` and `PermissionCenter`, which are main-actor types, so the closures
/// and their caller are too.
@MainActor
private enum PermissionStateMachineProperty {
    static var defaultSeed: UInt64 {
        ProcessInfo.processInfo.environment["PERMISSION_STATE_MACHINE_SEED"].flatMap(UInt64.init)
            ?? 0x5EED_F10A_7A11
    }

    static var defaultIterations: Int {
        ProcessInfo.processInfo.environment["PERMISSION_STATE_MACHINE_ITERATIONS"].flatMap(Int.init) ?? 250
    }

    /// Runs `makeSequence` `iterations` times over one seed, shrinks the first sequence that breaks
    /// `violation` one event at a time, and records the seed, the reason and the smallest sequence.
    static func check<Sequence: Collection & CustomStringConvertible>(_ label: String,
                                                                    seed: UInt64 = defaultSeed,
                                                                    iterations: Int = defaultIterations,
                                                                    makeSequence: @MainActor (inout PermissionStateMachineRandom) -> Sequence,
                                                                    shrink: @MainActor (Sequence) -> [Sequence],
                                                                    violation: @MainActor (Sequence) -> String?) {
        var random = PermissionStateMachineRandom(seed: seed)
        var recorded = 0
        for _ in 0..<iterations {
            let sequence = makeSequence(&random)
            guard let reason = violation(sequence) else { continue }
            let smallest = shrinkToSmallest(sequence, shrink: shrink, violation: violation)
            let smallestReason = violation(smallest) ?? reason
            Issue.record("""
                \(label) failed: \(smallestReason)
                seed: \(seed) — replay with PERMISSION_STATE_MACHINE_SEED=\(seed)
                smallest failing sequence: \(smallest)
                """)
            recorded += 1
            if recorded == 3 { return }
        }
    }

    static func shrinkToSmallest<Sequence: Collection>(_ start: Sequence,
                                                       shrink: @MainActor (Sequence) -> [Sequence],
                                                       violation: @MainActor (Sequence) -> String?) -> Sequence {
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

// MARK: - The row → action table

/// One row as the Permissions tab holds it.
private struct PermissionRow: CustomStringConvertible {
    let id: PermissionID
    let state: PermissionState
    let isRequired: Bool
    let requiresRelaunch: Bool

    var description: String {
        "\(id.rawValue){state=\(state.rawValue), required=\(isRequired), relaunch=\(requiresRelaunch)}"
    }

    var item: PermissionCenter.Item {
        PermissionCenter.Item(id: id,
                              info: PermissionInfo.info(for: id),
                              state: state,
                              isRequired: isRequired,
                              requiresRelaunch: requiresRelaunch)
    }
}

/// The actions the notes record for each permission. A property test uses this as its spec: the
/// flow may only offer one of these for a row of that permission.
private func permissionActionsRecordedInTheNotes(_ id: PermissionID) -> Set<PermissionPrimaryAction> {
    switch id {
    case .helper:
        [.openSettings, .repairHelper, .installHelper, .relaunch]
    case .openAtLogin:
        [.turnOnAtLogin, .turnOffAtLogin, .openSettings, .relaunch]
    case .accessibility, .finderAutomation, .notifications:
        [.allow, .openSettings, .relaunch]
    case .fullDiskAccess, .finderExtension:
        [.openSettings, .relaunch]
    case .backgroundRecording, .autoCleanSchedule:
        [.openSettings, .setUpAgent, .checkAgain, .relaunch]
    }
}

@Suite
@MainActor
struct PermissionFlowPropertyTests {
    private func makeRows(_ random: inout PermissionStateMachineRandom) -> [PermissionRow] {
        (0..<random.permissionEventCount()).map { _ in
            var id = random.permissionPick(PermissionID.allCases)
            var state = random.permissionPick(PermissionState.allCases)
            // A row can only need a relaunch when macOS reports a granted Accessibility answer that
            // this process cannot use yet; the resolver turns that into "needs approval".
            let requiresRelaunch = random.permissionBool()
            if requiresRelaunch {
                id = .accessibility
                state = .needsApproval
            }
            return PermissionRow(id: id,
                                state: state,
                                isRequired: random.permissionBool(),
                                requiresRelaunch: requiresRelaunch)
        }
    }

    @Test func aRowOnlyEverOffersTheActionRecordedForIt() {
        PermissionStateMachineProperty.check("row action", makeSequence: { random in
            self.makeRows(&random)
        }, shrink: { PermissionStateMachineProperty.removingOne($0) }, violation: { rows in
            for row in rows {
                let action = PermissionFlow.primaryAction(for: row.item)
                if let action, !permissionActionsRecordedInTheNotes(row.id).contains(action) {
                    return "\(row) offered \(action) (\(row.description))"
                }
                // The notes' own rules, independent of the table above.
                if row.state == .checking, action != nil {
                    return "a row that is still reading offered \(action!) (\(row))"
                }
                if row.requiresRelaunch, action != .relaunch {
                    return "a row that needs a relaunch offered \(String(describing: action)) (\(row))"
                }
                if action == nil, row.state != .granted, row.state != .notApplicable, row.state != .checking {
                    return "a \(row.state.rawValue) row offered nothing (\(row))"
                }
                if action == .relaunch, !row.requiresRelaunch {
                    return "a row offered a relaunch without needing one (\(row))"
                }
            }
            return nil
        })
    }

    @Test func onlyTheSystemPromptsComeWithAnExplanation() {
        let explained = Set(PermissionPrimaryAction.allCases.filter(\.needsPrePrompt))
        #expect(explained == [.installHelper, .allow],
                "the pre-prompt covers exactly the actions where macOS shows its own alert")
    }

    @Test func theGuideBelongsToThePermissionsFlippedByHand() {
        // The guide stands beside System Settings, so it is for the switches a person turns on
        // there: the Helper, the two agents, Full Disk Access, Accessibility and the extension.
        #expect(Set(PermissionID.allCases.filter(PermissionFlow.hasGuide)) == [
            .helper, .backgroundRecording, .autoCleanSchedule, .fullDiskAccess, .accessibility, .finderExtension
        ])
    }
}

// MARK: - PermissionInfo

@Suite
@MainActor
struct PermissionInfoPropertyTests {
    @Test func everyPermissionHasTheCopyItsRowNeeds() {
        PermissionStateMachineProperty.check("permission info", makeSequence: { random in
            (0..<random.permissionEventCount()).map { _ in random.permissionPick(PermissionID.allCases) }
        }, shrink: { PermissionStateMachineProperty.removingOne($0) }, violation: { ids in
            for id in ids {
                let info = PermissionInfo.info(for: id)
                if info.id != id { return "info(for: .\(id.rawValue)) described \(info.id.rawValue)" }
                for (name, value) in [("title", info.title), ("purpose", info.purpose),
                                      ("withoutIt", info.withoutIt), ("neverAccessed", info.neverAccessed)]
                where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return "\(id.rawValue) has an empty \(name)"
                }
                // A grant macOS approves in Login Items always points at that pane. The pane can
                // hold a switch the app flips itself too (Open at login), so this is one-way.
                if info.grantMethod == .loginItemsApproval, info.settingsPane != .loginItems {
                    return "\(id.rawValue) grants through \(info.grantMethod.rawValue) "
                        + "but opens \(info.settingsPane.rawValue)"
                }
            }
            return nil
        })
    }

    @Test func theListIsExactlyThePermissionsTheAppHas() {
        #expect(PermissionInfo.all.map(\.id) == PermissionID.allCases)
        #expect(PermissionInfo.all == PermissionID.allCases.map(PermissionInfo.info(for:)))
        // Every way of granting a permission is used by at least one row, so a new grant method
        // cannot be added without saying which rows take it.
        #expect(Set(PermissionInfo.all.map(\.grantMethod)) == Set(PermissionGrantMethod.allCases))
    }

    @Test func everyStateIsDescribedOnce() {
        let labels = PermissionState.allCases.map(\.label)
        #expect(labels.count == PermissionState.allCases.count)
        #expect(Set(labels).count == labels.count, "two states share a label: \(labels)")
        #expect(labels.allSatisfy { !$0.isEmpty })
    }
}
