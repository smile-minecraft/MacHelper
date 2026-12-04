import Darwin
import Foundation
import Testing
@testable import DiskScan

/// What a duplicate search does with a file that changes after it was measured, and what a
/// cancelled search is still allowed to start.
///
/// Both cases are about the same thing: the bytes a search hashes must be the bytes it measured,
/// and a cancellation must stop it rather than let it walk into later stages. The fixtures below
/// drive both through `DuplicateSearchHook`, which the reading threads call as a stage starts and
/// right before a file is read.
@Suite(.serialized) struct DuplicateFinderMutationTests {
    // MARK: Files that change while the search reads them

    @Test func truncatedFileIsNotReportedAsDuplicate() throws {
        try HookScope.hold {
            let fixture = try MutationFixture(contents: Self.middleDifference(size: 200_000))
            defer { fixture.remove() }
            // Two files that agree on their opening 4 KB and their last 64 KB and differ in the middle:
            // only a full digest tells them apart. Truncate both to zero bytes just before that digest —
            // what is left is not what the search measured, so the two must not become a group.
            let truncated = HookCounter()
            fixture.onFileRead(.digest) { url in
                truncated.next()
                guard truncated.takeOnce(for: url.path) else { return }
                let fd = open(url.path, O_WRONLY | O_TRUNC)
                if fd >= 0 { close(fd) }
            }
            let result = try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0)
            #expect(truncated.count == fixture.paths.count)
            #expect(result.groups.isEmpty)
            #expect(result.unreadableFiles == fixture.paths.count)
        }
    }

    @Test func replacedFileIsNotReportedAsDuplicate() throws {
        try HookScope.hold {

            let fixture = try MutationFixture(contents: Self.middleDifference(size: 200_000))
            defer { fixture.remove() }
            // Put a's bytes over b in one atomic write: b's content now matches a, but the inode the
            // search measured is gone. Pairing them would report a group that did not exist when the
            // path was examined.
            let replacement = try Data(contentsOf: fixture.url("a"))
            fixture.onFileRead(.digest) { url in
                guard url.lastPathComponent == "b" else { return }
                try? replacement.write(to: url, options: .atomic)
            }
            let result = try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0)
            // A file whose identity changed is left out, so a is alone with its content.
            #expect(result.groups.isEmpty)
            #expect(result.unreadableFiles == 1)
        }
    }

    /// Two files of `size` bytes that share their opening 4 KB and their last 64 KB but differ in
    /// the middle, so a search reaches its last stage only to find them different.
    private static func middleDifference(size: Int) -> [(String, Data)] {
        var first = Data(count: size)
        first.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        var second = first
        second[size / 2] ^= 0xFF
        return [("a", first), ("b", second)]
    }

    // MARK: Entry points

    @Test func callerCanForwardItsOwnNonEscapingCheck() throws {
        try HookScope.hold {

            var block = Data(count: 200_000)
            block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            let fixture = try MutationFixture(contents: [("a", block), ("b", block), ("c", block)])
            defer { fixture.remove() }
            // A search never asks for cancellation after it returns, so a caller can pass a closure whose
            // lifetime it does not hand over — the shape every caller had before this parameter grew a
            // public `@escaping`. Forwarding a non-escaping closure only compiles while that holds.
            func checked(_ isCancelled: @Sendable () -> Bool) throws -> DuplicateSearchResult {
                try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0, isCancelled: isCancelled)
            }
            func plain(_ isCancelled: @Sendable () -> Bool) -> [DuplicateGroup] {
                DuplicateFinder.find(paths: fixture.paths, minSize: 0, isCancelled: isCancelled)
            }
            // Repeated searches: the reader threads are released just after the search returns, which is
            // where a borrowed check would be reported as having escaped.
            for _ in 0..<5 {
                #expect(try checked { false }.groups.count == 1)
                #expect(plain { false }.count == 1)
            }
        }
    }

    // MARK: Cancellation

    @Test func cancelledSearchStartsNoLaterStage() throws {
        try HookScope.hold {

            // Identical copies, well past the small-file shortcut: every stage has work to do, and the
            // files read before the cancellation already share their content.
            let fixture = try MutationFixture((0..<12).map { ("f\($0)", 20_000) }, identical: true)
            defer { fixture.remove() }
            // Other suites run searches of their own at the same time, so the record keeps what this
            // search did: stages announced on the thread that started it, files from this folder only.
            let stages = StageRecorder(watching: fixture.root.path)
            DuplicateSearchHook.install { stage, path in
                stages.announce(stage, path: path)
                // Cancel once the opening-block stage has read more than one file, so what it found so far is a
                // group and the stages behind it still have something to read.
                if stage == .prefix, stages.files(in: .prefix) >= 2 { stages.cancel() }
            }
            let result = try DuplicateFinder.findChecked(paths: fixture.paths, minSize: 0) { stages.isCancelled }
            // A cancelled search stops where it is: the stages after the one that noticed never start,
            // so no thread is opened for them and nothing is read in full.
            #expect(stages.entered == [.probe, .prefix])
            #expect(result.groups.isEmpty)
            #expect(result.unreadableFiles == 0)
        }
    }
}

