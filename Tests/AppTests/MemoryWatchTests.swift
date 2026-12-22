import AppKit
import Foundation
import Metrics
import Testing
@testable import MacHelper

/// The diagnostic file the memory watch writes when the footprint runs away.
///
/// Everything here works on a scratch directory and on values the test hands in: no timer is
/// started, the real app is never sampled, and `~/Library/Logs/MacHelper` is never touched.
@Suite("Memory watch diagnostic file")
@MainActor
struct MemoryWatchTests {
    private static let sampleDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "MemoryWatchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func capture(at date: Date, windows: [MemoryWindowCapture] = []) -> MemorySessionCapture {
        MemorySessionCapture(
            date: date,
            trigger: .sustainedGrowth,
            footprint: ProcessFootprint(physicalFootprintBytes: 512 * 1024 * 1024,
                                        residentBytes: 400 * 1024 * 1024,
                                        compressedBytes: 8 * 1024 * 1024),
            systemUptimeSeconds: 12_345,
            processUptimeSeconds: 3_600,
            windows: windows,
            page: "overview",
            screensAsleep: false,
            screenLocked: false,
            lowPowerMode: false,
            reduceMotion: false
        )
    }

    private func document(at date: Date, windows: [MemoryWindowCapture] = []) -> MemoryDiagnostic {
        MemoryWatch.makeDocument(
            capture: capture(at: date, windows: windows),
            samples: [MemorySample(uptimeSeconds: 12_280, footprintBytes: 480 * 1024 * 1024),
                      MemorySample(uptimeSeconds: 12_340, footprintBytes: 512 * 1024 * 1024)],
            vm: VMAddressSpaceSummary(
                tags: [VMTagTotal(tag: 1, name: "MALLOC", dirtyBytes: 100 * 1024 * 1024, swappedBytes: 0,
                                  residentBytes: 100 * 1024 * 1024, regionCount: 120)],
                regionCount: 4_200, incomplete: false),
            malloc: MallocFootprint(blocksInUse: 120_000, bytesInUse: 90 * 1024 * 1024,
                                    bytesAllocated: 128 * 1024 * 1024),
            environment: MemoryDiagnosticEnvironment(appVersion: "0.9.2", appBuild: "1",
                                                     macOSVersion: "14.4", chipFamily: "Apple M2"))
    }

    /// The name is the UTC time, so sorting the folder by name sorts it by time.
    @Test func theFileNameIsTheUtcTimeOfTheRecording() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-12-22T10:30:00Z"))
        #expect(MemoryWatch.fileName(for: date) == "memory-20261222T103000Z.json")
    }

    /// Only names this feature wrote are ever candidates for deletion. The folder also holds the
    /// operation log and whatever else the person put there.
    @Test func onlyOwnFileNamesAreEligibleForPruning() {
        #expect(MemoryWatch.isDiagnosticFileName("memory-20261222T103000Z.json"))
        #expect(!MemoryWatch.isDiagnosticFileName("operations.jsonl"))
        #expect(!MemoryWatch.isDiagnosticFileName("memory-20261222T103000Z.json.bak"))
        #expect(!MemoryWatch.isDiagnosticFileName("memory-latest.json"))
        #expect(!MemoryWatch.isDiagnosticFileName("memory-20261222T10300Z.json"))
        #expect(!MemoryWatch.isDiagnosticFileName("memory-2026122T103000Z.json"))
        #expect(!MemoryWatch.isDiagnosticFileName("MEMORY-20261222T103000Z.json"))
        #expect(!MemoryWatch.isDiagnosticFileName("memory-20261222X103000Z.json"))
        #expect(!MemoryWatch.isDiagnosticFileName("memory-20261222T103000X.json"))
    }

    /// Thirteen recordings leave ten files behind, and the three that go are the oldest.
    @Test func theNewestFilesAreKeptAndTheRestDeleted() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = Self.sampleDate
        for index in 0..<13 {
            let date = base.addingTimeInterval(Double(index) * 3_600)
            let url = MemoryWatch.write(document(at: date), dated: date, into: directory)
            #expect(url != nil)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let newest = (3..<13).map { MemoryWatch.fileName(for: base.addingTimeInterval(Double($0) * 3_600)) }
        #expect(names == newest.sorted(), "the ten newest files are the ones left")
    }

    /// The prune deletes its own files and nothing else: not the operation log, not a look-alike
    /// name, and not a folder that happens to be called like a recording.
    @Test func filesTheFeatureDidNotWriteAreNeverPruned() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileManager = FileManager.default
        let foreign = ["operations.jsonl", "notes.txt", "memory-latest.json", "memory-20260101T000000Z.json.bak"]
        for name in foreign {
            try Data("x".utf8).write(to: directory.appending(path: name))
        }
        // A folder with a matching name is not a file, so it is not a candidate for deletion.
        try fileManager.createDirectory(at: directory.appending(path: "memory-20200101T000000Z.json"),
                                        withIntermediateDirectories: true)

        for index in 0..<11 {
            let date = Self.sampleDate.addingTimeInterval(Double(index) * 3_600)
            MemoryWatch.write(document(at: date), dated: date, into: directory)
        }

        let remaining = Set(try fileManager.contentsOfDirectory(atPath: directory.path))
        for name in foreign {
            #expect(remaining.contains(name), "\(name) is not ours and must survive")
        }
        #expect(remaining.contains("memory-20200101T000000Z.json"))
        #expect(remaining.count == foreign.count + 1 + MemoryWatch.fileLimit)
    }

    /// A window title is the one field that can carry a document name or a person's name, so only
    /// the class of the window is written.
    @Test func theFileCarriesNoHomePathUserNameOrWindowTitle() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let secret = "\(NSUserName()) \(NSHomeDirectory())/report.pdf"
        window.title = secret
        let captured = MemoryWindowCapture(window)

        let url = try #require(MemoryWatch.write(document(at: Self.sampleDate, windows: [captured]),
                                                 dated: Self.sampleDate, into: directory))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains(secret), "the window title must not be written")
        #expect(!text.contains(NSHomeDirectory()), "no path to the home folder")
        #expect(!text.contains(NSUserName()), "no user name")
        #expect(!text.contains(directory.path), "not even the folder the file went into")
        #expect(text.contains("NSWindow"), "the class of the window is the part worth keeping")
    }

    /// The document says what it is and what was on screen when it was written.
    @Test func theDocumentCarriesTheSessionFacts() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(MemoryWatch.write(document(at: Self.sampleDate), dated: Self.sampleDate,
                                                 into: directory))
        let data = try Data(contentsOf: url)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 1)
        #expect(json["trigger"] as? String == "sustainedGrowth")
        #expect(json["page"] as? String == "overview")
        #expect(json["appVersion"] as? String == "0.9.2")
        #expect(json["appBuild"] as? String == "1")
        #expect(json["macOSVersion"] as? String == "14.4")
        #expect(json["chipFamily"] as? String == "Apple M2")
        #expect(json["screensAsleep"] as? Bool == false)
        #expect(json["screenLocked"] as? Bool == false)
        #expect(json["lowPowerMode"] as? Bool == false)
        #expect(json["reduceMotion"] as? Bool == false)
        #expect((json["samples"] as? [Any])?.count == 2)
        #expect(json["malloc"] != nil)
        #expect(json["footprint"] != nil)
        #expect((json["vmTags"] as? [Any])?.count == 1)
    }
}
