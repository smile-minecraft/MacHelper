import Charts
import Storage
import SwiftUI

/// Time range of the trend charts on the network, power and fan pages. Five minutes comes from
/// the live series in memory; the longer ranges come from the shared minute history.
enum PanelRange: String, CaseIterable, Identifiable {
    case live, hour, day
    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .live: 300
        case .hour: 3600
        case .day: 86_400
        }
    }

    /// Bucket for the history query and the downsampling of live points.
    var bucket: TimeInterval {
        switch self {
        case .live: 2
        case .hour: 60
        case .day: 600
        }
    }

    /// Two points further apart than this are drawn as separate runs, never joined across a gap.
    var gap: TimeInterval { self == .live ? 15 : bucket * 2.5 }

    var title: LocalizedStringKey {
        switch self {
        case .live: "5 min"
        case .hour: "1 hour"
        case .day: "24 hours"
        }
    }

    static var chips: [(PanelRange, LocalizedStringKey)] { allCases.map { ($0, $0.title) } }
}

/// One line of a trend chart. Secondary series are scaled onto the trailing axis.
struct TrendSeries: Identifiable, Equatable {
    let id: String
    let name: String
    let color: Color
    let points: [ChartPoint]
    var secondary = false
    var filled = true
}

/// The trailing axis of a two-axis chart: its fixed domain and label format.
struct SecondaryAxis {
    let domain: ClosedRange<Double>
    let format: (Double) -> String
}

/// One stacked point for a single series: its own value plus the cumulative vertical band
/// (`yStart...yEnd`) it occupies on the chart.
struct StackedChartPoint: Equatable, Sendable {
    let date: Date
    let yStart: Double
    let yEnd: Double
    let value: Double
}

/// One series in a stacked area chart, split into continuous runs so gaps stay empty.
struct StackedTrendBand: Identifiable, Equatable {
    let id: String
    let name: String
    let color: Color
    let runs: [[StackedChartPoint]]
    /// Flat chronological points for nearest-timestamp lookup during hover.
    let points: [StackedChartPoint]
}

/// Builds cumulative stacked bands from aligned (or partially overlapping) series while
/// preserving gaps longer than `gap`.
enum StackedTrendLayout {
    static func build(series: [TrendSeries], gap: TimeInterval) -> (bands: [StackedTrendBand], maxY: Double) {
        guard !series.isEmpty else { return ([], 0) }
        var dateSet: Set<TimeInterval> = []
        let maps: [[TimeInterval: Double]] = series.map { s in
            var map: [TimeInterval: Double] = [:]
            map.reserveCapacity(s.points.count)
            for p in s.points {
                let t = p.date.timeIntervalSince1970
                dateSet.insert(t)
                map[t] = max(p.value, 0)
            }
            return map
        }
        let sortedTimes = dateSet.sorted()
        guard !sortedTimes.isEmpty else {
            return (series.map { StackedTrendBand(id: $0.id, name: $0.name, color: $0.color, runs: [], points: []) }, 0)
        }

        // Split the shared timeline on gaps so missing intervals are never bridged.
        var timeRuns: [[TimeInterval]] = []
        for t in sortedTimes {
            if let last = timeRuns.last?.last, t - last <= gap {
                timeRuns[timeRuns.count - 1].append(t)
            } else {
                timeRuns.append([t])
            }
        }

        var bandRuns = Array(repeating: [[StackedChartPoint]](), count: series.count)
        var flatPoints = Array(repeating: [StackedChartPoint](), count: series.count)
        var maxY = 0.0

        for run in timeRuns {
            var currentRuns = Array(repeating: [StackedChartPoint](), count: series.count)
            for t in run {
                let date = Date(timeIntervalSince1970: t)
                var base = 0.0
                for idx in series.indices {
                    let v = maps[idx][t] ?? 0
                    let end = base + v
                    let pt = StackedChartPoint(date: date, yStart: base, yEnd: end, value: v)
                    currentRuns[idx].append(pt)
                    flatPoints[idx].append(pt)
                    base = end
                }
                if base > maxY { maxY = base }
            }
            for idx in series.indices {
                bandRuns[idx].append(currentRuns[idx])
            }
        }

        let bands = series.indices.map { idx in
            StackedTrendBand(id: series[idx].id, name: series[idx].name, color: series[idx].color,
                             runs: bandRuns[idx], points: flatPoints[idx])
        }
        return (bands, maxY)
    }
}

