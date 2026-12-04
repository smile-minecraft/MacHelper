import Foundation
import GRDB
import Testing
@testable import Storage

/// Property tests for the storage read paths. A deterministic in-memory database is queried
/// through the real API, and the result is compared with a small independent model built
/// from the same rows. The model mirrors the documented behavior (per-column averages,
/// gap-started buckets, per-minute process averages) instead of copying the SQL.
@Suite struct HistoryPerfPropertyTests {
    private static var columnKeyPaths: [String: WritableKeyPath<MetricSample, Double?>] {
        [
            "cpu": \.cpu,
            "gpu": \.gpu,
            "memory": \.memory,
            "temperature": \.temperature,
            "fan": \.fan,
            "power": \.power,
            "cpuPower": \.cpuPower,
            "gpuPower": \.gpuPower,
            "networkIn": \.networkIn,
            "networkOut": \.networkOut,
            "diskRead": \.diskRead,
            "diskWrite": \.diskWrite,
            "battery": \.battery,
        ]
    }

    private struct MetricRow {
        let time: Date
        let values: [String: Double]
    }

    private struct SeriesRow {
        let time: Date
        let series: String
        let sum: Double
        let count: Int
    }

    private struct ProcessRow {
        let time: Date
        let name: String
        let cpuSum: Double
        let cpuCount: Int
        let memorySum: Double
        let memoryCount: Int
    }

    private static let base = HistoryPerf.now.addingTimeInterval(-HistoryPerf.day)

    private func close(_ actual: Double?, _ expected: Double?) -> Bool {
        switch (actual, expected) {
        case (nil, nil): true
        case let (actual?, expected?):
            abs(actual - expected) <= 1e-9 * max(1, abs(expected))
        default: false
        }
    }

    private func metricSample(_ row: MetricRow) -> MetricSample {
        var sample = MetricSample(time: row.time)
        for (column, value) in row.values {
            sample[keyPath: Self.columnKeyPaths[column]!] = value
        }
        return sample
    }

    private func insertMetricRows(_ rows: [MetricRow], into history: MetricsHistory) throws {
        let columns = MetricSample.metricColumns
        let placeholders = Array(repeating: "?", count: columns.count + 1).joined(separator: ", ")
        let sql = "INSERT INTO sample (time, \(columns.joined(separator: ", "))) VALUES (\(placeholders))"
        try history.db.write { db in
            for row in rows {
                var arguments: [any DatabaseValueConvertible] = [row.time]
                for column in columns {
                    if let value = row.values[column] {
                        arguments.append(value)
                    } else {
                        arguments.append(DatabaseValue.null)
                    }
                }
                try db.execute(sql: sql, arguments: StatementArguments(arguments))
            }
        }
    }

    private func insertSeriesRows(_ rows: [SeriesRow], into history: MetricsHistory) throws {
        try history.db.write { db in
            for row in rows {
                try db.execute(sql: """
                    INSERT INTO series_sample (time, series, value_sum, value_count)
                    VALUES (?, ?, ?, ?)
                    """, arguments: [row.time, row.series, row.sum, row.count])
            }
        }
    }

