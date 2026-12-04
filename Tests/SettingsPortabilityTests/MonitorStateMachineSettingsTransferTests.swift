import Foundation
import SettingsPortability
import Telemetry
import Testing

/// Export / import state machine: version gate, duplicate section identity, conflict detection,
/// and all-or-nothing apply.
@Suite struct MonitorStateMachineSettingsTransferTests {
    @Test func duplicateSectionIDsKeepTheLastSnapshot() throws {
        let support = MonitorStateMachinePropertySupport.self
        let root = support.rootSeed()
        var rng = support.SplitMix64(seed: root)
        for _ in 0..<support.iterations(25) {
            let sampleSeed = rng.next()
            var local = support.SplitMix64(seed: sampleSeed)
            let plan = MonitorStateMachineExportPlan.random(using: &local)
            guard let failure = try plan.failure() else { continue }
            let shrunk = try support.shrink(plan,
                                            elementCount: { $0.ids.count },
                                            failingWithout: { candidate, index in
                                                guard candidate.ids.count > 1 else { return nil }
                                                var copy = candidate
                                                copy.ids.remove(at: index)
                                                if !copy.ids.contains(copy.selected) { copy.selected = copy.ids[0] }
                                                return copy
                                            },
                                            fails: { try $0.failure() != nil })
            Issue.record("seed \(sampleSeed) root \(root) \(shrunk) :: \(try shrunk.failure() ?? failure)")
            return
        }
    }

    @Test func importVersionsConflictsAndPartialFailure() throws {
        let support = MonitorStateMachinePropertySupport.self
        let root = support.rootSeed()
        var rng = support.SplitMix64(seed: root)
        for _ in 0..<support.iterations(30) {
            let sampleSeed = rng.next()
            var local = support.SplitMix64(seed: sampleSeed)
            let plan = MonitorStateMachineImportPlan.random(using: &local)
            guard let failure = try plan.failure() else { continue }
            let shrunk = try support.shrink(plan,
                                            elementCount: { $0.rows.count },
                                            failingWithout: { candidate, index in
                                                guard candidate.rows.count > 1 else { return nil }
                                                var copy = candidate
                                                copy.rows.remove(at: index)
                                                if let failingID = copy.failingID,
                                                   !copy.rows.contains(where: { $0.id == failingID }) {
                                                    copy.failingID = nil
                                                }
                                                return copy
                                            },
                                            fails: { try $0.failure() != nil })
            Issue.record("seed \(sampleSeed) root \(root) \(shrunk) :: \(try shrunk.failure() ?? failure)")
            return
        }
    }
}

private struct MonitorStateMachineExportPlan: Equatable, CustomStringConvertible {
    var ids: [String]
    var selected: String

    var description: String { "ids=\(ids) selected=\(selected)" }

    static func random(using rng: inout MonitorStateMachinePropertySupport.SplitMix64) -> Self {
        let pool = ["monitor", "alerts", "fans"]
        var ids = [pool[Int(rng.next() % UInt64(pool.count))]]
        let extra = Int(rng.next() % 4)
        for _ in 0..<extra {
            ids.append(pool[Int(rng.next() % UInt64(pool.count))])
        }
        if Set(ids).count == ids.count {
            ids.append(ids[0])
        }
        return Self(ids: ids, selected: ids[Int(rng.next() % UInt64(ids.count))])
    }

    func failure() throws -> String? {
        let sections = ids.enumerated().map { index, id in
            MonitorStateMachineMemorySection(id: id, value: "\(id)#\(index)")
        }
        let exporter = SettingsExporter(appVersion: "9.9.9", machineIdentifier: "Mac16,1",
                                        now: { Date(timeIntervalSince1970: 1_700_000_000) })
        let data = try exporter.export([selected], from: sections as [any SettingsSection])
        let archive = try SettingsArchive.decode(data)
        guard let last = sections.last(where: { $0.id == selected }) else { return "missing section" }
        let payload = archive.sections[selected]
        if payload != Data(last.value.utf8) {
            return "exported \(String(data: payload ?? Data(), encoding: .utf8) ?? "?") != last \(last.value)"
        }
        return nil
    }
}

private struct MonitorStateMachineImportPlan: Equatable, CustomStringConvertible {
    var schemaVersion: Int
    var rows: [(id: String, current: String, incoming: String, outcome: Outcome)]
    var failingID: String?

    enum Outcome: Equatable, CustomStringConvertible {
        case valid
        case invalid
        case incompatible
        var description: String {
            switch self {
            case .valid: "valid"
            case .invalid: "invalid"
            case .incompatible: "incompatible"
            }
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion && lhs.failingID == rhs.failingID
            && lhs.rows.elementsEqual(rhs.rows, by: { $0 == $1 })
    }

    var description: String {
        let rendered = rows.map { "\($0.id):\($0.current)->\($0.incoming)/\($0.outcome)" }.joined(separator: ",")
        return "schema=\(schemaVersion) fail=\(failingID ?? "-") [\(rendered)]"
    }

