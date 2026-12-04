import Foundation
import GRDB
@testable import Storage

/// Shared fixtures for the history performance tests: a fixed clock, a seedable random
/// generator, a scratch directory in the system temporary directory, and a deterministic
/// 30-day database. Nothing here asserts or changes production behavior; every helper stays
/// inside this `HistoryPerf` namespace.
enum HistoryPerf {
    /// A whole minute and whole hour, so bucket arithmetic in the tests has no remainder.
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let day: TimeInterval = 86_400
    static let minuteCount = 30 * 1_440
    static let seriesCount = 12
    static let processCount = 8
    static let volumeCount = 2
    static let diskSpaceHourCount = 400 * 24

    /// Fixed series keys: ten temperature sensors and both CPU clusters.
    static var seriesNames: [String] {
        (0..<10).map { "temperature.HistoryPerf \($0)" }
            + [HistorySeries.cpuPerformance, HistorySeries.cpuEfficiency]
    }

    static var processNames: [String] {
        (0..<processCount).map { "HistoryPerf process \($0)" }
    }

    static var volumeNames: [String] {
        (0..<volumeCount).map { "history-perf-volume-\($0)" }
    }

    /// A small deterministic generator. Tests must not depend on `SystemRandomNumberGenerator`,
    /// which cannot be seeded, so two runs always produce the same database.
    struct Random {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state
        }

        /// Uniform value in `0..<1`.
        mutating func unit() -> Double {
            Double(next() >> 11) / 9_007_199_254_740_992
        }

