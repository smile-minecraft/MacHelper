import CryptoKit
import Foundation

/// One node of a saved scan tree: a serializable mirror of `DiskNode`.
/// Files that were too small to keep as nodes live in their directory's `smallFilesSize`.
public struct CachedNode: Codable, Sendable, Equatable {
    public var name: String
    public var isDirectory: Bool
    public var modified: Date
    /// Allocated bytes on disk (as reported by the original scan).
    public var size: UInt64
    public var fileCount: Int
    public var smallFilesSize: UInt64
    public var smallFilesCount: Int
    /// errno captured during the scan if this directory could not be read, otherwise 0.
    public var readError: Int32
    /// True when this node stands for a cloud-only (dataless) folder that was skipped, never opened or read.
    public var skippedCloudOnly: Bool
    public var children: [CachedNode]

    public init(name: String, isDirectory: Bool, modified: Date, size: UInt64,
                fileCount: Int, smallFilesSize: UInt64, smallFilesCount: Int,
                readError: Int32, skippedCloudOnly: Bool, children: [CachedNode]) {
        self.name = name
        self.isDirectory = isDirectory
        self.modified = modified
        self.size = size
        self.fileCount = fileCount
        self.smallFilesSize = smallFilesSize
        self.smallFilesCount = smallFilesCount
        self.readError = readError
        self.skippedCloudOnly = skippedCloudOnly
        self.children = children
    }

    init(diskNode: DiskNode) {
        self.init(name: diskNode.name, isDirectory: diskNode.isDirectory, modified: diskNode.modified,
                  size: diskNode.size, fileCount: diskNode.fileCount,
                  smallFilesSize: diskNode.smallFilesSize, smallFilesCount: diskNode.smallFilesCount,
                  readError: diskNode.readError, skippedCloudOnly: diskNode.skippedCloudOnly,
                  children: diskNode.children.map(CachedNode.init(diskNode:)))
    }
}

