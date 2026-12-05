import Charts
import Diagnostics
import Storage
import SwiftUI

struct HealthView: View {
    let app: AppModel
    @Bindable var model: HealthModel
    /// Half a screen: the summary reads as two columns and the two process lists stack.
    @Environment(\.isCompactPage) private var compact

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let error = model.error {
                    Text(error).font(.mhCallout).foregroundStyle(Theme.amber).textSelection(.enabled)
                }
                if let score = model.score(store: app.store) {
                    HealthScoreCard(score: score)
                }
                // The group is always on screen, so it is the one that owns the transaction that
                // plays the replace of one page state with the next.
                Group {
                    if let report = model.report {
                        reportSections(report)
                    } else if model.loading {
                        VStack(spacing: 12) {
                            ScanningArt(art: "px.empty.scan")
                            Text("Checking…").font(.mhCallout).foregroundStyle(Palette.textMuted)
                            ProgressView().controlSize(.small)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                }
                .transition(Motion.pageIn)
            }
            .padding(.horizontal, 28).padding(.vertical, 22)
            .frame(maxWidth: 1100).frame(maxWidth: .infinity)
            // The report replaces the "Checking…" art as one state giving way to the next, so the
            // old state leaves at once and the new one fades in: a cross-fade of two heavy trees
            // (charts, cards, lists) re-renders both every frame.
            //
            // The "Updating…" hint is not animated here: a page-wide implicit animation made every
            // animatable property of the report — the disk chart included — animate whenever a
            // check started or ended, which read as the chart flickering. The hint animates itself.
            // `animatesStateChanges`, so Reduce Motion still cross-fades the two states.
            .animatesStateChanges(model.report == nil)
        }
        .task(id: model.window) { await reload() }
        .task { await model.loadSecurity() }
        .onDisappear { model.cancelBackgroundRefresh() }
        // Running the check again sits in the window toolbar and the Actions menu (⌘R).
        .focusedSceneValue(\.pageCommands, PageCommands(refresh: PageCommand(id: "runAgain", title: "Run again",
                                                                           systemImage: "arrow.clockwise",
                                                                           isEnabled: !model.loading && !model.updating) {
            Task { await reload(force: true) }
        }))
    }

    private func reload(force: Bool = false) async { await model.load(history: app.store.persistentHistory, forceRefresh: force) }

    /// The report's cards, in the order the page reads them. One container, so the whole report
    /// arrives and leaves as one state instead of five sections each needing its own transition.
    @ViewBuilder private func reportSections(_ report: HealthReport) -> some View {
        findings(report)
        summary(report)
        DiskTrendCard(points: model.diskPoints, free: report.system.diskFreeBytes)
        SecuritySection(model: model)
        processes(report)
    }

    /// The page title and the period picker. At half a screen the picker takes its own row:
    /// side by side it left the title and the subtitle about 160 pt.
    @ViewBuilder private var header: some View {
        if compact {
            VStack(alignment: .leading, spacing: 12) {
                PageHeader(section: .health, subtitle: String(localized: "A one-off check of the last hours of history, free space and background items."))
                HStack(spacing: 10) {
                    periodPicker
                    updatingHint
                    Spacer(minLength: 0)
                }
            }
        } else {
            PageHeader(section: .health, subtitle: String(localized: "A one-off check of the last hours of history, free space and background items.")) {
                periodPicker
                updatingHint
            }
        }
    }

    private var periodPicker: some View {
        Picker("Period", selection: $model.window) {
            Text("1 hour").tag(HealthModel.Window.hour)
            Text("24 hours").tag(HealthModel.Window.day)
            Text("7 days").tag(HealthModel.Window.week)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    @ViewBuilder private var updatingHint: some View {
        // The group is always on screen, so it is the one that owns the transaction that plays the
        // hint's insert and removal. The hint is one small caption: a plain cross-fade, with no
        // movement, in both modes.
        Group {
            if model.updating {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Updating…").font(.mhCaption).foregroundStyle(Palette.textMuted)
                }
            }
        }
        .transition(Motion.stateSwap)
        .animatesStateChanges(model.updating)
    }

    // MARK: Findings

    private func findings(_ report: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: ThemeStore.shared.isSoft ? 14 : 8) {
            if report.findings.isEmpty {
                Label("No problems found in this period.", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Theme.mint).font(.mhHeadline)
                    .card()
            }
            ForEach(report.findings) { f in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: symbol(f.severity)).foregroundStyle(color(f.severity)).font(.mhTitle3)
                        .accessibilityLabel(severityLabel(f.severity))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.title).font(.mhHeadline).foregroundStyle(Palette.text)
                        Text(f.detail).font(.mhCallout).foregroundStyle(Palette.textMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let section = action(f.id) {
                        Button(section.title) { app.show(section) }
                    }
                }
                .card()
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func action(_ id: String) -> AppSection? {
        let section: AppSection?
        switch id {
        case "disk.low": section = .optimize
        case "background.many": section = .startup
        case "cpu.busy", "cpu.process", "memory.high", "thermal.hot": section = .monitor
        default: section = nil
        }
        return section?.isVisible == true ? section : nil
    }

    private func symbol(_ s: HealthReport.Severity) -> String {
        switch s {
        case .critical: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        case .ok: "checkmark.circle.fill"
        }
    }

    private func color(_ s: HealthReport.Severity) -> Color {
        switch s {
        case .critical: Theme.rose
        case .warning: Theme.amber
        case .info: Theme.blue
        case .ok: Theme.mint
        }
    }

    private func severityLabel(_ s: HealthReport.Severity) -> String {
        switch s {
        case .critical: String(localized: "Critical")
        case .warning: String(localized: "Warning")
        case .info: String(localized: "Note")
        case .ok: String(localized: "OK")
        }
    }

    // MARK: Summary

    private func summary(_ report: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Equal columns across the card instead of a block packed to the left: four on a wide
            // window, two at half a screen so the values keep their width.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading),
                                     count: compact ? 2 : 4),
                      alignment: .leading, spacing: 14) {
                stat("CPU", "\(Fmt.percent(report.cpu.average)) · \(Fmt.percent(report.cpu.maximum))")
                stat("Memory", "\(Fmt.percent(report.memory.average)) · \(Fmt.percent(report.memory.maximum))")
                stat("Temperature", Fmt.celsius(report.temperature.maximum))
                stat("Power", Fmt.watts(report.power.average))
                stat("Recorded", Fmt.percent(report.coverage))
                stat("Swap", report.system.swapUsedBytes.map { Fmt.bytes(Int64($0)) } ?? "–")
                stat("Uptime", report.system.uptimeSeconds.map { Duration.seconds($0).formatted(.units(allowed: [.days, .hours], width: .abbreviated)) } ?? "–")
                stat("Background items", report.system.activeBackgroundItems.map { "\($0)" } ?? "–",
                     note: report.system.activeBackgroundItems == nil ? String(localized: "Needs the Helper") : nil)
            }
            Text("CPU and memory: average · highest. Temperature: highest. Power: average.")
                .font(.mhCaption2).foregroundStyle(Palette.textFaint)
        }
        .card()
    }

    private func stat(_ title: LocalizedStringKey, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.mhCaption).foregroundStyle(Palette.textMuted)
            Text(value).font(Theme.smallNumeral).foregroundStyle(Palette.text)
            if let note { Text(note).font(.mhCaption2).foregroundStyle(Theme.amber) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Processes

    @ViewBuilder
    private func processes(_ report: HealthReport) -> some View {
        if report.topByCPU.isEmpty && report.topByMemory.isEmpty {
            Text("Turn on “Record process usage” in Settings → General → Data to see which processes were busiest.")
                .font(.mhCallout).foregroundStyle(Palette.textMuted).card()
        } else if compact {
            VStack(alignment: .leading, spacing: 16) {
                busiestByCPU(report)
                largestByMemory(report)
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                busiestByCPU(report)
                largestByMemory(report)
            }
        }
    }

    private func busiestByCPU(_ report: HealthReport) -> some View {
        processList("Busiest by CPU", report.topByCPU,
                    note: "CPU is the share of one core while the process was among the busiest.") { Fmt.percent($0.averageCPU) }
    }

    private func largestByMemory(_ report: HealthReport) -> some View {
        processList("Largest by memory", report.topByMemory,
                    note: "Memory is the average footprint while the process was among the largest.") { Fmt.memory(UInt64(max($0.averageMemoryBytes, 0))) }
    }

    private func processList(_ title: LocalizedStringKey, _ lines: [HealthReport.ProcessLine],
                             note: LocalizedStringKey,
                             value: @escaping (HealthReport.ProcessLine) -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.mhHeadline)
            ForEach(lines, id: \.name) { line in
                HStack {
                    Text(line.name).lineLimit(1).foregroundStyle(Palette.text)
                    Spacer()
                    Text(value(line)).font(.mhCallout.monospacedDigit()).foregroundStyle(Palette.text)
                    Text("\(Fmt.percent(line.presence)) of the time").font(.mhCaption).foregroundStyle(Palette.textMuted)
                        .frame(minWidth: 110, alignment: .trailing)
                }
            }
            Text(note)
                .font(.mhCaption2).foregroundStyle(Palette.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }
}

