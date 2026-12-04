import CryptoKit
import Darwin
import Foundation

/// Files with identical content.
public struct DuplicateGroup: Codable, Sendable, Hashable, Identifiable {
    public struct File: Codable, Sendable, Hashable, Identifiable {
        public var id: String { path }
        public let path: String
        public let modified: Date
        /// An APFS clone of another file in the group: they share storage, so deleting just one of them
        /// frees (almost) nothing.
        public let sharesStorage: Bool
    }

    public var id: String { hash }
    public let hash: String
    /// Size of one copy, in bytes.
    public let size: UInt64
    /// Oldest first: the usual one to keep.
    public let files: [File]

    /// Space freed by keeping one copy: clones of one another count as a single copy.
    public let reclaimable: UInt64
}

/// Outcome of a duplicate search.
public struct DuplicateSearchResult: Sendable {
    public let groups: [DuplicateGroup]
    /// Files skipped before any content was read because they were cloud-only (dataless).
    public let cloudOnlyFiles: Int
    /// Files whose content could not be read.
    public let unreadableFiles: Int
}

public enum DuplicateFinder {
    /// Finds groups of identical regular files among `paths` (files only, symlinks ignored).
    ///
    /// Content is compared in widening steps: size, then the opening 4 KB, then the first and last
    /// 64 KB, then a full SHA-256, which alone decides a group. A file that is alone behind a cheap
    /// fingerprint cannot have a twin and is never read in full. Files are read on a few private
    /// threads at once, with the number of open reads capped.
    ///
    /// Legacy non-throwing entry point for existing callers: on protection failure it performs no I/O,
    /// prints a notice to stderr and returns an empty array. Prefer `findChecked` when the caller can handle errors.
    ///
    /// `isCancelled` is asked on the calling thread and on every thread that reads, but never after the
    /// search returns, so callers keep handing in their own non-escaping closures.
    public static func find(paths: [String], minSize: UInt64 = 1 << 20,
                            isCancelled: @Sendable () -> Bool = { false }) -> [DuplicateGroup] {
        do { return try findChecked(paths: paths, minSize: minSize, isCancelled: isCancelled).groups }
        catch {
            FileHandle.standardError.write(Data("duplicate search aborted: the system would not let it run without downloading cloud-only files; no files were read\n".utf8))
            return []
        }
    }

    /// Same as `find`, but throws when the materialization ban cannot be installed and
    /// reports how many files were left out. The ban is installed on the calling thread and on
    /// every thread that reads, and only for the duration of the search.
    public static func findChecked(paths: [String], minSize: UInt64 = 1 << 20,
                                   isCancelled: @Sendable () -> Bool = { false }) throws -> DuplicateSearchResult {
        try ThreadMaterializePolicy.withBan {
            try withoutActuallyEscaping(isCancelled) { cancellable in
                // The reader threads are joined before the search returns, but their own closures are
                // released a moment later, and Swift traps when an escaping view of a borrowed closure
                // is still alive as the block ends. So the borrowed view spends the search in a box
                // that gives it back before the end of the block; a reader that asks afterwards — only
                // possible if it was still running — reads as cancelled.
                let cancellation = CancellationCheck()
                cancellation.hold(cancellable)
                defer { cancellation.hold(nil) }
                return try search(paths: paths, minSize: minSize, isCancelled: cancellation.isCancelled)
            }
        }
    }

