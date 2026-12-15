import DiskScan
import SwiftUI

/// One cohesive, desaturated palette (not a rainbow). Each top-level folder gets a hue; everything
/// below it inherits the hue and only varies in lightness, so the hierarchy stays readable. Tones are
/// dark enough for white labels.
enum DiskPalette {
    private static let hues: [(h: Double, s: Double, b: Double)] = [
        (0.59, 0.58, 0.74),   // blue
        (0.48, 0.60, 0.62),   // teal
        (0.38, 0.48, 0.60),   // green
        (0.08, 0.62, 0.74),   // amber
        (0.01, 0.55, 0.72),   // coral
        (0.67, 0.36, 0.66),   // slate indigo
        (0.94, 0.45, 0.70),   // rose
        (0.15, 0.48, 0.58),   // olive
        (0.54, 0.40, 0.56),   // steel
        (0.06, 0.42, 0.56),   // clay
    ]

    static func color(branch: Int, depth: Int, rank: Int = 0, isFile: Bool, highlighted: Bool, dimmed: Bool = false) -> Color {
        let base: Color
        if branch < 0 {
            base = Color(hue: 0.62, saturation: 0.06, brightness: highlighted ? 0.62 : 0.52)
        } else {
            let t = hues[branch % hues.count]
            let d = Double(max(depth - 1, 0))
            let shade = Double(rank % 3) * 0.035          // neighbours differ slightly
            let s = max(t.s - d * 0.07 - (isFile ? 0.16 : 0), 0.22)
            let b = min(t.b + d * 0.04 + shade + (highlighted ? 0.10 : 0), 0.86)
            base = Color(hue: t.h, saturation: s, brightness: b)
        }
        return dimmed ? base.opacity(0.35) : base
    }

    /// Bloated folders and unused files: a pale warm tone that stands out from the hue families.
    static func flagged(highlighted: Bool, dimmed: Bool = false) -> Color {
        let c = Color(hue: 0.10, saturation: highlighted ? 0.34 : 0.26, brightness: highlighted ? 0.99 : 0.95)
        return dimmed ? c.opacity(0.35) : c
    }

    /// Labels on a flagged (pale) block.
    static let flaggedLabel = Color(hue: 0.08, saturation: 0.55, brightness: 0.30)
}

/// White label with a soft shadow, truncated to fit `width`.
private func fittedLabel(_ ctx: GraphicsContext, _ text: String, font: Font, width: CGFloat,
                         color: Color = .white) -> GraphicsContext.ResolvedText? {
    var s = text
    for _ in 0..<12 {
        let r = ctx.resolve(Text(s).font(font).foregroundStyle(color))
        if r.measure(in: CGSize(width: 10_000, height: 100)).width <= width { return r }
        guard s.count > 3 else { return nil }
        s = String(s.prefix(max(Int(Double(s.count) * 0.75), 2))) + "…"
        if s.count <= 2 { return nil }
    }
    return nil
}

/// Shrinks a label a step at a time until it fits, instead of ellipsizing it: the centre of a
/// narrow sunburst is only a few points wide, and "142.…" there says less than nothing. The font
/// steps down from `maxSize` and the text is dropped when even `minSize` does not fit.
private func shrinkingLabel(_ ctx: GraphicsContext, _ text: String, width: CGFloat, color: Color,
                            maxSize: CGFloat, weight: Font.Weight = .bold, minSize: CGFloat = 7) -> GraphicsContext.ResolvedText? {
    var size = maxSize
    while size >= minSize {
        let resolved = ctx.resolve(Text(verbatim: text).font(.system(size: size, weight: weight)).foregroundStyle(color))
        if resolved.measure(in: CGSize(width: 10_000, height: 100)).width <= width { return resolved }
        size -= 1
    }
    return nil
}

/// A number for the same place: it never ellipsizes, so it is only drawn when it fits.
private func fittedNumber(_ ctx: GraphicsContext, _ text: String, width: CGFloat,
                          color: Color, maxSize: CGFloat = 12, minSize: CGFloat = 8) -> GraphicsContext.ResolvedText? {
    var size = maxSize
    while size >= minSize {
        let resolved = ctx.resolve(Text(verbatim: text).font(.display(size, weight: .semibold).monospacedDigit())
            .foregroundStyle(color))
        if resolved.measure(in: CGSize(width: 10_000, height: 100)).width <= width { return resolved }
        size -= 1
    }
    return nil
}

/// A shadow behind labels drawn over the rings, so a bright arc never washes one out.
private func labelContext(_ ctx: GraphicsContext) -> GraphicsContext {
    var c = ctx
    c.addFilter(.shadow(color: .black.opacity(0.35), radius: 1.2, x: 0, y: 0.6))
    return c
}

/// Floating card next to the cursor.
struct ChartTooltip: View {
    let info: HoverInfo
    let share: Double?

