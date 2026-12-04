import CryptoKit
import Darwin
import Foundation
import Testing
@testable import DiskScan

/// Property tests for the duplicate finder: on generated file sets, the groups it reports must be
/// exactly the equivalence classes of "the same bytes", and a group's metadata must follow from its
/// members.
///
/// The reference below reads every file whole and groups by byte equality, so it shares no
/// filtering, hashing or short-circuit logic with the finder. A failing case is shrunk before it is
/// printed; the seed and iteration count come from `DUPLICATES_PROPERTY_SEED` and
/// `DUPLICATES_PROPERTY_ITERATIONS` and default to a fixed seed.
@Suite struct DuplicateFinderPropertyTests {
    @Test func randomFileSetsMatchByteEquality() throws {
        let seed = UInt64(ProcessInfo.processInfo.environment["DUPLICATES_PROPERTY_SEED"] ?? "") ?? 0x5EED_2026_1204
        let iterations = Int(ProcessInfo.processInfo.environment["DUPLICATES_PROPERTY_ITERATIONS"] ?? "") ?? 20
        var generator = SplitMix64(state: seed)
        for iteration in 0..<iterations {
            let specs = DuplicateSetGenerator.specs(count: Int.random(in: 10...32, using: &generator),
                                                    using: &generator)
            if let failure = try DuplicateSetChecker.check(specs) {
                var minimal = specs
                var chunk = max(1, minimal.count / 2)
                while chunk >= 1 {
                    var index = 0
                    var shrank = false
                    while index < minimal.count {
                        var candidate = minimal
                        candidate.removeSubrange(index..<min(index + chunk, candidate.count))
                        if try DuplicateSetChecker.check(candidate) != nil {
                            minimal = candidate
                            shrank = true
                        } else {
                            index += chunk
                        }
                    }
                    if !shrank { chunk /= 2 }
                }
                Issue.record("""
                    duplicate groups disagree with byte equality (seed \(seed), iteration \(iteration))
                    \(failure)
                    minimal file set:
                    \(minimal.map(\.description).joined(separator: "\n"))
                    rerun with DUPLICATES_PROPERTY_SEED=\(seed) DUPLICATES_PROPERTY_ITERATIONS=\(iteration + 1)
                    """)
                return
            }
        }
    }