    /// Files read at the same time. Enough to keep a fast SSD busy; low enough that a duplicate
    /// search never turns into a disk hog for everything else on the machine.
    static let maxConcurrentReads = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1))

    /// Bytes compared in the first stage. Same-size files usually differ in the opening block:
    /// container headers, codec settings, metadata.
    private static let prefixBytes = 4 << 10
    /// Bytes compared at the start and the end in the second stage.
    private static let edgeBytes = 64 << 10
    /// Bytes per read when hashing a whole file.
    private static let hashBytes = 2 << 20

    private static func search(paths: [String], minSize: UInt64,
                               isCancelled: @escaping @Sendable () -> Bool) throws -> DuplicateSearchResult {
        var seenPaths = Set<String>()
        let uniquePaths = paths.filter { seenPaths.insert($0).inserted }
        // A cancelled search stops examining paths instead of walking the whole list: a path it did
        // not examine cannot be paired with a twin, and no group is ever invented from one.
        DuplicateSearchHook.run(.probe)
        let probes = try read(Array(uniquePaths.indices), bufferBytes: 0, isCancelled: isCancelled) { index, _ in
            probe(uniquePaths[index], minSize: minSize)
        }
        var cloudOnlyFiles = 0
        var unreadableFiles = probes.unreadable
        var bySize: [UInt64: [DuplicateCandidate]] = [:]
        for probe in probes.values.values {
            switch probe {
            case .candidate(let candidate): bySize[candidate.size, default: []].append(candidate)
            case .cloudOnly: cloudOnlyFiles += 1
            case .skipped: break
            }
        }

        // Hard links are one file, so one path stands for each inode. A size with no inode pair
        // cannot hold a duplicate and is never read.
        var candidates: [DuplicateCandidate] = []
        for infos in bySize.values where infos.count > 1 {
            var byInode: [InodeKey: DuplicateCandidate] = [:]
            for info in infos {
                let key = InodeKey(dev: info.dev, ino: info.ino)
                // The same folder reports the same inode through several links. The first path in
                // sort order is the one reported, so two searches agree on it.
                if let kept = byInode[key], kept.path <= info.path { continue }
                byInode[key] = info
            }
            if byInode.count > 1 { candidates += byInode.values.sorted { $0.path < $1.path } }
        }
        guard candidates.count > 1, !isCancelled() else {
            return DuplicateSearchResult(groups: [], cloudOnlyFiles: cloudOnlyFiles, unreadableFiles: unreadableFiles)
        }

        // Each stage is entered only while the search is still wanted: a cancelled search stops
        // where it is instead of opening threads for work whose result nobody will read.
        let prefix = try sample(.prefix, candidates, Array(candidates.indices), isCancelled: isCancelled)
        unreadableFiles += prefix.unreadable
        guard !isCancelled() else {
            return DuplicateSearchResult(groups: [], cloudOnlyFiles: cloudOnlyFiles, unreadableFiles: unreadableFiles)
        }
        // Files no bigger than the opening sample have already had their whole content fingerprinted:
        // reading both edges of them again and then hashing them would be three opens for one answer.
        let wholeFileKnown = prefix.survivors.filter { candidates[$0].size <= UInt64(prefixBytes) }
        let edges = try sample(.edges, candidates, prefix.survivors.filter { candidates[$0].size > UInt64(prefixBytes) },
                               isCancelled: isCancelled)
        unreadableFiles += edges.unreadable
        guard !isCancelled() else {
            return DuplicateSearchResult(groups: [], cloudOnlyFiles: cloudOnlyFiles, unreadableFiles: unreadableFiles)
        }
        let full = try digests(of: candidates, indices: (wholeFileKnown + edges.survivors).sorted(),
                               isCancelled: isCancelled)
        unreadableFiles += full.unreadable

        var byContent: [ContentKey: [Int]] = [:]
        for (index, digest) in full.digests {
            byContent[ContentKey(size: candidates[index].size, digest: digest), default: []].append(index)
        }
        var groups: [DuplicateGroup] = []
        for (key, indices) in byContent where indices.count > 1 {
            let members = indices.map { candidates[$0] }
            let clones = members.map { cloneID($0.path) }
            var families: [UInt64: Int] = [:]
            for id in clones where id != 0 { families[id, default: 0] += 1 }
            // A clone ID used by one file only is not a family: nothing else shares its blocks.
            let shared = clones.map { $0 != 0 && families[$0, default: 0] > 1 }
            let files = zip(members, shared)
                .sorted { ($0.0.modified, $0.0.path) < ($1.0.modified, $1.0.path) }
                .map { DuplicateGroup.File(path: $0.0.path, modified: $0.0.modified, sharesStorage: $0.1) }
            // Independent copies on disk: each unshared file, plus one per clone family.
            let copies = shared.filter { !$0 }.count + families.values.filter { $0 > 1 }.count
            groups.append(DuplicateGroup(hash: key.digest, size: key.size, files: files,
                                         reclaimable: key.size * UInt64(max(copies - 1, 0))))
        }
        // Biggest win first; size and hash break ties the same way on every run.
        groups.sort {
            if $0.reclaimable != $1.reclaimable { return $0.reclaimable > $1.reclaimable }
            if $0.size != $1.size { return $0.size > $1.size }
            return $0.hash < $1.hash
        }
        return DuplicateSearchResult(groups: groups, cloudOnlyFiles: cloudOnlyFiles, unreadableFiles: unreadableFiles)
    }

    // MARK: Widening comparison

    /// Applies a cheap fingerprint to each index and keeps only the files that still share a
    /// fingerprint with another file of the same size. When the search is cancelled mid-way the
    /// files read so far still form groups, as before.
    private static func sample(_ sampling: Sampling, _ candidates: [DuplicateCandidate],
                               _ indices: [Int], isCancelled: @escaping @Sendable () -> Bool)
        throws -> (survivors: [Int], unreadable: Int) {
        guard !indices.isEmpty else { return ([], 0) }
        DuplicateSearchHook.run(sampling.stage)
        let reads = try read(indices, bufferBytes: sampling.bufferBytes, isCancelled: isCancelled) { index, buffer in
            fingerprint(of: candidates[index], sampling: sampling, buffer: buffer)
        }
        var buckets: [StageKey: [Int]] = [:]
        for (index, value) in reads.values {
            buckets[StageKey(size: candidates[index].size, fingerprint: value), default: []].append(index)
        }
        return (buckets.values.filter { $0.count > 1 }.flatMap { $0 }.sorted(), reads.unreadable)
    }

    private static func digests(of candidates: [DuplicateCandidate], indices: [Int],
                                isCancelled: @escaping @Sendable () -> Bool)
        throws -> (digests: [Int: String], unreadable: Int) {
        guard !indices.isEmpty else { return ([:], 0) }
        DuplicateSearchHook.run(.digest)
        let reads = try read(indices, bufferBytes: hashBytes, isCancelled: isCancelled) { index, buffer in
            fullDigest(of: candidates[index], buffer: buffer, isCancelled: isCancelled)
        }
        return (reads.values, reads.unreadable)
    }

    /// Fingerprint of the sampled bytes, or nil when the file cannot be read.
    private static func fingerprint(of candidate: DuplicateCandidate, sampling: Sampling,
                                    buffer: UnsafeMutableRawBufferPointer) -> UInt64? {
        DuplicateSearchHook.run(sampling.stage, path: candidate.path)
        let fd = open(candidate.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var hasher = ContentFingerprint()
        switch sampling {
        case .prefix:
            let want = Int(min(candidate.size, UInt64(prefixBytes)))
            guard let read = pread(fd, into: buffer, at: 0, count: want) else { return nil }
            hasher.update(UnsafeRawBufferPointer(start: buffer.baseAddress, count: read))
        case .edges:
            let head = Int(min(candidate.size, UInt64(edgeBytes)))
            guard let readHead = pread(fd, into: buffer, at: 0, count: head) else { return nil }
            hasher.update(UnsafeRawBufferPointer(start: buffer.baseAddress, count: readHead))
            if candidate.size > UInt64(edgeBytes * 2) {
                // A tail that cannot be read only weakens the filter, as it always did; the full
                // hash still decides.
                if let readTail = pread(fd, into: buffer, at: candidate.size - UInt64(edgeBytes), count: edgeBytes) {
                    hasher.update(UnsafeRawBufferPointer(start: buffer.baseAddress, count: readTail))
                }
            }
        }
        return hasher.finalize()
    }

    /// What one path turned out to be before any content is read.
    private enum Probe: Sendable {
        case candidate(DuplicateCandidate)
        case cloudOnly
        case skipped
    }

    /// One lstat: nil when the path cannot be examined at all.
    private static func probe(_ path: String, minSize: UInt64) -> Probe? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_size >= 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG, UInt64(st.st_size) >= minSize else { return .skipped }
        // Cloud-only files keep their logical size, so they pass the size filter. Skip them before
        // any content is touched; with the ban installed, opening one would fail instead of downloading.
        if st.st_flags & UInt32(SF_DATALESS) != 0 { return .cloudOnly }
        return .candidate(DuplicateCandidate(
            path: path, size: UInt64(st.st_size), dev: st.st_dev, ino: st.st_ino,
            modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))))
    }

    /// Full SHA-256, or nil when the file cannot be read or the search was cancelled.
    ///
    /// A digest only answers the question the search asked if it covers exactly the file that was
    /// measured: the same inode, still the same size, and every one of those bytes read. A file that
    /// was truncated, replaced or extended between the size probe and here has no answer, so it is
    /// left out instead of being hashed as something it is not (two files truncated to nothing would
    /// otherwise look like one duplicate pair).
    private static func fullDigest(of candidate: DuplicateCandidate, buffer: UnsafeMutableRawBufferPointer,
                                   isCancelled: @Sendable () -> Bool) -> String? {
        DuplicateSearchHook.run(.digest, path: candidate.path)
        let fd = open(candidate.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_dev == candidate.dev, st.st_ino == candidate.ino,
              st.st_size >= 0, UInt64(st.st_size) == candidate.size else { return nil }
        var hasher = SHA256()
        var offset: UInt64 = 0
        while true {
            if isCancelled() { return nil }
            guard let read = pread(fd, into: buffer, at: offset, count: buffer.count) else { return nil }
            if read == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: read))
            offset += UInt64(read)
        }
        guard offset == candidate.size else { return nil }
        return hex(hasher.finalize())
    }

    /// Reads up to `count` bytes at `offset` into the start of `buffer`; returns the number of bytes
    /// read (0 at end of file) or nil when the read failed.
    private static func pread(_ fd: Int32, into buffer: UnsafeMutableRawBufferPointer,
                              at offset: UInt64, count: Int) -> Int? {
        guard count >= 0, count <= buffer.count else { return nil }
        guard count > 0 else { return 0 }
        var total = 0
        while total < count {
            let read = Darwin.pread(fd, buffer.baseAddress! + total, count - total, off_t(offset) + off_t(total))
            if read < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if read == 0 { break }
            total += read
        }
        return total
    }

    /// Runs `body` for each index on at most `maxConcurrentReads` private threads and waits for
    /// them. Each thread installs the cloud-only ban for itself — the ban belongs to a thread, so
    /// it does not follow work handed to another one — and reuses one read buffer.
    private static func read<Value: Sendable>(
        _ indices: [Int], bufferBytes: Int, isCancelled: @escaping @Sendable () -> Bool,
        _ body: @escaping @Sendable (Int, UnsafeMutableRawBufferPointer) -> Value?
    ) throws -> (values: [Int: Value], unreadable: Int) {
        guard !indices.isEmpty else { return ([:], 0) }
        let results = ReadResults<Value>()
        let workers = min(maxConcurrentReads, indices.count)
        let done = DispatchGroup()
        for worker in 0..<workers {
            done.enter()
            let thread = Thread {
                defer { done.leave() }
                guard ThreadMaterializePolicy.install() else {
                    results.failProtection()
                    return
                }
                defer { ThreadMaterializePolicy.restore() }
                var buffer = [UInt8](repeating: 0, count: bufferBytes)
                var values: [Int: Value] = [:]
                var unreadable = 0
                buffer.withUnsafeMutableBytes { raw in
                    var slot = worker
                    while slot < indices.count {
                        // A reader that could not install the ban has nothing to contribute, so the
                        // others stop too instead of reading files for a search that will be thrown away.
                        if results.shouldStop || isCancelled() { break }
                        if let value = body(indices[slot], raw) {
                            values[indices[slot]] = value
                        } else if !isCancelled() {
                            unreadable += 1
                        }
                        slot += workers
                    }
                }
                results.add(values, unreadable: unreadable)
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        done.wait()
        if results.protectionFailed { throw MaterializeProtectionError.processPolicyUnavailable }
        return (results.values, results.unreadable)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)   // SHA-256 is 32 bytes, two hex characters each.
        for byte in digest {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// APFS clone ID (0 if not on APFS or unavailable). Files with the same ID share blocks.
    static func cloneID(_ path: String) -> UInt64 {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        var buf = [UInt8](repeating: 0, count: 32)
        let rc = buf.withUnsafeMutableBytes { getattrlist(path, &list, $0.baseAddress, $0.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) }
        guard rc == 0 else { return 0 }
        return buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) }
    }
}

