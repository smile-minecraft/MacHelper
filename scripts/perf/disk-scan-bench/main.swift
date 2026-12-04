// Disk analysis benchmark driver.
//
// Compiled twice by scripts/perf/disk-scan-bench.sh, once against the base commit and once
// against the candidate tree, from the same sources. Every phase prints one line:
//   PERF <phase> <milliseconds>
// The script interleaves both builds on the same tree and reports medians, so a comparison is
// not skewed by other work on the machine.
//
// Environment:
//   MH_PERF_TREE   tree to scan (default: tmp/perf-tree next to the package root)
//   MH_PERF_RUNS   runs per phase inside one process (default: 3)
//   MH_PERF_ONLY   comma-separated phases; default: all
import Darwin
import Foundation

// MARK: - Deterministic PRNG

private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}

// MARK: - Fixture tree

private enum PerfTree {
    /// Bump when the generation rules change: a tree built from another spec is rebuilt.
    static let spec = "v1 dirs=3000 perDir=5..14 heavyEvery=50 heavy=250 bigEvery=200 extraBig=100"

    static func treeURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["MH_PERF_TREE"] { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("tmp/perf-tree")
    }

    static func prepare() throws -> URL {
        let root = treeURL()
        let marker = root.appendingPathComponent(".perf-spec")
        let fm = FileManager.default
        if let data = try? Data(contentsOf: marker), String(decoding: data, as: UTF8.self) == spec,
           fm.fileExists(atPath: root.appendingPathComponent(".perf-complete").path) {
            return root
        }
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(spec.utf8).write(to: marker)

        var rng = SplitMix64(seed: 0x5EED_D15C_0BAD_F00D)
        // Each new directory hangs off one of the previous 40, capped in depth, so the paths stay
        // a realistic length instead of turning into one deep chain.
        var parents: [(path: String, depth: Int)] = [(root.path, 0)]
        var directories: [String] = []
        for i in 0..<3000 {
            let candidates = Array(parents.suffix(40)).filter { $0.depth < 8 }
            let parent = candidates.isEmpty ? parents[0] : candidates[rng.int(candidates.count)]
            let path = parent.path + "/d" + String(i)
            try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
            directories.append(path)
            parents.append((path, parent.depth + 1))
        }

        let small = Data(count: 3111)
        let medium = Data(count: 65_537)
        for (index, dir) in directories.enumerated() {
            for f in 0..<(5 + rng.int(10)) {
                try (rng.int(4) == 0 ? medium : small).write(to: URL(fileURLWithPath: "\(dir)/f\(f).bin"))
            }
            if index % 50 == 0 {
                for f in 0..<250 { try small.write(to: URL(fileURLWithPath: "\(dir)/heavy-\(f).dat")) }
            }
            if index % 200 == 0 {
                try Data(count: 1_572_864).write(to: URL(fileURLWithPath: "\(dir)/big.bin"))
            }
        }
        for i in 0..<100 {
            try Data(count: 1_310_720).write(to: URL(fileURLWithPath: "\(directories[rng.int(directories.count)])/extra-big-\(i).bin"))
        }
        try Data().write(to: root.appendingPathComponent(".perf-complete"))
        return root
    }
}

// MARK: - Flat serialization probe (a candidate format, measured against the current one)

/// The same tree as `CachedNode`, stored as parallel arrays in pre-order. JSON repeats a key for
/// every object and nests a container per node; parallel arrays write each key once and keep the
/// numbers in tight arrays, which a snapshot with tens of thousands of nodes benefits from.
struct FlatSnapshot: Codable {
    var rootPath = ""
    var scannedAt = 0.0
    var elapsed = 0.0
    var files = 0
    var directories = 0
    var bytes: UInt64 = 0
    var unreadable = 0
    var cloudOnly = 0
    var protected = 0
    var names: [String] = []
    var isDirectory: [Bool] = []
    var modified: [Double] = []
    var size: [UInt64] = []
    var fileCount: [Int] = []
    var smallFilesSize: [UInt64] = []
    var smallFilesCount: [Int] = []
    var readError: [Int32] = []
    var skippedCloudOnly: [Bool] = []
    var childCount: [Int] = []