    @Test func emptyFilesGroupTogether() throws {
        let fixture = try DuplicateSetChecker.Fixture(specs: [
            Spec(path: "a/empty", kind: .file(size: 0)),
            Spec(path: "b/empty", kind: .file(size: 0)),
            Spec(path: "c/empty-copy", kind: .copy(of: "a/empty")),
            Spec(path: "d/one-byte", kind: .file(size: 1)),
        ])
        defer { fixture.remove() }
        let result = try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0)
        #expect(result.groups.count == 1)
        let group = try #require(result.groups.first)
        #expect(group.size == 0)
        #expect(group.reclaimable == 0)
        #expect(Set(group.files.map(\.path)) == Set(fixture.urls(["a/empty", "b/empty", "c/empty-copy"]).map(\.path)))
        #expect(group.hash == DuplicateSetChecker.sha256(of: Data()))
        #expect(result.unreadableFiles == 0)
    }

    @Test func hardLinksCollapseAndSymlinksAreNotFiles() throws {
        let fixture = try DuplicateSetChecker.Fixture(specs: [
            Spec(path: "original", kind: .file(size: 5000)),
            Spec(path: "hard-link", kind: .hardLink(to: "original")),
            Spec(path: "copy", kind: .copy(of: "original")),
            Spec(path: "symlink", kind: .symlink(to: "original")),
            Spec(path: "dangling", kind: .symlink(to: "missing")),
        ])
        defer { fixture.remove() }
        // Every path is offered twice: a repeated path is still one file.
        let result = try DuplicateFinder.findChecked(paths: fixture.paths + fixture.paths, minSize: 0)
        #expect(result.groups.count == 1)
        let group = try #require(result.groups.first)
        // One path stands for the inode, and it is the first in sort order: a set's iteration order
        // changes between runs, so anything else would make the report differ run to run.
        #expect(Set(group.files.map(\.path)) == Set(fixture.urls(["hard-link", "copy"]).map(\.path)))
        #expect(result.unreadableFiles == 0)
        #expect(result.cloudOnlyFiles == 0)
    }

    @Test func filesDifferingOnlyInOnePlaceAreSeparated() throws {
        var bytes = Data(count: 300_000)
        bytes.withUnsafeMutableBytes { _ = arc4random_buf($0.baseAddress!, $0.count) }
        var head = bytes
        head[0] ^= 0xFF                                  // only the first byte differs
        var tail = bytes
        tail[tail.count - 1] ^= 0xFF                      // only the last byte differs
        var middle = bytes
        middle[150_000] ^= 0xFF                           // same first and last 64 KB
        let fixture = try DuplicateSetChecker.Fixture(specs: [
            Spec(path: "a", kind: .bytes(bytes)),
            Spec(path: "a-copy", kind: .copy(of: "a")),
            Spec(path: "b", kind: .bytes(middle)),
            Spec(path: "c", kind: .bytes(tail)),
            Spec(path: "d", kind: .bytes(head)),
        ])
        defer { fixture.remove() }
        let result = try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0)
        #expect(result.groups.count == 1)
        #expect(Set(result.groups[0].files.map(\.path)) == Set(fixture.urls(["a", "a-copy"]).map(\.path)))
        #expect(result.groups[0].hash == DuplicateSetChecker.sha256(of: bytes))
    }

    @Test func filesAreOldestFirstAndTiesBreakOnPath() throws {
        let fixture = try DuplicateSetChecker.Fixture(specs: [
            Spec(path: "newest", kind: .file(size: 9000)),
            Spec(path: "oldest", kind: .copy(of: "newest")),
            Spec(path: "middle", kind: .copy(of: "newest")),
        ])
        defer { fixture.remove() }
        let now = Date()
        let urls = fixture.urls(["newest", "oldest", "middle"])
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: urls[0].path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: urls[1].path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)], ofItemAtPath: urls[2].path)
        let group = try #require(try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0).groups.first)
        #expect(group.files.map(\.path) == fixture.urls(["oldest", "middle", "newest"]).map(\.path))

        // The same timestamp everywhere: the path decides, so two runs say the same thing.
        for url in urls { try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path) }
        let tied = try #require(try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0).groups.first)
        #expect(tied.files.map(\.path) == fixture.urls(["middle", "newest", "oldest"]).map(\.path))
    }

    @Test func cancellationKeepsWhatWasAlreadyFound() throws {
        let fixture = try DuplicateSetChecker.Fixture(specs: [
            Spec(path: "a", kind: .file(size: 20_000)),
            Spec(path: "a-copy", kind: .copy(of: "a")),
            Spec(path: "b", kind: .file(size: 20_000)),
            Spec(path: "b-copy", kind: .copy(of: "b")),
        ])
        defer { fixture.remove() }
        // Cancelled from the start: nothing is read, so nothing is reported and nothing is charged
        // as unreadable.
        let cancelled = try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0, isCancelled: { true })
        #expect(cancelled.groups.isEmpty)
        #expect(cancelled.unreadableFiles == 0)
        let complete = try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0)
        #expect(complete.groups.count == 2)
    }
}

// MARK: - Generated file sets

/// One file to create: fresh content of a given size, a copy of an earlier file, a link, or an exact
/// byte array.
private struct Spec: CustomStringConvertible {
    enum Kind {
        case file(size: Int)
        case copy(of: String)
        case hardLink(to: String)
        case symlink(to: String)
        case bytes(Data)
        /// A copy of `source` with one byte flipped: earliest, last, or middle.
        case mutatedCopy(of: String, at: MutationSite)
    }

