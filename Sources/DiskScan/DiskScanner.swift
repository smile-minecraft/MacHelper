import CSystemBridge
import Darwin
import Foundation
import Telemetry

public struct ScanOptions: Sendable {
    /// Files at least this large become their own nodes; smaller ones are aggregated per directory.
    public var keepFilesLargerThan: UInt64 = 1 << 20
    /// Descend into other volumes mounted below the root (default: stay on one device, like `du -x`).
    public var crossDevices = false
    public var threads = max(2, ProcessInfo.processInfo.activeProcessorCount)
    /// Absolute paths not to descend into.
    public var skipPaths: Set<String> = []

    public init() {}
}

public struct ScanProgress: Sendable, Codable {
    public var files: Int
    public var directories: Int
    public var bytes: UInt64
    public var unreadableDirectories: Int
    /// Directories that were skipped because they are cloud-only (dataless) or failed with EDEADLK.
    /// They are also counted in `unreadableDirectories`, so partial results are never reported as complete.
    public var cloudOnlyDirectories: Int
    /// Directories macOS keeps from every app, whatever its permissions: System Integrity Protection,
    /// data vaults, and folders owned by root or another account. Full Disk Access doesn't change
    /// them, so they don't make a scan incomplete. Also counted in `unreadableDirectories`.
    public var protectedDirectories: Int

    /// Unreadable directories that are neither cloud-only nor protected by macOS: usually missing
    /// Full Disk Access. Only these make a result incomplete.
    public var inaccessibleDirectories: Int { max(0, unreadableDirectories - cloudOnlyDirectories - protectedDirectories) }

    public init(files: Int, directories: Int, bytes: UInt64, unreadableDirectories: Int,
                cloudOnlyDirectories: Int = 0, protectedDirectories: Int = 0) {
        self.files = files
        self.directories = directories
        self.bytes = bytes
        self.unreadableDirectories = unreadableDirectories
        self.cloudOnlyDirectories = cloudOnlyDirectories
        self.protectedDirectories = protectedDirectories
    }

    private enum CodingKeys: String, CodingKey {
        case files, directories, bytes, unreadableDirectories, cloudOnlyDirectories, protectedDirectories
    }

    // Saved scans from before protectedDirectories existed decode with 0.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(files: try c.decode(Int.self, forKey: .files), directories: try c.decode(Int.self, forKey: .directories),
                  bytes: try c.decode(UInt64.self, forKey: .bytes),
                  unreadableDirectories: try c.decode(Int.self, forKey: .unreadableDirectories),
                  cloudOnlyDirectories: try c.decodeIfPresent(Int.self, forKey: .cloudOnlyDirectories) ?? 0,
                  protectedDirectories: try c.decodeIfPresent(Int.self, forKey: .protectedDirectories) ?? 0)
    }
}

/// Why a directory couldn't be read, as far as the person scanning can do anything about it.
public enum ReadFailure: Sendable, Equatable {
    /// Protected by macOS whatever the app's permissions (see `ScanProgress.protectedDirectories`).
    case protectedBySystem
    /// Probably needs Full Disk Access, or the folder's own permissions shut the user out.
    case inaccessible

    /// EPERM outside the home folder and external drives is System Integrity Protection or a data
    /// vault; inside them it is privacy protection (TCC), which Full Disk Access lifts. EACCES on a
    /// folder owned by another account is plain Unix permissions, which no app permission changes.
    public static func classify(path: String, code: Int32, home: String = NSHomeDirectory(),
                                ownerUID: (String) -> uid_t? = ReadFailure.owner) -> ReadFailure {
        // A whole-disk scan sees the home folder through the Data volume's path.
        let p = path.hasPrefix("/System/Volumes/Data/") ? String(path.dropFirst("/System/Volumes/Data".count)) : path
        let userSpace = p == home || p.hasPrefix(home + "/") || p.hasPrefix("/Volumes/")
        switch code {
        case EPERM: return userSpace ? .inaccessible : .protectedBySystem
        case EACCES:
            if let uid = ownerUID(path), uid != getuid() { return .protectedBySystem }
            return .inaccessible
        default: return .inaccessible
        }
    }

    public static func owner(_ path: String) -> uid_t? {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_uid : nil
    }
}

public struct ScanResult: Sendable {
    public let root: DiskNode
    public let progress: ScanProgress
    public let elapsed: TimeInterval
    public let cancelled: Bool
}

