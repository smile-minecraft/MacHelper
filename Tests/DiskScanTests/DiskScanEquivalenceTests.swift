import Darwin
import Foundation
import Testing
@testable import DiskScan

// MARK: - Deterministic PRNG

/// SplitMix64: fast, and reproducible from one number, so any failing tree can be rebuilt from
/// the seed printed in the failure message.
private struct PropertyRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ bound: Int) -> Int { bound <= 0 ? 0 : Int(next() % UInt64(bound)) }
}

// MARK: - Random tree specifications

/// One change to the fixture tree. Directories are named by their creation order (0 is the root,
/// which is created first), files by theirs.
private enum TreeOp {
    case directory(parent: Int, name: String)
    case file(parent: Int, name: String, bytes: Int)
    case hardLink(parent: Int, name: String, file: Int)
    case symlink(parent: Int, name: String, target: String)
}

private struct TreeSpec {
    var ops: [TreeOp] = []
    /// 0 keeps every file as a node; a positive value folds the smaller ones into their directory.
    var keepFilesLargerThan = 4096

    /// Small trees with every shape the scanner has to agree with: empty directories, nested
    /// directories, empty files, files on both sides of the keep threshold, hard links and symlinks.
    init(seed: UInt64) {
        var rng = PropertyRNG(seed: seed)
        keepFilesLargerThan = rng.int(2) == 0 ? 0 : 4096
        var directories = 0
        var files = 0
        var links = 0
        for _ in 0..<(6 + rng.int(18)) {
            let parent = rng.int(directories + 1)
            switch rng.int(10) {
            case 0, 1, 2, 3:
                ops.append(.directory(parent: parent, name: "d\(directories)"))
                directories += 1
            case 4, 5, 6, 7:
                let bytes = [0, 1, 512, 4096, 4097, 65_536][rng.int(6)]
                ops.append(.file(parent: parent, name: "f\(files).bin", bytes: bytes))
                files += 1
            case 8:
                if files > 0 {
                    ops.append(.hardLink(parent: parent, name: "h\(links)", file: rng.int(files)))
                    links += 1
                }
            default:
                // A short target keeps the link's own allocation at zero; whether it resolves is
                // irrelevant, the scanner must not follow it either way.
                let target = files > 0 ? "f\(rng.int(files)).bin" : "d0"
                ops.append(.symlink(parent: parent, name: "s\(links)", target: target))
                links += 1
            }
        }
    }

    /// Trees with hard links are compared as totals only: which of two links carries the shared
    /// bytes depends on the order the scanner happens to visit the directories in.
    var hasHardLinks: Bool {
        ops.contains { if case .hardLink = $0 { return true } else { return false } }
    }

    var description: String {
        ops.map { op in
            switch op {
            case let .directory(parent, name): "dir \(parent) \(name)"
            case let .file(parent, name, bytes): "file \(parent) \(name) \(bytes)B"
            case let .hardLink(parent, name, file): "link \(parent) \(name) -> file#\(file)"
            case let .symlink(parent, name, target): "symlink \(parent) \(name) -> \(target)"
            }
        }.joined(separator: "\n  ")
    }
}

