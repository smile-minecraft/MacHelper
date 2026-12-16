import DiskScan
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct DiskAnalysisView: View {
    @Bindable var model: DiskAnalysisModel
    @State private var sideTab: SideTab = .contents
    @State private var confirmTrash = false
    @State private var dropTargeted = false
    @State private var showProtected = false

    /// The smallest the chart is drawn when the window is too short for the notes above it and a
    /// bigger square: it shrinks to the room they leave, and only a window too short for a readable
    /// chart makes the notes scroll instead.
    private static let chartMinHeight: CGFloat = 64
    /// The least of the notes that stays on screen; below that the chart keeps its own minimum.
    private static let notesMinHeight: CGFloat = 48
    /// Height of the notes above the chart and of the line under it, so the chart takes exactly
    /// the room they leave. They start at the hint's single-line height and the notes floor rather
    /// than zero: `onGeometryChange` only reports after the first layout, so a zero start sized
    /// the chart for a column that did not exist yet and re-laid it out a frame later, which is
    /// the jump seen when a restored scan appears. Once measured they keep the last value across
    /// state swaps, so a restore never collapses the column back to the seed.
    @State private var notesHeight: CGFloat = DiskAnalysisView.notesMinHeight
    @State private var hintHeight: CGFloat = 15

    enum SideTab: String, CaseIterable, Identifiable {
        case contents, largest, duplicates, changes, insights
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .contents: "Contents"
            case .largest: "Largest"
            case .duplicates: "Duplicates"
            case .changes: "Changes"
            case .insights: "Suggestions"
            }
        }

        var symbol: String {
            switch self {
            case .contents: "folder"
            case .largest: "arrow.up.arrow.down"
            case .duplicates: "square.on.square"
            case .changes: "clock.arrow.circlepath"
            case .insights: "lightbulb"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if let scannedAt = model.restoredAt { savedScanBanner(scannedAt) }
            Divider()
            ZStack {
                // The step on screen leaves at once and the next fades in (`pageIn`), so the chart
                // and the lists of two steps are never drawn on top of each other. The group is
                // always on screen, so it is the one that owns the transaction that plays the
                // replace.
                Group { content }
                    .transition(Motion.pageIn)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // `animatesStateChanges`, not `animatesStates`: with Reduce Motion the page state must
            // still cross-fade (the transition it plays is `.opacityOnly`), not cut.
            .animatesStateChanges(model.phase)
        }
        // No page-wide animation on `restoredAt`: the banner appears in the same update as the
        // results it belongs to, and a second animation over the whole page animated the chart
        // and the notes into their places twice, which is what made a restored scan jump.
        .quickLookPreview($model.previewURL)
        .task { model.restoreSavedScanIfNeeded() }
        // The layouts belong to the tree on screen; keeping them after the page closes would keep
        // that whole scan in memory.
        .onDisappear { DiskChartLayoutCache.removeAll() }
        // Scan, rescan and stop live in the window toolbar; the Actions menu offers the same
        // through ⌘R, so the page itself defines no keyboard shortcut.
        // The search field is in the toolbar only while the Largest Files tab is showing.
        .focusedSceneValue(\.pageCommands, pageCommands.withSearch(model.root != nil && sideTab == .largest))
    }

    /// The page's scan button and its stop twin. ⌘R runs the scan (Refresh in the Actions menu).
    private var pageCommands: PageCommands {
        // A scan that has stopped counting is still a scan: its results are being sorted out
        // and the stop button is what abandons it.
        if model.phase.isScanning {
            return PageCommands(primary: PageCommand(id: "stop", title: "Stop", systemImage: "stop.circle") {
                model.cancel()
            })
        }
        return PageCommands(refresh: PageCommand(id: "scan",
                                                 title: model.root == nil ? "Scan" : "Rescan",
                                                 systemImage: model.root == nil ? "play.circle" : "arrow.clockwise") {
            model.scan()
        })
    }

    /// The result on screen is a saved one: it may not match the disk any more.
    private func savedScanBanner(_ scannedAt: Date) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.mh(size: 14, weight: .semibold))
                .foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Saved scan from \(scannedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.mh(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text("This result may be out of date. Scan again to update it.")
                    .font(.mhCaption)
                    .foregroundStyle(Palette.textMuted)
                Text("Collecting, removing, and duplicate search are disabled for a saved scan.")
                    .font(.mhCaption2)
                    .foregroundStyle(Palette.textFaint)
            }
            Spacer()
            Button("Clear Saved Scan") { model.clearSavedScan() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Palette.inset)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $model.target) {
                ForEach(model.targets) { t in Label(t.title, systemImage: t.symbol).tag(t) }
            }
            .labelsHidden()
            .frame(width: 220)
            .disabled(model.phase.isScanning)

            Spacer()

            Picker("", selection: $model.mode) {
                Label("Sunburst", systemImage: "chart.pie").tag(DiskAnalysisModel.ChartMode.sunburst)
                Label("Treemap", systemImage: "square.grid.2x2").tag(DiskAnalysisModel.ChartMode.treemap)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
        }
        .padding(10)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loadingSavedScan:
            VStack(spacing: 14) {
                ScanningArt(art: "px.empty.scan")
                Text("Loading saved scan…")
                    .font(.mhCallout).foregroundStyle(Palette.textMuted)
                ProgressView().controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .idle where model.root == nil:
            ScrollingCenter {
                PixelEmptyState(art: "px.empty.scan", title: "Disk Analysis",
                                message: "Choose a location to analyze, then click Scan.") {
                    Button("Scan \(model.target.title)") { model.scan() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
        case .scanning:
            scanInProgress {
                Text("Scanned \(model.progress.files.formatted()) files · \(Fmt.bytes(Int64(clamping: model.progress.bytes)))")
                    .font(.mhCallout).monospacedDigit().foregroundStyle(Palette.textMuted)
            }
        // The scanner has finished and its results are being sorted out: comparing them with the
        // previous scan, finding what is worth pointing out, saving the copy the next open shows.
        // On a large volume that takes as long again as a quick scan, so the page says what it is
        // waiting for rather than showing a scan that stopped counting under a turning magnifier.
        case .finishing:
            scanInProgress {
                Text("Organizing the results…")
                    .font(.mhCallout).foregroundStyle(Palette.textMuted)
                Text("Scanned \(model.progress.files.formatted()) files · \(Fmt.bytes(Int64(clamping: model.progress.bytes)))")
                    .font(.mhCaption).monospacedDigit().foregroundStyle(Palette.textFaint)
            }
        case .failed(let message):
            ContentUnavailableView("Scan Failed", systemImage: "exclamationmark.triangle", description: Text(message))
        default:
            if let focus = model.focus { results(focus) }
        }
    }

    /// The page while a scan is running and while its results are being sorted out: the art, the
    /// line that says which of the two is happening, and the spinner.
    private func scanInProgress<Line: View>(@ViewBuilder line: () -> Line) -> some View {
        VStack(spacing: 14) {
            ScanningArt(art: "px.empty.scan")
            line()
            ProgressView().controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func results(_ focus: DiskNode) -> some View {
        // Half a screen, and half of that again under the Helper strip: the notes a saved scan
        // adds above the chart wrap to a dozen lines there. The columns keep the height the window
        // gives them and scroll their own content, rather than asking the split view for more
        // height than the window has — which pushes every column, sidebar included, up under the
        // title bar.
        GeometryReader { geo in
            HStack(spacing: 0) {
                leftColumn(focus, height: geo.size.height)
                Divider()
                fileColumn(focus)
            }
        }
    }

    /// Path, scan figures, chart and the line under it, in exactly the height the window leaves.
    /// The notes scroll when they would take the room the chart needs; the chart gives way only
    /// as far as `chartMinHeight`, and the line under it is dropped before either is squeezed.
    private func leftColumn(_ focus: DiskNode, height: CGFloat) -> some View {
        let padding: CGFloat = 24          // 12 pt above and below the column
        let gap: CGFloat = 8               // between the rows
        // The line under the chart is the first thing a short window gives up: the notes then
        // still keep a readable strip beside a chart of `chartMinHeight`.
        let hasHint = !model.isShowingSavedScan
        let hintWithGap = hasHint ? hintHeight + gap : 0
        let notesWanted = min(notesHeight, Self.notesMinHeight)
        let showsHint = hasHint && height - padding - gap - hintWithGap - Self.chartMinHeight >= notesWanted
        let hint = showsHint ? hintWithGap : 0
        let room = max(0, height - padding - gap - hint)
        let notes = min(notesHeight, max(Self.notesMinHeight, room - Self.chartMinHeight))
        let chart = max(Self.chartMinHeight, room - notes)

        return VStack(alignment: .leading, spacing: gap) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: gap) {
                    breadcrumbs
                    summary
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { notesHeight = $0 }
            }
            .frame(height: notes)
            .scrollBounceBehavior(.basedOnSize)

            ZStack(alignment: .bottomLeading) {
                // Both charts are the same area of the page in two forms: the shared cross-fade
                // (`Motion.fade`) is the documented choice for one version of an area replacing
                // another in place. Each chart keeps its own layout across the switch
                // (`DiskChartLayoutCache`), so the fade never shows a blank canvas. The group is
                // always on screen, so it is the one that owns the transaction that plays the
                // replace.
                Group {
                    switch model.mode {
                    case .sunburst: SunburstChart(model: model, focus: focus)
                    case .treemap: TreemapChart(model: model, focus: focus)
                    }
                }
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity)
            .frame(height: chart)
            // The chart's height settles from the measured notes and hint. Animating that settle
            // moves the chart after it appears, so a height change never animates; the cross-fade
            // on `model.mode` still plays.
            .animation(nil, value: chart)
            .animation(Motion.fade, value: model.mode)

            // A saved scan cannot be collected from; the banner explains why, so the collector
            // hint would contradict the disabled actions.
            if showsHint {
                Text(model.mode == .sunburst ? "Click a ring to open a folder, click the center to go up; right-click or drag items to the collector." : "Click a block to open its folder; right-click or drag items to the collector.")
                    .font(.mhCaption).foregroundStyle(Palette.textMuted)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { hintHeight = $0 }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding / 2)
        .frame(height: height, alignment: .top)
    }

    /// The files of the folder on screen, the tab that lists them and the collector.
    private func fileColumn(_ focus: DiskNode) -> some View {
        VStack(spacing: 0) {
            // Five tab names don't fit the column in every language: fall back to a smaller
            // control, then to a menu that still shows the full names.
            ViewThatFits(in: .horizontal) {
                sideTabPicker
                sideTabPicker.controlSize(.small)
                Picker("", selection: $sideTab) {
                    ForEach(SideTab.allCases, id: \.self) { tab in
                        Label { Text(tab.title) } icon: { Image(systemName: tab.symbol) }.tag(tab)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }
            .padding(8)
            switch sideTab {
            case .contents:
                List { ForEach(Array(focus.children.prefix(60))) { node in row(node, total: focus.size) } }
                    .listStyle(.plain)
            case .largest:
                // The search filters this list only, so it is in the toolbar while the tab is open.
                VStack(spacing: 0) {
                    largestFilters
                    List { ForEach(model.largestFiles(in: focus)) { node in row(node, total: focus.size) } }
                        .listStyle(.plain)
                }
                .searchable(text: $model.searchText, placement: .toolbar, prompt: Text("Search names and paths"))
            case .duplicates:
                DuplicatesList(model: model)
            case .changes:
                ChangesList(model: model)
            case .insights:
                InsightsList(model: model)
            }
            Divider()
            collector
        }
        // Half a screen: the chart keeps enough room to read and the list narrows, rather
        // than the fixed column pushing the chart out of the window.
        .frame(minWidth: 260, idealWidth: 340, maxWidth: 340)
    }

    private var sideTabPicker: some View {
        Picker("", selection: $sideTab) {
            ForEach(SideTab.allCases, id: \.self) { tab in Text(tab.title).tag(tab) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var largestFilters: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Picker("Size", selection: $model.minFileBytes) {
                    Text("Any size").tag(UInt64(0))
                    Text("Over 10 MB").tag(UInt64(10_000_000))
                    Text("Over 100 MB").tag(UInt64(100_000_000))
                    Text("Over 1 GB").tag(UInt64(1_000_000_000))
                }
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
            }
            HStack {
                Picker("Kind", selection: $model.kindFilter) {
                    Text("All kinds").tag(FileKind?.none)
                    ForEach(FileKind.allCases) { Text($0.title).tag(FileKind?.some($0)) }
                }
                Picker("Modified", selection: $model.olderThanDays) {
                    Text("Any time").tag(Int?.none)
                    ForEach([30, 90, 365, 730], id: \.self) { d in Text("Unchanged for \(d) days").tag(Int?.some(d)) }
                }
                Spacer(minLength: 0)
                if model.isFileFilterActive {
                    Button("Clear Filters") { model.clearFileFilters() }
                        .buttonStyle(.link)
                }
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .padding(.horizontal, 8)
    }

    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(model.breadcrumbs.enumerated()), id: \.element.id) { i, node in
                    if i > 0 { Image(systemName: "chevron.right").font(.mhCaption2).foregroundStyle(Palette.textFaint) }
                    Button(i == 0 ? node.path : node.name) { model.zoom(to: node) }
                        .buttonStyle(.plain)
                        .foregroundStyle(i == model.breadcrumbs.count - 1 ? .primary : .secondary)
                }
            }
            .font(.mhCallout)
        }
    }

    @ViewBuilder private var summary: some View {
        stats
        if model.root != nil {
            Group {
                spaceAccountingSummary
                if let v = model.volume { snapshotSummary(v.snapshots) }
            }
            .font(.mhCaption).foregroundStyle(Palette.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
        if model.progress.cloudOnlyDirectories > 0 {
            HStack {
                Image(systemName: "icloud.slash").foregroundStyle(Theme.orange)
                Text("\(model.progress.cloudOnlyDirectories) cloud-only folders were skipped; their contents were not downloaded.")
            }
            .font(.mhCaption)
        }
        if model.progress.inaccessibleDirectories > 0 {
            HStack {
                Image(systemName: "lock.fill").foregroundStyle(Theme.orange)
                Text("\(model.progress.inaccessibleDirectories) folders couldn’t be read; the results are incomplete.")
                Button("Open Full Disk Access Settings") { PermissionFlow.shared.openGuided(.fullDiskAccess) }.buttonStyle(.link)
            }
            .font(.mhCaption)
        }
        // Expected on a whole-disk scan: no app may read these, so it's a quiet note, not a warning.
        if model.progress.protectedDirectories > 0 {
            HStack {
                Image(systemName: "lock.shield").foregroundStyle(Palette.textMuted)
                Text("\(model.progress.protectedDirectories) system folders are protected by macOS and weren’t measured.")
                    .foregroundStyle(Palette.textMuted)
                Button("Show") { showProtected = true }.buttonStyle(.link)
                    .popover(isPresented: $showProtected, arrowEdge: .bottom) { ProtectedFoldersList(paths: model.unreadableFolders(.protectedBySystem)) }
            }
            .font(.mhCaption)
        }
    }

    /// Found, disk used and purgeable: one row while the column is wide enough for a line each,
    /// stacked as soon as half a screen leaves them too narrow to read. Wrapped inside a row they
    /// grew to a dozen lines and made the page taller than the window.
    private var stats: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { statTexts }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) { statTexts }
        }
        .font(.mhCaption).foregroundStyle(Palette.textMuted)
    }

    @ViewBuilder private var statTexts: some View {
        if let root = model.root {
            Text("Found \(Fmt.bytes(Int64(clamping: root.size))) in \(model.progress.files.formatted()) files, \(String(format: "%.1f", model.elapsed)) s")
        }
        if let v = model.volume {
            Text("Disk used \(Fmt.bytes(v.used)) of \(Fmt.bytes(v.total))")
            if v.purgeable > 0 { Text("Purgeable \(Fmt.bytes(v.purgeable))").help("Space macOS frees automatically when needed (mostly local Time Machine snapshots and system caches).") }
        }
    }

    /// Whether the scan's total may be read against the volume's usage, and if not, why.
    @ViewBuilder private var spaceAccountingSummary: some View {
        switch model.spaceAccounting {
        case .wholeVolume(let whole):
            VStack(alignment: .leading, spacing: 2) {
                if whole.unattributedBytes > 0 {
                    Text("The scan covered this volume: \(Fmt.bytes(Int64(clamping: whole.scannedBytes))) of \(Fmt.bytes(whole.volume.used)) in use was measured. The remaining \(Fmt.bytes(Int64(clamping: whole.unattributedBytes))) is system data or space shared with other volumes, and is not space you can clean.")
                } else {
                    Text("The scan covered this volume and measured \(Fmt.bytes(Int64(clamping: whole.scannedBytes))) of \(Fmt.bytes(whole.volume.used)) in use.")
                }
                if whole.overcountedBytes > 0 {
                    Text("The scan counted \(Fmt.bytes(Int64(clamping: whole.overcountedBytes))) more than the volume reports; files changed while it ran or blocks are shared.")
                }
            }
        case .subfolder(let folder):
            Text("The scan covered a folder inside this volume, not the whole volume, so \(Fmt.bytes(Int64(clamping: folder.scannedBytes))) can't be compared with the \(Fmt.bytes(folder.volume.used)) the volume reports.")
        case .partialScan(let partial):
            Text("Some folders could not be read, so \(Fmt.bytes(Int64(clamping: partial.gapBytes))) of the volume's \(Fmt.bytes(partial.volume.used)) in use is not accounted for. That gap is not space you can clean.")
        case .unmeasured(let unmeasured):
            switch unmeasured.reason {
            case .noScan:
                EmptyView()
            case .savedScan:
                Text("These disk figures were read after the saved scan, so they can't be compared with its result.")
            case .incompleteScan:
                Text("The scan stopped before it finished, so its total can't be compared with the volume.")
            case .volumeUnavailable:
                // The figures are still being read: the page shows the scan's results first and
                // the capacities follow. Only a read that came back empty is worth saying out
                // loud, which is the same note a volume that cannot be read always got.
                if !model.isReadingVolume {
                    Text("The volume's capacity couldn't be read, so the scan total can't be compared with it.")
                }
            case .differentVolume:
                Text("The scan and the disk figures belong to different volumes, so they can't be compared.")
            }
        }
    }

    /// Snapshot dates and count; never a size, and never an action.
    @ViewBuilder private func snapshotSummary(_ snapshots: LocalSnapshots) -> some View {
        Group {
            switch snapshots {
            case .none:
                HStack(spacing: 6) {
                    Image(systemName: "camera.on.rectangle")
                    Text("No local snapshots")
                }
            case .list(let dates, let total):
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "camera.on.rectangle")
                        Text("\(total) local snapshots")
                    }
                    if !dates.isEmpty {
                        Text("Taken \(dates.map { $0.formatted(date: .abbreviated, time: .shortened) }.joined(separator: ", "))")
                            .padding(.leading, 20)
                    }
                }
            case .unavailable(let reason):
                HStack(spacing: 6) {
                    Image(systemName: "camera.on.rectangle").foregroundStyle(Theme.orange)
                    Text("Snapshot list unavailable: \(reason)")
                }
            }
        }
        .help("Local snapshots share space with the volume; macOS manages them, and this app does not delete them.")
    }

    private func row(_ node: DiskNode, total: UInt64) -> some View {
        HStack {
            Image(systemName: node.isDirectory ? (node.skippedCloudOnly ? "icloud.slash" : "folder.fill") : "doc")
                .foregroundStyle(node.skippedCloudOnly ? Theme.orange : node.isDirectory ? Theme.accent : .secondary)
                .help(node.skippedCloudOnly ? String(localized: "Only in the cloud; contents were not downloaded") : "")
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).lineLimit(1).truncationMode(.middle)
                if let flag = model.flag(node) {
                    Text(flag).font(.mhCaption2).foregroundStyle(Theme.amber).lineLimit(1)
                } else if sideTab == .largest {
                    Text(node.parent?.path ?? "").font(.mhCaption2).foregroundStyle(Palette.textMuted).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer()
            Text(Fmt.bytes(Int64(clamping: node.size))).monospacedDigit().foregroundStyle(Palette.textMuted)
        }
        .contentShape(Rectangle())
        .listRowBackground(model.flag(node) != nil ? DiskPalette.flagged(highlighted: false).opacity(0.18) : nil)
        .onTapGesture(count: 2) { if node.isDirectory { model.zoom(to: node) } else { model.quickLook(node) } }
        .contextMenu { NodeMenu(model: model, node: node) }
        .draggable(node.url)
    }

    // MARK: Collector

    private var collector: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Collector", systemImage: "tray.full")
                    .font(.mhHeadline)
                Spacer()
                Text(Fmt.bytes(Int64(clamping: model.collectorSize))).monospacedDigit()
            }
            if model.collector.isEmpty {
                Text(model.isShowingSavedScan
                     ? LocalizedStringKey("Collecting is disabled for a saved scan. Scan again to update it.")
                     : LocalizedStringKey("Drag items you want to delete here, then move them to the Trash in one go."))
                    .font(.mhCaption).foregroundStyle(Palette.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 50)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(model.collector) { node in
                            HStack {
                                Text(node.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(Fmt.bytes(Int64(clamping: node.size))).monospacedDigit().foregroundStyle(Palette.textMuted)
                                Button { model.removeFromCollector(node) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(Palette.textFaint)
                            }
                            .font(.mhCaption)
                        }
                    }
                }
                .frame(maxHeight: 120)
                Button("Move to Trash…") { confirmTrash = true }
                    .disabled(model.isTrashingCollector)
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isShowingSavedScan)
            }
            if let m = model.lastMessage { Text(m).font(.mhCaption2).foregroundStyle(Palette.textMuted) }
        }
        .padding(10)
        .background(dropTargeted && !model.isShowingSavedScan ? Theme.accent.opacity(0.15) : Color.clear)
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.isShowingSavedScan else { return false }
            for u in urls { model.addToCollector(path: u.standardizedFileURL.path) }
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .confirmationDialog("Move \(model.collector.count) items (\(Fmt.bytes(Int64(clamping: model.collectorSize)))) to the Trash?",
                            isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashCollector() } }
                .disabled(model.isTrashingCollector)
        } message: {
            Text("Items go to the Trash and can be restored from there.")
        }
    }
}

