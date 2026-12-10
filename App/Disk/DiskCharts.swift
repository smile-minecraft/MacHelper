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
        let layout: SunburstLayout
    }

    private struct TreemapEntry {
        weak var focus: DiskNode?
        let ticket: DiskChartLayoutTicket
        let cells: [TreemapCell]
    }

    private static var sunburstEntry: SunburstEntry?
    private static var treemapEntry: TreemapEntry?

    static func sunburst(focus: DiskNode, revision: Int) -> SunburstLayout? {
        guard let entry = sunburstEntry, entry.focus === focus,
              entry.ticket == DiskChartLayoutTicket(focus: focus, revision: revision) else { return nil }
        return entry.layout
    }

    static func store(_ layout: SunburstLayout, focus: DiskNode, revision: Int) {
        sunburstEntry = SunburstEntry(focus: focus,
                                      ticket: DiskChartLayoutTicket(focus: focus, revision: revision),
                                      layout: layout)
    }

    static func treemap(focus: DiskNode, revision: Int, size: CGSize) -> [TreemapCell]? {
        guard let entry = treemapEntry, entry.focus === focus,
              entry.ticket == DiskChartLayoutTicket(focus: focus, revision: revision, size: size) else { return nil }
        return entry.cells
    }

    static func store(_ cells: [TreemapCell], focus: DiskNode, revision: Int, size: CGSize) {
        treemapEntry = TreemapEntry(focus: focus,
                                   ticket: DiskChartLayoutTicket(focus: focus, revision: revision, size: size),
                                   cells: cells)
    }

    /// Drops both entries. The page calls this when it closes, so a large scan tree is not kept
    /// alive by a chart that is no longer on screen.
    static func removeAll() {
        sunburstEntry = nil
        treemapEntry = nil
    }
}

// MARK: - Sunburst

struct SunburstChart: View {
    let model: DiskAnalysisModel
    let focus: DiskNode

    @State private var layout: SunburstLayout?
    @State private var hoveredArc: Int?
    @State private var pointer: CGPoint?
    /// The folder the current layout belongs to; the zoom transition runs when it changes.
    @State private var drawnFocus: ObjectIdentifier?
    /// Four rings: deeper sunbursts get unreadably thin outer rings.
    private let maxDepth = 4