        /// Uniform value in `range`.
        mutating func value(in range: ClosedRange<Double>) -> Double {
            range.lowerBound + unit() * (range.upperBound - range.lowerBound)
        }
    }

    /// Scratch space for the benchmark database. The default is a unique directory under the
    /// system temporary directory, so a test run never writes inside the checkout and two runs
    /// never share a database. The A/B script can still point a run at a fixed directory.
    static func scratchDirectory() -> URL {
        if let path = ProcessInfo.processInfo.environment["MACHELPER_HISTORY_PERF_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
            .appending(path: "machelper-history-perf-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// Creates the scratch directory and returns it. The caller removes it with `defer` once
    /// the test is done.
    static func prepareScratchDirectory() throws -> URL {
        let directory = scratchDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// SQLite binds at most 999 parameters by default (macOS ships a higher limit, but the
    /// benchmark must also run on the baseline checkout). Four arguments per series or six
    /// per process stay below it at 200 rows per statement.
    static let rowsPerStatement = 200

    // MARK: - Seeding

    /// Opens a migrated history database and writes 30 days of deterministic minute data into
    /// every table the history charts read. Direct SQL is used on purpose: this fixture builds
    /// a database as the app would have left it, without paying the recorder's per-minute
    /// commit cost thousands of times.
    @discardableResult
    static func seedDatabase(at url: URL,
                             retention: TimeInterval = 30 * day) throws -> MetricsHistory {
        let history = try MetricsHistory(url: url, retention: retention)
        let store = try HistoryStore(url: url)
        try store.setProcessCollectionEnabled(true)
        try store.setSeriesCollectionEnabled(true)
        try seedMetrics(history)
        try seedSeries(history)
        try seedProcesses(history)
        try seedVolumeCapacity(history)
        return history
    }

    private static func seedMetrics(_ history: MetricsHistory) throws {
        var random = Random(seed: 0x5EED_0001)
        let columns = MetricSample.metricColumns
        let placeholders = Array(repeating: "?", count: columns.count + 1).joined(separator: ", ")
        let sampleSQL = """
            INSERT OR REPLACE INTO sample (time, \(columns.joined(separator: ", ")))
            VALUES (\(placeholders))
            """
        let accumulatorSQL = """
            INSERT OR REPLACE INTO sample_accumulator (time, column, total_sum, total_count)
            VALUES (?, ?, ?, ?)
            """
        try history.db.write { db in
            let sample = try db.makeStatement(sql: sampleSQL)
            let accumulator = try db.makeStatement(sql: accumulatorSQL)
            for minute in 0..<minuteCount {
                let time = now.addingTimeInterval(TimeInterval(minute - minuteCount) * 60)
                var arguments: [any DatabaseValueConvertible] = [time]
                var accumulatorRows: [(String, Double)] = []
                for (index, column) in columns.enumerated() {
                    if random.unit() < 0.8 {
                        let value = random.value(in: 0...(100 + Double(index)))
                        arguments.append(value)
                        accumulatorRows.append((column, value))
                    } else {
                        arguments.append(DatabaseValue.null)
                    }
                }
                try sample.execute(arguments: StatementArguments(arguments))
                for (column, value) in accumulatorRows {
                    try accumulator.execute(arguments: [time, column, value, 1])
                }
            }
        }
    }

    private static func seedSeries(_ history: MetricsHistory) throws {
        var random = Random(seed: 0x5EED_0002)
        let names = seriesNames
        let insertSQL = """
            INSERT OR REPLACE INTO series_sample (time, series, value_sum, value_count)
            VALUES (?, ?, ?, ?)
            """
        try history.db.write { db in
            let insert = try db.makeStatement(sql: insertSQL)
            for minute in 0..<minuteCount {
                let time = now.addingTimeInterval(TimeInterval(minute - minuteCount) * 60)
                for (index, series) in names.enumerated() {
                    // Leave every tenth minute absent so the gap-run code sees real gaps.
                    guard random.unit() >= 0.1 else { continue }
                    let count = random.unit() < 0.2 ? 2 : 1
                    let average = random.value(in: 0...Double(100 + index))
                    try insert.execute(arguments: [time, series, average * Double(count), count])
                }
            }
        }
    }

    private static func seedProcesses(_ history: MetricsHistory) throws {
        var random = Random(seed: 0x5EED_0003)
        let names = processNames
        let inserts = [
            """
            INSERT OR REPLACE INTO process_sample (time, name, cpu_sum, cpu_count, memory_sum, memory_count)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            "INSERT OR REPLACE INTO process_sample_minute (time, hidden_count) VALUES (?, ?)",
        ]
        try history.db.write { db in
            let sample = try db.makeStatement(sql: inserts[0])
            let minute = try db.makeStatement(sql: inserts[1])
            for minuteIndex in 0..<minuteCount {
                let time = now.addingTimeInterval(TimeInterval(minuteIndex - minuteCount) * 60)
                let hidden = random.unit() < 0.1 ? 2 : 0
                try minute.execute(arguments: [time, hidden])
                for (index, name) in names.enumerated() {
                    guard random.unit() >= 0.05 else { continue }
                    let count = random.unit() < 0.2 ? 2 : 1
                    let cpu = random.value(in: 0...Double(index + 1)) * Double(count)
                    let memory = random.value(in: 0...Double(1_000 + index)) * Double(count)
                    try sample.execute(arguments: [time, name, cpu, count, memory, count])
                }
            }
        }
    }

    private static func seedVolumeCapacity(_ history: MetricsHistory) throws {
        var random = Random(seed: 0x5EED_0004)
        try history.db.write { db in
            let capacity = try db.makeStatement(sql: """
                INSERT OR REPLACE INTO volume_capacity (volume, time, free, total)
                VALUES (?, ?, ?, ?)
                """)
            let space = try db.makeStatement(sql: "INSERT OR REPLACE INTO disk_space (time, free, total) VALUES (?, ?, ?)")
            let hourCount = diskSpaceHourCount
            for hour in 0..<hourCount {
                let time = now.addingTimeInterval(TimeInterval(hour - hourCount) * 3_600)
                try space.execute(arguments: [time, random.value(in: 0...1_000), 2_000])
                for name in volumeNames {
                    try capacity.execute(arguments: [name, time, random.value(in: 0...1_000), 2_000])
                }
            }
        }
    }
}
