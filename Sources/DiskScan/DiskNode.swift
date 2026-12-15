import Foundation

/// One node of a scanned tree: a directory, or a file large enough to keep individually.
///
/// Files smaller than `ScanOptions.keepFilesLargerThan` are not stored as nodes; their sizes are
/// folded into their directory's `smallFilesSize`, which keeps memory bounded for million-file trees.
/// Nodes are mutated only while scanning (each directory by exactly one worker) and are read-only after.
public final class DiskNode: @unchecked Sendable, Identifiable {
    public let name: String
    public let isDirectory: Bool
    public let modified: Date
    public internal(set) weak var parent: DiskNode?
    public internal(set) var children: [DiskNode] = []

    /// Allocated bytes on disk, recursive, with hard links and APFS clones counted once.
    public internal(set) var size: UInt64 = 0
    /// Number of files below this node (recursive).
    public internal(set) var fileCount: Int = 0
    /// Bytes of files that were too small to keep as nodes (this directory only).
    public internal(set) var smallFilesSize: UInt64 = 0
    public internal(set) var smallFilesCount: Int = 0
    /// errno if the directory could not be read (permission denied etc.).
    public internal(set) var readError: Int32 = 0
    /// True when this node stands for a cloud-only (dataless) folder that was skipped, never opened or read.
    public internal(set) var skippedCloudOnly = false
    /// True when this node was rebuilt from a saved scan instead of a live one.
    /// Restored trees are records of the past: browse them, never collect, trash, or hash them.
    public internal(set) var restoredFromCache = false

    /// Root nodes carry the absolute path they were scanned from.
    let rootPath: String?

    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    init(name: String, isDirectory: Bool, modified: Date, parent: DiskNode?, rootPath: String? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.modified = modified
        self.parent = parent
        self.rootPath = rootPath
    }

    public var path: String {
        if let rootPath { return rootPath }
        guard let parent else { return name }
        let p = parent.path
        return p.hasSuffix("/") ? p + name : p + "/" + name
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    /// Ancestors from the root down to (and including) self.
    public var lineage: [DiskNode] {
        var chain: [DiskNode] = []
        var n: DiskNode? = self
        while let cur = n { chain.append(cur); n = cur.parent }
        return chain.reversed()
    }

    /// Depth-first walk of every node below (and including) self.
    public func forEach(_ body: (DiskNode) -> Void) {
        var stack: [DiskNode] = [self]
        while let n = stack.popLast() {
            body(n)
            stack.append(contentsOf: n.children)
        }
    }

    /// Largest kept files below this node. Keeps a bounded min-heap of at most `limit`
    /// candidates: O(n log limit) time and O(limit) extra memory instead of collecting
    /// every file and fully sorting the tree. The heap root is always the weakest retained
    /// candidate under the (size, name, path) ordering and is replaced only by a strictly
    /// better node, so the result matches a full sort of the same ordering.
    public func largestFiles(limit: Int) -> [DiskNode] {
        guard limit > 0 else { return [] }
        // Strict ordering: `a` ranks ahead of `b` (is better) when it is larger, or on an
        // equal size when its name (then path) sorts first. This makes output deterministic
        // even for equal-sized files.
        func ahead(_ a: DiskNode, _ b: DiskNode) -> Bool {
            if a.size != b.size { return a.size > b.size }
            if a.name != b.name { return a.name < b.name }
            return a.path < b.path
        }
        // Weakest-first ordering for the heap: the minimum (by `weaker`) sits at the root.
        func weaker(_ a: DiskNode, _ b: DiskNode) -> Bool {
            if a.size != b.size { return a.size < b.size }
            if a.name != b.name { return a.name > b.name }
            return a.path > b.path
        }
        var heap: [DiskNode] = []
        heap.reserveCapacity(min(limit, 1024))
        func siftUp(_ index: Int) {
            var child = index
            while child > 0 {
                let parent = (child - 1) / 2
                guard weaker(heap[child], heap[parent]) else { break }
                heap.swapAt(child, parent)
                child = parent
            }
        }
        func siftDown(_ index: Int) {
            var parent = index
            while true {
                let left = parent * 2 + 1
                let right = left + 1
                var weakest = parent
                if left < heap.count, weaker(heap[left], heap[weakest]) { weakest = left }
                if right < heap.count, weaker(heap[right], heap[weakest]) { weakest = right }
                guard weakest != parent else { break }
                heap.swapAt(parent, weakest)
                parent = weakest
            }
        }
        forEach { node in
            guard !node.isDirectory else { return }
            if heap.count < limit {
                heap.append(node)
                siftUp(heap.count - 1)
            } else if let weakest = heap.first, ahead(node, weakest) {
                heap[0] = node
                siftDown(0)
            }
        }
        return heap.sorted(by: ahead)
    }

    /// Post-order: sums sizes/counts upward and sorts children largest first.
    func finalize() {
        // Iterative post-order to stay safe on very deep trees.
        var order: [DiskNode] = []
        var stack: [DiskNode] = [self]
        while let n = stack.popLast() {
            order.append(n)
            stack.append(contentsOf: n.children)
        }
        for n in order.reversed() where n.isDirectory {
            var size = n.smallFilesSize
            var count = n.smallFilesCount
            for c in n.children {
                size += c.size
                count += c.isDirectory ? c.fileCount : 1
            }
            n.size = size
            n.fileCount = count
            n.children.sort { $0.size > $1.size }
        }
    }
}