/// Area/line chart with axis labels and a hover readout (time plus every series' value at the
/// pointer), shared by the panel pages so they read the same way.
struct PanelTrendChart: View {
    let series: [TrendSeries]
    let range: PanelRange
    let format: (Double) -> String
    var secondary: SecondaryAxis?
    /// Fixed primary domain (fan rpm). nil scales to the data, never below `minimumMax`.
    var primaryDomain: ClosedRange<Double>?
    var minimumMax: Double = 1
    var height: CGFloat = 150
    /// When true, primary series are stacked cumulatively from bottom to top as a stacked area chart.
    var stacked = false
    /// Optional total row label shown at the top of the hover tooltip when `stacked` is true.
    var stackedTotalTitle: String? = nil

    @State private var hover: Date?

    private var stackedLayout: (bands: [StackedTrendBand], maxY: Double) {
        guard stacked else { return ([], 0) }
        return StackedTrendLayout.build(series: series.filter { !$0.secondary }, gap: range.gap)
    }

    private func domain(stackedMax: Double) -> ClosedRange<Double> {
        if let primaryDomain { return primaryDomain }
        let peak = stacked ? stackedMax : Self.peak(series)
        return 0...max(peak * 1.18, minimumMax)
    }

    /// Always ends at the current bucket, rounded up so a large bucket cannot clip the newest
    /// sample, even when the newest sample is older. A stopped sampler leaves the recent part of
    /// the window visibly empty instead of looking live.
    static func xDomain(for series: [TrendSeries], range: PanelRange, now: Date) -> ClosedRange<Date> {
        // The series is deliberately ignored: samples never move the right edge away from now.
        _ = series
        let bucket = range.bucket > 0 ? range.bucket : 1
        let end = Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / bucket) * bucket)
        return end.addingTimeInterval(-range.seconds)...end
    }

    private var xDomain: ClosedRange<Date> { Self.xDomain(for: series, range: range, now: Date()) }

    private static func peak(_ series: [TrendSeries]) -> Double {
        var peak = 0.0
        for s in series where !s.secondary {
            for p in s.points where p.value > peak { peak = p.value }
        }
        return peak
    }

    /// Maps a secondary value onto the primary scale.
    private func scaled(_ v: Double, in d: ClosedRange<Double>) -> Double {
        guard let s = secondary else { return v }
        let f = (v - s.domain.lowerBound) / max(s.domain.upperBound - s.domain.lowerBound, .ulpOfOne)
        return d.lowerBound + min(max(f, 0), 1) * (d.upperBound - d.lowerBound)
    }

    private func unscaled(_ v: Double, in d: ClosedRange<Double>) -> Double {
        guard let s = secondary else { return v }
        let f = (v - d.lowerBound) / max(d.upperBound - d.lowerBound, .ulpOfOne)
        return s.domain.lowerBound + f * (s.domain.upperBound - s.domain.lowerBound)
    }

    private func ticks(in d: ClosedRange<Double>) -> [Double] {
        (0...4).map { d.lowerBound + Double($0) / 4 * (d.upperBound - d.lowerBound) }
    }

    var body: some View {
        let layout = stackedLayout
        let d = domain(stackedMax: layout.maxY)
        let yTicks = ticks(in: d)
        // Gap splitting is needed only for the non-stacked marks and hover snapping; the stacked
        // layout already owns its runs, so a stacked chart must not build a second copy.
        let plotted: [(series: TrendSeries, runs: [[ChartPoint]])] = stacked
            ? []
            : series.map { (series: $0, runs: segments($0.points)) }
        Chart {
            if stacked {
                ForEach(layout.bands) { band in
                    ForEach(Array(band.runs.enumerated()), id: \.offset) { index, run in
                        let key = "\(band.id)·\(index)"
                        ForEach(run, id: \.date) { p in
                            AreaMark(x: .value("Time", p.date),
                                     yStart: .value("Base", p.yStart),
                                     yEnd: .value("Value", p.yEnd),
                                     series: .value("Run", key))
                                .foregroundStyle(LinearGradient(colors: [band.color.opacity(0.62), band.color.opacity(0.28)],
                                                                startPoint: .top, endPoint: .bottom))
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Time", p.date),
                                     y: .value("Value", p.yEnd),
                                     series: .value("Run", key))
                                .foregroundStyle(band.color.opacity(0.95))
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 1.25))
                        }
                    }
                }
            } else {
                ForEach(plotted, id: \.series.id) { item in
                    ForEach(Array(item.runs.enumerated()), id: \.offset) { index, run in
                        let key = "\(item.series.id)·\(index)"
                        ForEach(run, id: \.date) { p in
                            let y = item.series.secondary ? scaled(p.value, in: d) : p.value
                            if item.series.filled {
                                AreaMark(x: .value("Time", p.date), yStart: .value("Base", d.lowerBound), yEnd: .value("Value", y),
                                         series: .value("Run", key))
                                    .foregroundStyle(LinearGradient(colors: [item.series.color.opacity(0.42), item.series.color.opacity(0.03)],
                                                                    startPoint: .top, endPoint: .bottom))
                                    .interpolationMethod(.monotone)
                            }
                            LineMark(x: .value("Time", p.date), y: .value("Value", y), series: .value("Run", key))
                                .foregroundStyle(item.series.color)
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 1.6))
                        }
                    }
                }
            }
            if let hover {
                RuleMark(x: .value("Time", hover))
                    .foregroundStyle(Palette.textMuted.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, spacing: 0,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(at: hover, stackedBands: layout.bands)
                    }
                if stacked {
                    ForEach(layout.bands) { band in
                        if let p = nearestStacked(band.points, to: hover) {
                            PointMark(x: .value("Time", p.date), y: .value("Value", p.yEnd))
                                .foregroundStyle(band.color)
                                .symbolSize(32)
                        }
                    }
                } else {
                    ForEach(series) { s in
                        if let p = nearest(s.points, to: hover) {
                            PointMark(x: .value("Time", p.date), y: .value("Value", s.secondary ? scaled(p.value, in: d) : p.value))
                                .foregroundStyle(s.color)
                                .symbolSize(36)
                        }
                    }
                }
            }
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: d)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(Palette.chartGridLine)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(format(v)).font(.mh(size: 9.5).monospacedDigit()).foregroundStyle(Palette.chartAxisText)
                    }
                }
            }
            if let secondary {
                AxisMarks(position: .trailing, values: yTicks) { value in
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(secondary.format(unscaled(v, in: d))).font(.mh(size: 9.5).monospacedDigit()).foregroundStyle(Palette.chartAxisText)
                        }
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(Palette.chartGridLine)
                AxisValueLabel(format: .dateTime.hour().minute())
                    .font(.mh(size: 9.5))
                    .foregroundStyle(Palette.chartAxisText)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let frame = proxy.plotFrame else {
                                if hover != nil { hover = nil }
                                return
                            }
                            let x = location.x - geo[frame].origin.x
                            guard x >= 0, x <= geo[frame].width, let rawDate: Date = proxy.value(atX: x) else {
                                if hover != nil { hover = nil }
                                return
                            }
                            // Snap to the nearest sample timestamp so Swift Charts only re-renders
                            // when the pointer crosses to another sample, not on every mouse pixel.
                            let snapped = snappedHoverDate(for: rawDate, stackedBands: layout.bands) ?? rawDate
                            if hover != snapped { hover = snapped }
                        case .ended:
                            if hover != nil { hover = nil }
                        }
                    }
            }
        }
        .frame(height: height)
        .transaction { $0.animation = nil }
    }

    private func snappedHoverDate(for rawDate: Date, stackedBands: [StackedTrendBand]) -> Date? {
        if stacked {
            return stackedBands.first.flatMap { nearestStacked($0.points, to: rawDate)?.date }
        }
        var bestDate: Date?
        var bestDistance = TimeInterval.greatestFiniteMagnitude
        for s in series {
            if let p = nearest(s.points, to: rawDate) {
                let dist = abs(p.date.timeIntervalSince(rawDate))
                if dist < bestDistance {
                    bestDistance = dist
                    bestDate = p.date
                }
            }
        }
        return bestDate
    }

    private func tooltip(at date: Date, stackedBands: [StackedTrendBand]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(date, format: range == .live ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
                .font(.mh(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.text)
            if stacked {
                if let totalTitle = stackedTotalTitle,
                   let top = stackedBands.last.flatMap({ nearestStacked($0.points, to: date) }) {
                    HStack(spacing: 5) {
                        Text(totalTitle).font(.mh(size: 10.5, weight: .semibold)).foregroundStyle(Palette.text)
                        Spacer(minLength: 8)
                        Text(format(top.yEnd))
                            .font(.display(10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(Palette.text)
                    }
                    Rectangle().fill(Palette.hairline).frame(height: 1).padding(.vertical, 1)
                }
                ForEach(stackedBands.reversed()) { band in
                    HStack(spacing: 5) {
                        Circle().fill(band.color).frame(width: 6, height: 6)
                        Text(band.name).font(.mh(size: 10.5)).foregroundStyle(Palette.textMuted)
                        Spacer(minLength: 8)
                        Text(nearestStacked(band.points, to: date).map { format($0.value) } ?? "–")
                            .font(.display(10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.text)
                    }
                }
            } else {
                ForEach(series) { s in
                    HStack(spacing: 5) {
                        Circle().fill(s.color).frame(width: 6, height: 6)
                        Text(s.name).font(.mh(size: 10.5)).foregroundStyle(Palette.textMuted)
                        Spacer(minLength: 8)
                        Text(nearest(s.points, to: date).map { s.secondary ? secondary?.format($0.value) ?? format($0.value) : format($0.value) } ?? "–")
                            .font(.display(10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.text)
                    }
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(minWidth: 120)
        .background(Palette.raised, in: SurfaceShape(cornerRadius: 7, style: .continuous))
        .overlay(SurfaceShape(cornerRadius: 7, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1))
        .shadow(color: Palette.glassShadow, radius: 4, y: 2)
    }

    private func nearestStacked(_ points: [StackedChartPoint], to date: Date) -> StackedChartPoint? {
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].date < date { lo = mid + 1 } else { hi = mid }
        }
        let candidates = [points[lo], points[max(lo - 1, 0)]]
        guard let best = candidates.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
              abs(best.date.timeIntervalSince(date)) <= range.gap else { return nil }
        return best
    }

    /// The point closest to `date`, if it lies within one gap of it (no readout across a gap).
    private func nearest(_ points: [ChartPoint], to date: Date) -> ChartPoint? {
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].date < date { lo = mid + 1 } else { hi = mid }
        }
        let candidates = [points[lo], points[max(lo - 1, 0)]]
        guard let best = candidates.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
              abs(best.date.timeIntervalSince(date)) <= range.gap else { return nil }
        return best
    }

    private func segments(_ points: [ChartPoint]) -> [[ChartPoint]] {
        var runs: [[ChartPoint]] = []
        for p in points {
            if let last = runs.last?.last, p.date.timeIntervalSince(last.date) <= range.gap {
                runs[runs.count - 1].append(p)
            } else {
                runs.append([p])
            }
        }
        return runs
    }
}

/// Title row of a panel card: title, optional subtitle, then trailing content (legend, chips).
struct PanelCardHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title).font(.mh(size: 13.5, weight: .bold)).foregroundStyle(Palette.text).fixedSize()
            if let subtitle {
                Text(subtitle).font(.mh(size: 10.5)).foregroundStyle(Palette.textFaint).lineLimit(1)
            }
            Spacer(minLength: 4)
            trailing
        }
        .accessibilityAddTraits(.isHeader)
    }
}