    init(result: ScanResult) {
        rootPath = result.root.path
        elapsed = result.elapsed
        files = result.progress.files
        directories = result.progress.directories
        bytes = result.progress.bytes
        unreadable = result.progress.unreadableDirectories
        cloudOnly = result.progress.cloudOnlyDirectories
        protected = result.progress.protectedDirectories
        var stack: [DiskNode] = [result.root]
        var order: [DiskNode] = []
        while let n = stack.popLast() {
            order.append(n)
            for c in n.children.reversed() { stack.append(c) }
        }
        names.reserveCapacity(order.count)
        isDirectory.reserveCapacity(order.count)
        modified.reserveCapacity(order.count)
        size.reserveCapacity(order.count)
        fileCount.reserveCapacity(order.count)
        smallFilesSize.reserveCapacity(order.count)
        smallFilesCount.reserveCapacity(order.count)
        readError.reserveCapacity(order.count)
        skippedCloudOnly.reserveCapacity(order.count)
        childCount.reserveCapacity(order.count)
        for n in order {
            names.append(n.name)
            isDirectory.append(n.isDirectory)
            modified.append(n.modified.timeIntervalSince1970)
            size.append(n.size)
            fileCount.append(n.fileCount)
            smallFilesSize.append(n.smallFilesSize)
            smallFilesCount.append(n.smallFilesCount)
            readError.append(n.readError)
            skippedCloudOnly.append(n.skippedCloudOnly)
            childCount.append(n.children.count)
        }
    }
}

// MARK: - Timing

private func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    return sorted.count % 2 == 1 ? sorted[sorted.count / 2]
        : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}

private func measure(_ phase: String, runs: Int, _ body: () throws -> Void) rethrows {
    var samples: [Double] = []
    for _ in 0..<runs {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }
    print(String(format: "PERF %@ %.3f", phase, median(samples)))
}

private func nodeCount(_ node: DiskNode) -> Int {
    var n = 0
    node.forEach { _ in n += 1 }
    return n
}

// MARK: - Main

let env = ProcessInfo.processInfo.environment
let wantsAll = env["MH_PERF_ONLY"] == nil
let only = Set((env["MH_PERF_ONLY"] ?? "").split(separator: ",").map(String.init))
func wants(_ phase: String) -> Bool { wantsAll || only.contains(phase) }
let runs = Int(env["MH_PERF_RUNS"] ?? "") ?? 3

let root = try PerfTree.prepare()
if only == ["prepare"] {
    print("PERF-NOTE tree ready at \(root.path)")
    exit(0)
}
let rootURL = URL(fileURLWithPath: root.path)

var defaultOptions = ScanOptions()
defaultOptions.keepFilesLargerThan = 1 << 20
if let threads = Int(env["MH_PERF_THREADS"] ?? "") { defaultOptions.threads = threads }
var allOptions = defaultOptions
allOptions.keepFilesLargerThan = 0

var live: ScanResult?
if wants("scan.default") {
    try measure("scan.default", runs: max(runs, 5)) { live = try DiskScanner(options: defaultOptions).scan(rootURL) }
} else {
    live = try DiskScanner(options: defaultOptions).scan(rootURL)
}
let scanned = live!

var every: ScanResult?
if wants("scan.keepAll") {
    try measure("scan.keepAll", runs: max(runs, 5)) { every = try DiskScanner(options: allOptions).scan(rootURL) }
} else {
    every = try DiskScanner(options: allOptions).scan(rootURL)
}
let all = every!

print("PERF-NOTE nodes.default \(nodeCount(scanned.root)) nodes.keepAll \(nodeCount(all.root)) "
      + "files \(scanned.progress.files) dirs \(scanned.progress.directories) bytes \(scanned.root.size)")

let cacheDirectory = PerfTree.treeURL().deletingLastPathComponent().appendingPathComponent("perf-cache")
let cache = ScanResultCache(directory: cacheDirectory)

var snapshots: [ScanResultSnapshot] = []
if wants("snapshot.capture") {
    try measure("snapshot.capture", runs: 3) { snapshots = [ScanResultSnapshot(result: scanned), ScanResultSnapshot(result: all)] }
} else {
    snapshots = [ScanResultSnapshot(result: scanned), ScanResultSnapshot(result: all)]
}

if wants("cache.save") {
    try measure("cache.save", runs: 3) { for s in snapshots { try cache.save(s) } }
    // Same work split up: encoding, then the owner-only write with its fsync.
    let encoder = JSONEncoder()
    var encoded: Data = Data()
    try measure("cache.encode", runs: 3) { encoded = try encoder.encode(snapshots[1]) }
    print("PERF-NOTE cache.bytes \(encoded.count)")
    let writeURL = cacheDirectory.appendingPathComponent("encode-probe.json")
    try measure("cache.writeOnly", runs: 3) { try encoded.write(to: writeURL, options: .atomic) }
} else {
    for s in snapshots { try cache.save(s) }
}