/// Parallel directory scanner built on getattrlistbulk(2).
///
/// - Sizes are allocated bytes (what the file actually occupies), not logical length.
/// - Hard links: counted once per (device, inode).
/// - APFS clones: the first member of a clone family counts its full allocation; later members
///   count only their private (unshared) bytes.
/// - Never follows symlinks; stays on the starting device unless `crossDevices`.
public final class DiskScanner: @unchecked Sendable {
    private let options: ScanOptions
    private let lock = NSLock()
    private var counters = ScanProgress(files: 0, directories: 0, bytes: 0, unreadableDirectories: 0)
    /// Files whose shared storage still needs counting. Workers only collect these;
    /// allocation happens in scanProtected after all workers finish, in path order,
    /// so the same directory always attributes shared blocks identically.
    private var pendingShared: [SharedFile] = []
    private var cancelled = false
    /// Test seam: replaces the low-level directory attribute read for instances that set it.
    var directoryEnumeration: ((Int32, UnsafeMutablePointer<MHDirEntry>, Int32) -> Int32)? = nil
    /// Test seam: receives the shared files a scan collected, just before they are attributed, so a
    /// test can replay the attribution under a different ordering.
    var sharedFilesObserver: (([SharedFile]) -> Void)? = nil

    public init(options: ScanOptions = ScanOptions()) { self.options = options }

    public var progress: ScanProgress { lock.withLock { counters } }

    public func cancel() { lock.withLock { cancelled = true } }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// The path a scan of `url` reports as its root (and caches under).
    /// realpath, not resolvingSymlinksInPath: Foundation strips "/private" ("/private/var" → "/var"),
    /// which is a symlink and can't be opened with O_NOFOLLOW.
    public static func canonicalPath(_ url: URL) -> String {
        realpath(url.path, nil).map { p in defer { free(p) }; return String(cString: p) }
            ?? url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Blocking. Call from a background task.
    public func scan(_ url: URL) throws -> ScanResult {
        let interval = PerfSignpost.diskScan.beginInterval("disk.fullScan")
        defer { PerfSignpost.diskScan.endInterval("disk.fullScan", interval) }
        return try ThreadMaterializePolicy.withBan { try scanProtected(url) }
    }

    private func scanProtected(_ url: URL) throws -> ScanResult {
        let start = Date()
        let rootPath = Self.canonicalPath(url)
        var st = stat()
        guard lstat(rootPath, &st) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT) }
        let rootDevice = Int32(st.st_dev)
        let root = DiskNode(name: (rootPath as NSString).lastPathComponent, isDirectory: true,
                            modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                            parent: nil, rootPath: rootPath)
        // Listing a dataless folder would fetch its contents from the cloud. Report the root instead
        // of opening it; with the policy installed, opening it would fail with EDEADLK anyway.
        if (st.st_mode & S_IFMT) == S_IFDIR, st.st_flags & UInt32(SF_DATALESS) != 0 {
            root.skippedCloudOnly = true
            counters.unreadableDirectories = 1
            counters.cloudOnlyDirectories = 1
            return ScanResult(root: root, progress: progress, elapsed: Date().timeIntervalSince(start),
                              cancelled: isCancelled)
        }

        let queue = WorkQueue(initial: (root, rootPath))
        let group = DispatchGroup()
        // Each worker installs the ban on its own thread before touching anything; a worker
        // that cannot install it does no I/O and stops the whole scan.
        let policyFailed = ScanFlag()
        for _ in 0..<options.threads {
            group.enter()
            let thread = Thread { [self] in
                let capacity = 2048
                let buffer = UnsafeMutablePointer<MHDirEntry>.allocate(capacity: capacity)
                defer { buffer.deallocate(); group.leave() }
                guard ThreadMaterializePolicy.install() else {
                    policyFailed.set()
                    while let _ = queue.take() { queue.finish(adding: []) }
                    return
                }
                defer { ThreadMaterializePolicy.restore() }
                while let (node, path) = queue.take() {
                    let subdirs = isCancelled || policyFailed.isSet ? [] : readDirectory(node, path: path, rootDevice: rootDevice,
                                                                   buffer: buffer, capacity: capacity)
                    queue.finish(adding: subdirs)
                }
            }
            thread.stackSize = 1 << 20
            thread.qualityOfService = .utility
            thread.start()
        }
        group.wait()
        if policyFailed.isSet { throw MaterializeProtectionError.processPolicyUnavailable }

        // Deterministic attribution: workers only collected shared files. Decide ownership
        // here, single-threaded, in sorted path order, so repeated scans agree exactly.
        resolveSharedFilesDeterministically()