// MARK: - Duplicate search internals

/// One regular file worth reading: it shares its size with at least one other file.
private struct DuplicateCandidate: Sendable {
    let path: String
    let size: UInt64
    let dev: Int32
    let ino: UInt64
    let modified: Date
}

/// Hard links share one inode, hence one file.
private struct InodeKey: Hashable {
    let dev: Int32
    let ino: UInt64
}

/// A cheap-stage bucket. A fingerprint only counts within one file size.
private struct StageKey: Hashable {
    let size: UInt64
    let fingerprint: UInt64
}

/// What a group is keyed by: identical content at one size. The full SHA-256 is the content identity.
private struct ContentKey: Hashable {
    let size: UInt64
    let digest: String
}

private enum Sampling {
    /// The opening 4 KB.
    case prefix
    /// The first and last 64 KB.
    case edges

    var bufferBytes: Int {
        switch self {
        case .prefix: 4 << 10
        case .edges: 64 << 10
        }
    }

    var stage: DuplicateSearchHook.Stage {
        switch self {
        case .prefix: .prefix
        case .edges: .edges
        }
    }
}

/// 64-bit content fingerprint for the cheap stages. It is a filter, never the decision: two files
/// that differ outside the sampled bytes can still share a fingerprint, and all that costs is one
/// full hash. Files with equal fingerprints everywhere are not called duplicates until the full
/// SHA-256 agrees.
private struct ContentFingerprint {
    private var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    private var length = 0

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        length += bytes.count
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        var hash = state
        var offset = 0
        while offset + 8 <= bytes.count {
            hash = Self.mix(hash ^ base.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            offset += 8
        }
        if offset < bytes.count {
            // A short tail is zero-padded; the total length is mixed in by finalize(), so it cannot
            // pass for a longer run of zero bytes.
            var tail: UInt64 = 0
            withUnsafeMutableBytes(of: &tail) { destination in
                destination.copyBytes(from: UnsafeRawBufferPointer(rebasing: bytes[offset...]))
            }
            hash = Self.mix(hash ^ tail)
        }
        state = hash
    }