private enum PropertyTree {
    /// Creates `spec` under `root`. Ops that point at something a shrinked spec removed are
    /// skipped, so any subsequence of a generated spec is still materializable.
    static func materialize(_ spec: TreeSpec, at root: String) throws {
        let fm = FileManager.default
        var directories = [root]
        var files: [String] = []
        for op in spec.ops {
            switch op {
            case let .directory(parent, name):
                guard parent < directories.count else { continue }
                let path = directories[parent] + "/" + name
                try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
                directories.append(path)
            case let .file(parent, name, bytes):
                guard parent < directories.count else { continue }
                let path = directories[parent] + "/" + name
                try Data(repeating: 0x5A, count: bytes).write(to: URL(fileURLWithPath: path))
                files.append(path)
            case let .hardLink(parent, name, file):
                guard parent < directories.count, file < files.count else { continue }
                guard link(files[file], directories[parent] + "/" + name) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            case let .symlink(parent, name, target):
                guard parent < directories.count else { continue }
                guard symlink(target, directories[parent] + "/" + name) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }
}

// MARK: - Independent reference

/// What the tree on disk holds, computed without any part of the scanner: `FileManager` lists the
/// names, `lstat` supplies the allocated bytes, and hard links are counted once per inode.
private struct ReferenceMeasurement {
    struct Entry: Equatable {
        let size: UInt64
        let fileCount: Int
    }

    private struct Inode: Hashable {
        let device: UInt64
        let number: UInt64
    }

    var totalSize: UInt64 = 0
    var nodeCount = 0
    var files = 0
    var directories = 0
    /// Absolute path to size and file count, for every directory and every file kept as a node.
    var entries: [String: Entry] = [:]

    static func measure(root: String, keepFilesLargerThan: UInt64) -> ReferenceMeasurement {
        var result = ReferenceMeasurement()
        var seenInodes = Set<Inode>()

        func walk(_ path: String) -> (size: UInt64, files: Int) {
            result.directories += 1
            result.nodeCount += 1
            var size: UInt64 = 0
            var fileCount = 0
            let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            for name in names.sorted() {
                let childPath = path + "/" + name
                var st = stat()
                guard lstat(childPath, &st) == 0 else { continue }
                if st.st_mode & S_IFMT == S_IFDIR {
                    let child = walk(childPath)
                    size += child.size
                    fileCount += child.files
                    result.entries[childPath] = Entry(size: child.size, fileCount: child.files)
                    continue
                }
                result.files += 1
                fileCount += 1
                let allocated = UInt64(max(st.st_blocks, 0)) * 512
                var counted = allocated
                if st.st_nlink > 1 {
                    let inode = Inode(device: UInt64(UInt32(bitPattern: st.st_dev)), number: UInt64(st.st_ino))
                    counted = seenInodes.insert(inode).inserted ? allocated : 0
                }
                size += counted
                if allocated >= keepFilesLargerThan {
                    result.nodeCount += 1
                    result.entries[childPath] = Entry(size: counted, fileCount: 1)
                }
            }
            return (size, fileCount)
        }

        let rootStats = walk(root)
        result.totalSize = rootStats.size
        result.entries[root] = Entry(size: rootStats.size, fileCount: rootStats.files)
        return result
    }
}

// MARK: - Property test

/// Scans `spec` and compares the result with the reference measurement.
/// Returns the first differences, or nil when the two agree.
private func differences(for spec: TreeSpec) throws -> String? {
    let base = FileManager.default.temporaryDirectory
        .appending(path: "diskscan-equivalence-\(UUID().uuidString)")
    let root = base.appending(path: "tree").path
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try PropertyTree.materialize(spec, at: root)

    var options = ScanOptions()
    options.keepFilesLargerThan = UInt64(spec.keepFilesLargerThan)
    let scanned = try DiskScanner(options: options).scan(URL(fileURLWithPath: root))
    let canonicalRoot = DiskScanner.canonicalPath(URL(fileURLWithPath: root))
    let reference = ReferenceMeasurement.measure(root: canonicalRoot,
                                                 keepFilesLargerThan: UInt64(spec.keepFilesLargerThan))

    var found: [String] = []
    func record(_ message: String) { if found.count < 3 { found.append(message) } }

    var nodes = 0
    scanned.root.forEach { _ in nodes += 1 }
    if scanned.root.size != reference.totalSize {
        record("total size \(scanned.root.size) != reference \(reference.totalSize)")
    }
    if nodes != reference.nodeCount { record("\(nodes) nodes, reference counted \(reference.nodeCount)") }
    if scanned.progress.files != reference.files {
        record("\(scanned.progress.files) files, reference counted \(reference.files)")
    }
    if scanned.progress.directories != reference.directories {
        record("\(scanned.progress.directories) directories, reference counted \(reference.directories)")
    }
    guard found.isEmpty, !spec.hasHardLinks else {
        return found.isEmpty ? nil : found.joined(separator: "; ")
    }
    scanned.root.forEach { node in
        guard let expected = reference.entries[node.path] else {
            record("scan kept \(node.path), reference has no such node")
            return
        }
        if node.size != expected.size {
            record("\(node.path) is \(node.size) bytes, reference \(expected.size)")
        }
        if node.isDirectory, node.fileCount != expected.fileCount {
            record("\(node.path) holds \(node.fileCount) files, reference \(expected.fileCount)")
        }
    }
    return found.isEmpty ? nil : found.joined(separator: "; ")
}

/// Shrinks a failing spec to a smaller one that still fails, so the reported case is readable.
private func shrink(_ spec: TreeSpec) throws -> TreeSpec {
    func fails(_ candidate: TreeSpec) throws -> Bool { try differences(for: candidate) != nil }
    var best = spec
    var attempts = 0
    var improved = true
    while improved, attempts < 400 {
        improved = false
        for index in best.ops.indices.reversed() {
            var candidate = best
            candidate.ops.remove(at: index)
            attempts += 1
            if try fails(candidate) { best = candidate; improved = true; break }
        }
        if improved { continue }
        for index in best.ops.indices {
            guard case let .file(parent, name, bytes) = best.ops[index], bytes > 0 else { continue }
            var candidate = best
            candidate.ops[index] = .file(parent: parent, name: name, bytes: bytes / 2)
            attempts += 1
            if try fails(candidate) { best = candidate; improved = true; break }
        }
    }
    return best
}

@Suite struct DiskScanEquivalenceTests {

    /// Random trees, fixed seed: the scan's total size, node count, per-directory file counts and
    /// per-node sizes must equal an independent `FileManager` + `lstat` walk of the same tree.
    /// `MH_DISKSCAN_PROPERTY_ITERATIONS` raises the iteration count and
    /// `MH_DISKSCAN_PROPERTY_SEED` replays another seed.
    @Test(.enabled(if: getuid() != 0))
    func scannedTreeMatchesIndependentReference() throws {
        let environment = ProcessInfo.processInfo.environment
        let iterations = environment["MH_DISKSCAN_PROPERTY_ITERATIONS"].flatMap(Int.init) ?? 20
        let baseSeed = environment["MH_DISKSCAN_PROPERTY_SEED"].flatMap(UInt64.init) ?? 0x5CA1_7E5E_0000_0001
        for iteration in 0..<iterations {
            let seed = baseSeed &+ UInt64(iteration)
            let spec = TreeSpec(seed: seed)
            guard let failure = try differences(for: spec) else { continue }
            let minimal = try shrink(spec)
            Issue.record("""
                seed \(seed) (iteration \(iteration)) disagrees with the reference: \(failure)
                smallest failing case found (keepFilesLargerThan \(minimal.keepFilesLargerThan)):
                  \(minimal.description)
                """)
        }
    }

    /// A symlinked directory is listed, not entered: it is one non-directory entry, and the tree
    /// behind it is counted once, where it actually lives.
    @Test(.enabled(if: getuid() != 0))
    func symlinkedDirectoriesAreNotFollowed() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "diskscan-symlink-\(UUID().uuidString)")
        let root = base.appending(path: "tree")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "real"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try Data(count: 65_536).write(to: root.appending(path: "real/big.bin"))
        try fm.createSymbolicLink(atPath: root.appending(path: "shortcut").path, withDestinationPath: "real")
        try fm.createSymbolicLink(atPath: root.appending(path: "dangling").path, withDestinationPath: "nowhere")

        var options = ScanOptions()
        options.keepFilesLargerThan = 0        // keep the links as nodes so their size is visible
        let scanned = try DiskScanner(options: options).scan(root)
        let reference = ReferenceMeasurement.measure(root: DiskScanner.canonicalPath(root),
                                                     keepFilesLargerThan: 0)

        // The link itself is an entry, the directory behind it is not scanned twice.
        #expect(scanned.progress.directories == 2)
        #expect(scanned.progress.files == 3)          // big.bin, shortcut, dangling
        #expect(scanned.root.size == reference.totalSize)
        var bigFiles = 0
        var links = 0
        scanned.root.forEach { node in
            if node.name == "big.bin" { bigFiles += 1 }
            if node.name == "shortcut" || node.name == "dangling" {
                links += 1
                #expect(!node.isDirectory)
            }
        }
        #expect(bigFiles == 1)
        #expect(links == 2)
    }
}
