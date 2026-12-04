import CSystemBridge
import Darwin
import Foundation
import Testing
@testable import DiskScan

/// Scratch directory under the boot volume's temporary directory, removed on teardown.
private final class BridgeScratch {
    let root: URL
    let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appending(path: "bridgescratch-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? fm.removeItem(at: root) }

    @discardableResult
    func file(_ rel: String, bytes: Int) throws -> URL {
        let url = root.appending(path: rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        if bytes > 0 { data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) } }
        try data.write(to: url)
        return url
    }

    func directory(_ rel: String) throws -> URL {
        let url = root.appending(path: rel)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func scan() throws -> ScanResult {
        var options = ScanOptions()
        options.keepFilesLargerThan = 4096
        return try DiskScanner(options: options).scan(root)
    }
}

/// What one file reports about itself through `getattrlist(2)`, read one file at a time.
private struct SingleFileCloneInfo {
    var allocated: UInt64
    var privateSize: UInt64
    var cloneID: UInt64
    var refCount: UInt32
}

/// Reference accounting that never goes through `getattrlistbulk`: one `getattrlist` call per file,
/// then the rule the scanner documents (first file of a clone family counts all its blocks, later
/// members only their private blocks; a hard link counts once).
private func referenceCountedBytes(in root: URL) -> UInt64 {
    let fm = FileManager.default
    guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey],
                                   options: [], errorHandler: { _, _ in true }) else { return 0 }
    var total: UInt64 = 0
    var seenClones = Set<UInt64>()
    var seenLinks = Set<String>()
    for case let url as URL in walk {
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
        let info = singleFileCloneInfo(url)
        if info.refCount > 1, info.cloneID != 0 {
            total += seenClones.insert(info.cloneID).inserted ? info.allocated : min(info.privateSize, info.allocated)
        } else if let inode = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
                  let linkCount = linkCount(url), linkCount > 1 {
            let key = "\(String(describing: inode))"
            if seenLinks.insert(key).inserted { total += info.allocated }
        } else {
            total += info.allocated
        }
    }
    return total
}

private func linkCount(_ url: URL) -> Int? {
    var st = stat()
    guard lstat(url.path, &st) == 0 else { return nil }
    return Int(st.st_nlink)
}

/// Reads one file's clone attributes with `getattrlist(2)`. The returned buffer is a 4-byte total
/// length followed by the attributes in request order, 4-byte aligned, so this is three fixed reads.
private func singleFileCloneInfo(_ url: URL) -> SingleFileCloneInfo {
    var req = attrlist()
    req.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    req.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
    req.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)
    var buffer = [UInt8](repeating: 0, count: 128)
    let rc = buffer.withUnsafeMutableBytes { raw in
        getattrlist(url.path, &req, raw.baseAddress, raw.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
    }
    let allocated = UInt64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
    guard rc == 0 else { return SingleFileCloneInfo(allocated: allocated, privateSize: 0, cloneID: 0, refCount: 0) }

    return buffer.withUnsafeBytes { raw -> SingleFileCloneInfo in
        var info = SingleFileCloneInfo(allocated: allocated, privateSize: 0, cloneID: 0, refCount: 0)
        let limit = min(raw.count, Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
        var cursor = MemoryLayout<UInt32>.size
        // The returned-attributes set says which of the requested attributes are present.
        guard cursor + 20 <= limit else { return info }
        let returned = raw.loadUnaligned(fromByteOffset: cursor, as: attribute_set_t.self)
        cursor += 20
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0, cursor + 8 <= limit {
            info.privateSize = UInt64(bitPattern: raw.loadUnaligned(fromByteOffset: cursor, as: Int64.self))
            cursor += 8
        }
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0, cursor + 8 <= limit {
            info.cloneID = raw.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)
            cursor += 8
        }
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT) != 0, cursor + 4 <= limit {
            info.refCount = raw.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
        }
        return info
    }
}

private func entryName(_ entry: MHDirEntry) -> String {
    withUnsafeBytes(of: entry.name) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
}