if wants("cache.load") {
    try measure("cache.load", runs: 3) {
        for s in snapshots {
            guard let loaded = cache.load(rootPath: s.rootPath), let tree = loaded.rebuildTree() else {
                throw NSError(domain: "bench", code: 1)
            }
            _ = tree
        }
    }
    // Decoding and rebuilding on their own, to tell serialization from object creation.
    if let data = try? Data(contentsOf: cache.fileURL(for: snapshots[1].rootPath)) {
        print("PERF-NOTE cache.fileBytes \(data.count)")
        var decoded: ScanResultSnapshot?
        try measure("cache.decode", runs: 3) { decoded = try JSONDecoder().decode(ScanResultSnapshot.self, from: data) }
        if let decoded { try measure("cache.rebuild", runs: 3) { _ = decoded.rebuildTree() } }
        if let decoded { try measure("cache.decodeRebuild", runs: 3) {
            _ = try JSONDecoder().decode(ScanResultSnapshot.self, from: data).rebuildTree()
        } }
    }
} else {
    for s in snapshots {
        guard let loaded = cache.load(rootPath: s.rootPath), loaded.rebuildTree() != nil else {
            throw NSError(domain: "bench", code: 1)
        }
    }
}

// The rebuilt tree must describe exactly the same tree as the live scan.
if let loaded = cache.load(rootPath: all.root.path), let restored = loaded.rebuildTree() {
    var mismatch = 0
    var liveNodes: [DiskNode] = []
    all.root.forEach { liveNodes.append($0) }
    var restoredNodes: [DiskNode] = []
    restored.forEach { restoredNodes.append($0) }
    if liveNodes.count != restoredNodes.count { mismatch += 1 }
    for (a, b) in zip(liveNodes, restoredNodes) where a.size != b.size || a.fileCount != b.fileCount
        || a.smallFilesSize != b.smallFilesSize || a.smallFilesCount != b.smallFilesCount || a.name != b.name {
        mismatch += 1
    }
    print("PERF-CHECK cacheRoundTrip nodes \(liveNodes.count) mismatches \(mismatch) bytes \(restored.size)")
}

if wants("insights") {
    try measure("insights", runs: runs) { _ = SpaceInsights.find(in: all.root, lastUse: { _ in nil }) }
} else {
    _ = SpaceInsights.find(in: all.root, lastUse: { _ in nil })
}
if wants("largestFiles") {
    try measure("largestFiles", runs: runs) { _ = all.root.largestFiles(limit: 100) }
}
let filter = FileFilter(text: "heavy-1", minBytes: 1024)
if wants("filter") {
    try measure("filter", runs: runs) { _ = filter.evaluate(in: all.root) }
    // Same walk without the text search: the difference is what building each node's path and
    // case-insensitive search cost.
    try measure("filter.noText", runs: runs) { _ = FileFilter(minBytes: 1024).evaluate(in: all.root) }
    try measure("filter.walkOnly", runs: runs) { _ = FileFilter().evaluate(in: all.root) }
    try measure("filter.pathBuild", runs: runs) {
        var total = 0
        all.root.forEach { total += $0.path.utf8.count }
        if total == 0 { throw NSError(domain: "bench", code: 2) }
    }
} else {
    _ = filter.evaluate(in: all.root)
}
if wants("sunburst") {
    try measure("sunburst", runs: runs) { _ = SunburstLayout(center: all.root) }
} else {
    _ = SunburstLayout(center: all.root)
}
if wants("treemap") {
    try measure("treemap", runs: runs) {
        _ = TreemapLayout(center: all.root, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800))
    }
} else {
    _ = TreemapLayout(center: all.root, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800))
}
if wants("family") {
    // What the app does around a scan: change comparison snapshots, then insights against them.
    let previous = ScanSnapshot(root: all.root)
    try measure("family.scanSnapshot", runs: runs) { _ = ScanSnapshot(root: all.root) }
    try measure("family.changes", runs: runs) { _ = previous.changes(since: previous) }
} else {
    _ = ScanSnapshot(root: all.root)
}

if wants("flat") {
    try measure("flat.encode", runs: runs) { _ = try JSONEncoder().encode(FlatSnapshot(result: all)) }
    let flat = FlatSnapshot(result: all)
    let encoded = try JSONEncoder().encode(flat)
    print("PERF-NOTE flat.bytes \(encoded.count)")
    try measure("flat.decode", runs: runs) { _ = try JSONDecoder().decode(FlatSnapshot.self, from: encoded) }
}