    let path: String
    let kind: Kind

    /// Regular files, the only things a duplicate search looks at.
    var isRegularFile: Bool {
        switch kind {
        case .file, .copy, .bytes, .mutatedCopy: true
        case .hardLink, .symlink: false
        }
    }

    var description: String {
        switch kind {
        case .file(let size): "file \(path) (\(size) bytes)"
        case .copy(let source): "copy \(path) of \(source)"
        case .hardLink(let source): "hard link \(path) -> \(source)"
        case .symlink(let source): "symlink \(path) -> \(source)"
        case .bytes(let data): "file \(path) (\(data.count) bytes, fixed content)"
        case .mutatedCopy(let source, let site): "copy \(path) of \(source) with the \(site) byte flipped"
        }
    }
}

private enum MutationSite: String, CaseIterable {
    case first, middle, last
}

/// Deterministic generator: the whole state is the seed, so a reported seed reproduces a run.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(state: UInt64) { self.state = state }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private enum DuplicateSetGenerator {
    /// Sizes that cross every internal boundary: empty, tiny, the 4 KB opening sample, the 64 KB
    /// edges, the point where head and tail start to overlap, and comfortably larger files.
    private static let sizes = [0, 1, 7, 4095, 4096, 4097, 65_535, 65_536, 65_537, 131_072, 131_073, 200_000]

    static func specs(count: Int, using generator: inout SplitMix64) -> [Spec] {
        var specs: [Spec] = []
        for index in 0..<count {
            let path = "d\(index % 4)/f\(index)"
            let earlier = specs.filter(\.isRegularFile).map(\.path)
            let roll = Int.random(in: 0..<10, using: &generator)
            if earlier.isEmpty || roll < 4 {
                specs.append(Spec(path: path, kind: .file(size: sizes.randomElement(using: &generator)!)))
            } else if roll < 6 {
                specs.append(Spec(path: path, kind: .copy(of: earlier.randomElement(using: &generator)!)))
            } else if roll == 6 {
                specs.append(Spec(path: path, kind: .hardLink(to: earlier.randomElement(using: &generator)!)))
            } else if roll == 7 {
                specs.append(Spec(path: path, kind: .symlink(to: earlier.randomElement(using: &generator)!)))
            } else {
                // A copy that differs in exactly one byte, so size and most content match.
                specs.append(Spec(path: path, kind: .mutatedCopy(of: earlier.randomElement(using: &generator)!,
                                                                at: MutationSite.allCases.randomElement(using: &generator)!)))
            }
        }
        return specs
    }
}

// MARK: - Fixture, reference and comparison

private enum DuplicateSetChecker {
    /// The property. Returns nil when the finder agrees with byte equality, or a description of the
    /// first disagreement.
    static func check(_ specs: [Spec]) throws -> String? {
        let fixture = try Fixture(specs: specs)
        defer { fixture.remove() }
        // Every other path is offered twice: a repeated path must count once.
        var offered = fixture.paths
        offered += offered.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element : nil }
        let result = try DuplicateFinder.findChecked(paths: offered, minSize: 0)
        if result.cloudOnlyFiles != 0 { return "cloudOnlyFiles is \(result.cloudOnlyFiles) in a local fixture" }
        if result.unreadableFiles != 0 { return "unreadableFiles is \(result.unreadableFiles) in a readable fixture" }