    /// Small shares keep a decimal (0.2 %), so a 1 GB folder in a 600 GB scan doesn't read as 0 %.
    static func percent(_ f: Double) -> String {
        if f > 0, f < 0.001 { return "<0.1%" }
        return f.formatted(.percent.precision(.fractionLength(f < 0.1 ? 1 : 0)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // The share is the first thing read: big, then the size beside it.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let share {
                    Text(Self.percent(share)).font(.display(24, weight: .bold).monospacedDigit()).foregroundStyle(Palette.text)
                }
                Text(Fmt.bytes(Int64(clamping: info.size))).font(.display(13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(share == nil ? Palette.text : Palette.textMuted)
            }
            if share != nil {
                Text("of the folder shown").font(.mh(size: 10.5)).foregroundStyle(Palette.textFaint)
            }
            Text(info.title).font(.mh(size: 13, weight: .semibold)).lineLimit(1).padding(.top, 2)
            Text(info.detail).font(.mh(size: 11.5)).foregroundStyle(Palette.textMuted)
            if let flag = info.flag {
                Label(flag, systemImage: "exclamationmark.triangle.fill")
                    .font(.mh(size: 11.5, weight: .medium)).foregroundStyle(Theme.amber)
            }
            if let path = info.path {
                Text(Fmt.shortPath(path)).font(.mh(size: 10.5)).foregroundStyle(Palette.textFaint).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: 320, alignment: .leading)
        .background(.regularMaterial, in: SurfaceShape(cornerRadius: 9, style: .continuous))
        .overlay(SurfaceShape(cornerRadius: 9, style: .continuous).strokeBorder(Palette.stroke))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .allowsHitTesting(false)
    }
}

/// Places the tooltip near the pointer, flipped to stay inside the chart.
private struct TooltipLayer: View {
    let model: DiskAnalysisModel
    let point: CGPoint?
    let bounds: CGSize
    let total: UInt64

    var body: some View {
        // The tooltip carries its own transition: on the stack below, which is on screen the whole
        // time the chart is, a transition is never played and the card appeared as a cut. The stack
        // only owns the transaction, which it sees because `model.hover` changes while it exists.
        ZStack(alignment: .topLeading) {
            if let info = model.hover, let p = point {
                let flipX = p.x > bounds.width - 300, flipY = p.y > bounds.height - 90
                ChartTooltip(info: info, share: total > 0 ? Double(info.size) / Double(total) : nil)
                    .fixedSize()
                    .alignmentGuide(.leading) { d in flipX ? d.width + 14 - p.x : -p.x - 14 }
                    .alignmentGuide(.top) { d in flipY ? d.height + 14 - p.y : -p.y - 16 }
                    .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
                    .transition(Motion.stateSwap)
            }
        }
        // Only the appearance and disappearance fade. The card itself follows the pointer without
        // an animation, so it never trails behind the cursor while it crosses one arc after another.
        .animation(Motion.stateChange, value: model.hover != nil)
    }
}

/// Which chart was drawn, so a layout that finishes late can be checked against the chart that is
/// on screen now.
///
/// A layout is computed off the main thread from a folder and a revision of the scan tree. If the
/// person opens another folder or a scan replaces the tree while it runs, the result belongs to a
/// chart nobody is looking at any more; applying it would flash the previous folder inside the new
/// one. The rule lives here, in one place, so both charts and their tests use the same answer.
struct DiskChartLayoutTicket: Hashable {
    let focus: ObjectIdentifier
    let revision: Int
    /// Rounded chart size, for layouts whose geometry depends on it (the treemap). Zero for the sunburst.
    let width: Int
    let height: Int

    init(focus: DiskNode, revision: Int, size: CGSize = .zero) {
        self.focus = ObjectIdentifier(focus)
        self.revision = revision
        self.width = Int(size.width.rounded())
        self.height = Int(size.height.rounded())
    }

    /// Whether a layout computed for `result` may still be drawn.
    func accepts(_ result: DiskChartLayoutTicket, cancelled: Bool = false) -> Bool {
        !cancelled && result == self
    }
}

/// The last layout of each chart, tagged with the folder, scan revision and size it was drawn for.
///
/// Both chart types ask here before they measure the tree themselves: switching between the
/// sunburst and the treemap (or coming back to a folder) then draws from the first frame, instead
/// of showing a blank canvas while the same tree is laid out a second time. Entries hold the tree
/// they belong to, so they are dropped when the page closes.
@MainActor
enum DiskChartLayoutCache {
    private struct SunburstEntry {
        /// The folder the layout was drawn for. A released tree can have its address reused, and a
        /// new node at that address is a different folder, so the identity is checked as well.
        weak var focus: DiskNode?
        let ticket: DiskChartLayoutTicket
        let layout: SunburstSnapshot
    }

    private struct TreemapEntry {
        weak var focus: DiskNode?
        let ticket: DiskChartLayoutTicket
        let cells: [TreemapSnapshot.Cell]
    }

    private static var sunburstEntry: SunburstEntry?
    private static var treemapEntry: TreemapEntry?

    fileprivate static func sunburst(focus: DiskNode, revision: Int) -> SunburstSnapshot? {
        guard let entry = sunburstEntry, entry.focus === focus,
              entry.ticket == DiskChartLayoutTicket(focus: focus, revision: revision) else { return nil }
        return entry.layout
    }

    fileprivate static func store(_ layout: SunburstSnapshot, focus: DiskNode, revision: Int) {
        sunburstEntry = SunburstEntry(focus: focus,
                                      ticket: DiskChartLayoutTicket(focus: focus, revision: revision),
                                      layout: layout)
    }

    fileprivate static func treemap(focus: DiskNode, revision: Int, size: CGSize) -> TreemapSnapshot? {
        guard let entry = treemapEntry, entry.focus === focus,
              entry.ticket == DiskChartLayoutTicket(focus: focus, revision: revision, size: size) else { return nil }
        return TreemapSnapshot(snapshotCells: entry.cells)
    }

    fileprivate static func store(_ cells: TreemapSnapshot, focus: DiskNode, revision: Int, size: CGSize) {
        treemapEntry = TreemapEntry(focus: focus,
                                   ticket: DiskChartLayoutTicket(focus: focus, revision: revision, size: size),
                                   cells: cells.cells)
    }

    /// Drops both entries. The page calls this when it closes, so a large scan tree is not kept
    /// alive by a chart that is no longer on screen.
    static func removeAll() {
        sunburstEntry = nil
        treemapEntry = nil
    }
}

// MARK: - Immutable chart snapshots

/// Immutable, value-type projection of a `DiskNode` subtree (see `DiskChartSnapshot`).
private struct DiskNodeSnapshot {
    let live: DiskNode
    let isDirectory: Bool
    let size: UInt64
    let fileCount: Int
    let name: String
    let children: [DiskNodeSnapshot]

    /// Projects `node` and its subtree. Must run on the main actor, which is the
    /// only actor that mutates a scanned tree, so the walk reads one consistent tree.
    init(projecting node: DiskNode) {
        live = node
        isDirectory = node.isDirectory
        size = node.size
        fileCount = node.fileCount
        name = node.name
        children = node.children.map { DiskNodeSnapshot(projecting: $0) }
    }
}

/// One main-actor projection of the focus subtree, handed to a detached layout task.
///
/// `DiskNode` is a mutable reference type, and `detachFromTree()` rewrites
/// `children`/`size`/`fileCount`/`parent` on the main actor. Any detached task
/// still walking the live tree races those writes. Projecting the subtree first
/// leaves the detached task reading only values it owns, so the rendered geometry
/// cannot tear against a concurrent tree edit even though both tasks run at once.
private struct DiskChartSnapshot: @unchecked Sendable {
    let focus: DiskNodeSnapshot
    /// Absolute path of the focus folder, captured on the main actor so the
    /// detached copy can be rooted there without walking live `parent` links.
    let rootPath: String
    let rootHasParent: Bool
    /// Detached copy tree rebuilt on the main actor at projection time, so the
    /// detached layout task only ever reads a tree it owns (never the live one
    /// `detachFromTree()` may be rewriting concurrently).
    let materializedRoot: DiskNode

    @MainActor init(projecting focus: DiskNode) {
        self.focus = DiskNodeSnapshot(projecting: focus)
        rootPath = focus.path
        rootHasParent = focus.parent != nil
        materializedRoot = ScanResultSnapshot.rebuildCopy(of: focus)
    }


    /// The detached copy tree in the exact `DiskNode` shape `SunburstLayout` and
    /// `TreemapLayout` consume, rooted at the captured focus path.
    ///
    /// Built once, on the main actor, inside `init(projecting:)` — never inside the
    /// detached task — so the flattening walk cannot race a concurrent tree edit.
    /// `DiskNode`'s initializer and its child/size setters are internal to the
    /// `DiskScan` module, so the copy cannot be built by mutating live nodes from
    /// the app layer. Instead the focus subtree is flattened with the same public
    /// completed-scan snapshot the cache uses, then rebuilt through that cache's
    /// own public restore path (`rebuildTree()`), which constructs fresh `DiskScan`-
    /// internal nodes rooted at the captured focus path. The copy's `path`/`parent`
    /// chains therefore mirror the live focus subtree without ever touching it, and
    /// the detached layout only reads the copy it owns. (The `#if DEBUG` demo-tree
    /// builder is intentionally not used: it does not exist in Release builds.)
    func materializedTree() -> DiskNode { materializedRoot }
}

private extension ScanResultSnapshot {
    /// Rebuilds a detached `DiskNode` copy of `focus` through the public completed-scan
    /// handoff (`ScanResult` -> `ScanResultSnapshot` -> `rebuildTree()`), rooted at
    /// `focus.path`.
    ///
    /// Must run on the main actor: `ScanResultSnapshot(result:)` flattens the live
    /// subtree, and that walk must never run concurrently with `detachFromTree()`
    /// rewriting `children`/`size`/`fileCount`/`parent` on the main actor. Only the
    /// finished copy is handed to the detached layout task, which then reads a tree
    /// it owns exclusively. Keeps the API non-optional like the cache's own
    /// empty-node fallback if the rebuild somehow yields no tree.
    @MainActor static func rebuildCopy(of focus: DiskNode) -> DiskNode {
        struct Payload: Encodable {
            let schemaVersion = 1
            let rootPath: String
            let scannedAt = Date(timeIntervalSince1970: 0)
            let elapsed: TimeInterval = 0
            let progress = ScanProgress(files: 0, directories: 0, bytes: 0, unreadableDirectories: 0)
            let root: CachedNode
        }
        func makeCached(_ node: DiskNode, remainingDepth: Int) -> CachedNode {
            let children = remainingDepth > 0
                ? node.children.map { makeCached($0, remainingDepth: remainingDepth - 1) }
                : []
            return CachedNode(name: node.name,
                              isDirectory: node.isDirectory,
                              modified: node.modified,
                              size: node.size,
                              fileCount: node.fileCount,
                              smallFilesSize: node.smallFilesSize,
                              smallFilesCount: node.smallFilesCount,
                              readError: node.readError,
                              skippedCloudOnly: node.skippedCloudOnly,
                              children: children)
        }
        // Sunburst renders up to 4 rings and Treemap up to 2 levels; 6 levels gives full headroom
        // while keeping main-actor projection fast and completely detached from live mutations.
        let payload = Payload(rootPath: focus.path, root: makeCached(focus, remainingDepth: 6))
        guard let data = try? JSONEncoder().encode(payload),
              let snapshot = try? JSONDecoder().decode(ScanResultSnapshot.self, from: data),
              let rebuilt = snapshot.rebuildTree() else {
            return focus
        }
        return rebuilt
    }
}

/// Immutable sunburst geometry derived from a snapshot tree.
///
/// `SunburstLayout` keeps live `DiskNode` references in its arcs, so arcs computed
/// off the main thread must be re-projected into values before the main actor draws
/// them. Center summary fields are captured with the snapshot for the same reason.
private struct SunburstSnapshot: Sendable {
    struct Arc: Sendable {
        let id: Int
        let name: String?
        let isDirectory: Bool
        let depth: Int
        let start: Double
        let end: Double
        let size: UInt64
        let otherCount: Int
        let branch: Int
        /// Absolute path of the live node this arc represents (nil for "other").
        let path: String?
        /// Ancestor paths (focus folder first, self last) for hover highlighting.
        let lineagePaths: [String]
    }
    let centerName: String
    let centerSize: UInt64
    let centerHasParent: Bool
    let arcs: [Arc]
    let maxDepth: Int
    private let byDepth: [[Arc]]

    init(layout: SunburstLayout, snapshot: DiskChartSnapshot? = nil) {
        centerName = layout.center.name
        centerSize = layout.center.size
        centerHasParent = snapshot?.rootHasParent ?? (layout.center.parent != nil)
        maxDepth = layout.maxDepth
        arcs = layout.arcs.map { arc in
            Arc(id: arc.id, name: arc.node?.name, isDirectory: arc.node?.isDirectory ?? false,
                depth: arc.depth, start: arc.start, end: arc.end, size: arc.size,
                otherCount: arc.otherCount, branch: arc.branch,
                path: arc.node?.path,
                lineagePaths: arc.node.map { node in
                    var chain: [String] = []
                    var current: DiskNode? = node
                    while let n = current { chain.append(n.path); current = n.parent }
                    return chain.reversed()
                } ?? [])
        }
        var grouped = Array(repeating: [Arc](), count: maxDepth + 1)
        for a in arcs where a.depth <= maxDepth { grouped[a.depth].append(a) }
        byDepth = grouped.map { $0.sorted { $0.start < $1.start } }
    }

    /// The arc at an angle fraction on a given ring, if any.
    func arc(atFraction f: Double, depth: Int) -> Arc? {
        guard depth >= 1, depth < byDepth.count else { return nil }
        let ring = byDepth[depth]
        var lo = 0, hi = ring.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let a = ring[mid]
            if f < a.start { hi = mid - 1 } else if f >= a.end { lo = mid + 1 } else { return a }
        }
        return nil
    }
}

/// Immutable treemap geometry derived from a snapshot tree.
private struct TreemapSnapshot: Sendable {
    struct Cell: Sendable {
        let id: Int
        let name: String?
        let isDirectory: Bool
        let rect: CGRect
        let depth: Int
        let size: UInt64
        let branch: Int
        let parent: Int?
        let rank: Int
        let hasHeader: Bool
        let path: String?
    }
    let cells: [Cell]

