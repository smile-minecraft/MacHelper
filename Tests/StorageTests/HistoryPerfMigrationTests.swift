import Foundation
import GRDB
import Testing
@testable import Storage

/// The series index is added by a schema migration, so an existing history database must keep
/// every row while the index is created. The tests build a database with the current schema,
/// remove the index and its migration marker to obtain the pre-migration shape, insert data,
/// and then reopen the file through `MetricsHistory`, which reruns the migration.
@Suite struct HistoryPerfMigrationTests {
    private let indexName = "series_sample_series_time"
    private let minute = HistoryPerf.now.addingTimeInterval(-3_600)
    private let hour = HistoryPerf.now.addingTimeInterval(-7_200)

    private func indexNames(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT name FROM pragma_index_list('series_sample')")
    }

    private func appliedMigrations(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
    }

    @Test func freshDatabaseHasTheSeriesIndex() throws {
        let history = try MetricsHistory(inMemory: ())
        try history.db.read { db in
            let names = try indexNames(db)
            let migrations = try appliedMigrations(db)
            #expect(names.contains(indexName))
            #expect(migrations.contains("v9"))
        }
    }

    @Test func migratingAnExistingDatabaseKeepsEveryRow() throws {
        let directory = try HistoryPerf.prepareScratchDirectory()
            .appending(path: "migration-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "history.sqlite")

        do {
            let history = try MetricsHistory(url: url, retention: 30 * HistoryPerf.day)
            try history.db.write { db in
                try db.execute(sql: """
                    INSERT INTO sample (time, cpu, temperature) VALUES (?, ?, ?)
                    """, arguments: [minute, 42.0, 61.0])
                try db.execute(sql: """
                    INSERT INTO sample_accumulator (time, column, total_sum, total_count)
                    VALUES (?, ?, ?, ?)
                    """, arguments: [minute, "cpu", 84.0, 2])
                try db.execute(sql: "INSERT INTO disk_space (time, free, total) VALUES (?, ?, ?)",
                               arguments: [hour, 100.0, 200.0])
                try db.execute(sql: """
                    INSERT INTO volume_capacity (volume, time, free, total)
                    VALUES (?, ?, ?, ?)
                    """, arguments: ["history-perf-volume", hour, 100.0, 200.0])
                try db.execute(sql: """
                    INSERT INTO process_sample (time, name, cpu_sum, cpu_count, memory_sum, memory_count)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [minute, "HistoryPerf process", 1.0, 1, 1_000.0, 1])
                try db.execute(sql: "INSERT INTO process_sample_minute (time, hidden_count) VALUES (?, ?)",
                               arguments: [minute, 2])
                try db.execute(sql: """
                    INSERT INTO series_sample (time, series, value_sum, value_count)
                    VALUES (?, ?, ?, ?)
                    """, arguments: [minute, "history.perf.a", 42.0, 10])
                try db.execute(sql: """
                    INSERT INTO series_sample (time, series, value_sum, value_count)
                    VALUES (?, ?, ?, ?)
                    """, arguments: [minute.addingTimeInterval(60), "history.perf.b", 7.0, 1])

                // Obtain the pre-v9 shape without a hand-written copy of the old schema:
                // v9 only adds this index, so dropping it and its marker is exactly the
                // database an older build leaves behind.
                try db.execute(sql: "DROP INDEX \(indexName)")
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v9'")
                let namesAfterDrop = try indexNames(db)
                let migrationsAfterDrop = try appliedMigrations(db)
                #expect(!namesAfterDrop.contains(indexName))
                #expect(!migrationsAfterDrop.contains("v9"))
            }
        }

        let reopened = try MetricsHistory(url: url, retention: 30 * HistoryPerf.day)
        try reopened.db.read { db in
            let migrations = try appliedMigrations(db)
            let names = try indexNames(db)
            let sampleCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sample")
            let accumulatorCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sample_accumulator")
            let processCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM process_sample")
            let processMinuteCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM process_sample_minute")
            let seriesCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM series_sample")
            let diskSpaceCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM disk_space")
            let capacityCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM volume_capacity")
            #expect(migrations.contains("v9"))
            #expect(names.contains(indexName))
            #expect(sampleCount == 1)
            #expect(accumulatorCount == 1)
            #expect(processCount == 1)
            #expect(processMinuteCount == 1)
            #expect(seriesCount == 2)
            #expect(diskSpaceCount == 1)
            #expect(capacityCount == 1)
        }
        let count = try reopened.count()
        let samples = try reopened.samples(since: minute, bucket: 60)
        let series = try reopened.seriesSamples("history.perf.a", since: minute,
                                                until: minute.addingTimeInterval(60))
        let available = try reopened.availableSeries()
        let processUsage = try reopened.processUsage(since: minute,
                                                     until: minute.addingTimeInterval(60))
        let capacity = VolumeCapacityHistory(history: reopened)
        let capacityPoints = try capacity.points(volume: "history-perf-volume",
                                                 since: hour, until: hour.addingTimeInterval(3_600))
        #expect(count == 1)
        #expect(samples.first?.cpu == 42)
        #expect(series.first?.value == 4.2)
        #expect(available.map(\.series) == ["history.perf.a", "history.perf.b"])
        #expect(processUsage.byCPU.first?.name == "HistoryPerf process")
        #expect(capacityPoints.count == 1)

        // A second open finds the migration already applied and still reads the data.
        try MetricsHistory.migrator.migrate(reopened.db)
        let secondRead = try reopened.seriesSamples("history.perf.b", since: minute,
                                                    until: minute.addingTimeInterval(120))
        #expect(secondRead.first?.value == 7)
    }
}
