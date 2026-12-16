import Darwin
import Foundation
import Testing
@testable import DiskScan

// MARK: - The previous attribution, kept as the reference

/// Deciding ownership exactly as the scanner did before the sort keys were precomputed: every
/// comparison rebuilt both full paths with `DiskNode.path`, a recursive getter, and the files were
/// taken in that order, each `(kind, key)` counting its full allocation once. The shipped ordering
/// has to reproduce this result file by file, so the tests below replay it on the same input.
private func legacySharedAttribution(files: [SharedFile]) -> [UInt64] {
    let ordered = files.enumerated().sorted { lhs, rhs in
        let a = lhs.element
        let b = rhs.element
        let ka = a.dir.path + "/" + a.name
        let kb = b.dir.path + "/" + b.name
        if ka != kb { return ka < kb }
        if a.kind == .hardLink, b.kind == .clone { return true }
        if a.kind == .clone, b.kind == .hardLink { return false }
        return a.key < b.key
    }
    var counted = [UInt64](repeating: 0, count: files.count)
    var seenHardLinks = Set<UInt64>()
    var seenClones = Set<UInt64>()
    for (index, file) in ordered {
        let first = file.kind == .hardLink ? seenHardLinks.insert(file.key).inserted : seenClones.insert(file.key).inserted
        counted[index] = first ? file.full : (file.kind == .hardLink ? 0 : file.unshared)
    }
    return counted
}

// MARK: - Fixture

/// A tree in the temporary directory (APFS on the boot volume, so `clonefile` makes real clones)
/// whose shared files sit in directories named to make the ordering interesting. "!" (0x21),
/// " " (0x20), "-" (0x2D) and "." (0x2E) all sort below "/" (0x2F), so "a-1/hl1.bin" comes before
/// "a/hl1.bin" even though the directory "a" comes before "a-1": a comparator over
/// (directory, name) pairs would hand the allocation to the other file.
private final class SharedFixture {
    struct Group {
        /// Paths relative to the root, in the order they were created.
        let paths: [String]
        /// The member the full-path rule gives the whole allocation to.
        let carriesFull: String
    }

