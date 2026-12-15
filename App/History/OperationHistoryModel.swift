import CleanEngine
import Foundation
import Observation

@MainActor
@Observable
final class OperationHistoryModel {
    enum Period: String, CaseIterable, Identifiable {
        case today, week, month, all

        var id: String { rawValue }

        func start(from now: Date = .now, calendar: Calendar = .current) -> Date? {
            switch self {
            case .today: calendar.startOfDay(for: now)
            case .week: calendar.date(byAdding: .day, value: -7, to: now)
            case .month: calendar.date(byAdding: .day, value: -30, to: now)
            case .all: nil
            }
        }
    }

    private let log: OperationLog
    private(set) var entries: [OperationLog.Entry] = [] {
        didSet { recomputeCache() }
    }
    private(set) var skippedLines = 0
    var period: Period = .all { didSet { if period != oldValue { recomputeCache() } } }
    var kind: OperationKind? { didSet { if kind != oldValue { recomputeCache() } } }

    enum Display: String, CaseIterable, Identifiable { case records, bySource, byMonth; var id: String { rawValue } }
    var display: Display = .records
    /// Rule, task and detector titles by the id written in the log's `source` field.
    private(set) var sourceTitles: [String: String] = [:]

    var sourceStats: [OperationSourceStats] { cachedSourceStats }
    var monthTotals: [OperationMonthTotal] { cachedMonthTotals }

    func title(for source: String) -> String {
        if let t = sourceTitles[source] { return t }
        if source.hasPrefix("purge."), let t = sourceTitles[String(source.dropFirst(6))] { return t }
        return source
    }

    init(log: OperationLog = .shared) {
        self.log = log
    }

    private(set) var filtered: [OperationLog.Entry] = []
    private(set) var summary = OperationHistorySummary(entries: [])

    /// Rebuilds the cached filter/statistics once per (entries, period, kind) change,
    /// instead of recomputing them on every render.
    private func recomputeCache() {
        filtered = OperationHistoryFilter(kind: kind, from: period.start()).apply(to: entries)
        summary = OperationHistorySummary(entries: filtered)
        cachedSourceStats = OperationSourceStats.compute(filtered)
        cachedMonthTotals = OperationMonthTotal.compute(filtered)
    }

    private var cachedSourceStats: [OperationSourceStats] = []
    private var cachedMonthTotals: [OperationMonthTotal] = []

    /// Generation of the latest `load()` request: a slower earlier read must not
    /// overwrite a newer one when both finish out of order.
    @ObservationIgnored private var loadGeneration = 0
    /// Single-flight guard while a background read is running.
    private(set) var isLoading = false

    func load() {
        loadGeneration &+= 1
        let generation = loadGeneration
        let log = self.log
        let keepTitles = !sourceTitles.isEmpty
        isLoading = true
        Task { [log, keepTitles, generation] in
            let (titles, loaded, skipped) = await Task.detached(priority: .userInitiated) {
                var titles: [String: String] = [:]
                if !keepTitles {
                    for r in (try? RuleSet.load()) ?? [] { titles[r.id] = r.title }
                    for t in MaintenanceCatalog.all { titles[t.id] = t.title }
                    for t in SystemCleanupCatalog.all { titles[t.id] = t.title }
                    for d in (try? ArtifactDetector.loadBuiltIn()) ?? [] { titles[d.id] = d.title }
                }
                let result = log.readAll()
                return (titles, result.entries, result.skippedLines)
            }.value
            // Back on the main actor (the outer Task inherits @MainActor isolation):
            // only the latest load may write, so a slower earlier read cannot
            // overwrite a newer one.
            guard generation == self.loadGeneration else { return }
            if !titles.isEmpty { self.sourceTitles = titles }
            self.entries = loaded
            self.skippedLines = skipped
            self.isLoading = false
        }
    }
}