    func finalize() -> UInt64 { Self.mix(state ^ UInt64(length)) }

    private static func mix(_ value: UInt64) -> UInt64 {
        var x = value
        x ^= x >> 30
        x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 27
        x = x &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return x
    }
}

/// The borrowed cancellation check of one search, lent to its reader threads. A check that has been
/// given back reads as cancelled, so a reader that somehow outlives the search stops instead of
/// touching a closure the caller no longer owns.
private final class CancellationCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var check: (@Sendable () -> Bool)?

    func hold(_ new: (@Sendable () -> Bool)?) { lock.withLock { check = new } }

    func isCancelled() -> Bool { lock.withLock { check }?() ?? true }
}

/// Test seam. A search reads every file several times, in widening stages, so a test that wants to
/// see which stage a cancelled search still starts — or what happens to a file that changes between
/// two of them — needs a point inside the search to look. The reading threads announce a stage right
/// before it starts and a file right before it is read; production never installs a hook.
enum DuplicateSearchHook {
    enum Stage: String, Sendable { case probe, prefix, edges, digest }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var hook: (@Sendable (Stage, String) -> Void)?

    static func install(_ new: (@Sendable (Stage, String) -> Void)?) { lock.withLock { hook = new } }

    /// `path` is empty for a stage announcement.
    static func run(_ stage: Stage, path: String = "") {
        let installed = lock.withLock { hook }
        installed?(stage, path)
    }
}