/// The saved tree as one flat array per field, in pre-order.
///
/// Nodes keep their pre-order positions, so a node's children are not adjacent: every node
/// records the index of its parent instead. Rebuilding walks the arrays once, back to front,
/// which is safe because a parent always precedes its children.
fileprivate struct FlatScanTree: Sendable {
    var names: [String] = []
    var isDirectory: [Bool] = []
    /// Seconds since 1970, so the field stays one number per node.
    var modified: [Double] = []
    var size: [UInt64] = []
    var fileCount: [Int] = []
    var smallFilesSize: [UInt64] = []
    var smallFilesCount: [Int] = []
    var readError: [Int32] = []
    var skippedCloudOnly: [Bool] = []
    /// Index of this node's parent in the same arrays; -1 for the root.
    var parentIndex: [Int32] = []

    /// Captures a live or restored `DiskNode` tree. Iterative, like every other walk here, so a
    /// very deep tree cannot overflow the stack.
    init(_ root: DiskNode) {
        var stack: [(node: DiskNode, parent: Int32)] = [(root, -1)]
        while let (node, parent) = stack.popLast() {
            append(node.name, node.isDirectory, node.modified, node.size, node.fileCount,
                   node.smallFilesSize, node.smallFilesCount, node.readError, node.skippedCloudOnly, parent)
            let index = Int32(names.count - 1)
            // Reversed so the flat order visits siblings in the order the scan left them.
            for child in node.children.reversed() { stack.append((child, index)) }
        }
    }

    /// Converts a tree read from a v1 snapshot.
    init(cachedRoot: CachedNode) {
        var stack: [(node: CachedNode, parent: Int32)] = [(cachedRoot, -1)]
        while let (node, parent) = stack.popLast() {
            append(node.name, node.isDirectory, node.modified, node.size, node.fileCount,
                   node.smallFilesSize, node.smallFilesCount, node.readError, node.skippedCloudOnly, parent)
            let index = Int32(names.count - 1)
            for child in node.children.reversed() { stack.append((child, index)) }
        }
    }

    init(names: [String], isDirectory: [Bool], modified: [Double], size: [UInt64], fileCount: [Int],
         smallFilesSize: [UInt64], smallFilesCount: [Int], readError: [Int32], skippedCloudOnly: [Bool],
         parentIndex: [Int32]) {
        self.names = names
        self.isDirectory = isDirectory
        self.modified = modified
        self.size = size
        self.fileCount = fileCount
        self.smallFilesSize = smallFilesSize
        self.smallFilesCount = smallFilesCount
        self.readError = readError
        self.skippedCloudOnly = skippedCloudOnly
        self.parentIndex = parentIndex
    }

    private mutating func append(_ name: String, _ isDirectory: Bool, _ modified: Date, _ size: UInt64,
                                 _ fileCount: Int, _ smallFilesSize: UInt64, _ smallFilesCount: Int,
                                 _ readError: Int32, _ skippedCloudOnly: Bool, _ parent: Int32) {
        names.append(name)
        self.isDirectory.append(isDirectory)
        self.modified.append(modified.timeIntervalSince1970)
        self.size.append(size)
        self.fileCount.append(fileCount)
        self.smallFilesSize.append(smallFilesSize)
        self.smallFilesCount.append(smallFilesCount)
        self.readError.append(readError)
        self.skippedCloudOnly.append(skippedCloudOnly)
        parentIndex.append(parent)
    }

    /// True when every field has the same length and the parent indices describe one tree whose
    /// root is a directory first node. Checked when a snapshot is read, so the walks below can
    /// trust it: a restored file that holds children, or a negative count, would otherwise show up
    /// as a broken tree long after the snapshot was read.
    var isWellFormed: Bool {
        let count = names.count
        guard count > 0, isDirectory.count == count, modified.count == count, size.count == count,
              fileCount.count == count, smallFilesSize.count == count, smallFilesCount.count == count,
              readError.count == count, skippedCloudOnly.count == count, parentIndex.count == count,
              parentIndex[0] == -1, isDirectory[0] else { return false }
        for i in 0..<count {
            if fileCount[i] < 0 || smallFilesCount[i] < 0 { return false }
            if i == 0 { continue }
            let parent = Int(parentIndex[i])
            if parent < 0 || parent >= i { return false }
            // Only a directory can be someone's parent.
            if !isDirectory[parent] { return false }
        }
        return true
    }

    /// Nested mirror of the tree, built back to front: a node's children all sit at higher indices.
    func cachedTree() -> CachedNode {
        guard !names.isEmpty else { return Self.emptyNode }
        var pending = [[CachedNode]](repeating: [], count: names.count)
        var root: CachedNode?
        for i in stride(from: names.count - 1, through: 0, by: -1) {
            pending[i].reverse()   // collected back to front above; siblings go back in order
            let node = CachedNode(name: names[i], isDirectory: isDirectory[i],
                                  modified: Date(timeIntervalSince1970: modified[i]), size: size[i],
                                  fileCount: fileCount[i], smallFilesSize: smallFilesSize[i],
                                  smallFilesCount: smallFilesCount[i], readError: readError[i],
                                  skippedCloudOnly: skippedCloudOnly[i], children: pending[i])
            let parent = Int(parentIndex[i])
            if parent < 0 { root = node } else { pending[parent].append(node) }
        }
        return root ?? Self.emptyNode
    }

    /// Builds `DiskNode` objects straight from the arrays, skipping the nested mirror entirely.
    func diskTree(rootPath: String) -> DiskNode? {
        guard !names.isEmpty else { return nil }
        var nodes: [DiskNode] = []
        nodes.reserveCapacity(names.count)
        for i in 0..<names.count {
            let parent = Int(parentIndex[i])
            let node = DiskNode(name: names[i], isDirectory: isDirectory[i],
                                modified: Date(timeIntervalSince1970: modified[i]),
                                parent: parent < 0 ? nil : nodes[parent],
                                rootPath: parent < 0 ? rootPath : nil)
            node.restoredFromCache = true
            node.size = size[i]
            node.fileCount = fileCount[i]
            node.smallFilesSize = smallFilesSize[i]
            node.smallFilesCount = smallFilesCount[i]
            node.readError = readError[i]
            node.skippedCloudOnly = skippedCloudOnly[i]
            if parent >= 0 { nodes[parent].children.append(node) }
            nodes.append(node)
        }
        return nodes[0]
    }

    /// Only reachable if a well-formedness check was skipped; keep the API non-optional.
    private static let emptyNode = CachedNode(name: "", isDirectory: true, modified: Date(), size: 0,
                                              fileCount: 0, smallFilesSize: 0, smallFilesCount: 0,
                                              readError: 0, skippedCloudOnly: false, children: [])
}

/// A complete, restorable record of one scan.
///
/// Restored trees describe what was on disk at `scannedAt`; the volume may be unmounted,
/// permissions may have changed, or a path may now name different content. They exist so the
/// UI can show the previous picture together with `scannedAt`. They are never authoritative
/// for any operation that reads or removes data.
public struct ScanResultSnapshot: Codable, Sendable {
    /// 1 stored the tree as nested `CachedNode` objects, one JSON object per node.
    /// 2 stores the tree as one flat array per field, in pre-order, with a `parentIndex` per node.
    public static let currentSchemaVersion = 2

    /// Bumped when the on-disk format changes; older formats stay readable, unknown ones are rejected.
    public let schemaVersion: Int
    /// Absolute path the scan was rooted at (symlinks resolved).
    public let rootPath: String
    public let scannedAt: Date
    public let elapsed: TimeInterval
    public let progress: ScanProgress