        root.finalize()
        return ScanResult(root: root, progress: progress, elapsed: Date().timeIntervalSince(start), cancelled: isCancelled)
    }

    /// Reads one directory; returns its subdirectories to scan next.
    private func readDirectory(_ node: DiskNode, path: String, rootDevice: Int32,
                               buffer: UnsafeMutablePointer<MHDirEntry>, capacity: Int) -> [(DiskNode, String)] {
        /// Records a directory read failure once, including the cloud-only distinction.
        func recordReadFailure(_ code: Int32) {
            // ERANGE: a nullfs mirror such as an App Translocation mount, whose contents are counted
            // where they really are. Not a folder the user owns, so not a failure either.
            if code == ERANGE { return }
            node.readError = code
            if code == EDEADLK { node.skippedCloudOnly = true }
            let protected = code != EDEADLK && ReadFailure.classify(path: path, code: code) == .protectedBySystem
            lock.withLock {
                counters.unreadableDirectories += 1
                if code == EDEADLK { counters.cloudOnlyDirectories += 1 }
                if protected { counters.protectedDirectories += 1 }
            }
        }

        // A signal can interrupt the open or the read (EINTR); that is worth another try.
        var fd: Int32 = -1
        for _ in 0..<5 {
            fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 || errno != EINTR { break }
        }
        guard fd >= 0 else {
            recordReadFailure(errno)
            return []
        }
        defer { close(fd) }

        var subdirs: [(DiskNode, String)] = []
        var files = 0
        var bytes: UInt64 = 0
        // Files whose storage may be shared (hard links, APFS clones); resolved under the global lock.
        // `path` is the directory's own path, the value `node.path` returns, so a shared file's full
        // path costs one concatenation here instead of a recursive walk inside the sort.
        var shared: [SharedFile] = []
        let enumerate = directoryEnumeration ?? mh_read_dir_entries

        var interruptions = 0
        while true {
            let n = enumerate(fd, buffer, Int32(capacity))
            if n < 0 {
                let code = errno
                if code == EINTR, interruptions < 5 {
                    interruptions += 1
                    continue
                }
                recordReadFailure(code)
                break
            }
            if n == 0 { break }
            for i in 0..<Int(n) {
                // Pointer access avoids copying the 344-byte MHDirEntry per iteration in this hot loop.
                let entryPtr = buffer.advanced(by: i)
                guard entryPtr.pointee.error == 0 else { continue }
                // `name` is a fixed 256-byte C array imported as a tuple, so read it through
                // the entry pointer instead of copying the whole entry.
                let namePtr = UnsafeRawPointer(entryPtr).assumingMemoryBound(to: CChar.self)
                let name = String(cString: namePtr)
                let modified = Date(timeIntervalSince1970: TimeInterval(entryPtr.pointee.modTime))
                let e = entryPtr.pointee

                if e.objType == 2 { // VDIR
                    let childPath = path.hasSuffix("/") ? path + name : path + "/" + name
                    if !options.crossDevices, e.devID != rootDevice { continue }
                    if options.skipPaths.contains(childPath) { continue }
                    let child = DiskNode(name: name, isDirectory: true, modified: modified, parent: node)
                    node.children.append(child)
                    // Never open a cloud-only folder: listing it would download its contents.
                    if e.flags & UInt32(SF_DATALESS) != 0 {
                        child.skippedCloudOnly = true
                        lock.withLock {
                            counters.unreadableDirectories += 1
                            counters.cloudOnlyDirectories += 1
                        }
                        continue
                    }
                    subdirs.append((child, childPath))
                    continue
                }

                files += 1
                let alloc = e.allocSize
                let keep = alloc >= options.keepFilesLargerThan
                    ? DiskNode(name: name, isDirectory: false, modified: modified, parent: node) : nil
                if let keep { node.children.append(keep) }

                if e.linkCount > 1 {
                    shared.append(SharedFile(kind: .hardLink, key: UInt64(UInt32(bitPattern: e.devID)) << 40 ^ e.fileID,
                                             full: alloc, unshared: 0, node: keep, dir: node, name: name,
                                             sortKey: path + "/" + name))
                } else if e.cloneRefCount > 1, e.cloneID != 0 {
                    // The private size is not in the directory listing (asking for it there
                    // doubles the listing cost), so read it for the files that share blocks.
                    var privateSize: UInt64 = 0
                    var cloneID: UInt64 = 0
                    var cloneRefCount: UInt32 = 0
                    var status: Int32 = -1
                    // A signal can interrupt the query too; that is worth one more try.
                    for attempt in 0..<2 {
                        status = mh_read_clone_info(fd, namePtr, &privateSize, &cloneID, &cloneRefCount)
                        if status == 0 || errno != EINTR || attempt == 1 { break }
                    }
                    // Without the private size the file still shares blocks, so counting all of
                    // its allocation is the safe answer: never report less than is really used.
                    let unshared = status == 0 ? min(privateSize, alloc) : alloc
                    shared.append(SharedFile(kind: .clone, key: e.cloneID, full: alloc,
                                             unshared: unshared, node: keep, dir: node, name: name,
                                             sortKey: path + "/" + name))
                } else {
                    record(alloc, keep: keep, in: node)
                    bytes += alloc
                }
            }
        }

        // Workers only collect shared files; ownership is decided later in one thread.
        lock.withLock {
            pendingShared.append(contentsOf: shared)
            counters.files += files
            counters.directories += 1
            counters.bytes += bytes
        }
        return subdirs
    }

    /// Attributes every collected shared file exactly once, in deterministic path order.
    /// Hard links: the first path in sorted order counts the full allocation, others count 0.
    /// Clones: the first path in sorted order counts the full allocation, others their private bytes.
    /// Runs single-threaded after all workers finish (called from scanProtected), so two
    /// scans of the same tree always attribute the same directory sizes.
    private func resolveSharedFilesDeterministically() {
        lock.lock()
        let files = pendingShared
        lock.unlock()
        guard !files.isEmpty else { return }
        sharedFilesObserver?(files)
        let counted = Self.sharedAttribution(files: files)
        var extraBytes: UInt64 = 0
        lock.withLock {
            for (f, size) in zip(files, counted) {
                record(size, keep: f.node, in: f.dir)
                extraBytes += size
            }
            counters.bytes += extraBytes
            pendingShared = []
        }
    }

    /// Orders collected shared files by their full path and returns, for every file in `files`, the
    /// bytes it contributes to the directory it was found in: the first file of a hard link, or of
    /// an APFS clone family, counts its full allocation, later hard links count 0 and later clones
    /// their private bytes.
    ///
    /// The order is the one the comparator always used — the full path string decides, ties go to
    /// the hard link before the clone and then to the smaller key — so a directory whose name
    /// extends another one with a character below "/" ("a-1" sorts before "a/") still decides
    /// ownership the same way. What changed is only when the path is built: once per file, by the
    /// worker that already holds its directory's path, instead of twice per comparison.
    static func sharedAttribution(files: [SharedFile]) -> [UInt64] {
        guard !files.isEmpty else { return [] }
        var order = Array(files.indices)
        order.sort { i, j in
            let a = files[i], b = files[j]
            // One comparison settles almost every pair: the two < checks are the strict order
            // of String, so equal keys fall through to the tie-breaks exactly as != then < did.
            if a.sortKey < b.sortKey { return true }
            if b.sortKey < a.sortKey { return false }
            if a.kind == .hardLink, b.kind == .clone { return true }
            if a.kind == .clone, b.kind == .hardLink { return false }
            return a.key < b.key
        }
        var counted = [UInt64](repeating: 0, count: files.count)
        var seenHardLinks = Set<UInt64>()
        var seenClones = Set<UInt64>()
        for i in order {
            let f = files[i]
            let first = f.kind == .hardLink ? seenHardLinks.insert(f.key).inserted : seenClones.insert(f.key).inserted
            counted[i] = first ? f.full : (f.kind == .hardLink ? 0 : f.unshared)
        }
        return counted
    }

    private func record(_ size: UInt64, keep: DiskNode?, in dir: DiskNode) {
        if let keep {
            keep.size = size
        } else {
            dir.smallFilesSize += size
            dir.smallFilesCount += 1
        }
    }
}