    init(snapshotCells: [Cell]) {
        self.cells = snapshotCells
    }

    init(cells: [TreemapCell]) {
        self.cells = cells.map { cell in
            Cell(id: cell.id, name: cell.node?.name, isDirectory: cell.node?.isDirectory ?? false,
                 rect: cell.rect, depth: cell.depth, size: cell.size, branch: cell.branch,
                 parent: cell.parent, rank: cell.rank, hasHeader: cell.hasHeader,
                 path: cell.node?.path)
        }
    }

    func cell(withID id: Int) -> Cell? {
        guard id >= 0, id < cells.count else { return nil }
        return cells[id]
    }

    func cell(at point: CGPoint) -> Cell? {
        cells.last { $0.rect.contains(point) }
    }
}

// MARK: - Sunburst

struct SunburstChart: View {
    let model: DiskAnalysisModel
    let focus: DiskNode

    @State private var layout: SunburstSnapshot?
    @State private var hoveredArc: Int?
    @State private var pointer: CGPoint?
    /// The folder the current layout belongs to; the zoom transition runs when it changes.
    @State private var drawnFocus: ObjectIdentifier?
    /// Four rings: deeper sunbursts get unreadably thin outer rings.
    private let maxDepth = 4

    init(model: DiskAnalysisModel, focus: DiskNode, precomputed: SunburstLayout? = nil) {
        self.model = model
        self.focus = focus
        _layout = State(initialValue: precomputed.map { SunburstSnapshot(layout: $0) })
        _drawnFocus = State(initialValue: precomputed.map { _ in ObjectIdentifier(focus) })
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let size = CGSize(width: side, height: side)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in draw(&ctx, size: size) }
                    .frame(width: side, height: side)
                    .contentShape(Circle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let p): pointer = p; updateHover(at: p, size: size)
                        case .ended: pointer = nil; hoveredArc = nil; model.hover = nil
                        }
                    }
                    .onTapGesture(coordinateSpace: .local) { p in tap(at: p, size: size) }
                    .contextMenu { contextMenu }
                    .onDrag { dragProvider() }
                TooltipLayer(model: model, point: pointer, bounds: size, total: focus.size)
            }
            .frame(width: side, height: side)
            .modifier(ZoomTransition(focus: drawnFocus, inward: model.zoomedIn))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Sunburst: \(layout?.centerName ?? focus.name), \(Fmt.bytes(Int64(clamping: layout?.centerSize ?? focus.size)))")
            .accessibilityChildren {
                ForEach(focus.children.prefix(20)) { c in Text("\(c.name) \(Fmt.bytes(Int64(clamping: c.size)))") }
            }
        }
        .task(id: TaskKey(focus: ObjectIdentifier(focus), revision: model.revision)) {
            // A folder this chart already laid out (going back up, switching chart type) draws from
            // the first frame instead of a blank canvas.
            if let cached = DiskChartLayoutCache.sunburst(focus: focus, revision: model.revision) {
                layout = cached
                drawnFocus = ObjectIdentifier(focus)
                hoveredArc = nil
                return
            }
            // Project the live subtree on this (main) actor first: the detached layout below
            // then reads only the snapshot copy, never the mutable live tree that
            // detachFromTree() may be rewriting at the same moment.
            let snapshot = DiskChartSnapshot(projecting: focus)
            let depth = maxDepth
            let revision = model.revision
            let computed = await Task.detached(priority: .userInitiated) { SunburstSnapshot(layout: SunburstLayout(center: snapshot.materializedTree(), maxDepth: depth), snapshot: snapshot) }.value
            // The person may have opened another folder while the tree was being laid out. Writing
            // this result then would draw the previous folder inside the new one.
            guard !Task.isCancelled else { return }
            DiskChartLayoutCache.store(computed, focus: focus, revision: revision)
            layout = computed
            drawnFocus = ObjectIdentifier(focus)
            hoveredArc = nil
        }
    }

    private struct TaskKey: Equatable { let focus: ObjectIdentifier; let revision: Int }

    private var hoveredNode: DiskNode? {
        guard let id = hoveredArc, let layout, id < layout.arcs.count,
              let path = layout.arcs[id].path else { return nil }
        return model.node(atPath: path)
    }

    /// Resolves a snapshot arc back to its live node (nil for aggregated "other").
    private func liveNode(for arc: SunburstSnapshot.Arc) -> DiskNode? {
        arc.path.flatMap { model.node(atPath: $0) }
    }

    private func isFlagged(_ arc: SunburstSnapshot.Arc) -> Bool {
        liveNode(for: arc).map { model.flag($0) != nil } ?? false
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        guard let layout else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let ring = min(size.width, size.height) / 2 / CGFloat(maxDepth + 1)
        let separator = Color(nsColor: .windowBackgroundColor)

        // The hovered arc and its ancestors stay bright; everything else dims.
        let hovered = hoveredArc.flatMap { id in layout.arcs.first { $0.id == id } }
        let path: Set<String> = Set(hovered?.lineagePaths ?? [])
        // When a filter is active, matching files and the folders that contain them stay
        // bright and everything else fades; matched files get an accent edge.
        let filter = model.isFileFilterActive ? model.fileFilterResult(in: focus) : nil
        func filterDim(_ arc: SunburstSnapshot.Arc) -> Bool {
            guard let filter else { return false }
            guard let live = liveNode(for: arc) else { return true }
            return arc.isDirectory
                ? !filter.containingFolders.contains(ObjectIdentifier(live))
                : !filter.matching.contains(ObjectIdentifier(live))
        }
        func filterMatch(_ arc: SunburstSnapshot.Arc) -> Bool {
            guard let filter, !arc.isDirectory, let live = liveNode(for: arc) else { return false }
            return filter.matching.contains(ObjectIdentifier(live))
        }
        func onPath(_ a: SunburstSnapshot.Arc) -> Bool {
            guard let hovered else { return true }
            if a.id == hovered.id { return true }
            guard let aPath = a.path else { return false }
            return path.contains(aPath)
        }

        for arc in layout.arcs where arc.depth <= maxDepth {
            let inner = CGFloat(arc.depth) * ring
            let outer = inner + ring
            let a0 = Angle.degrees(-90 + arc.start * 360)
            let a1 = Angle.degrees(-90 + arc.end * 360)
            var p = Path()
            p.addArc(center: center, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
            p.addArc(center: center, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
            p.closeSubpath()
            let dimmed = !onPath(arc) || filterDim(arc)
            let color = isFlagged(arc)
                ? DiskPalette.flagged(highlighted: arc.id == hoveredArc, dimmed: dimmed)
                : DiskPalette.color(branch: arc.branch, depth: arc.depth, isFile: !arc.isDirectory,
                                    highlighted: arc.id == hoveredArc, dimmed: dimmed)
            ctx.fill(p, with: .color(color))
            ctx.stroke(p, with: .color(separator), lineWidth: 1.5)
            if isFlagged(arc), onPath(arc) {
                ctx.stroke(p, with: .color(Theme.amber), lineWidth: 1.5)
            } else if filterMatch(arc) {
                ctx.stroke(p, with: .color(Theme.accent), lineWidth: 1.5)
            }
        }

        // Labels along the arc, upright, only where they fit.
        let lctx = labelContext(ctx)
        for arc in layout.arcs where arc.depth <= 3 && onPath(arc) && !filterDim(arc) {
            let mid = (arc.start + arc.end) / 2
            let radius = (CGFloat(arc.depth) + 0.5) * ring
            let arcLength = CGFloat(arc.end - arc.start) * 2 * .pi * radius
            guard arcLength > 40, ring > 20 else { continue }
            let name = arc.name ?? String(localized: "Other")
            let font = Font.mh(size: arc.depth == 1 ? 12.5 : 11, weight: .semibold)
            let isFlagged = isFlagged(arc)
            let drawCtx = isFlagged ? ctx : lctx
            guard let label = fittedLabel(drawCtx, name, font: font, width: arcLength - 14,
                                          color: isFlagged ? DiskPalette.flaggedLabel : .white) else { continue }
            let theta = Angle.degrees(-90 + mid * 360).radians
            let pos = CGPoint(x: center.x + cos(theta) * radius, y: center.y + sin(theta) * radius)
            var rotation = theta + .pi / 2
            if sin(theta) > 0 { rotation -= .pi }          // bottom half: flip so text stays upright
            var c = drawCtx
            c.translateBy(x: pos.x, y: pos.y)
            c.rotate(by: .radians(rotation))
            c.draw(label, at: .zero, anchor: .center)
        }

        // Center: the focused folder; click to go up. A narrow chart makes a small disc, so both
        // labels are drawn only when they fit inside it: an overlapping label is worse than none.
        // The labels describe the layout that is drawn, not the folder the page has moved to: while
        // a new folder is being laid out its rings are not on screen yet, and a new name over the old
        // rings would read as the wrong folder.
        let r = ring - 4
        let disc = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        ctx.fill(disc, with: .color(Palette.card))
        ctx.stroke(disc, with: .color(Palette.stroke), lineWidth: 1)
        if let title = shrinkingLabel(ctx, layout.centerName, width: 2 * r - 14, color: Palette.text, maxSize: 13) {
            ctx.draw(title, at: CGPoint(x: center.x, y: center.y - 8), anchor: .center)
        }
        if let bytes = fittedNumber(ctx, Fmt.bytes(Int64(clamping: layout.centerSize)), width: 2 * r - 12, color: Palette.textMuted) {
            ctx.draw(bytes, at: CGPoint(x: center.x, y: center.y + 8), anchor: .center)
        }
        if layout.centerHasParent, r > 34 {
            ctx.draw(Text(verbatim: "↑").font(.mh(size: 11, weight: .bold)).foregroundStyle(Palette.textFaint),
                     at: CGPoint(x: center.x, y: center.y + 26), anchor: .center)
        }
    }

    private func updateHover(at p: CGPoint, size: CGSize) {
        guard let layout, let (f, depth) = SunburstLayout.polar(p, in: size, maxDepth: maxDepth) else {
            hoveredArc = nil
            model.hover = nil
            return
        }
        if depth == 0 {
            hoveredArc = nil
            model.hover = model.hoverInfo(for: focus)
            return
        }
        let arc = layout.arc(atFraction: f, depth: depth)
        hoveredArc = arc?.id
        model.hover = arc.flatMap { model.hoverInfo(for: liveNode(for: $0), otherSize: $0.size, otherCount: $0.otherCount) }
    }

    private func tap(at p: CGPoint, size: CGSize) {
        guard let layout, let (f, depth) = SunburstLayout.polar(p, in: size, maxDepth: maxDepth) else { return }
        if depth == 0 { model.zoomOut(); return }
        guard let node = layout.arc(atFraction: f, depth: depth).flatMap({ liveNode(for: $0) }) else { return }
        // Jump straight to the clicked folder; a click on a file opens the folder that holds it.
        let target = node.isDirectory ? node : node.parent
        if let target, target !== focus { model.zoom(to: target) }
    }

    @ViewBuilder private var contextMenu: some View {
        if let node = hoveredNode { NodeMenu(model: model, node: node) }
    }

    private func dragProvider() -> NSItemProvider {
        guard let node = hoveredNode else { return NSItemProvider() }
        return NSItemProvider(object: node.url as NSURL)
    }
}

// MARK: - Treemap

struct TreemapChart: View {
    let model: DiskAnalysisModel
    let focus: DiskNode

    @State private var cells: [TreemapSnapshot.Cell] = []
    @State private var grid: TreemapSnapshot?
    @State private var hoveredCell: Int?
    @State private var pointer: CGPoint?

    /// The folder the current layout belongs to; the zoom transition runs when it changes.
    @State private var drawnFocus: ObjectIdentifier?

    init(model: DiskAnalysisModel, focus: DiskNode, precomputed: [TreemapCell] = []) {
        self.model = model
        self.focus = focus
        let projected = TreemapSnapshot(cells: precomputed)
        _cells = State(initialValue: projected.cells)
        _grid = State(initialValue: precomputed.isEmpty ? nil : projected)
        // A precomputed layout belongs to `focus`, so the zoom transition must not replay the
        // first frame as if the folder had just been opened.
        _drawnFocus = State(initialValue: precomputed.isEmpty ? nil : ObjectIdentifier(focus))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in draw(&ctx) }
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let p): pointer = p; updateHover(at: p)
                        case .ended: pointer = nil; hoveredCell = nil; model.hover = nil
                        }
                    }
                    .onTapGesture(coordinateSpace: .local) { p in open(at: p) }
                    .contextMenu { if let node = hoveredNode { NodeMenu(model: model, node: node) } }
                    .onDrag { hoveredNode.map { NSItemProvider(object: $0.url as NSURL) } ?? NSItemProvider() }
                TooltipLayer(model: model, point: pointer, bounds: geo.size, total: focus.size)
            }
            .modifier(ZoomTransition(focus: drawnFocus, inward: model.zoomedIn))
            .task(id: Key(focus: ObjectIdentifier(focus), revision: model.revision, w: Int(geo.size.width), h: Int(geo.size.height))) {
                // A folder and size this chart already drew (going back up, switching chart type)
                // draws from the first frame instead of a blank canvas.
                if let cached = DiskChartLayoutCache.treemap(focus: focus, revision: model.revision, size: geo.size) {
                    grid = cached
                    cells = cached.cells
                    drawnFocus = ObjectIdentifier(focus)
                    hoveredCell = nil
                    return
                }
                // Project the live subtree on this (main) actor first so the detached
                // layout reads only the snapshot copy, never the mutable live tree.
                let snapshot = DiskChartSnapshot(projecting: focus)
                let revision = model.revision
                let bounds = CGRect(origin: .zero, size: geo.size)
                // Anything under 0.4 % of the area joins "Other" instead of becoming confetti.
                let minArea = max(bounds.width * bounds.height * 0.004, 48)
                let computed = await Task.detached { TreemapSnapshot(cells: TreemapLayout(center: snapshot.materializedTree(), bounds: bounds, minArea: minArea).cells) }.value
                // The person may have opened another folder or resized the window while the tree
                // was being laid out; those cells would land on a chart that no longer shows them.
                guard !Task.isCancelled else { return }
                DiskChartLayoutCache.store(computed, focus: focus, revision: revision, size: geo.size)
                grid = computed
                cells = computed.cells
                drawnFocus = ObjectIdentifier(focus)
                hoveredCell = nil
            }
            .accessibilityLabel("Treemap: \(focus.name), click a block to open it")
        }
    }

    private struct Key: Equatable { let focus: ObjectIdentifier; let revision: Int; let w: Int; let h: Int }

    private var hoveredNode: DiskNode? {
        guard let id = hoveredCell, id < cells.count,
              let path = cells[id].path else { return nil }
        return model.node(atPath: path)
    }

    /// Resolves a snapshot cell back to its live node (nil for aggregated "other").
    private func liveNode(for cell: TreemapSnapshot.Cell) -> DiskNode? {
        cell.path.flatMap { model.node(atPath: $0) }
    }

    private func isFlagged(_ cell: TreemapSnapshot.Cell) -> Bool {
        liveNode(for: cell).map { model.flag($0) != nil } ?? false
    }

    /// The innermost cell under the point (nested cells come after their parent).
    private func cell(at p: CGPoint) -> TreemapSnapshot.Cell? {
        cells.last { $0.rect.contains(p) }
    }

    private func updateHover(at p: CGPoint) {
        let c = cell(at: p)
        hoveredCell = c?.id
        model.hover = c.flatMap { model.hoverInfo(for: liveNode(for: $0), otherSize: $0.size) }
    }

    /// One click opens one level: the top-level block that contains the point.
    private func open(at p: CGPoint) {
        guard let c = cell(at: p) else { return }
        let top = c.parent.map { cells[$0] } ?? c
        if let node = liveNode(for: top), node.isDirectory {
            model.zoom(to: node)
        } else if let node = liveNode(for: c) {
            model.quickLook(node)
        }
    }

    private func draw(_ ctx: inout GraphicsContext) {
        let lctx = labelContext(ctx)
        let hoveredTop = hoveredCell.flatMap { id in cells[id].parent ?? id }
        // When a filter is active, matching files and the folders that contain them stay
        // bright and everything else fades; matched files get an accent edge.
        let filter = model.isFileFilterActive ? model.fileFilterResult(in: focus) : nil
        func filterDim(_ cell: TreemapSnapshot.Cell) -> Bool {
            guard let filter else { return false }
            guard let live = liveNode(for: cell) else { return true }
            return cell.isDirectory
                ? !filter.containingFolders.contains(ObjectIdentifier(live))
                : !filter.matching.contains(ObjectIdentifier(live))
        }
        func filterMatch(_ cell: TreemapSnapshot.Cell) -> Bool {
            guard let filter, !cell.isDirectory, let live = liveNode(for: cell) else { return false }
            return filter.matching.contains(ObjectIdentifier(live))
        }
        for c in cells {
            let r = c.rect.insetBy(dx: 1, dy: 1)
            guard r.width > 1, r.height > 1 else { continue }
            let isHovered = c.id == hoveredCell
            let fdim = filterDim(c)
            let color = isFlagged(c)
                ? DiskPalette.flagged(highlighted: isHovered, dimmed: fdim)
                : DiskPalette.color(branch: c.branch, depth: c.depth, rank: c.rank,
                                    isFile: !c.isDirectory, highlighted: isHovered, dimmed: fdim)
            let shape = Path(roundedRect: r, cornerRadius: c.depth == 1 ? 6 : 4, style: .continuous)
            ctx.fill(shape, with: .color(color))
            if c.hasHeader {
                // Darker title bar for the top-level folder; its contents sit below.
                let header = Path(roundedRect: CGRect(x: r.minX, y: r.minY, width: r.width, height: 21), cornerRadius: 6, style: .continuous)
                ctx.fill(header, with: .color(.black.opacity(0.18)))
            }
            if isFlagged(c), !isHovered {
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: c.depth == 1 ? 6 : 4, style: .continuous),
                           with: .color(Theme.amber), lineWidth: 1.5)
            } else if filterMatch(c) {
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: c.depth == 1 ? 6 : 4, style: .continuous),
                           with: .color(Theme.accent), lineWidth: 1.5)
            }
            if c.id == hoveredTop && c.depth == 1 {
                ctx.stroke(shape, with: .color(.white.opacity(0.85)), lineWidth: 2)
            } else if isHovered {
                ctx.stroke(shape, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            }
            // Flagged blocks are pale: dark labels without the shadow.
            if !fdim { drawLabel(isFlagged(c) ? ctx : lctx, c, in: r) }
        }
    }

    private func drawLabel(_ ctx: GraphicsContext, _ c: TreemapSnapshot.Cell, in r: CGRect) {
        let live = liveNode(for: c)
        let name = c.name ?? String(localized: "Other")
        let size = Fmt.bytes(Int64(clamping: c.size))
        let fg: Color = isFlagged(c) ? DiskPalette.flaggedLabel : .white
        if c.hasHeader {
            guard r.width > 60 else { return }
            let sizeText = ctx.resolve(Text(size).font(.display(11.5, weight: .semibold).monospacedDigit()).foregroundStyle(fg.opacity(0.85)))
            let sw = sizeText.measure(in: CGSize(width: 400, height: 30)).width
            let title0 = model.containsFlagged(live) ? "⚠︎ " + name : name
            if let title = fittedLabel(ctx, title0, font: .system(size: 12.5, weight: .bold), width: r.width - sw - 24, color: fg) {
                ctx.draw(title, at: CGPoint(x: r.minX + 8, y: r.minY + 10.5), anchor: .leading)
            }
            ctx.draw(sizeText, at: CGPoint(x: r.maxX - 8, y: r.minY + 10.5), anchor: .trailing)
            return
        }
        // Leaf blocks: name and size, stacked, only when there is room.
        let big = c.depth == 1
        guard r.width > 54, r.height > (big ? 36 : 30) else { return }
        let nameFont = Font.mh(size: big ? 13.5 : 12, weight: .semibold)
        guard let title = fittedLabel(ctx, name, font: nameFont, width: r.width - 14, color: fg) else { return }
        ctx.draw(title, at: CGPoint(x: r.minX + 7, y: r.minY + 6), anchor: .topLeading)
        if r.height > (big ? 52 : 44) {
            ctx.draw(Text(size).font(.mh(size: big ? 12 : 11).monospacedDigit()).foregroundStyle(fg.opacity(0.82)),
                     at: CGPoint(x: r.minX + 7, y: r.minY + (big ? 25 : 22)), anchor: .topLeading)
        }
    }
}