/// The test seam is process-wide, so the tests that install a hook take turns: a search of one test
/// must not find the hook of another.
private enum HookScope {
    private static let lock = NSLock()

    static func hold<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

// MARK: - Scratch files

/// A temporary folder of regular files, removed by `remove()`.
private final class MutationFixture {
    let root: URL
    /// Paths of the files, in the order they were created.
    let paths: [String]
    private let fm = FileManager.default

    /// Files of the given sizes. Files of the same size get different bytes unless `identical` is
    /// set, so a group can only come from content the search actually reads.
    convenience init(_ files: [(String, Int)], identical: Bool = false) throws {
        var block = Data(count: files.map(\.1).max() ?? 0)
        if !block.isEmpty {
            block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        }
        try self.init(contents: files.map { name, size in
            if identical { return (name, Data(block.prefix(size))) }
            var data = Data(count: size)
            if size > 0 { data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) } }
            return (name, data)
        })
    }

    init(contents: [(String, Data)]) throws {
        root = fm.temporaryDirectory.appending(path: "dup-mutation-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var made: [String] = []
        do {
            for (name, data) in contents {
                let url = root.appending(path: name)
                try data.write(to: url)
                made.append(url.path)
            }
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
        paths = made
    }

    func url(_ name: String) -> URL { root.appending(path: name) }

    func remove() {
        DuplicateSearchHook.install(nil)
        try? fm.removeItem(at: root)
    }

    /// Runs `change` on the reading thread right before a file of this fixture is read in `stage`.
    func onFileRead(_ stage: DuplicateSearchHook.Stage, _ change: @escaping @Sendable (URL) -> Void) {
        let prefix = root.path + "/"
        DuplicateSearchHook.install { announced, path in
            guard announced == stage, path.hasPrefix(prefix) else { return }
            change(URL(fileURLWithPath: path))
        }
    }
}

/// Which stages one search started and how many files each stage read.
private final class StageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private let root: String
    /// The thread that started the search: a stage is announced there, before the reading threads
    /// are spawned, so it says nothing about the searches other suites run at the same time.
    private let caller = UInt64(UInt(bitPattern: pthread_self()))
    private var order: [DuplicateSearchHook.Stage] = []
    private var reads: [DuplicateSearchHook.Stage: Int] = [:]
    private var cancelled = false

    init(watching root: String) { self.root = root }

    func announce(_ stage: DuplicateSearchHook.Stage, path: String) {
        guard path.isEmpty ? UInt64(UInt(bitPattern: pthread_self())) == caller : path.hasPrefix(root + "/") else { return }
        lock.withLock {
            if path.isEmpty {
                if !order.contains(stage) { order.append(stage) }
            } else {
                reads[stage, default: 0] += 1
            }
        }
    }

    func files(in stage: DuplicateSearchHook.Stage) -> Int { lock.withLock { reads[stage, default: 0] } }

    func cancel() { lock.withLock { cancelled = true } }
    var isCancelled: Bool { lock.withLock { cancelled } }
    var entered: [DuplicateSearchHook.Stage] { lock.withLock { order } }
}

/// A counter shared with the reading threads.
private final class HookCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var spent = Set<String>()

    func next() { lock.withLock { calls += 1 } }

    var count: Int { lock.withLock { calls } }

    /// True the first time it is asked about `key`, false afterwards.
    func takeOnce(for key: String) -> Bool { lock.withLock { spent.insert(key).inserted } }
}