extension PanelCardHeader where Trailing == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Colored dot plus name, for chart legends.
struct LegendDot: View {
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            SurfaceShape(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(title).font(.mh(size: 10.5)).foregroundStyle(Palette.textMuted).lineLimit(1)
        }
    }
}

/// Live points of the last five minutes, averaged into buckets so the chart stays light.
@MainActor
enum PanelSeries {
    static func live(_ store: MonitorStore, _ key: SeriesKey, bucket: TimeInterval = PanelRange.live.bucket) -> [ChartPoint] {
        let history = store.history
        let cutoff = Date().addingTimeInterval(-PanelRange.live.seconds)
        let total = history.count(key)
        guard total > 0 else { return [] }
        var start = 0
        while start < total, let p = history.point(at: key, offset: start), p.date <= cutoff {
            start += 1
        }
        guard start < total else { return [] }
        guard bucket > 0 else {
            return (start..<total).compactMap { history.point(at: key, offset: $0) }
        }
        // One pass over the ring: older versions filtered into a second array and then averaged
        // that copy. The ring is already chronological, so both steps can share the loop.
        var out: [ChartPoint] = []
        var bucketIndex: TimeInterval = 0
        var started = false
        var sum = 0.0
        var count = 0
        for offset in start..<total {
            guard let p = history.point(at: key, offset: offset), p.date >= cutoff else { continue }
            let idx = floor(p.date.timeIntervalSince1970 / bucket)
            if !started {
                bucketIndex = idx
                started = true
            } else if idx != bucketIndex, count > 0 {
                out.append(ChartPoint(date: Date(timeIntervalSince1970: bucketIndex * bucket), value: sum / Double(count)))
                bucketIndex = idx
                sum = 0
                count = 0
            }
            sum += p.value
            count += 1
        }
        if count > 0 {
            out.append(ChartPoint(date: Date(timeIntervalSince1970: bucketIndex * bucket), value: sum / Double(count)))
        }
        return out
    }