    /// The tree as flat parallel arrays (see `FlatScanTree`).
    /// A snapshot with tens of thousands of nodes writes each field once instead of repeating ten
    /// keys per node, and reads one array at a time instead of opening a container per node;
    /// measured on a 43,567-file tree that is ~4x cheaper to encode and ~1.6x cheaper to decode.
    fileprivate let tree: FlatScanTree

    /// Captures `result`'s tree and scan metadata. Pure mapping with no I/O.
    public init(result: ScanResult, scannedAt: Date = Date()) {
        schemaVersion = Self.currentSchemaVersion
        rootPath = result.root.path
        self.scannedAt = scannedAt
        elapsed = result.elapsed
        progress = result.progress
        tree = FlatScanTree(result.root)
    }

    /// The saved tree as nested `CachedNode` objects, rebuilt from the flat arrays on every access.
    /// Prefer `rebuildTree()` when a `DiskNode` tree is what the caller needs: it builds those
    /// directly, without the intermediate nodes this property allocates.
    public var root: CachedNode { tree.cachedTree() }

    /// Rebuilds the tree with `restoredFromCache` set on every node.
    /// Restoration must not open or traverse `rootPath`: every byte shown comes from this snapshot.
    public func rebuildTree() -> DiskNode? {
        tree.diskTree(rootPath: rootPath)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, rootPath, scannedAt, elapsed, progress
        /// v1 only: the tree as nested objects.
        case root
        /// v2 only: the tree as one array per field, pre-order.
        case names, isDirectory, modified, size, fileCount, smallFilesSize, smallFilesCount,
             readError, skippedCloudOnly, parentIndex
    }

    private enum VersionKey: String, CodingKey { case schemaVersion }

    public init(from decoder: Decoder) throws {
        // Read the version first: it decides how the tree below is laid out.
        let version = try decoder.container(keyedBy: VersionKey.self).decode(Int.self, forKey: .schemaVersion)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = version
        rootPath = try c.decode(String.self, forKey: .rootPath)
        scannedAt = try c.decode(Date.self, forKey: .scannedAt)
        elapsed = try c.decode(TimeInterval.self, forKey: .elapsed)
        progress = try c.decode(ScanProgress.self, forKey: .progress)
        switch version {
        case 1:
            // Saved by an older build: convert once here, then save it back as v2 on the next save.
            tree = FlatScanTree(cachedRoot: try c.decode(CachedNode.self, forKey: .root))
        case 2:
            tree = try Self.flatTree(from: c)
        default:
            throw DecodingError.dataCorruptedError(forKey: CodingKeys.schemaVersion, in: c,
                                                   debugDescription: "unsupported schemaVersion \(version)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try c.encode(rootPath, forKey: .rootPath)
        try c.encode(scannedAt, forKey: .scannedAt)
        try c.encode(elapsed, forKey: .elapsed)
        try c.encode(progress, forKey: .progress)
        try c.encode(tree.names, forKey: .names)
        try c.encode(tree.isDirectory, forKey: .isDirectory)
        try c.encode(tree.modified, forKey: .modified)
        try c.encode(tree.size, forKey: .size)
        try c.encode(tree.fileCount, forKey: .fileCount)
        try c.encode(tree.smallFilesSize, forKey: .smallFilesSize)
        try c.encode(tree.smallFilesCount, forKey: .smallFilesCount)
        try c.encode(tree.readError, forKey: .readError)
        try c.encode(tree.skippedCloudOnly, forKey: .skippedCloudOnly)
        try c.encode(tree.parentIndex, forKey: .parentIndex)
    }

    /// Decodes the v2 flat arrays and checks that they really describe one tree.
    private static func flatTree(from c: KeyedDecodingContainer<CodingKeys>) throws -> FlatScanTree {
        let tree = FlatScanTree(names: try c.decode([String].self, forKey: .names),
                                isDirectory: try c.decode([Bool].self, forKey: .isDirectory),
                                modified: try c.decode([Double].self, forKey: .modified),
                                size: try c.decode([UInt64].self, forKey: .size),
                                fileCount: try c.decode([Int].self, forKey: .fileCount),
                                smallFilesSize: try c.decode([UInt64].self, forKey: .smallFilesSize),
                                smallFilesCount: try c.decode([Int].self, forKey: .smallFilesCount),
                                readError: try c.decode([Int32].self, forKey: .readError),
                                skippedCloudOnly: try c.decode([Bool].self, forKey: .skippedCloudOnly),
                                parentIndex: try c.decode([Int32].self, forKey: .parentIndex))
        guard tree.isWellFormed else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription:
                "scan tree arrays do not describe one pre-order tree: fields differ in length, "
                + "a parentIndex is missing, or a parent does not precede its children"))
        }
        return tree
    }
}