/// Collects what the reader threads found. Every thread adds its own part once, so the lock only
/// serialises those few writes.
private final class ReadResults<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int: Value] = [:]
    private var failures = 0
    private var protectionFailure = false

    func add(_ values: [Int: Value], unreadable: Int) {
        lock.withLock {
            stored.merge(values) { _, new in new }
            failures += unreadable
        }
    }

    func failProtection() { lock.withLock { protectionFailure = true } }

    var values: [Int: Value] { lock.withLock { stored } }
    var unreadable: Int { lock.withLock { failures } }
    var protectionFailed: Bool { lock.withLock { protectionFailure } }
    var shouldStop: Bool { protectionFailed }
}

// MARK: - Scan snapshots (what changed since the last scan)

/// Directory sizes from one scan, saved so the next scan of the same folder can show what grew.
public struct ScanSnapshot: Codable, Sendable {
    public let root: String
    public let date: Date
    /// Directory path → allocated bytes, for directories of at least `minSize` up to `depth` levels.
    public let sizes: [String: UInt64]

    public init(root: DiskNode, date: Date = Date(), depth: Int = 6, minSize: UInt64 = 10 << 20) {
        self.root = root.path
        self.date = date
        var sizes: [String: UInt64] = [:]
        var stack: [(DiskNode, Int)] = [(root, 0)]
        while let (n, d) = stack.popLast() {
            guard n.isDirectory, n.size >= minSize else { continue }
            sizes[n.path] = n.size
            if d < depth { stack.append(contentsOf: n.children.map { ($0, d + 1) }) }
        }
        self.sizes = sizes
    }