    static func random(using rng: inout MonitorStateMachinePropertySupport.SplitMix64) -> Self {
        let versions = [0, 1, 2, 9]
        let schema = versions[Int(rng.next() % UInt64(versions.count))]
        let count = 1 + Int(rng.next() % 3)
        var rows: [(id: String, current: String, incoming: String, outcome: Outcome)] = []
        for index in 0..<count {
            let outcome: Outcome
            switch rng.next() % 5 {
            case 0: outcome = .invalid
            case 1: outcome = .incompatible
            default: outcome = .valid
            }
            let current = "current-\(index)"
            let incoming = rng.next() % 2 == 0 ? current : "incoming-\(index)"
            rows.append((id: "section-\(index)", current: current, incoming: incoming, outcome: outcome))
        }
        let failingID = rows.contains(where: { $0.outcome == .valid && $0.current != $0.incoming }) && rng.next() % 2 == 0
            ? rows.last(where: { $0.outcome == .valid && $0.current != $0.incoming })?.id
            : nil
        return Self(schemaVersion: schema, rows: rows, failingID: failingID)
    }

    func failure() throws -> String? {
        let sections = rows.map { row in
            let validation: SectionValidation = switch row.outcome {
            case .valid:
                .valid(SettingsPayload(data: Data(row.incoming.utf8), summary: row.id))
            case .invalid:
                .invalid("bad \(row.id)")
            case .incompatible:
                .incompatible("no \(row.id)")
            }
            let section = MonitorStateMachineMemorySection(id: row.id, value: row.current, validation: validation)
            if failingID == row.id { section.applyError = MonitorStateMachineSettingsError.expected }
            return section
        }
        let incoming = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.incoming) })
        let data = try SettingsArchive(schemaVersion: schemaVersion, appVersion: "9.9.9",
                                       machineIdentifier: "Mac16,1",
                                       exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                       sections: incoming.mapValues { Data($0.utf8) }).encoded()
        let importer = SettingsImporter(sections: sections as [any SettingsSection])
        if schemaVersion != SettingsArchive.currentSchemaVersion {
            do {
                _ = try importer.plan(for: data)
                return "schema \(schemaVersion) was accepted"
            } catch is SettingsArchiveError {
                for section in sections where section.value != rows.first(where: { $0.id == section.id })?.current {
                    return "\(section.id) changed while the archive was rejected"
                }
                return nil
            }
        }

        let plan = try importer.plan(for: data)
        for row in rows {
            guard let entry = plan.entries.first(where: { $0.section == row.id }) else {
                return "missing plan entry \(row.id)"
            }
            switch row.outcome {
            case .invalid:
                guard case .invalid = entry.status else { return "\(row.id) status \(entry.status)" }
            case .incompatible:
                guard case .incompatible = entry.status else { return "\(row.id) status \(entry.status)" }
            case .valid:
                if row.current == row.incoming {
                    guard case .unchanged = entry.status else { return "\(row.id) should be unchanged" }
                } else {
                    guard case .overwrite = entry.status else { return "\(row.id) should overwrite" }
                }
            }
        }

        let originals = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.current) })
        do {
            try importer.apply(plan)
            if failingID != nil { return "apply succeeded even though \(failingID!) throws" }
        } catch let error as SettingsImportError {
            guard case .applyFailed(let section, _, _) = error, section == failingID else {
                return "unexpected apply error \(error)"
            }
            for section in sections {
                if section.value != originals[section.id] {
                    return "\(section.id) left at \(section.value) after rollback"
                }
            }
            return nil
        }

        for section in sections {
            let row = rows.first { $0.id == section.id }!
            let expected: String
            if row.outcome == .valid, row.current != row.incoming {
                expected = row.incoming
            } else {
                expected = row.current
            }
            if section.value != expected { return "\(section.id) is \(section.value), expected \(expected)" }
        }
        let again = try importer.plan(for: data)
        if again.entries.contains(where: { if case .overwrite = $0.status { return true }; return false }) {
            return "a second plan still wants to overwrite: \(again.entries)"
        }
        return nil
    }
}

private final class MonitorStateMachineMemorySection: SettingsSection, Equatable, @unchecked Sendable {
    let id: String
    var value: String
    var validation: SectionValidation?
    var applyError: Error?

    init(id: String, value: String, validation: SectionValidation? = nil) {
        self.id = id
        self.value = value
        self.validation = validation
    }

    func snapshot() throws -> Data { Data(value.utf8) }

    func validate(_ data: Data) -> SectionValidation {
        validation ?? .valid(SettingsPayload(data: data, summary: id))
    }

    func apply(_ data: Data) throws {
        if let applyError { throw applyError }
        value = String(decoding: data, as: UTF8.self)
    }

    func restore(_ snapshot: Data) throws {
        value = String(decoding: snapshot, as: UTF8.self)
    }

    static func == (lhs: MonitorStateMachineMemorySection, rhs: MonitorStateMachineMemorySection) -> Bool {
        lhs.id == rhs.id && lhs.value == rhs.value
    }
}

private enum MonitorStateMachineSettingsError: Error { case expected }