    let root: URL
    let canonicalRoot: String
    private(set) var hardLinkGroups: [Group] = []
    /// Empty when `clonefile` is unavailable here (the temporary directory is not on APFS).
    private(set) var cloneGroups: [Group] = []
    private let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appending(path: "diskscan-shared-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        canonicalRoot = DiskScanner.canonicalPath(root)
        do {
            hardLinkGroups = try makeHardLinkGroups()
            cloneGroups = try makeCloneGroups()
            try addUnsharedFiles()
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    deinit { try? fm.removeItem(at: root) }

    /// Allocated bytes on disk: the number the scanner reads from the directory listing.
    func allocated(_ rel: String) -> UInt64 {
        let url = root.appending(path: rel)
        return UInt64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
    }

    private func write(_ rel: String, bytes: Int) throws {
        let url = root.appending(path: rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Random content, so APFS neither compresses nor deduplicates it.
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
        try data.write(to: url)
    }

    private func makeHardLinkGroups() throws -> [Group] {
        // (bytes, paths, the member that carries the allocation)
        let specs: [(Int, [String], String)] = [
            // "a-1" and "a.d" sort before "a/", so the link in "a" counts nothing.
            (2 << 20, ["a/hl1.bin", "a-1/hl1.bin", "a.d/hl1.bin"], "a-1/hl1.bin"),
            // One directory down, and "b-dir" before "b/".
            (2_621_440, ["b/hl2.bin", "b-dir/hl2.bin", "b/nested/hl2.bin"], "b-dir/hl2.bin"),
            // Inside one directory: names below "/" order by their own characters.
            (1_572_864, ["plain/ hl3.bin", "plain/!hl3.bin", "plain/-hl3.bin", "plain/.hl3.bin", "plain/hl3.bin"],
             "plain/ hl3.bin"),
            // Nested directories, "!deep" before "deep".
            (1_310_720, ["d/!deep/hl4.bin", "d/deep/hl4.bin", "d/deep/more/hl4.bin"], "d/!deep/hl4.bin"),
            // A link at the root against one in a subdirectory.
            (1_572_864, ["hl5.bin", "z/hl5.bin"], "hl5.bin"),
            // A hidden directory against a plain one.
            (1_572_864, [".dot/hl6.bin", "0dir/hl6.bin"], ".dot/hl6.bin"),
        ]
        var groups: [Group] = []
        for (bytes, paths, carriesFull) in specs {
            try write(paths[0], bytes: bytes)
            let original = root.appending(path: paths[0])
            for rel in paths.dropFirst() {
                let dest = root.appending(path: rel)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard link(original.path, dest.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            groups.append(Group(paths: paths, carriesFull: carriesFull))
        }
        return groups
    }

    private func makeCloneGroups() throws -> [Group] {
        // (bytes, original, clones, the member that carries the allocation)
        let specs: [(Int, String, [String], String)] = [
            (4 << 20, "c/orig.bin", ["c-1/clone.bin", "c.d/clone.bin"], "c-1/clone.bin"),
            (3 << 20, "c/orig2.bin", ["c/!clone2.bin", "c-1/clone2.bin"], "c-1/clone2.bin"),
            // A clone whose own name sorts before the original's inside the same directory.
            (2 << 20, "c2/orig3.bin", ["c2/!clone3.bin"], "c2/!clone3.bin"),
        ]
        var groups: [Group] = []
        for (bytes, source, clones, carriesFull) in specs {
            try write(source, bytes: bytes)
            let original = root.appending(path: source)
            var made: [URL] = []
            for rel in clones {
                let dest = root.appending(path: rel)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard clonefile(original.path, dest.path, 0) == 0 else { break }
                made.append(dest)
            }
            // A family needs every member it was meant to have: a partial one would change which
            // path carries the allocation. Without clone support the spec is left out entirely.
            guard made.count == clones.count else {
                for url in made { try? fm.removeItem(at: url) }
                continue
            }
            groups.append(Group(paths: [source] + clones, carriesFull: carriesFull))
        }
        return groups
    }

    private func addUnsharedFiles() throws {
        for (rel, bytes) in [("plain/tiny.txt", 3000), ("a/tiny.txt", 4000), ("c.d/tiny.txt", 512)] {
            try write(rel, bytes: bytes)
        }
    }
}

// MARK: - Tests

@Suite struct SharedAttributionTests {
    /// Every directory's size and every shared file's share stay what the previous comparator
    /// produced, whatever the number of workers and whether small files become nodes.
    @Test func attributionMatchesThePreviousAlgorithmInEveryConfiguration() throws {
        let fixture = try SharedFixture()
        var problems: [String] = []

        // The two keep thresholds produce different node sets, so scans are only compared with
        // each other inside one threshold; both are compared with the reference.
        for keepAll in [true, false] {
            var baseline: [String: UInt64]?
            var baselineLabel = ""
            for threads in [1, 2, 4, 8] {
                var options = ScanOptions()
                options.threads = threads
                if keepAll { options.keepFilesLargerThan = 0 }
                let label = "threads \(threads), keepFilesLargerThan \(options.keepFilesLargerThan)"

                let scanner = DiskScanner(options: options)
                var collected: [SharedFile] = []
                scanner.sharedFilesObserver = { collected = $0 }
                let root = try scanner.scan(fixture.root).root
                guard !collected.isEmpty else {
                    problems.append("\(label): no shared file was collected")
                    continue
                }
                // The path each worker wrote is the one the previous comparator rebuilt.
                for file in collected where file.sortKey != file.dir.path + "/" + file.name {
                    problems.append("\(label): sort key \(file.sortKey) != \(file.dir.path)/\(file.name)")
                }
                let previous = legacySharedAttribution(files: collected)
                let current = DiskScanner.sharedAttribution(files: collected)
                var previousByNode: [ObjectIdentifier: UInt64] = [:]
                for (index, file) in collected.enumerated() {
                    if current[index] != previous[index] {
                        problems.append("\(label): \(file.sortKey) counts \(current[index]), previous algorithm \(previous[index])")
                    }
                    // Every shared file of the fixture is at least 1 MiB, so it is a node even when
                    // small files are folded into their directory.
                    guard let node = file.node else {
                        problems.append("\(label): \(file.sortKey) was not kept as a node")
                        continue
                    }
                    previousByNode[ObjectIdentifier(node)] = previous[index]
                }
                // What each directory must hold: the shared files contribute what the previous
                // algorithm decided, everything else keeps the allocation it was scanned with.
                func expectedSize(_ node: DiskNode) -> UInt64 {
                    if !node.isDirectory { return previousByNode[ObjectIdentifier(node)] ?? node.size }
                    var size = node.smallFilesSize
                    for child in node.children { size += expectedSize(child) }
                    return size
                }
                var snapshot: [String: UInt64] = [:]
                root.forEach { node in
                    snapshot[node.path] = node.size
                    guard node.isDirectory else { return }
                    let expected = expectedSize(node)
                    if node.size != expected {
                        problems.append("\(label): \(node.path) is \(node.size) bytes, previous algorithm gives \(expected)")
                    }
                }
                // Scans with the same options also have to agree with each other.
                if let baseline {
                    for path in Set(baseline.keys).union(snapshot.keys).sorted() where baseline[path] != snapshot[path] {
                        let other = baseline[path].map(String.init) ?? "missing"
                        let mine = snapshot[path].map(String.init) ?? "missing"
                        problems.append("\(label): \(path) is \(mine), \(baselineLabel) gives \(other)")
                    }
                } else {
                    baseline = snapshot
                    baselineLabel = label
                }
            }
        }

        #expect(problems.isEmpty, "\(problems.count) problems, first: \(problems.prefix(4))")
    }

    /// The allocation follows the full path string, not the directory names: a character below "/"
    /// in a directory name makes that directory's file come first.
    @Test func fullAllocationFollowsTheFullPathString() throws {
        let fixture = try SharedFixture()
        var options = ScanOptions()
        options.keepFilesLargerThan = 0
        let root = try DiskScanner(options: options).scan(fixture.root).root
        func size(_ rel: String) -> UInt64? { root.descendant(atPath: fixture.canonicalRoot + "/" + rel)?.size }

        #expect(fixture.hardLinkGroups.count == 6)
        for group in fixture.hardLinkGroups {
            for path in group.paths {
                let expected = path == group.carriesFull ? fixture.allocated(path) : 0
                #expect(size(path) == expected, "\(path)")
                #expect(fixture.allocated(path) > 0, "\(path) has an allocation to share")
            }
        }
    }

    /// A clone family pays its blocks once, at the member the full-path order reaches first.
    @Test func cloneFamilyPaysOnceAtItsFirstPath() throws {
        let fixture = try SharedFixture()
        guard !fixture.cloneGroups.isEmpty else {
            print("clonefile unsupported here; skipping the clone family check")
            return
        }
        var options = ScanOptions()
        options.keepFilesLargerThan = 0
        let root = try DiskScanner(options: options).scan(fixture.root).root
        func size(_ rel: String) -> UInt64? { root.descendant(atPath: fixture.canonicalRoot + "/" + rel)?.size }

        for group in fixture.cloneGroups {
            let full = fixture.allocated(group.carriesFull)
            #expect(full > 0)
            #expect(size(group.carriesFull) == full, "\(group.carriesFull) carries the family")
            for path in group.paths where path != group.carriesFull {
                let counted = try #require(size(path))
                // Untouched clones share every block, so only their private bytes can count.
                #expect(counted < full, "\(path) counts \(counted) of \(full)")
            }
            let total = group.paths.reduce(UInt64(0)) { $0 + (size($1) ?? 0) }
            #expect(total >= full && total < full * UInt64(group.paths.count), "\(total) for \(group.paths.count) members")
        }
    }
}

// MARK: - Benchmark

/// Compares deciding ownership the old way against the precomputed keys on a synthetic tree that
/// never touches the disk. It is not part of a normal test run: set
/// `DISKSCAN_SHARED_ATTRIBUTION_BENCHMARK=1` to enable it. The numbers are for people to read; the
/// assertions are that both orderings agree and that the precomputed one is at least ten times
/// faster.
@Suite struct SharedAttributionBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DISKSCAN_SHARED_ATTRIBUTION_BENCHMARK"] != nil))
    func precomputedSortKeysAttributeFarFaster() throws {
        let fileCount = 200_000
        let levels = 10

        // Directory nodes ten levels deep, two branches per level.
        let root = DiskNode(name: "bench", isDirectory: true, modified: Date(), parent: nil, rootPath: "/Volumes/Bench")
        var directories: [DiskNode] = []
        var level: [DiskNode] = [root]
        for depth in 0..<levels {
            var next: [DiskNode] = []
            for parent in level {
                for branch in 0..<2 {
                    let dir = DiskNode(name: "level\(depth)-\(branch)", isDirectory: true, modified: Date(), parent: parent)
                    parent.children.append(dir)
                    next.append(dir)
                }
            }
            directories.append(contentsOf: next)
            level = next
        }

        var names: [String] = []
        names.reserveCapacity(fileCount)
        var directoryOf: [Int] = []
        directoryOf.reserveCapacity(fileCount)
        var facts: [(kind: SharedFile.Kind, key: UInt64, full: UInt64, unshared: UInt64)] = []
        facts.reserveCapacity(fileCount)
        for i in 0..<fileCount {
            names.append("file\(i).bin")
            directoryOf.append(i % directories.count)
            facts.append((i % 3 == 0 ? .clone : .hardLink, UInt64(i / 2), UInt64(2 << 20), UInt64(1 << 20)))
        }

        // The walker already holds the directory's path when it lists it, so the precomputed keys
        // start from those.
        var directoryPaths: [String] = []
        directoryPaths.reserveCapacity(directories.count)
        for dir in directories { directoryPaths.append(dir.path) }

        let collectionStart = Date()
        var files: [SharedFile] = []
        files.reserveCapacity(fileCount)
        for i in 0..<fileCount {
            let fact = facts[i]
            files.append(SharedFile(kind: fact.kind, key: fact.key, full: fact.full, unshared: fact.unshared,
                                    node: nil, dir: directories[directoryOf[i]], name: names[i],
                                    sortKey: directoryPaths[directoryOf[i]] + "/" + names[i]))
        }
        let collectionSeconds = Date().timeIntervalSince(collectionStart)

        let attributeStart = Date()
        let current = DiskScanner.sharedAttribution(files: files)
        let attributeSeconds = Date().timeIntervalSince(attributeStart)
        let currentSeconds = collectionSeconds + attributeSeconds

        let previousStart = Date()
        let previous = legacySharedAttribution(files: files)
        let previousSeconds = Date().timeIntervalSince(previousStart)

        #expect(current == previous)
        #expect(current.count == fileCount)
        #expect(current.contains { $0 > 0 })

        let speedup = previousSeconds / max(currentSeconds, 0.000_001)
        func seconds(_ value: Double) -> String { String(format: "%.3f", value) }
        print("shared attribution, \(fileCount) files over \(directories.count) directories \(levels) levels deep: " +
              "previous \(seconds(previousSeconds)) s, precomputed keys \(seconds(currentSeconds)) s " +
              "(collecting \(seconds(collectionSeconds)) s, sorting \(seconds(attributeSeconds)) s), " +
              "\(String(format: "%.1f", speedup))x faster")
        #expect(speedup >= 10)
    }
}