@Suite struct DiskScanBridgeTests {
    /// A capacity far below the number of entries must still return every entry exactly once.
    /// Before the buffer length was capped at the minimum entry size, `count > capacity` let the
    /// decoder stop early while the kernel had already advanced past the entries it dropped.
    @Test func smallCapacityListsEveryEntry() throws {
        let fx = try BridgeScratch()
        var expected = Set<String>()
        for i in 0..<300 {
            let name = "f\(i).t"
            try fx.file(name, bytes: 8)
            expected.insert(name)
        }
        for i in 0..<5 {
            let name = "d\(i)"
            try fx.directory(name)
            expected.insert(name)
        }

        let fd = open(fx.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try #require(fd >= 0, "open failed with errno \(errno)")
        defer { close(fd) }

        let capacity = 4
        let buffer = UnsafeMutablePointer<MHDirEntry>.allocate(capacity: capacity)
        defer { buffer.deallocate() }

        var names: [String] = []
        var reads = 0
        while true {
            errno = 0
            let n = mh_read_dir_entries(fd, buffer, Int32(capacity))
            if n < 0 {
                Issue.record("mh_read_dir_entries failed with errno \(errno)")
                break
            }
            if n == 0 { break }
            #expect(n <= Int32(capacity), "reported \(n) entries into a buffer of \(capacity)")
            for i in 0..<min(Int(n), capacity) {
                let name = entryName(buffer[i])
                if !name.isEmpty { names.append(name) }
            }
            reads += 1
            if reads > 1_000 { break }
        }
        #expect(reads <= 1_000, "the read loop did not terminate")
        #expect(names.count == expected.count, "listed \(names.count) entries, expected \(expected.count)")
        #expect(Set(names) == expected)
    }

    /// A zero or negative capacity has nothing to read and must not touch the buffer.
    @Test func nonPositiveCapacityReadsNothing() throws {
        let fx = try BridgeScratch()
        try fx.file("only.txt", bytes: 8)
        let fd = open(fx.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try #require(fd >= 0)
        defer { close(fd) }
        let buffer = UnsafeMutablePointer<MHDirEntry>.allocate(capacity: 1)
        defer { buffer.deallocate() }
        #expect(mh_read_dir_entries(fd, buffer, 0) == 0)
        #expect(mh_read_dir_entries(fd, buffer, -3) == 0)
    }

    /// The bridge reports more entries than fit instead of dropping them, and the scanner treats
    /// that as a directory read failure rather than the end of the directory.
    @Test func overflowIsRecordedAsAReadFailure() throws {
        let fx = try BridgeScratch()
        let scanner = DiskScanner()
        scanner.directoryEnumeration = { _, _, _ in errno = EOVERFLOW; return -1 }
        let result = try scanner.scan(fx.root)
        #expect(result.root.readError == EOVERFLOW)
        #expect(result.progress.unreadableDirectories == 1)
    }

    /// An untouched clone family: the shared blocks are counted once, exactly as the bulk listing
    /// did when it still carried ATTR_CMNEXT_PRIVATESIZE.
    @Test func cloneFamilyCountsSharedBlocksOnce() throws {
        let fx = try BridgeScratch()
        let original = try fx.file("orig.bin", bytes: 1 << 20)
        let clone = fx.root.appending(path: "clone.bin")
        guard clonefile(original.path, clone.path, 0) == 0 else {
            print("clonefile unsupported here (errno \(errno)); skipping")
            return
        }
        let originalInfo = singleFileCloneInfo(original)
        let cloneInfo = singleFileCloneInfo(clone)
        try #require(cloneInfo.refCount > 1, "clonefile did not produce a clone family")
        #expect(cloneInfo.cloneID == originalInfo.cloneID)
        #expect(cloneInfo.privateSize == 0)

        let result = try fx.scan()
        let expected = referenceCountedBytes(in: fx.root)
        #expect(result.root.fileCount == 2)
        #expect(result.progress.bytes == expected)
        #expect(result.root.size == expected)
        #expect(result.root.size == originalInfo.allocated)
    }

    /// A clone whose first 4 KiB were overwritten afterwards. Copy-on-write gives those blocks to
    /// the copy, and on APFS the file leaves its clone family (it reports refcount 1 afterwards), so
    /// both the per-file reference and the scan count each file's full allocation, the same as
    /// `stat`. The point of the case is that the two paths still agree.
    @Test func partiallyOverwrittenCloneMatchesPerFileReference() throws {
        let fx = try BridgeScratch()
        let original = try fx.file("orig.bin", bytes: 1 << 20)
        let clone = fx.root.appending(path: "clone.bin")
        guard clonefile(original.path, clone.path, 0) == 0 else {
            print("clonefile unsupported here (errno \(errno)); skipping")
            return
        }
        let handle = try FileHandle(forWritingTo: clone)
        try handle.write(contentsOf: Data(count: 4096))
        try handle.close()

        let originalInfo = singleFileCloneInfo(original)
        let cloneInfo = singleFileCloneInfo(clone)
        // The overwrite is visible in the attributes: both files now own private blocks.
        #expect(cloneInfo.privateSize > 0)
        #expect(cloneInfo.privateSize < cloneInfo.allocated)

        let result = try fx.scan()
        let expected = referenceCountedBytes(in: fx.root)
        #expect(result.root.fileCount == 2)
        #expect(result.progress.bytes == expected)
        #expect(result.root.size == expected)
        #expect(expected == originalInfo.allocated + cloneInfo.allocated)
    }
}

@Suite struct DiskScanCacheWellFormedTests {
    /// Writes a small snapshot, then rewrites one JSON field and checks the loader rejects it.
    private func expectRejected(_ mutate: (inout [String: Any]) -> Void, _ comment: Comment) throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "wellformed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base.appending(path: "fixture/a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appending(path: "cache"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "fixture")
        try Data(count: 8192).write(to: root.appending(path: "a/one.bin"))
        try Data(count: 8192).write(to: root.appending(path: "two.bin"))

        var options = ScanOptions()
        options.keepFilesLargerThan = 512
        let cache = ScanResultCache(directory: base.appending(path: "cache"))
        let rootPath = DiskScanner.canonicalPath(root)
        try cache.save(ScanResultSnapshot(result: try DiskScanner(options: options).scan(root)))
        let file = cache.fileURL(for: rootPath)
        let valid = try Data(contentsOf: file)
        #expect(cache.load(rootPath: rootPath) != nil, "the untouched snapshot must load")

        var object = try #require(try JSONSerialization.jsonObject(with: valid) as? [String: Any])
        mutate(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: file, options: .atomic)
        #expect(cache.load(rootPath: rootPath) == nil, comment)
    }

    @Test(.enabled(if: getuid() != 0))
    func rootMustBeADirectory() throws {
        try expectRejected({ object in
            var flags = object["isDirectory"] as? [Bool] ?? []
            flags[0] = false
            object["isDirectory"] = flags
        }, "accepted a scan tree whose root is a file")
    }

    @Test(.enabled(if: getuid() != 0))
    func onlyDirectoriesCanBeParents() throws {
        try expectRejected({ object in
            // Node 0 is the root; make the second node (a directory of the fixture) a file first,
            // then let it keep its children.
            var flags = object["isDirectory"] as? [Bool] ?? []
            let parents = object["parentIndex"] as? [Int] ?? []
            guard let index = (1..<parents.count).first(where: { flags[$0] && parents.contains($0) }) else { return }
            flags[index] = false
            object["isDirectory"] = flags
        }, "accepted a file node that has children")
    }

    @Test(.enabled(if: getuid() != 0))
    func countsCannotBeNegative() throws {
        try expectRejected({ object in
            var counts = object["fileCount"] as? [Int] ?? []
            counts[0] = -1
            object["fileCount"] = counts
        }, "accepted a negative file count")
        try expectRejected({ object in
            var counts = object["smallFilesCount"] as? [Int] ?? []
            counts[counts.count - 1] = -5
            object["smallFilesCount"] = counts
        }, "accepted a negative small-file count")
    }
}