    public struct Change: Codable, Sendable, Hashable, Identifiable {
        public var id: String { path }
        public let path: String
        public let before: UInt64?
        public let after: UInt64?
        public var delta: Int64 { Int64(after ?? 0) - Int64(before ?? 0) }
    }

    /// Biggest changes from `old` to `self`, most significant first. Only the deepest changed folder of
    /// a chain is reported (a parent that grew only because its child did is left out).
    public func changes(since old: ScanSnapshot, minDelta: UInt64 = 50 << 20, limit: Int = 40) -> [Change] {
        let paths = Set(sizes.keys).union(old.sizes.keys)
        var changes = paths.compactMap { p -> Change? in
            let c = Change(path: p, before: old.sizes[p], after: sizes[p])
            return c.delta.magnitude >= minDelta ? c : nil
        }
        // Drop a parent whose change is explained (≥ 80 %) by one of its changed children.
        let byPath = Dictionary(uniqueKeysWithValues: changes.map { ($0.path, $0) })
        changes.removeAll { parent in
            byPath.values.contains { child in
                child.path.hasPrefix(parent.path + "/") && (child.delta.signum() == parent.delta.signum())
                    && Double(child.delta.magnitude) >= 0.8 * Double(parent.delta.magnitude)
            }
        }
        return Array(changes.sorted { $0.delta.magnitude > $1.delta.magnitude }.prefix(limit))
    }

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/MacHelper/scans")
    }

    static func file(for root: String) -> URL {
        let digest = SHA256.hash(data: Data(root.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(digest).json")
    }

    /// The last saved snapshot of `root`, if any.
    public static func load(root: String) -> ScanSnapshot? {
        guard let data = try? Data(contentsOf: file(for: root)) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(ScanSnapshot.self, from: data)
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try e.encode(self).write(to: Self.file(for: root), options: .atomic)
    }
}

// MARK: - File kinds (for filtering)

public enum FileKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case video, image, audio, archive, diskImage, application, document, developer, other
    public var id: String { rawValue }

    private static let table: [FileKind: Set<String>] = [
        .video: ["mov", "mp4", "m4v", "mkv", "avi", "wmv", "flv", "webm", "mts", "m2ts", "mpg", "mpeg", "3gp", "braw", "r3d"],
        .image: ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp", "raw", "cr2", "cr3", "nef", "arw",
                 "dng", "psd", "ai", "svg", "exr"],
        .audio: ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "alac", "ogg", "opus", "caf", "logicx"],
        .archive: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "lz4", "cpgz"],
        .diskImage: ["dmg", "iso", "img", "sparseimage", "sparsebundle", "vmdk", "vdi", "qcow2", "raw-img", "xip", "pkg", "mpkg", "ipsw"],
        .application: ["app", "ipa", "apk", "exe", "msi"],
        .document: ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "txt", "rtf", "md", "epub", "csv"],
        .developer: ["o", "a", "dylib", "so", "jar", "class", "pyc", "wasm", "sqlite", "db", "log", "core", "dSYM"],
    ]

    public static func of(_ name: String) -> FileKind {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return .other }
        return table.first { $0.value.contains(ext) }?.key ?? .other
    }
}