extension FileKind {
    var title: String {
        switch self {
        case .video: String(localized: "Videos")
        case .image: String(localized: "Images")
        case .audio: String(localized: "Audio")
        case .archive: String(localized: "Archives")
        case .diskImage: String(localized: "Disk images and installers")
        case .application: String(localized: "Apps")
        case .document: String(localized: "Documents")
        case .developer: String(localized: "Developer files")
        case .other: String(localized: "Other")
        }
    }
}

private struct DuplicatesList: View {
    @Bindable var model: DiskAnalysisModel

    var body: some View {
        if let groups = model.duplicates {
            let total = groups.reduce(0) { $0 + $1.reclaimable }
            if let note = model.duplicatesMessage {
                Text(note).font(.mhCaption).foregroundStyle(Theme.orange)
            }
            Text("\(groups.count) groups · \(Fmt.bytes(Int64(clamping: total))) reclaimable")
                .font(.mhCaption).foregroundStyle(Palette.textMuted)
            List {
                ForEach(groups.prefix(200)) { g in
                    Section {
                        ForEach(Array(g.files.enumerated()), id: \.element.id) { i, f in
                            HStack {
                                Image(systemName: i == 0 ? "star.fill" : "doc.on.doc").foregroundStyle(i == 0 ? Color.yellow : .secondary)
                                    .help(i == 0 ? String(localized: "Oldest copy (suggested to keep)") : "")
                                VStack(alignment: .leading, spacing: 1) {
                                    Text((f.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Text(Fmt.shortPath((f.path as NSString).deletingLastPathComponent)).font(.mhCaption2)
                                        .foregroundStyle(Palette.textMuted).lineLimit(1).truncationMode(.head)
                                }
                                if f.sharesStorage {
                                    Text("Clone").font(.mhCaption2).foregroundStyle(Theme.orange)
                                        .help(String(localized: "Shares storage with another copy; deleting it alone frees almost nothing."))
                                }
                            }
                            .contextMenu {
                                Button("Add to Collector") { model.addToCollector(path: f.path) }
                                if let node = model.node(atPath: f.path) {
                                    Button("Show in Finder") { model.revealInFinder(node) }
                                    Button("Quick Look") { model.quickLook(node) }
                                }
                            }
                            .draggable(URL(fileURLWithPath: f.path))
                        }
                    } header: {
                        HStack {
                            Text("\(Fmt.bytes(Int64(clamping: g.size))) × \(g.files.count)")
                            Spacer()
                            Button("Collect All but the Oldest") { model.collectDuplicates(g) }
                                .buttonStyle(.link).font(.mhCaption)
                                .disabled(g.reclaimable == 0)
                        }
                    }
                }
            }
            .listStyle(.plain)
        } else if model.isShowingSavedScan {
            VStack(spacing: 8) {
                Spacer()
                Text("Duplicate search is disabled for a saved scan. Scan again to update it.")
                    .font(.mhCaption).foregroundStyle(Palette.textMuted).multilineTextAlignment(.center)
                Spacer()
            }
            .frame(maxWidth: .infinity).padding()
        } else {
            VStack(spacing: 8) {
                Spacer()
                if let note = model.duplicatesMessage {
                    Text(note).font(.mhCaption).foregroundStyle(Theme.orange).multilineTextAlignment(.center)
                }
                if model.findingDuplicates {
                    ProgressView()
                    Text("Comparing file contents…").font(.mhCaption).foregroundStyle(Palette.textMuted)
                } else {
                    Text("Finds files of 1 MB or more with identical content in this scan.")
                        .font(.mhCaption).foregroundStyle(Palette.textMuted).multilineTextAlignment(.center)
                    Button("Find Duplicates") { Task { await model.findDuplicates() } }.buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity).padding()
        }
    }
}

private struct ChangesList: View {
    let model: DiskAnalysisModel

    var body: some View {
        if let since = model.changesSince {
            Text("Compared with the scan of \(since.formatted(date: .abbreviated, time: .shortened))")
                .font(.mhCaption).foregroundStyle(Palette.textMuted)
            if model.changes.isEmpty {
                Text("No folder changed by more than 50 MB.").font(.mhCallout).foregroundStyle(Palette.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.changes) { c in
                    HStack {
                        Image(systemName: c.delta > 0 ? "arrow.up.right" : "arrow.down.right")
                            .foregroundStyle(c.delta > 0 ? Theme.orange : .green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((c.path as NSString).lastPathComponent).lineLimit(1)
                            Text(c.before == nil ? String(localized: "New") : (c.after == nil ? String(localized: "Gone or now small") : Fmt.shortPath(c.path)))
                                .font(.mhCaption2).foregroundStyle(Palette.textMuted).lineLimit(1).truncationMode(.head)
                        }
                        Spacer()
                        Text((c.delta > 0 ? "+" : "−") + Fmt.bytes(Int64(clamping: c.delta.magnitude))).monospacedDigit()
                            .foregroundStyle(c.delta > 0 ? Theme.orange : .green)
                    }
                    .contextMenu {
                        if let node = model.node(atPath: c.path) {
                            Button("Open Folder") { model.zoom(to: node) }
                            Button("Show in Finder") { model.revealInFinder(node) }
                        }
                    }
                }
                .listStyle(.plain)
            }
        } else {
            Text("Scan the same location again later to see which folders grew or shrank.")
                .font(.mhCaption).foregroundStyle(Palette.textMuted).multilineTextAlignment(.center)
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Big files that look unused and folders that look bloated, found in the current scan.
private struct InsightsList: View {
    let model: DiskAnalysisModel

    var body: some View {
        if let i = model.insights, !(i.unusedFiles.isEmpty && i.bloatedFolders.isEmpty) {
            List {
                if !i.bloatedFolders.isEmpty {
                    Section("Bloated folders") {
                        ForEach(i.bloatedFolders) { b in
                            item(path: b.path, size: b.size, icon: "folder.fill", reason: DiskAnalysisModel.reasonText(b),
                                 extra: b.largestChild.map { c in String(localized: "Mostly \(c) (\(Fmt.bytes(Int64(clamping: b.largestChildSize ?? 0))))") })
                        }
                    }
                }
                if !i.unusedFiles.isEmpty {
                    Section("Not used for \(i.unusedDays) days (\(Fmt.bytes(Int64(clamping: i.unusedBytes))))") {
                        ForEach(i.unusedFiles) { u in
                            item(path: u.path, size: u.size, icon: "doc", reason: DiskAnalysisModel.reasonText(u), extra: nil)
                        }
                    }
                }
            }
            .listStyle(.plain)
        } else {
            Text(model.insights == nil
                 ? "Scan a location to find big files that look unused and folders that look bloated."
                 : "Nothing stands out: no big file unused for half a year, no oversized cache or log folder.")
                .font(.mhCaption).foregroundStyle(Palette.textMuted).multilineTextAlignment(.center)
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func item(path: String, size: UInt64, icon: String, reason: String, extra: String?) -> some View {
        let node = model.node(atPath: path)
        return HStack(alignment: .top) {
            Image(systemName: icon).foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(reason).font(.mhCaption2).foregroundStyle(Theme.amber).lineLimit(2)
                if let extra { Text(extra).font(.mhCaption2).foregroundStyle(Palette.textMuted).lineLimit(1) }
                Text(Fmt.shortPath((path as NSString).deletingLastPathComponent)).font(.mhCaption2).foregroundStyle(Palette.textFaint)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Text(Fmt.bytes(Int64(clamping: size))).monospacedDigit().foregroundStyle(Palette.textMuted)
        }
        .help(path)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard let node else { return }
            if node.isDirectory { model.zoom(to: node) } else { model.quickLook(node) }
        }
        .contextMenu { if let node { NodeMenu(model: model, node: node) } }
    }
}

/// The folders macOS keeps from every app, listed so the note above can be checked.
private struct ProtectedFoldersList: View {
    let paths: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Protected by macOS").font(.mhHeadline)
            Text("System Integrity Protection, data vaults, and folders that belong to the system or another user account. Full Disk Access doesn’t open them to any app.")
                .font(.mhCaption).foregroundStyle(Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            List(paths, id: \.self) { path in
                Text(path).font(.mhCaption).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            .listStyle(.plain)
            .frame(minHeight: 160)
        }
        .padding(14)
        .frame(width: 460, height: 340)
    }
}
