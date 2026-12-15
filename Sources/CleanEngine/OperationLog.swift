import Darwin
import Foundation

/// Append-only JSON Lines log of every real (non-dry-run) removal and maintenance task,
/// at ~/Library/Logs/MacHelper/operations.jsonl. Shared by the app and the CLI.
public struct OperationLog: Sendable {
    public struct Entry: Codable, Sendable {
        public let time: Date
        public let command: String
        public let path: String
        public let source: String
        public let bytes: UInt64
        public let result: String
        public let message: String?

        public init(time: Date, command: String, path: String, source: String, bytes: UInt64, result: String, message: String?) {
            self.time = time
            self.command = command
            self.path = path
            self.source = source
            self.bytes = bytes
            self.result = result
            self.message = message
        }
    }

    public static let shared = OperationLog(url: MacHelperPaths.operationLog)
    public let url: URL

    public init(url: URL) { self.url = url }

    public func append(command: String, outcomes: [ItemOutcome]) {
        let now = Date()
        append(outcomes.map {
            Entry(time: now, command: command, path: $0.path, source: $0.source, bytes: $0.bytes,
                  result: $0.result.rawValue, message: $0.message)
        })
    }

    /// Files at most this large are kept as-is; a larger log rotates to "<name>.1" before the
    /// next append, so one previous generation survives for inspection.
    static let maxLogBytes: Int64 = 2 * 1024 * 1024

    public func append(_ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var blob = Data()
        for e in entries {
            guard let line = try? encoder.encode(e) else { continue }
            blob.append(line)
            blob.append(0x0A)
        }
        guard !blob.isEmpty else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // One open + flock + single write: concurrent processes (app and CLI) can never interleave
        // half-lines, and nothing here ever truncates the existing log.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return }
        defer { flock(fd, LOCK_UN) }
        let current = fileSize(of: fd)
        if current > Self.maxLogBytes {
            // Rotate under the lock: renaming while holding it keeps readers and other writers
            // from ever seeing a half-rotated pair. The old generation is preserved as ".1".
            // After the rename this descriptor still points at the archived inode, so reopen the
            // live path and write the new batch there instead.
            let rotated = url.path + ".1"
            _ = rename(url.path, rotated)
            let fresh = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
            guard fresh >= 0 else { return }
            defer { close(fresh) }
            guard flock(fresh, LOCK_EX) == 0 else { return }
            writeAll(blob, to: fresh)
            return
        }
        writeAll(blob, to: fd)
    }

    private func fileSize(of fd: Int32) -> Int64 {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return 0 }
        return Int64(st.st_size)
    }

    private func writeAll(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = data.count
            var offset = 0
            while remaining > 0 {
                let written = write(fd, base.advanced(by: offset), remaining)
                guard written > 0 else { break }
                offset += written
                remaining -= written
            }
        }
        _ = fsync(fd)
    }

    /// Most recent entries first. Reads backwards from the end of the file, so a huge capped log
    /// never has to be loaded into memory to show the last few hundred entries.
    public func read(limit: Int = 200) -> [Entry] {
        guard limit > 0 else { return [] }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 0 else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var entries: [Entry] = []
        var chunkSize = 64 * 1024
        var end = Int64(st.st_size)
        // Each pass reads the previous window and glues the following window's partial first
        // line onto its end, so a line cut by a window edge is decoded whole. The final pass
        // reaches the start of the file, where the first line is complete, not cut.
        var carry = Data()
        while end > 0, entries.count < limit {
            let start = max(Int64(0), end - Int64(chunkSize))
            let length = Int(end - start)
            var buffer = [UInt8](repeating: 0, count: length)
            let readCount = buffer.withUnsafeMutableBufferPointer { buf in
                Darwin.pread(fd, buf.baseAddress, length, off_t(start))
            }
            guard readCount > 0 else { break }
            var data = Data(buffer.prefix(readCount))
            if !carry.isEmpty {
                data.append(carry)
            }
            let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
            // When the window does not reach the file start, its first line may be cut in the
            // middle and is completed only in the NEXT (older) pass, where it is the tail glued
            // through the carry. So skip it here; the final pass (start == 0) keeps every line.
            let completeLines = start == 0 ? Array(lines) : Array(lines.dropFirst())
            for line in completeLines.reversed() {
                let entry = try? decoder.decode(Entry.self, from: Data(line))
                if let entry { entries.append(entry) }
                if entries.count >= limit { break }
            }
            if start == 0 { break }
            // The first line of this window may be cut in the middle; keep it for the next pass.
            carry = lines.first.map { Data($0) } ?? Data()
            end = start
            chunkSize *= 2
        }
        return entries
    }

    /// Every readable entry, newest first. Lines that can't be decoded are left out and counted,
    /// so a viewer can say that part of the file was skipped.
    public func readAll() -> ReadResult {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ReadResult(entries: [], skippedLines: 0)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var entries: [Entry] = []
        var skipped = 0
        for line in text.split(whereSeparator: \.isNewline) {
            guard let entry = try? decoder.decode(Entry.self, from: Data(line.utf8)) else {
                skipped += 1
                continue
            }
            entries.append(entry)
        }
        return ReadResult(entries: entries.reversed(), skippedLines: skipped)
    }

    public struct ReadResult: Sendable {
        public let entries: [Entry]
        public let skippedLines: Int

        public init(entries: [Entry], skippedLines: Int) {
            self.entries = entries
            self.skippedLines = skippedLines
        }
    }
}