public enum ScanCacheError: Error, Equatable {
    /// A cancelled scan must never be persisted.
    case cancelledScan
}

/// Persistent store for one snapshot per scanned location.
///
/// Layout: `<directory>/<16 hex of SHA-256 of rootPath>.json`, sibling to the change-comparison
/// snapshots in `MacHelper/scans` but kept separate so the two never overwrite each other.
/// The directory is created owner-only (0o700) and files are written owner-only (0o600).
/// Snapshots contain absolute paths of the user's files; they stay on this Mac, are readable
/// only by this user, and are never uploaded or shared.
///
/// Reading a snapshot never opens, lists, or stats anything under `rootPath`; it only reads
/// the snapshot file itself. Saving is atomic (temporary file, then rename) and replaces only
/// the previous snapshot of that location. A cancelled scan persists nothing, so the previous
/// snapshot is left intact.
public struct ScanResultCache: Sendable {
    public static let defaultDirectoryName = "scan-results"

    public let directory: URL

    /// `nil` uses `~/Library/Application Support/MacHelper/scan-results`. Tests pass their own directory.
    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/MacHelper/\(Self.defaultDirectoryName)")
    }

    /// Saves `snapshot`, atomically replacing this location's previous snapshot.
    public func save(_ snapshot: ScanResultSnapshot) throws {
        let url = fileURL(for: snapshot.rootPath)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // An existing directory keeps its old mode, so drop group and other access before
        // anything is written. The owner's own bits are left as they are.
        let mode = (try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int) ?? 0o700
        if mode & 0o077 != 0 {
            try FileManager.default.setAttributes([.posixPermissions: mode & 0o700], ofItemAtPath: directory.path)
        }
        // Atomic write: a temporary file in this directory, then rename, replacing the old snapshot.
        // The file is created owner-only, so its contents are never readable by others, not
        // even between the write and a later chmod.
        try Self.writeOwnerOnly(JSONEncoder().encode(snapshot), to: url)
    }

    private static func writeOwnerOnly(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp").path
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var failure: Int32 = 0
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = errno
                    return
                }
                offset += written
            }
        }
        if failure == 0, fsync(fd) != 0 { failure = errno }
        close(fd)
        if failure == 0, rename(temporary, url.path) != 0 { failure = errno }
        if failure != 0 {
            unlink(temporary)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
    }

    /// Persists the outcome of a completed scan. A cancelled scan is refused before anything
    /// is written, so any previously saved snapshot stays intact.
    public func save(result: ScanResult, scannedAt: Date = Date()) throws {
        guard !result.cancelled else { throw ScanCacheError.cancelledScan }
        try save(ScanResultSnapshot(result: result, scannedAt: scannedAt))
    }

    /// Returns the saved snapshot for `rootPath`, or nil when it is missing, unreadable,
    /// carries another `rootPath`, or was written in a format this build cannot read. Never touches `rootPath`.
    public func load(rootPath: String) -> ScanResultSnapshot? {
        guard let data = try? Data(contentsOf: fileURL(for: rootPath)) else { return nil }
        // Unknown schema versions fail to decode, so a future format is rejected here too.
        guard let snapshot = try? JSONDecoder().decode(ScanResultSnapshot.self, from: data) else { return nil }
        guard snapshot.rootPath == rootPath else { return nil }
        return snapshot
    }

    /// Deletes the saved snapshot for `rootPath`. Succeeds when none exists.
    public func clear(rootPath: String) throws {
        do {
            try FileManager.default.removeItem(at: fileURL(for: rootPath))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing saved for this location: clearing is already done.
        }
    }

    /// Exposed for tests that plant damaged snapshot files at the expected location.
    func fileURL(for rootPath: String) -> URL {
        let digest = SHA256.hash(data: Data(rootPath.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(digest).json")
    }
}

/// Gate for any operation that reads or removes data.
///
/// A restored tree is a record of the past: the volume may be unmounted, permissions may have
/// changed, and a path may name different content than it did at scan time
/// (a file moved back to the cloud, or replaced by new content). None of these can be told
/// apart from inside the snapshot, so restored trees can be browsed only — no removing,
/// no collecting, and no content hashing (hashing would read the file and, for dataless
/// cloud files, could materialize it). Only a live scan re-authorizes those operations.
public enum ScanCacheSafety {
    /// True only when `node` itself came from a live scan. Every node of a restored tree carries
    /// `restoredFromCache`, so restored trees are rejected whether the caller passes the root or
    /// any descendant.
    public static func isLiveScan(_ node: DiskNode) -> Bool {
        !node.restoredFromCache
    }
}