    static func average(_ points: [ChartPoint], bucket: TimeInterval) -> [ChartPoint] {
        guard bucket > 0, !points.isEmpty else { return points }
        var out: [ChartPoint] = []
        var bucketIndex = floor(points[0].date.timeIntervalSince1970 / bucket)
        var sum = 0.0, count = 0
        for p in points {
            let idx = floor(p.date.timeIntervalSince1970 / bucket)
            if idx != bucketIndex, count > 0 {
                out.append(ChartPoint(date: Date(timeIntervalSince1970: bucketIndex * bucket), value: sum / Double(count)))
                bucketIndex = idx; sum = 0; count = 0
            }
            sum += p.value
            count += 1
        }
        if count > 0 {
            out.append(ChartPoint(date: Date(timeIntervalSince1970: bucketIndex * bucket), value: sum / Double(count)))
        }
        return out
    }

    /// One stored column as chart points; minutes without a value are left out (shown as gaps).
    static func history(_ samples: [MetricSample], _ column: KeyPath<MetricSample, Double?>) -> [ChartPoint] {
        samples.compactMap { s in s[keyPath: column].map { ChartPoint(date: s.time, value: $0) } }
    }
}

/// Reads the shared minute history for the 1 hour and 24 hour ranges, off the main actor, and
/// refreshes once a minute while the range stays selected.
@MainActor
@Observable
final class PanelHistory {
    private(set) var samples: [MetricSample] = []
    private(set) var loadedRange: PanelRange?

    func run(_ range: PanelRange, history: MetricsHistory?) async {
        guard range != .live else { samples = []; loadedRange = .live; return }
        if loadedRange != range { samples = [] }
        while !Task.isCancelled {
            let since = Date().addingTimeInterval(-range.seconds)
            let bucket = range.bucket
            let rows = await Task.detached(priority: .utility) {
                (try? history?.samples(since: since, bucket: bucket)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            samples = rows
            loadedRange = range
            try? await Task.sleep(for: .seconds(60))
        }
    }
}
