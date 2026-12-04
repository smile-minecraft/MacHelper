import Foundation
import Testing
@testable import DiskScan

/// Scratch tree and cache directory, both under one temporary base so tests stay isolated.
private final class FormatScratch {
    let base: URL
    let cacheDirectory: URL
    let fm = FileManager.default

    init() throws {
        base = fm.temporaryDirectory.appending(path: "scancacheformat-\(UUID().uuidString)")
        cacheDirectory = base.appending(path: "cache")
        try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    deinit { try? fm.removeItem(at: base) }

    func root(_ name: String) throws -> URL {
        let dir = base.appending(path: name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    func file(_ rel: String, bytes: Int, under root: URL) throws -> URL {
        let url = root.appending(path: rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        return url
    }

    func scan(_ root: URL) throws -> ScanResult {
        var options = ScanOptions()
        options.keepFilesLargerThan = 512
        return try DiskScanner(options: options).scan(root)
    }
}

/// The shape schemaVersion 1 files were written in: the tree as nested `CachedNode` objects.
/// Kept here on its own so the v1 compatibility path is tested against the old layout, not against
/// whatever the current encoder happens to produce.
private struct LegacyV1Snapshot: Encodable {
    let schemaVersion = 1
    let rootPath: String
    let scannedAt: Date
    let elapsed: TimeInterval
    let progress: ScanProgress
    let root: CachedNode
}

/// One line per node: everything a restored tree must reproduce, in tree order.
private func signature(_ node: DiskNode) -> [String] {
    var lines: [String] = []
    node.forEach { n in
        lines.append("\(n.path)|\(n.isDirectory)|\(n.size)|\(n.fileCount)|\(n.smallFilesSize)"
                     + "|\(n.smallFilesCount)|\(n.readError)|\(n.skippedCloudOnly)")
    }
    return lines
}

private func rawJSON(_ url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite struct DiskScanCacheFormatTests {

    /// A snapshot written by an older build still loads, describes the same tree, and is rewritten
    /// as v2 the next time it is saved.
    @Test(.enabled(if: getuid() != 0))
    func legacyV1FileStaysReadableAndIsRewrittenAsV2() throws {
        let fx = try FormatScratch()
        let root = try fx.root("fixture")
        try fx.file("top.bin", bytes: 4096, under: root)
        try fx.file("small.txt", bytes: 64, under: root)        // folded into smallFiles
        try fx.file("a/sub.bin", bytes: 8192, under: root)
        try fx.file("a/deep/deep.bin", bytes: 2048, under: root)
        try fx.fm.createDirectory(at: root.appending(path: "empty"), withIntermediateDirectories: true)

        let scan = try fx.scan(root)
        let rootPath = DiskScanner.canonicalPath(root)
        let scannedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let legacy = LegacyV1Snapshot(rootPath: rootPath, scannedAt: scannedAt, elapsed: scan.elapsed,
                                      progress: scan.progress, root: CachedNode(diskNode: scan.root))
        let cache = ScanResultCache(directory: fx.cacheDirectory)
        let file = cache.fileURL(for: rootPath)
        try JSONEncoder().encode(legacy).write(to: file, options: .atomic)
        let plantedVersion = try rawJSON(file)["schemaVersion"] as? Int
        #expect(plantedVersion == 1)

        let loaded = try #require(cache.load(rootPath: rootPath))
        #expect(loaded.schemaVersion == 1)
        #expect(loaded.rootPath == rootPath)
        #expect(abs(loaded.scannedAt.timeIntervalSince(scannedAt)) < 0.001)
        let restored = try #require(loaded.rebuildTree())
        #expect(signature(restored) == signature(scan.root))

        // A v1 snapshot is never written back in its old layout.
        try cache.save(loaded)
        let rewritten = try rawJSON(file)
        #expect(rewritten["schemaVersion"] as? Int == ScanResultSnapshot.currentSchemaVersion)
        #expect(rewritten["root"] == nil)
        let rewrittenParents = rewritten["parentIndex"] as? [Int]
        #expect(rewrittenParents?.isEmpty == false)

        let reloaded = try #require(cache.load(rootPath: rootPath))
        #expect(reloaded.schemaVersion == ScanResultSnapshot.currentSchemaVersion)
        let reloadedTree = try #require(reloaded.rebuildTree())
        #expect(signature(reloadedTree) == signature(scan.root))
    }

    /// v2 keeps one array per field and one parent index per node, so the tree is described by
    /// positions instead of nested objects.
    @Test(.enabled(if: getuid() != 0))
    func v2FileStoresFlatArraysWithParentIndices() throws {
        let fx = try FormatScratch()
        let root = try fx.root("fixture")
        try fx.file("top.bin", bytes: 4096, under: root)
        try fx.file("a/sub.bin", bytes: 8192, under: root)
        try fx.file("a/deep/deep.bin", bytes: 16384, under: root)
        try fx.file("b/other.bin", bytes: 4096, under: root)

        let scan = try fx.scan(root)
        let cache = ScanResultCache(directory: fx.cacheDirectory)
        try cache.save(ScanResultSnapshot(result: scan, scannedAt: Date(timeIntervalSince1970: 1_700_000_000)))

        let object = try rawJSON(cache.fileURL(for: DiskScanner.canonicalPath(root)))
        #expect(object["schemaVersion"] as? Int == 2)
        #expect(object["root"] == nil)
        #expect(object["children"] == nil)
        let names = try #require(object["names"] as? [String])
        let parentIndex = try #require(object["parentIndex"] as? [Int])
        #expect(names.isEmpty == false)
        #expect(parentIndex.count == names.count)
        for key in ["isDirectory", "modified", "size", "fileCount", "smallFilesSize", "smallFilesCount",
                    "readError", "skippedCloudOnly"] {
            let field = try #require(object[key] as? [Any], "missing field \(key)")
            #expect(field.count == names.count, "field \(key) has \(field.count) entries, names has \(names.count)")
        }
        // Pre-order: the first node is the root and every other node names an earlier parent.
        #expect(parentIndex.first == -1)
        for (index, parent) in parentIndex.enumerated() where index > 0 {
            #expect(parent >= 0 && parent < index, "node \(index) has parent \(parent)")
        }
        #expect(names[0] == scan.root.name)
        // Root first, then its children in order: the arrays are in natural pre-order.
        var flat: [String] = []
        func walk(_ node: DiskNode) {
            flat.append(node.name)
            for child in node.children { walk(child) }
        }
        walk(scan.root)
        #expect(names == flat)
    }

    /// A v2 file whose arrays do not describe one tree is rejected instead of building a broken tree.
    @Test(.enabled(if: getuid() != 0))
    func malformedV2ArraysAreRejected() throws {
        let fx = try FormatScratch()
        let root = try fx.root("fixture")
        try fx.file("top.bin", bytes: 4096, under: root)
        try fx.file("a/one.bin", bytes: 4096, under: root)
        try fx.file("a/two.bin", bytes: 4096, under: root)

        let cache = ScanResultCache(directory: fx.cacheDirectory)
        let rootPath = DiskScanner.canonicalPath(root)
        try cache.save(ScanResultSnapshot(result: try fx.scan(root)))
        let file = cache.fileURL(for: rootPath)
        let valid = try Data(contentsOf: file)
        #expect(cache.load(rootPath: rootPath) != nil)

        func rewrite(_ mutate: (inout [String: Any]) -> Void) throws {
            var object = try #require(try JSONSerialization.jsonObject(with: valid) as? [String: Any])
            mutate(&object)
            try JSONSerialization.data(withJSONObject: object).write(to: file, options: .atomic)
        }

        // A node without a parent can only be the first one.
        try rewrite { object in
            var parents = object["parentIndex"] as? [Int] ?? []
            parents[0] = 0
            object["parentIndex"] = parents
        }
        #expect(cache.load(rootPath: rootPath) == nil, "accepted a root that names a parent")

        // A parent must precede its children.
        try rewrite { object in
            var parents = object["parentIndex"] as? [Int] ?? []
            parents[parents.count - 1] = 99
            object["parentIndex"] = parents
        }
        #expect(cache.load(rootPath: rootPath) == nil, "accepted a forward parent index")

        // Every field must describe the same number of nodes.
        try rewrite { object in
            var sizes = object["size"] as? [Any] ?? []
            sizes.removeLast()
            object["size"] = sizes
        }
        #expect(cache.load(rootPath: rootPath) == nil, "accepted arrays of different lengths")

        // The untouched file still loads, so the rejections above come from the damage alone.
        try valid.write(to: file, options: .atomic)
        #expect(cache.load(rootPath: rootPath) != nil)
    }
}