        let expected = try reference(specs: specs, root: fixture.root)
        let actual = Set(result.groups.map(GroupSummary.init))
        guard actual == expected else {
            return """
                expected \(expected.count) groups, found \(result.groups.count)
                missing: \(expected.subtracting(actual).map(\.description).sorted())
                unexpected: \(actual.subtracting(expected).map(\.description).sorted())
                """
        }
        for group in result.groups {
            let order = group.files.map(\.modified)
            if order != order.sorted() { return "group \(group.hash.prefix(8)) is not oldest first" }
            if group.files.contains(where: \.sharesStorage) {
                return "group \(group.hash.prefix(8)) claims shared storage where no file is a clone"
            }
        }
        return nil
    }

    /// Byte-equality reference: one class per distinct content among regular files, with hard links
    /// collapsed to the smallest path of their inode.
    private static func reference(specs: [Spec], root: URL) throws -> Set<GroupSummary> {
        struct Entry { let path: String; let size: UInt64; let bytes: Data }
        var byInode: [String: Entry] = [:]
        for spec in specs {
            let path = root.appending(path: spec.path).path
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            let key = "\(st.st_dev):\(st.st_ino)"
            if let kept = byInode[key], kept.path <= path { continue }
            byInode[key] = Entry(path: path, size: UInt64(st.st_size),
                                 bytes: try Data(contentsOf: URL(fileURLWithPath: path)))
        }
        var byContent: [Data: [Entry]] = [:]
        for entry in byInode.values { byContent[entry.bytes, default: []].append(entry) }
        return Set(byContent.compactMap { bytes, entries in
            guard entries.count > 1 else { return nil }
            let size = UInt64(bytes.count)
            return GroupSummary(size: size, hash: sha256(of: bytes), paths: Set(entries.map(\.path)),
                                reclaimable: size * UInt64(entries.count - 1), hasSharedStorage: false)
        })
    }

    final class Fixture {
        let root: URL
        private let relativePaths: [String]

        init(specs: [Spec]) throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "dup-property-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            do {
                for spec in specs {
                    try Self.create(spec, in: root)
                }
            } catch {
                try? FileManager.default.removeItem(at: root)
                throw error
            }
            self.root = root
            self.relativePaths = specs.map(\.path)
        }

        private static func create(_ spec: Spec, in root: URL) throws {
            let url = root.appending(path: spec.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch spec.kind {
            case .file(let size):
                var data = Data(count: size)
                if size > 0 { data.withUnsafeMutableBytes { _ = arc4random_buf($0.baseAddress!, size) } }
                try data.write(to: url)
            case .copy(let source):
                try Data(contentsOf: root.appending(path: source)).write(to: url)
            case .hardLink(let source):
                try FileManager.default.linkItem(at: root.appending(path: source), to: url)
            case .symlink(let source):
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: root.appending(path: source))
            case .bytes(let data):
                try data.write(to: url)
            case .mutatedCopy(let source, let site):
                var data = try Data(contentsOf: root.appending(path: source))
                guard !data.isEmpty else { try data.write(to: url); return }
                let index = switch site {
                case .first: data.startIndex
                case .middle: data.startIndex + data.count / 2
                case .last: data.index(before: data.endIndex)
                }
                data[index] ^= 0xFF
                try data.write(to: url)
            }
        }

        /// Paths in spec order, with repeats kept.
        var paths: [String] { relativePaths.map { root.appending(path: $0).path } }

        func urls(_ relative: [String]) -> [URL] { relative.map { root.appending(path: $0) } }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The parts of a group a search must get right, comparable across implementations.
private struct GroupSummary: Hashable, CustomStringConvertible {
    let size: UInt64
    let hash: String
    let paths: Set<String>
    let reclaimable: UInt64
    let hasSharedStorage: Bool

    init(size: UInt64, hash: String, paths: Set<String>, reclaimable: UInt64, hasSharedStorage: Bool) {
        self.size = size
        self.hash = hash
        self.paths = paths
        self.reclaimable = reclaimable
        self.hasSharedStorage = hasSharedStorage
    }

    init(_ group: DuplicateGroup) {
        self.init(size: group.size, hash: group.hash, paths: Set(group.files.map(\.path)),
                  reclaimable: group.reclaimable, hasSharedStorage: group.files.contains(where: \.sharesStorage))
    }

    var description: String {
        "\(size) bytes × \(paths.count) files, frees \(reclaimable), hash \(hash.prefix(8)): \(paths.sorted().map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))"
    }
}