/// Shared context menu for a node in either chart or list.
struct NodeMenu: View {
    let model: DiskAnalysisModel
    let node: DiskNode

    var body: some View {
        if node.isDirectory { Button("Open Folder") { model.zoom(to: node) } }
        Button("Add to Collector") { model.addToCollector(node) }
            .disabled(model.isShowingSavedScan)
        Button("Show in Finder") { model.revealInFinder(node) }
        Button("Quick Look") { model.quickLook(node) }
        Divider()
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.path, forType: .string)
        }
    }
}

/// When a chart has drawn a new folder, it grows in from slightly smaller (opening a folder) or
/// settles from slightly larger (going back up), so a click reads as moving in or out.
///
/// The pixel look draws in whole blocks and does not move. Reduce Motion keeps the change readable
/// with the shared fade but drops the scale, because a scale re-rasterizes the whole canvas every
/// frame and is exactly the movement that setting asks to remove.
private struct ZoomTransition: ViewModifier {
    let focus: ObjectIdentifier?
    let inward: Bool
    @State private var scale: CGFloat = 1
    @State private var opacity: Double = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the chart itself grows or shrinks. Only then is `scale` touched at all.
    static func playsMovement(reduced: Bool, isPixel: Bool) -> Bool { !reduced && !isPixel }