    init(model: DiskAnalysisModel, focus: DiskNode, precomputed: SunburstLayout? = nil) {
        self.model = model
        self.focus = focus
        _layout = State(initialValue: precomputed)
        _drawnFocus = State(initialValue: precomputed.map { ObjectIdentifier($0.center) })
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
            .accessibilityLabel("Sunburst: \(layout?.center.name ?? focus.name), \(Fmt.bytes(Int64(clamping: layout?.center.size ?? focus.size)))")
            .accessibilityChildren {
                ForEach(focus.children.prefix(20)) { c in Text("\(c.name) \(Fmt.bytes(Int64(clamping: c.size)))") }
            }
        }
        .task(id: TaskKey(focus: ObjectIdentifier(focus), revision: model.revision)) {
            // A folder this chart already laid out (going back up, switching chart type) draws from
            // the first frame instead of a blank canvas.
            if let cached = DiskChartLayoutCache.sunburst(focus: focus, revision: model.revision) {
                layout = cached
                drawnFocus = ObjectIdentifier(cached.center)
                hoveredArc = nil
                return
            }
            let f = focus
            let depth = maxDepth
            let revision = model.revision
            let computed = await Task.detached { SunburstLayout(center: f, maxDepth: depth) }.value
            // The person may have opened another folder while the tree was being laid out. Writing
            // this result then would draw the previous folder inside the new one.
            guard !Task.isCancelled else { return }
            DiskChartLayoutCache.store(computed, focus: f, revision: revision)
            layout = computed
            drawnFocus = ObjectIdentifier(f)
            hoveredArc = nil
        }
    }

    private struct TaskKey: Equatable { let focus: ObjectIdentifier; let revision: Int }

    private var hoveredNode: DiskNode? {
        guard let id = hoveredArc, let layout, id < layout.arcs.count else { return nil }
        return layout.arcs[id].node
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        guard let layout else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let ring = min(size.width, size.height) / 2 / CGFloat(maxDepth + 1)
        let separator = Color(nsColor: .windowBackgroundColor)

        // The hovered arc and its ancestors stay bright; everything else dims.
        let hovered = hoveredArc.flatMap { id in layout.arcs.first { $0.id == id } }
        let path: Set<ObjectIdentifier> = Set(hovered?.node?.lineage.map(ObjectIdentifier.init) ?? [])
        // When a filter is active, matching files and the folders that contain them stay
        // bright and everything else fades; matched files get an accent edge.
        let filter = model.isFileFilterActive ? model.fileFilterResult(in: focus) : nil
        func filterDim(_ node: DiskNode?) -> Bool {
            guard let filter else { return false }
            guard let node else { return true }
            return node.isDirectory
                ? !filter.containingFolders.contains(ObjectIdentifier(node))
                : !filter.matching.contains(ObjectIdentifier(node))
        }
        func filterMatch(_ node: DiskNode?) -> Bool {
            guard let filter, let node, !node.isDirectory else { return false }
            return filter.matching.contains(ObjectIdentifier(node))
        }
        func onPath(_ a: SunburstArc) -> Bool {
            guard let hovered else { return true }
            if a.id == hovered.id { return true }
            return a.node.map { path.contains(ObjectIdentifier($0)) } ?? false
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
            let dimmed = !onPath(arc) || filterDim(arc.node)
            let color = model.flag(arc.node) != nil
                ? DiskPalette.flagged(highlighted: arc.id == hoveredArc, dimmed: dimmed)
                : DiskPalette.color(branch: arc.branch, depth: arc.depth, isFile: !(arc.node?.isDirectory ?? true),
                                    highlighted: arc.id == hoveredArc, dimmed: dimmed)
            ctx.fill(p, with: .color(color))
            ctx.stroke(p, with: .color(separator), lineWidth: 1.5)
            if model.flag(arc.node) != nil, onPath(arc) {
                ctx.stroke(p, with: .color(Theme.amber), lineWidth: 1.5)
            } else if filterMatch(arc.node) {
                ctx.stroke(p, with: .color(Theme.accent), lineWidth: 1.5)
            }
        }

        // Labels along the arc, upright, only where they fit.
        let lctx = labelContext(ctx)
        for arc in layout.arcs where arc.depth <= 3 && onPath(arc) && !filterDim(arc.node) {
            let mid = (arc.start + arc.end) / 2
            let radius = (CGFloat(arc.depth) + 0.5) * ring
            let arcLength = CGFloat(arc.end - arc.start) * 2 * .pi * radius
            guard arcLength > 40, ring > 20 else { continue }
            let name = arc.node?.name ?? String(localized: "Other")
            let font = Font.mh(size: arc.depth == 1 ? 12.5 : 11, weight: .semibold)
            let isFlagged = model.flag(arc.node) != nil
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
        let drawn = layout.center
        let r = ring - 4
        let disc = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        ctx.fill(disc, with: .color(Palette.card))
        ctx.stroke(disc, with: .color(Palette.stroke), lineWidth: 1)
        if let title = shrinkingLabel(ctx, drawn.name, width: 2 * r - 14, color: Palette.text, maxSize: 13) {
            ctx.draw(title, at: CGPoint(x: center.x, y: center.y - 8), anchor: .center)
        }
        if let bytes = fittedNumber(ctx, Fmt.bytes(Int64(clamping: drawn.size)), width: 2 * r - 12, color: Palette.textMuted) {
            ctx.draw(bytes, at: CGPoint(x: center.x, y: center.y + 8), anchor: .center)
        }
        if drawn.parent != nil, r > 34 {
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
        model.hover = arc.flatMap { model.hoverInfo(for: $0.node, otherSize: $0.size, otherCount: $0.otherCount) }
    }

    private func tap(at p: CGPoint, size: CGSize) {
        guard let layout, let (f, depth) = SunburstLayout.polar(p, in: size, maxDepth: maxDepth) else { return }
        if depth == 0 { model.zoomOut(); return }
        guard let node = layout.arc(atFraction: f, depth: depth)?.node else { return }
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

    @State private var cells: [TreemapCell] = []
    @State private var hoveredCell: Int?
    @State private var pointer: CGPoint?

    /// The folder the current layout belongs to; the zoom transition runs when it changes.
    @State private var drawnFocus: ObjectIdentifier?

    init(model: DiskAnalysisModel, focus: DiskNode, precomputed: [TreemapCell] = []) {
        self.model = model
        self.focus = focus
        _cells = State(initialValue: precomputed)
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
                    cells = cached
                    drawnFocus = ObjectIdentifier(focus)
                    hoveredCell = nil
                    return
                }
                let f = focus
                let revision = model.revision
                let bounds = CGRect(origin: .zero, size: geo.size)
                // Anything under 0.4 % of the area joins "Other" instead of becoming confetti.
                let minArea = max(bounds.width * bounds.height * 0.004, 48)
                let computed = await Task.detached { TreemapLayout(center: f, bounds: bounds, minArea: minArea).cells }.value
                // The person may have opened another folder or resized the window while the tree
                // was being laid out; those cells would land on a chart that no longer shows them.
                guard !Task.isCancelled else { return }
                DiskChartLayoutCache.store(computed, focus: f, revision: revision, size: geo.size)
                cells = computed
                drawnFocus = ObjectIdentifier(f)
                hoveredCell = nil
            }
            .accessibilityLabel("Treemap: \(focus.name), click a block to open it")
        }
    }

    private struct Key: Equatable { let focus: ObjectIdentifier; let revision: Int; let w: Int; let h: Int }

    private var hoveredNode: DiskNode? {
        guard let id = hoveredCell, id < cells.count else { return nil }
        return cells[id].node
    }

    /// The innermost cell under the point (nested cells come after their parent).
    private func cell(at p: CGPoint) -> TreemapCell? {
        cells.last { $0.rect.contains(p) }
    }

    private func updateHover(at p: CGPoint) {
        let c = cell(at: p)
        hoveredCell = c?.id
        model.hover = c.flatMap { model.hoverInfo(for: $0.node, otherSize: $0.size) }
    }

    /// One click opens one level: the top-level block that contains the point.
    private func open(at p: CGPoint) {
        guard let c = cell(at: p) else { return }
        let top = c.parent.map { cells[$0] } ?? c
        if let node = top.node, node.isDirectory {
            model.zoom(to: node)
        } else if let node = c.node {
            model.quickLook(node)
        }
    }

    private func draw(_ ctx: inout GraphicsContext) {
        let lctx = labelContext(ctx)
        let hoveredTop = hoveredCell.flatMap { id in cells[id].parent ?? id }
        // When a filter is active, matching files and the folders that contain them stay
        // bright and everything else fades; matched files get an accent edge.
        let filter = model.isFileFilterActive ? model.fileFilterResult(in: focus) : nil
        func filterDim(_ node: DiskNode?) -> Bool {
            guard let filter else { return false }
            guard let node else { return true }
            return node.isDirectory
                ? !filter.containingFolders.contains(ObjectIdentifier(node))
                : !filter.matching.contains(ObjectIdentifier(node))
        }
        func filterMatch(_ node: DiskNode?) -> Bool {
            guard let filter, let node, !node.isDirectory else { return false }
            return filter.matching.contains(ObjectIdentifier(node))
        }
        for c in cells {
            let r = c.rect.insetBy(dx: 1, dy: 1)
            guard r.width > 1, r.height > 1 else { continue }
            let isHovered = c.id == hoveredCell
            let fdim = filterDim(c.node)
            let color = model.flag(c.node) != nil
                ? DiskPalette.flagged(highlighted: isHovered, dimmed: fdim)
                : DiskPalette.color(branch: c.branch, depth: c.depth, rank: c.rank,
                                    isFile: !(c.node?.isDirectory ?? true), highlighted: isHovered, dimmed: fdim)
            let shape = Path(roundedRect: r, cornerRadius: c.depth == 1 ? 6 : 4, style: .continuous)
            ctx.fill(shape, with: .color(color))
            if c.hasHeader {
                // Darker title bar for the top-level folder; its contents sit below.
                let header = Path(roundedRect: CGRect(x: r.minX, y: r.minY, width: r.width, height: 21), cornerRadius: 6, style: .continuous)
                ctx.fill(header, with: .color(.black.opacity(0.18)))
            }
            if model.flag(c.node) != nil, !isHovered {
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: c.depth == 1 ? 6 : 4, style: .continuous),
                           with: .color(Theme.amber), lineWidth: 1.5)
            } else if filterMatch(c.node) {
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: c.depth == 1 ? 6 : 4, style: .continuous),
                           with: .color(Theme.accent), lineWidth: 1.5)
            }
            if c.id == hoveredTop && c.depth == 1 {
                ctx.stroke(shape, with: .color(.white.opacity(0.85)), lineWidth: 2)
            } else if isHovered {
                ctx.stroke(shape, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            }
            // Flagged blocks are pale: dark labels without the shadow.
            if !fdim { drawLabel(model.flag(c.node) != nil ? ctx : lctx, c, in: r) }
        }
    }

    private func drawLabel(_ ctx: GraphicsContext, _ c: TreemapCell, in r: CGRect) {
        let name = c.node?.name ?? String(localized: "Other")
        let size = Fmt.bytes(Int64(clamping: c.size))
        let fg: Color = model.flag(c.node) != nil ? DiskPalette.flaggedLabel : .white
        if c.hasHeader {
            guard r.width > 60 else { return }
            let sizeText = ctx.resolve(Text(size).font(.display(11.5, weight: .semibold).monospacedDigit()).foregroundStyle(fg.opacity(0.85)))
            let sw = sizeText.measure(in: CGSize(width: 400, height: 30)).width
            let title0 = model.containsFlagged(c.node) ? "⚠︎ " + name : name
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