/// A shared file collected by a worker, attributed later in deterministic path order.
struct SharedFile {
    enum Kind { case hardLink, clone }
    let kind: Kind
    let key: UInt64
    let full: UInt64
    let unshared: UInt64
    let node: DiskNode?
    let dir: DiskNode
    let name: String
    /// The file's full path, `dir.path + "/" + name`, built once by the worker that found it.
    /// Ownership is decided by sorting on this string, so it has to stay byte-for-byte what the
    /// comparator used to rebuild for every comparison.
    let sortKey: String
}

/// Shared stack of directories to read. `take()` blocks until work is available and returns nil
/// once the stack is empty and no worker can produce more.
private final class WorkQueue: @unchecked Sendable {
    private let cond = NSCondition()
    private var pending: [(DiskNode, String)]
    private var active = 0
    private var done = false

    init(initial: (DiskNode, String)) { pending = [initial] }

    func take() -> (DiskNode, String)? {
        cond.lock()
        defer { cond.unlock() }
        while pending.isEmpty && active > 0 && !done { cond.wait() }
        if pending.isEmpty || done {
            done = true
            cond.broadcast()
            return nil
        }
        active += 1
        return pending.removeLast()
    }

    func finish(adding subdirs: [(DiskNode, String)]) {
        cond.lock()
        defer { cond.unlock() }
        pending.append(contentsOf: subdirs)
        active -= 1
        if !subdirs.isEmpty || active == 0 { cond.broadcast() }
    }
}

/// A one-way flag shared by the scan's worker threads.
private final class ScanFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
