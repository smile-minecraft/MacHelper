import Foundation
import Testing
@testable import Storage

/// Repeatable benchmark over a deterministic 30-day history database. Disabled during the
/// normal test run; the perf script sets `MACHELPER_HISTORY_PERF=1` and runs only this test.
/// Each operation reports the median of several identical runs, and the whole result is
/// printed as one machine-readable JSON line so two checkouts can be compared.
@Suite(.serialized)
struct HistoryPerfBenchmarkTests {
    private struct Measurement {
        let medianMilliseconds: Double
        let samplesMilliseconds: [Double]
        let rows: Int

        var json: [String: Any] {
            ["medianMs": medianMilliseconds, "samplesMs": samplesMilliseconds, "rows": rows]
        }
    }

    private let iterations = 7

    private func measure(_ body: () throws -> Int) throws -> Measurement {
        _ = try body() // warm up caches and mmap pages; not reported.
        var samples: [Double] = []
        var rows = 0
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = CFAbsoluteTimeGetCurrent()
            rows = try body()
            samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
        }
        samples.sort()
        return Measurement(medianMilliseconds: samples[samples.count / 2],
                           samplesMilliseconds: samples,
                           rows: rows)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACHELPER_HISTORY_PERF"] == "1"))
    func thirtyDayHistory() throws {
        let directory = try HistoryPerf.prepareScratchDirectory()
        let databaseURL = directory.appending(path: "history-\(ProcessInfo.processInfo.processIdentifier).sqlite")
        let side = ProcessInfo.processInfo.environment["MACHELPER_HISTORY_PERF_SIDE"] ?? "current"
        let keepDatabase = ProcessInfo.processInfo.environment["MACHELPER_HISTORY_PERF_KEEP"] == "1"
        let sidecarSuffixes = ["-wal", "-shm"]
        let sidecarPaths = sidecarSuffixes.map { databaseURL.path + $0 }
        defer {
            if !keepDatabase {
                for path in [databaseURL.path] + sidecarPaths {
                    try? FileManager.default.removeItem(atPath: path)
                }
            }
        }
        for path in [databaseURL.path] + sidecarPaths {
            try? FileManager.default.removeItem(atPath: path)
        }

        let seedStart = CFAbsoluteTimeGetCurrent()
        let history = try HistoryPerf.seedDatabase(at: databaseURL)
        let seedMilliseconds = (CFAbsoluteTimeGetCurrent() - seedStart) * 1_000
        let store = try HistoryStore(url: databaseURL)
        let capacity = VolumeCapacityHistory(history: history)
        let now = HistoryPerf.now
        let hourAgo = now.addingTimeInterval(-3_600)
        let dayAgo = now.addingTimeInterval(-HistoryPerf.day)
        let weekAgo = now.addingTimeInterval(-7 * HistoryPerf.day)
        let monthAgo = now.addingTimeInterval(-30 * HistoryPerf.day)
        let sensors = Array(HistoryPerf.seriesNames.prefix(3))
        let eightSensors = Array(HistoryPerf.seriesNames.prefix(8))

        var operations: [String: Measurement] = [:]

        // Range queries and downsampling on the minute overview.
        operations["samples-1h-bucket60"] = try measure {
            try history.samples(since: hourAgo, bucket: 60).count
        }
        operations["samples-24h-bucket300"] = try measure {
            try history.samples(since: dayAgo, bucket: 300).count
        }
        operations["samples-7d-bucket1800"] = try measure {
            try history.samples(since: weekAgo, bucket: 1_800).count
        }
        operations["samples-30d-bucket3600"] = try measure {
            try history.samples(since: monthAgo, bucket: 3_600).count
        }

        // Sensor and core series: range reads and gap-aware bucketing.
        operations["seriesSamples-one-30d"] = try measure {
            try history.seriesSamples(HistoryPerf.seriesNames[0], since: monthAgo, until: now).count
        }
        operations["seriesBuckets-1h-bucket60-3"] = try measure {
            try history.seriesBuckets(sensors, since: hourAgo, until: now, bucket: 60)
                .values.reduce(0) { $0 + $1.count }
        }
        operations["seriesBuckets-24h-bucket300-3"] = try measure {
            try history.seriesBuckets(sensors, since: dayAgo, until: now, bucket: 300)
                .values.reduce(0) { $0 + $1.count }
        }
        operations["seriesBuckets-7d-bucket1800-8"] = try measure {
            try history.seriesBuckets(eightSensors, since: weekAgo, until: now, bucket: 1_800)
                .values.reduce(0) { $0 + $1.count }
        }
        operations["availableSeries-30d"] = try measure {
            try history.availableSeries().count
        }

        // Process rankings for a day and for the whole month.
        operations["processUsage-24h-top10"] = try measure {
            let usage = try history.processUsage(since: dayAgo, until: now, top: 10)
            return usage.byCPU.count + usage.byMemory.count
        }
        operations["processUsage-30d-top10"] = try measure {
            let usage = try history.processUsage(since: monthAgo, until: now, top: 10)
            return usage.byCPU.count + usage.byMemory.count
        }

        // Per-volume capacity points for the chart's seven-day window.
        operations["volumeCapacity-7d-2volumes"] = try measure {
            var count = 0
            for volume in HistoryPerf.volumeNames {
                count += try capacity.points(volume: volume, since: weekAgo, until: now).count
            }
            return count
        }

        // Writes: 200 finished minutes per run, each with its own transaction and prune.
        var metricMinute = 0
        var metricTotals: [String: ColumnTotals] = [:]
        for (index, column) in MetricSample.metricColumns.enumerated() {
            metricTotals[column] = ColumnTotals(sum: Double(index + 1) * 1.5, count: 1)
        }
        operations["recordMinute-200"] = try measure {
            for _ in 0..<200 {
                let time = now.addingTimeInterval(TimeInterval(metricMinute) * 60)
                metricMinute += 1
                try history.recordMinute(FinishedMinute(time: time, totals: metricTotals), now: time)
            }
            return 200
        }

        var seriesMinute = 0
        let seriesTotals = Dictionary(uniqueKeysWithValues: HistoryPerf.seriesNames.map {
            ($0, ColumnTotals(sum: 42, count: 1))
        })
        operations["recordSeriesMinute-200x12"] = try measure {
            for _ in 0..<200 {
                let time = now.addingTimeInterval(TimeInterval(seriesMinute) * 60)
                seriesMinute += 1
                try history.recordSeriesMinute(FinishedSeriesMinute(time: time, totals: seriesTotals), now: time)
            }
            return 200
        }

        var processMinute = 0
        let processTotals = Dictionary(uniqueKeysWithValues: HistoryPerf.processNames.map { name in
            (name, ProcessUsageTotals(cpu: ColumnTotals(sum: 1.5, count: 1),
                                      memoryBytes: ColumnTotals(sum: 650, count: 1)))
        })
        operations["recordProcessMinute-200x8"] = try measure {
            for _ in 0..<200 {
                let time = now.addingTimeInterval(TimeInterval(processMinute) * 60)
                processMinute += 1
                try history.recordProcessMinute(FinishedProcessMinute(time: time, processes: processTotals),
                                                now: time)
            }
            return 200
        }

        // Cleanup: the user-facing clear operation, including its checkpoint step.
        var clearOffset = 0
        operations["clear-minuteSamples"] = try measure {
            let time = now.addingTimeInterval(TimeInterval(clearOffset) * 60)
            clearOffset += 1
            try store.clear(.minuteSamples, now: time)
            return 0
        }
        operations["clear-seriesSamples"] = try measure {
            try store.clear(.seriesSamples, now: now)
            return 0
        }
        operations["clear-processSamples"] = try measure {
            try store.clear(.processSamples, now: now)
            return 0
        }

        var payload: [String: Any] = [
            "side": side,
            "iterations": iterations,
            "seedMs": seedMilliseconds,
            "minuteCount": HistoryPerf.minuteCount,
            "seriesCount": HistoryPerf.seriesCount,
            "processCount": HistoryPerf.processCount,
            "operationCount": operations.count,
            "operations": operations.mapValues(\.json),
        ]
        payload["timestamp"] = ISO8601DateFormatter().string(from: Date())
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let line = String(decoding: data, as: UTF8.self)
        print("HISTORY_PERF_RESULT \(line)")

        for (name, measurement) in operations.sorted(by: { $0.key < $1.key }) {
            print("HISTORY_PERF op=\(name) median_ms=\(measurement.medianMilliseconds) rows=\(measurement.rows)")
        }
        #expect(operations.count == 18)
    }
}