    private func insertProcessRows(_ rows: [ProcessRow], hidden: [(Date, Int)],
                                   into history: MetricsHistory) throws {
        try history.db.write { db in
            for row in rows {
                try db.execute(sql: """
                    INSERT INTO process_sample (time, name, cpu_sum, cpu_count, memory_sum, memory_count)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [row.time, row.name, row.cpuSum, row.cpuCount, row.memorySum, row.memoryCount])
            }
            for (time, count) in hidden {
                try db.execute(sql: "INSERT INTO process_sample_minute (time, hidden_count) VALUES (?, ?)",
                               arguments: [time, count])
            }
        }
    }

    private func generatedMetricRows() -> [MetricRow] {
        var random = HistoryPerf.Random(seed: 0xA11CE)
        return (0..<600).map { minute in
            let time = Self.base.addingTimeInterval(TimeInterval(minute) * 60)
            var values: [String: Double] = [:]
            for (index, column) in MetricSample.metricColumns.enumerated() where random.unit() < 0.75 {
                values[column] = random.value(in: 0...Double(index + 2))
            }
            return MetricRow(time: time, values: values)
        }
    }

    // MARK: - Minute overview

    @Test func samplesMatchTheInMemoryModelForEveryBucket() throws {
        let history = try MetricsHistory(inMemory: (), retention: 30 * HistoryPerf.day)
        let rows = generatedMetricRows()
        try insertMetricRows(rows, into: history)
        let since = Self.base.addingTimeInterval(120)

        for bucket in [1.0, 60.0, 300.0, 1_800.0] {
            let expected = expectedSamples(rows, since: since, bucket: bucket)
            let actual = try history.samples(since: since, bucket: bucket)
            #expect(actual.count == expected.count, "bucket \(bucket) row count")
            for (actualRow, expectedRow) in zip(actual, expected) {
                #expect(actualRow.time == expectedRow.time, "bucket \(bucket) time")
                for column in MetricSample.metricColumns {
                    let keyPath = Self.columnKeyPaths[column]!
                    #expect(close(actualRow[keyPath: keyPath], expectedRow[keyPath: keyPath]),
                            "bucket \(bucket) column \(column)")
                }
            }
        }
    }

    private func expectedSamples(_ rows: [MetricRow], since: Date, bucket: TimeInterval) -> [MetricSample] {
        let seconds = max(Int(bucket), 1)
        var groups: [Int: (time: Date, totals: [String: (sum: Double, count: Int)])] = [:]
        for row in rows where row.time >= since {
            let key = Int(row.time.timeIntervalSince1970) / seconds
            var group = groups[key] ?? (Date(timeIntervalSince1970: TimeInterval(key * seconds)), [:])
            for (column, value) in row.values {
                let total = group.totals[column] ?? (sum: 0, count: 0)
                group.totals[column] = (total.sum + value, total.count + 1)
            }
            groups[key] = group
        }
        return groups.keys.sorted().map { key in
            let group = groups[key]!
            var sample = MetricSample(time: group.time)
            for (column, total) in group.totals {
                sample[keyPath: Self.columnKeyPaths[column]!] = total.sum / Double(total.count)
            }
            return sample
        }
    }

    // MARK: - Series buckets

    @Test func seriesBucketsMatchTheInMemoryModel() throws {
        let history = try MetricsHistory(inMemory: (), retention: 30 * HistoryPerf.day)
        let names = ["series.a", "series.b", "series.c", "series.d"]
        let rows = generatedSeriesRows(names: names)
        try insertSeriesRows(rows, into: history)
        let since = Self.base.addingTimeInterval(30)
        let until = Self.base.addingTimeInterval(900 * 60)

        for bucket in [60.0, 300.0, 1_800.0] {
            for selected in [names, Array(names.prefix(2)), ["series.missing"]] {
                let expected = expectedBuckets(rows, selected: selected, since: since, until: until, bucket: bucket)
                let actual = try history.seriesBuckets(selected, since: since, until: until, bucket: bucket)
                #expect(Set(actual.keys) == Set(expected.keys), "bucket \(bucket) keys")
                for name in expected.keys {
                    let actualBuckets = actual[name] ?? []
                    let modelBuckets = expected[name]!
                    #expect(actualBuckets.count == modelBuckets.count, "bucket \(bucket) \(name) count")
                    for (actualBucket, modelBucket) in zip(actualBuckets, modelBuckets) {
                        #expect(actualBucket.time == modelBucket.time, "bucket \(bucket) \(name) time")
                        #expect(actualBucket.lastSampleTime == modelBucket.lastSampleTime,
                                "bucket \(bucket) \(name) lastSampleTime")
                        #expect(actualBucket.storedMinuteCount == modelBucket.storedMinuteCount,
                                "bucket \(bucket) \(name) storedMinuteCount")
                        #expect(close(actualBucket.value, modelBucket.value), "bucket \(bucket) \(name) value")
                    }
                }
            }
        }
    }

    private func generatedSeriesRows(names: [String]) -> [SeriesRow] {
        var random = HistoryPerf.Random(seed: 0xBEE5)
        var rows: [SeriesRow] = []
        for (index, name) in names.enumerated() {
            var time = Self.base
            for _ in 0..<700 {
                // Gaps of 61 s and more must start a run; 30 s and 60 s stay connected.
                let step = [30, 60, 61, 90, 120][Int(random.next() % 5)]
                time = time.addingTimeInterval(TimeInterval(step))
                let count = random.unit() < 0.2 ? 2 : 1
                let average = random.value(in: 0...Double(index + 40))
                rows.append(SeriesRow(time: time, series: name,
                                      sum: average * Double(count), count: count))
            }
        }
        return rows
    }

    private func expectedBuckets(_ rows: [SeriesRow], selected: [String], since: Date,
                                 until: Date, bucket: TimeInterval) -> [String: [SeriesBucket]] {
        let seconds = max(Int(bucket), 60)
        var result: [String: [SeriesBucket]] = [:]
        for name in selected {
            let seriesRows = rows
                .filter { $0.series == name && $0.time >= since && $0.time < until }
                .sorted { $0.time < $1.time }
            guard !seriesRows.isEmpty else { continue }
            var run = 0
            var previousSeconds: Int?
            var grouped: [String: (time: Date, last: Date, sum: Double, count: Int, rows: Int)] = [:]
            for row in seriesRows {
                let secondsSince1970 = Int(row.time.timeIntervalSince1970)
                if let previousSeconds, secondsSince1970 - previousSeconds > 60 {
                    run += 1
                }
                previousSeconds = secondsSince1970
                let bucketIndex = secondsSince1970 / seconds
                let key = "\(bucketIndex)|\(run)"
                var group = grouped[key] ?? (time: row.time, last: row.time, sum: 0, count: 0, rows: 0)
                group.time = min(group.time, row.time)
                group.last = max(group.last, row.time)
                group.sum += row.sum
                group.count += row.count
                group.rows += 1
                grouped[key] = group
            }
            result[name] = grouped.values
                .sorted { $0.time < $1.time }
                .map { SeriesBucket(time: $0.time, value: $0.sum / Double($0.count),
                                    lastSampleTime: $0.last, storedMinuteCount: $0.rows) }
        }
        return result
    }

    @Test func availableSeriesMatchesTheLatestStoredMinute() throws {
        let history = try MetricsHistory(inMemory: (), retention: 30 * HistoryPerf.day)
        let rows = generatedSeriesRows(names: ["series.a", "series.b"])
        try insertSeriesRows(rows, into: history)

        var latest: [String: Date] = [:]
        for row in rows {
            latest[row.series] = max(latest[row.series] ?? .distantPast, row.time)
        }
        let actual = try history.availableSeries()
        #expect(actual.map(\.series) == latest.keys.sorted())
        for item in actual {
            #expect(item.lastSeen == latest[item.series])
        }
    }

    // MARK: - Process rankings

    @Test func processUsageMatchesTheInMemoryModel() throws {
        let history = try MetricsHistory(inMemory: (), retention: 30 * HistoryPerf.day)
        let names = ["proc.a", "proc.b", "proc.c", "proc.d", "proc.e"]
        let rows = generatedProcessRows(names: names)
        let hidden: [(Date, Int)] = [
            (Self.base.addingTimeInterval(600), 3),
            (Self.base.addingTimeInterval(1_200), 1),
            (Self.base.addingTimeInterval(2_400), 5),
        ]
        try insertProcessRows(rows, hidden: hidden, into: history)
        let since = Self.base.addingTimeInterval(600)
        let until = Self.base.addingTimeInterval(1_800 * 60)

        for top in [10, 0] {
            let expected = expectedProcessUsage(rows, hidden: hidden, since: since, until: until, top: top)
            let actual = try history.processUsage(since: since, until: until, top: top)
            #expect(actual.hiddenCount == expected.hiddenCount)
            #expect(actual.totalMinuteCount == expected.totalMinuteCount)
            #expect(actual.byCPU.map(\.name) == expected.byCPU.map(\.name), "top \(top) CPU order")
            #expect(actual.byMemory.map(\.name) == expected.byMemory.map(\.name), "top \(top) memory order")
            for (actualRank, expectedRank) in zip(actual.byCPU, expected.byCPU) {
                #expect(actualRank.minuteCount == expectedRank.minuteCount)
                #expect(close(actualRank.averageCPU, expectedRank.averageCPU))
            }
            for (actualRank, expectedRank) in zip(actual.byMemory, expected.byMemory) {
                #expect(actualRank.minuteCount == expectedRank.minuteCount)
                #expect(close(actualRank.averageMemoryBytes, expectedRank.averageMemoryBytes))
            }
        }
    }

    private func generatedProcessRows(names: [String]) -> [ProcessRow] {
        var random = HistoryPerf.Random(seed: 0xC0DE)
        var rows: [ProcessRow] = []
        for minute in 0..<1_500 {
            let time = Self.base.addingTimeInterval(TimeInterval(minute) * 60)
            for (index, name) in names.enumerated() where random.unit() < 0.8 {
                let count = random.unit() < 0.2 ? 2 : 1
                let cpu = random.value(in: 0...Double(index + 3))
                let memory = random.value(in: 0...Double(1_000 + index * 100))
                rows.append(ProcessRow(time: time, name: name,
                                       cpuSum: cpu * Double(count), cpuCount: count,
                                       memorySum: memory * Double(count), memoryCount: count))
            }
        }
        return rows
    }

    private func expectedProcessUsage(_ rows: [ProcessRow], hidden: [(Date, Int)],
                                      since: Date, until: Date, top: Int) -> ProcessUsageHistory {
        var minutes: [String: [(cpu: Double, memory: Double)]] = [:]
        for row in rows where row.time >= since && row.time < until {
            let cpu = row.cpuCount > 0 ? row.cpuSum / Double(row.cpuCount) : 0
            let memory = row.memoryCount > 0 ? row.memorySum / Double(row.memoryCount) : 0
            minutes[row.name, default: []].append((cpu, memory))
        }
        let ranks: [ProcessUsageRank] = minutes.map { name, values in
            ProcessUsageRank(name: name,
                             averageCPU: values.map(\.cpu).reduce(0, +) / Double(values.count),
                             averageMemoryBytes: values.map(\.memory).reduce(0, +) / Double(values.count),
                             minuteCount: values.count)
        }
        var cpu = ranks.sorted { left, right in
            if left.averageCPU != right.averageCPU { return left.averageCPU > right.averageCPU }
            return left.name < right.name
        }
        var memory = ranks.sorted { left, right in
            if left.averageMemoryBytes != right.averageMemoryBytes { return left.averageMemoryBytes > right.averageMemoryBytes }
            return left.name < right.name
        }
        if top > 0 {
            cpu = Array(cpu.prefix(top))
            memory = Array(memory.prefix(top))
        }
        let inRange = hidden.filter { $0.0 >= since && $0.0 < until }.map(\.1).max() ?? 0
        return ProcessUsageHistory(byCPU: cpu, byMemory: memory,
                                   totalMinuteCount: Int(floor(until.timeIntervalSince(since) / 60.0)),
                                   hiddenCount: inRange)
    }
}