    /// The opacity the new folder starts from. A dip to 0.35 read as a white flash over the
    /// window background, so with movement the scale alone carries the change. Reduce Motion has
    /// no scale, and keeps a shallow cross-fade so the change still reads as one.
    static func startOpacity(reduced: Bool) -> Double { reduced ? 0.7 : 1 }

    /// The fade that accompanies the movement, or the plain cross-fade when movement is dropped.
    /// Nil in the pixel look, which cuts.
    static func animation(reduced: Bool, isPixel: Bool) -> Animation? {
        if isPixel { return nil }
        return reduced ? Motion.fade : Motion.meter(0.24, reduced: false, isPixel: false)
    }

    func body(content: Content) -> some View {
        let reduced = reduceMotion || Motion.reduced
        let isPixel = ThemeStore.shared.isPixel
        return content
            .scaleEffect(scale)
            .opacity(opacity)
            .onChange(of: focus) { old, new in
                guard old != nil, new != nil,
                      let animation = Self.animation(reduced: reduced, isPixel: isPixel) else { return }
                if Self.playsMovement(reduced: reduced, isPixel: isPixel) {
                    scale = inward ? 0.9 : 1.08
                }
                opacity = Self.startOpacity(reduced: reduced)
                withAnimation(animation) {
                    scale = 1
                    opacity = 1
                }
            }
    }
}