/// Hourly free space for the last 30 days.
///
/// The marks are keyed by reading time, so a new report with more history appends points to the
/// same chart instead of replacing the chart (a new `Chart` would draw the axes again and flash).
/// The line is only marked as animating when the data changed: `.animation(_:value:)` compares
/// the points, and an unchanged array leaves the chart alone entirely.
private struct DiskTrendCard: View {
    let points: [DiskSpacePoint]
    let free: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Free space on the startup disk").font(.mhHeadline)
                Spacer()
                if let free { Text(Fmt.bytes(Int64(free))).font(Theme.smallNumeral) }
            }
            if points.count < 2 {
                Text("MacHelper records free space once an hour while it or background recording runs. The chart appears after a few hours.")
                    .font(.mhCallout).foregroundStyle(Palette.textMuted)
            } else {
                Chart {
                    ForEach(points, id: \.time) { p in
                        LineMark(x: .value("Time", p.time), y: .value("Free", p.free / 1e9))
                            .foregroundStyle(Theme.violet)
                            .interpolationMethod(.monotone)
                    }
                }
                .chartYAxisLabel("GB")
                .frame(height: 140)
                .animation(Motion.stateChange, value: points)
                .accessibilityLabel(Text("Free space chart"))
            }
        }
        .card()
    }
}

/// The score and every deduction behind it.
private struct HealthScoreCard: View {
    let score: HealthScore

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(spacing: 6) {
                HealthScoreRing(score: score, size: 104, lineWidth: 9)
                Text("Health score").font(.mhCaption).foregroundStyle(Palette.textMuted)
            }
            VStack(alignment: .leading, spacing: 6) {
                if score.deductions.isEmpty {
                    Text("Nothing lowers the score.").font(.mhCallout).foregroundStyle(Palette.text)
                } else {
                    ForEach(score.deductions) { d in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(verbatim: "−\(d.points)").font(.mh(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Palette.textMuted).frame(minWidth: 34, alignment: .trailing)
                            Text(d.title).font(.mhCallout).foregroundStyle(Palette.text)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .card()
    }
}
