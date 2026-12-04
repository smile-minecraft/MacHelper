import Foundation
import Testing
@testable import DiskScan

/// Wall-clock benchmark of the duplicate search alone, on a fixture that only has to exist once.
///
/// It is not part of the normal test run: set `DUPLICATES_BENCH_FIXTURE` to a folder (for example the
/// one `scripts/perf/duplicates-bench.sh` generates) to enable it. `DUPLICATES_BENCH_RUNS` sets the
/// number of measured runs (default 5) and `DUPLICATES_BENCH_MIN_MB` the minimum file size in MB
/// (default 0.05). The scan is not involved: the file list is read once, then only content
/// comparison is timed, so the numbers compare the finder and nothing else.
@Suite struct DuplicateFinderBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUPLICATES_BENCH_FIXTURE"] != nil))
    func duplicateSearchOnFixture() throws {
        let environment = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: environment["DUPLICATES_BENCH_FIXTURE"]!)
        let runs = Int(environment["DUPLICATES_BENCH_RUNS"] ?? "") ?? 5
        let minMegabytes = Double(environment["DUPLICATES_BENCH_MIN_MB"] ?? "") ?? 0.05
        let minBytes = UInt64(minMegabytes * 1_048_576)

        var files: [String] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            Issue.record("cannot enumerate \(root.path)")
            return
        }
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true, let size = values.fileSize, UInt64(size) >= minBytes else { continue }
            files.append(url.path)
        }
        #expect(!files.isEmpty)

        // One warm-up run so the page cache is warm the same way on every measured run.
        _ = try DuplicateFinder.findChecked(paths: files, minSize: minBytes)

        var seconds: [Double] = []
        var groupCount = 0
        var reports: [[String]] = []
        for _ in 0..<runs {
            let start = Date()
            let result = try DuplicateFinder.findChecked(paths: files, minSize: minBytes)
            seconds.append(Date().timeIntervalSince(start))
            groupCount = result.groups.count
            // Every run on unchanged input must produce the same report, in the same order.
            reports.append(result.groups.flatMap { group in
                [group.hash, String(group.size), String(group.reclaimable)] + group.files.map(\.path)
            })
        }
        let sorted = seconds.sorted()
        let median = sorted[sorted.count / 2]
        print(String(format: "duplicate search: %d files, %d groups, median %.3f s (min %.3f, max %.3f) runs %@",
                     files.count, groupCount, median, sorted.first!, sorted.last!,
                     seconds.map { String(format: "%.3f", $0) }.joined(separator: " ")))
        // The timing above is for people to read; what the test holds the finder to is that two runs
        // on the same files agree, which a race in the parallel reads would break.
        for report in reports.dropFirst() { #expect(report == reports[0]) }
    }
}
