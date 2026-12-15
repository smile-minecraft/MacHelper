import AppKit
import Diagnostics
import HelperProtocol
import Metrics
import Storage
import SwiftUI

struct OverviewView: View {
    let app: AppModel
    private var store: MonitorStore { app.store }

    var body: some View {
        page
            // The overview has no page commands; publishing an empty set withdraws the previous
            // page's, so the Actions menu and the toolbar never act on a page that is gone.
            .focusedSceneValue(\.pageCommands, PageCommands())
    }

    @ViewBuilder private var page: some View {
        // While the main window is closed or miniaturized this renders nothing, so the
        // store updates below do not re-evaluate the headline, readouts or process list.
        // The menu bar and background recording read the store directly, not this view.
        if app.hasVisibleMainWindow {
            ScrollView {
                VStack(alignment: .leading, spacing: ThemeStore.shared.isSoft ? 24 : 32) {
                    Headline(store: store, app: app)
                    Readouts(store: store, advanced: !ThemeStore.shared.isSimple)
                    if !ThemeStore.shared.isSoft {
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                    }
                    LowerColumns(app: app, store: store)
                    MachineLine()
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 32)
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onAppear { store.watchProcesses(true) }
            .onDisappear { store.watchProcesses(false) }
            .task {
                if AppSection.startup.isVisible, !ThemeStore.shared.isSimple, app.startupModel.items.isEmpty {
                    await app.startupModel.load()
                }
            }
        } else {
            Color.clear
        }
    }
}

// MARK: - Headline

/// The one bold element: a sentence that answers "is my Mac OK?", with the number that matters in it.
private struct Headline: View {
    let store: MonitorStore
    let app: AppModel
    @Environment(\.isCompactPage) private var compact

    // System reactions: cooldowns and priorities live here so the slime only reacts when
    // OverviewView decides, and the frequency setting scales every cooldown.
    @State private var systemReaction: MascotReaction?
    @State private var reactionExpiresAt: Date?
    @State private var lastShown: [MascotReaction: Date] = [:]
    @State private var previousHealthLevel: HealthScore.Level?
    @State private var previousHealthValue: Int?
    @State private var previousHelperEnabled: Bool?
    @State private var previousCharging = false
    @State private var previousOptimizePhase: OptimizeModel.Phase = .idle

    private struct Verdict {
        let sentence: String
        /// The part of the sentence drawn in the level color.
        let value: String?
        let level: StatusLevel
        var action: (LocalizedStringKey, AppSection)?
    }

    private var verdict: Verdict {
        let free = store.disk.map { Fmt.bytes($0.availableBytes) }
        if let t = store.cpuCelsius, t >= 95 {
            let v = Fmt.celsius(t)
            return Verdict(sentence: String(localized: "Your Mac is running hot at \(v)"), value: v, level: .critical,
                           action: action(ThemeStore.shared.isSimple ? "Check Health" : "Open Monitor",
                                          ThemeStore.shared.isSimple ? .health : .monitor))
        }
        if store.memory?.pressure == .critical {
            return Verdict(sentence: String(localized: "Memory is running out"), value: nil, level: .critical, action: action("Check Health", .health))
        }
        let diskLevel = store.diskFreeBytes.map { DiskSpaceLevels.level(freeBytes: Double($0)) }
        if diskLevel == .critical, let free {
            return Verdict(sentence: String(localized: "The disk is almost full, \(free) left"), value: free, level: .critical,
                           action: action("Free Up Space", .optimize))
        }
        if diskLevel == .low, let free {
            return Verdict(sentence: String(localized: "Your Mac runs smoothly, \(free) of space left"), value: free, level: .attention,
                           action: action("Free Up Space", .optimize))
        }
        if store.memory?.pressure == .warning {
            return Verdict(sentence: String(localized: "Memory is getting tight"), value: nil, level: .attention, action: action("Check Health", .health))
        }
        return Verdict(sentence: String(localized: "Your Mac runs smoothly"), value: nil, level: .good)
    }

    /// A suggested action is only useful when its page can actually be opened.
    private func action(_ title: LocalizedStringKey, _ section: AppSection) -> (LocalizedStringKey, AppSection)? {
        section.isVisible ? (title, section) : nil
    }

    /// The line under the sentence: how long the Mac has been up.
    private var detail: String {
        String(localized: "Up for \(Host.uptime) without a restart.")
    }

    /// The mascot's color is the worst of temperature, memory and free space (CPU spikes are too
    /// brief to recolor it); it holds up a sign toward the suggested action.
    private var mood: SlimeMascot.Mood {
        let levels = [StatusRules.temperature(store.cpuCelsius)?.level, StatusRules.memory(store.memory)?.level,
                      StatusRules.disk(freeBytes: store.diskFreeBytes)?.level, verdict.level].compactMap { $0 }
        var m = SlimeMascot.Mood(level: levels.max() ?? .good, holdsSign: verdict.action != nil)
        m.sleepy = m.level == .good && !m.holdsSign && (store.cpu?.total ?? 1) < 0.05
        m.reaction = activeSystemReaction
        return m
    }

    private var activeSystemReaction: MascotReaction? {
        guard let reaction = systemReaction else { return nil }
        if reaction.isSustained { return reaction }
        if let expires = reactionExpiresAt { return Date() < expires ? reaction : nil }
        return reaction
    }

    /// Sustained conditions (CPU, memory, disk, temperature, battery), most urgent first.
    private var sustainedCandidate: MascotReaction? {
        var candidates: [MascotReaction] = []
        if let t = store.cpuCelsius, t >= 95 { candidates.append(.tempHot) }
        if (store.cpu?.total ?? 0) >= 0.85 { candidates.append(.cpuHigh) }
        if store.memory != nil, store.memory?.pressure != .normal { candidates.append(.memoryTight) }
        if let free = store.diskFreeBytes, DiskSpaceLevels.level(freeBytes: Double(free)) != .healthy { candidates.append(.diskLow) }
        if let battery = store.battery, battery.charge <= 0.2, !battery.isCharging { candidates.append(.batteryLow) }
        return candidates.max { $0.priority < $1.priority }
    }

    private func isSustainedSatisfied(_ reaction: MascotReaction) -> Bool {
        switch reaction {
        case .cpuHigh: (store.cpu?.total ?? 0) >= 0.85
        case .memoryTight: store.memory != nil && store.memory?.pressure != .normal
        case .diskLow: store.diskFreeBytes.map { DiskSpaceLevels.level(freeBytes: Double($0)) } != .healthy
        case .tempHot: (store.cpuCelsius ?? 0) >= 95
        case .batteryLow: store.battery.map { $0.charge <= 0.2 && !$0.isCharging } ?? false
        default: false
        }
    }

    private func consider(_ reaction: MascotReaction) {
        // OverviewView already unmounts this view while the window is hidden; this guard
        // keeps any reaction from starting if it is ever reached without the window on screen.
        guard app.hasVisibleMainWindow else { return }
        let now = Date()
        let multiplier = MascotSettingsStore.shared.frequency.cooldownMultiplier
        if let last = lastShown[reaction], now.timeIntervalSince(last) < reaction.cooldownSeconds * multiplier { return }
        if let current = systemReaction, current != reaction {
            if current.isSustained, current.priority >= reaction.priority { return }
            if !current.isSustained, let expires = reactionExpiresAt, now < expires, current.priority > reaction.priority { return }
        }
        systemReaction = reaction
        lastShown[reaction] = now
        reactionExpiresAt = reaction.isSustained ? nil : now.addingTimeInterval(Double(reaction.durationFrames) / 8.0)
    }

    private func evaluateSustained() {
        guard app.hasVisibleMainWindow else { return }
        if let current = systemReaction, current.isSustained, !isSustainedSatisfied(current) {
            systemReaction = nil
            reactionExpiresAt = nil
        }
        if let candidate = sustainedCandidate {
            if systemReaction != candidate {
                if let current = systemReaction, !current.isSustained {
                    consider(candidate)
                } else {
                    systemReaction = candidate
                    lastShown[candidate] = Date()
                    reactionExpiresAt = nil
                }
            }
        } else if let current = systemReaction, current.isSustained {
            systemReaction = nil
            reactionExpiresAt = nil
        }
    }

    var body: some View {
        let v = verdict
        layout(v)
            .onAppear {
                let initialScore = app.healthModel.score(store: store)
                previousHealthLevel = initialScore?.level
                previousHealthValue = initialScore?.value
                previousHelperEnabled = HelperClient.shared.status == .enabled
                previousCharging = store.battery?.isCharging ?? false
                previousOptimizePhase = app.optimizeModel.phase
                evaluateSustained()
            }
            .onChange(of: store.cpu?.total) { _, _ in evaluateSustained() }
            .onChange(of: store.memory?.pressure) { _, _ in evaluateSustained() }
            .onChange(of: store.cpuCelsius) { _, _ in evaluateSustained() }
            .onChange(of: store.diskFreeBytes) { _, _ in evaluateSustained() }
            .onChange(of: store.battery?.charge) { _, _ in evaluateSustained() }
            .onChange(of: store.battery?.isCharging) { _, isCharging in
                let charging = isCharging ?? false
                if charging && !previousCharging { consider(.batteryCharging) }
                previousCharging = charging
                evaluateSustained()
            }
            .onChange(of: app.optimizeModel.phase) { _, phase in
                if phase == .finished && previousOptimizePhase != .finished { consider(.cleanupFinished) }
                previousOptimizePhase = phase
            }
            .onChange(of: app.healthModel.score(store: store)?.value) { _, value in
                let newScore = app.healthModel.score(store: store)
                if let oldLevel = previousHealthLevel, let newLevel = newScore?.level, newLevel != oldLevel {
                    consider(newLevel > oldLevel ? .healthWorsened : .healthImproved)
                } else if let oldValue = previousHealthValue, let newValue = value, newValue - oldValue >= 5 {
                    consider(.healthImproved)
                } else if let oldValue = previousHealthValue, let newValue = value, oldValue - newValue >= 5 {
                    consider(.healthWorsened)
                }
                previousHealthLevel = newScore?.level
                previousHealthValue = value
            }
            .task {
                if previousHelperEnabled == nil { previousHelperEnabled = HelperClient.shared.status == .enabled }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    let enabled = HelperClient.shared.status == .enabled
                    if let previous = previousHelperEnabled, previous != enabled {
                        consider(enabled ? .helperConnected : .helperDisconnected)
                    }
                    previousHelperEnabled = enabled
                }
            }
    }

    private func styled(_ v: Verdict) -> AttributedString {
        var a = AttributedString(v.sentence)
        if let value = v.value, let r = a.range(of: value) { a[r].foregroundColor = v.level.color }
        return a
    }

    /// The mascot, the sentence and the two things to the right of them. Half a screen is too
    /// narrow for that one row, so there the score and the suggested action move below the
    /// sentence instead of squeezing it into three lines.
    @ViewBuilder private func layout(_ v: Verdict) -> some View {
        if compact {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 20) {
                    mascot
                    sentence(v)
                }
                HStack(spacing: 16) { trailing(v) }
            }
        } else {
            HStack(alignment: .center, spacing: 24) {
                mascot
                sentence(v)
                Spacer(minLength: 16)
                trailing(v)
            }
        }
    }

    private var mascot: some View {
        SlimeMascot(mood: mood, cell: 4, frequency: MascotSettingsStore.shared.frequency)
    }

    private func sentence(_ v: Verdict) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(styled(v)).font(.display(34, weight: .semibold)).foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.mh(size: 14)).foregroundStyle(Palette.textMuted)
        }
    }

    @ViewBuilder private func trailing(_ v: Verdict) -> some View {
        if AppSection.health.isVisible, let score = app.healthModel.score(store: store) {
            HealthScoreBadge(score: score) { app.show(.health) }
        }
        if let (title, section) = v.action {
            Button { app.show(section) } label: { Text(title) }
                .buttonStyle(PrimaryButtonStyle())
        }
    }
}

// MARK: - Readouts

/// A row of instrument readouts: label, big number in the state color, and a quiet trend line.
private struct Readouts: View {
    let store: MonitorStore
    let advanced: Bool
    @Environment(\.isCompactPage) private var compact

    var body: some View {
        let soft = ThemeStore.shared.isSoft
        if compact {
            // Two columns: a readout needs about 180 pt for its label, number and trend line.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: soft ? 16 : 20, alignment: .top), count: 2),
                      alignment: .leading, spacing: soft ? 16 : 20) {
                basic
                if advanced { extra }
            }
        } else {
            VStack(alignment: .leading, spacing: soft ? 16 : 28) {
                HStack(alignment: .top, spacing: soft ? 16 : 32) { basic }
                    .fixedSize(horizontal: false, vertical: true)
                if advanced {
                    HStack(alignment: .top, spacing: soft ? 16 : 32) { extra }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var basic: some View {
        MetricReadout(store: store, key: .cpu, title: "CPU") { s in
            Readout(title: "CPU", value: Fmt.percent(s.cpu?.total), reading: StatusRules.cpu(s.cpu?.total),
                    series: s.history.thinnedValues(key: .cpu, seconds: 300, limit: 60), maxValue: 1)
        }
        MetricReadout(store: store, key: .memory, title: "Memory") { s in
            Readout(title: "Memory", value: Fmt.percent(s.memoryFraction), reading: StatusRules.memory(s.memory),
                    series: s.history.thinnedValues(key: .memory, seconds: 300, limit: 60), maxValue: 1)
        }
        MetricReadout(store: store, key: .temperature, title: "Temperature") { s in
            Readout(title: "Temperature", value: Fmt.celsius(s.cpuCelsius), reading: StatusRules.temperature(s.cpuCelsius),
                    series: s.history.thinnedValues(key: .temperature, seconds: 300, limit: 60), maxValue: nil)
        }
        MetricReadout(store: store, key: nil, title: "Free space") { s in
            Readout(title: "Free space", value: s.disk.map { Fmt.bytes($0.availableBytes) } ?? "–",
                    reading: StatusRules.disk(freeBytes: s.diskFreeBytes), series: nil, maxValue: nil,
                    bar: s.diskFreeFraction.map { 1 - $0 })
        }
    }

    @ViewBuilder private var extra: some View {
        MetricReadout(store: store, key: .gpu, title: "GPU") { s in
            Readout(title: "GPU", value: Fmt.percent(s.gpu?.utilization),
                    reading: StatusRules.fraction(s.gpu?.utilization).map { Reading(level: $0, word: "") },
                    series: s.history.thinnedValues(key: .gpu, seconds: 300, limit: 60), maxValue: 1)
        }
        MetricReadout(store: store, key: .netIn, title: "Network") { s in
            Readout(title: "Network", value: s.network.map { "\(Fmt.rate($0.inBytesPerSecond))/s" } ?? "–",
                    reading: nil, series: s.history.thinnedValues(key: .netIn, seconds: 300, limit: 60), maxValue: nil, note: s.network.map { String(localized: "Upload \(Fmt.rate($0.outBytesPerSecond))/s") })
        }
        MetricReadout(store: store, key: .power, title: "Power") { s in
            Readout(title: "Power", value: Fmt.watts(s.power?.systemWatts ?? s.power?.gpuWatts), reading: nil,
                    series: s.history.thinnedValues(key: .power, seconds: 300, limit: 60), maxValue: nil)
        }
        MetricReadout(store: store, key: .fan, title: "Fans") { s in
            Readout(title: "Fans", value: s.fans.first.map { "\(Fmt.rpm($0.actualRPM)) rpm" } ?? "–", reading: nil,
                    series: s.history.thinnedValues(key: .fan, seconds: 300, limit: 60), maxValue: s.fans.first?.maxRPM)
        }
    }
}

/// One instrument readout. Reads only its own series and metric, so a sample for another
/// module does not rebuild this card.
private struct MetricReadout<Content: View>: View {
    let store: MonitorStore
    let key: SeriesKey?
    let title: String
    @ViewBuilder let content: (MonitorStore) -> Content

    var body: some View {
        Group {
            _ = key
            content(store)
        }
        .accessibilityIdentifier(title)
    }
}

private struct Readout: View {
    let title: LocalizedStringKey
    let value: String
    let reading: Reading?
    let series: [Double]?
    let maxValue: Double?
    var bar: Double? = nil
    var note: String? = nil

    var body: some View {
        let level = reading?.level ?? .good
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title).font(.mh(size: 12.5, weight: .medium)).foregroundStyle(Palette.textMuted).lineLimit(1)
                if let word = reading?.word, !word.isEmpty {
                    Text(word).font(.mh(size: 12.5)).foregroundStyle(level == .good ? Palette.textFaint : level.color)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            // No rolling digits here: these change every second, and SwiftUI draws the numeric text
            // transition (with its blur) on the CPU, which cost about 30 % CPU for the nine readouts.
            Text(value).font(.display(30, weight: .medium).monospacedDigit()).foregroundStyle(level.color)
                .lineLimit(1).minimumScaleFactor(0.6)
            Group {
                if let bar {
                    Meter(fraction: bar, color: level == .good ? Palette.textMuted : level.color)
                } else {
                    AreaSparkline(values: recent, maxValue: maxValue, color: level == .good ? Palette.textFaint : level.color, lineWidth: 1.2)
                        .equatable()
                }
            }
            .frame(height: bar == nil ? 24 : 8)
            .padding(.top, bar == nil ? 0 : 8)
            if let note { Text(note).font(.mh(size: 11.5)).foregroundStyle(Palette.textFaint) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .softCard(padding: 14, fillHeight: true)
        .accessibilityElement(children: .combine)
    }

    /// Already-thinned values from the shared history sampler (at most 60 points).
    private var recent: [Double] { series ?? [] }
}

// MARK: - Lower columns

/// The two cards under the readouts: the busiest apps (or the tools, in simple mode) and what
/// needs attention. Half a screen stacks them instead of halving both.
private struct LowerColumns: View {
    let app: AppModel
    let store: MonitorStore
    @Environment(\.isCompactPage) private var compact

    var body: some View {
        let soft = ThemeStore.shared.isSoft
        let layout = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: soft ? 20 : 28))
            : AnyLayout(HStackLayout(alignment: .top, spacing: soft ? 20 : 40))
        layout {
            first
                .softCard(padding: 16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            ToDoList(app: app)
                .softCard(padding: 16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var first: some View {
        if ThemeStore.shared.isSimple {
            CommonTools(app: app)
        } else {
            BusiestApps(store: store)
        }
    }
}

private struct BusiestApps: View {
    let store: MonitorStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Busiest apps").font(Theme.heading).foregroundStyle(Palette.text)
            ProcessTable(items: Array((store.processes?.byCPU ?? []).prefix(6)), sort: .cpu)
        }
    }
}

private struct CommonTools: View {
    let app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tools").font(Theme.heading).foregroundStyle(Palette.text).padding(.bottom, 8)
            if AppSection.optimize.isVisible { tool(.optimize, "Free up space safely. You see everything before it’s cleaned.") }
            if AppSection.health.isVisible { tool(.health, "Find out what’s slowing your Mac down.") }
            if AppSection.disk.isVisible { tool(.disk, "See what takes up the most space.") }
            if AppSection.uninstall.isVisible { tool(.uninstall, "Remove apps completely, leftovers included.") }
        }
    }

    private func tool(_ s: AppSection, _ text: LocalizedStringKey) -> some View {
        Button { app.show(s) } label: {
            HStack(spacing: 12) {
                PixelIcon(name: s.icon, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.mh(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(text).font(.mh(size: 12)).foregroundStyle(Palette.textMuted)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8).padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowHoverStyle())
    }
}

/// What needs the person's attention, each with the action that fixes it. Empty is good news.
private struct ToDoList: View {
    let app: AppModel
    private var store: MonitorStore { app.store }

    private struct Item: Identifiable {
        let id: String
        let text: String
        let level: StatusLevel
        let action: LocalizedStringKey
        let section: AppSection
    }

    private var items: [Item] {
        var out: [Item] = []
        if let d = store.disk, let level = store.diskFreeBytes.map({ DiskSpaceLevels.level(freeBytes: Double($0)) }), level != .healthy {
            out.append(Item(id: "disk", text: String(localized: "Only \(Fmt.bytes(d.availableBytes)) of space is left."),
                            level: level == .critical ? .critical : .attention, action: "Free Up Space", section: .optimize))
        }
        if let p = store.memory?.pressure, p != .normal {
            out.append(Item(id: "memory", text: String(localized: "Memory is tight; quitting unused apps helps."),
                            level: p == .critical ? .critical : .attention, action: "Check Health", section: .health))
        }
        if let t = store.cpuCelsius, t >= 85 {
            out.append(Item(id: "temp", text: String(localized: "The CPU is at \(Fmt.celsius(t))."),
                            level: t >= 95 ? .critical : .attention, action: "Check Health", section: .health))
        }
        if AppSection.startup.isVisible {
            let broken = app.startupModel.items.filter(\.programMissing).count
            if broken > 0, !ThemeStore.shared.isSimple {
                out.append(Item(id: "startup", text: String(localized: "\(broken) startup items point to programs that no longer exist."),
                                level: .attention, action: "Review Startup Items", section: .startup))
            }
        }
        return out.filter { $0.section.isVisible }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Needs your attention").font(Theme.heading).foregroundStyle(Palette.text)
            let items = items
            if items.isEmpty {
                Text("Nothing right now.").font(.mh(size: 13)).foregroundStyle(Palette.textMuted)
                    .transition(Motion.swap)
            }
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(item.level.color).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    Text(item.text).font(.mh(size: 13)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { app.show(item.section) } label: {
                        Text(item.action).font(.mh(size: 13, weight: .medium)).underline().foregroundStyle(Palette.text)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)
                .transition(Motion.swap)
            }
        }
        // Items come and go as readings cross a threshold: they fade in place instead of popping.
        .animatesStates(items.map(\.id))
    }
}

/// The machine, quietly, at the bottom.
private struct MachineLine: View {
    var body: some View {
        HStack(spacing: 18) {
            Text(Host.modelName)
            Text(Host.osVersion)
            Text("Up \(Host.uptime)")
        }
        .font(.mh(size: 11.5)).foregroundStyle(Palette.textFaint)
    }
}

/// The one filled button: ink on light, light on dark (the instrument's only "accent").
struct PrimaryButtonStyle: ButtonStyle {
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, large: large)
    }

    private struct Content: View {
        let configuration: Configuration
        let large: Bool
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let fill = Theme.accent
            let soft = ThemeStore.shared.isSoft
            configuration.label
                .font(.mh(size: large ? 14 : 13, weight: .semibold))
                .foregroundStyle(fill.isDarkForeground(in: colorScheme) ? Color.white : Color.black)
                .padding(.horizontal, large ? 22 : 16).padding(.vertical, large ? 10 : 8)
                // Liquid Glass tinted with the accent; it brightens under the pointer by itself.
                .glassSurface(in: Capsule(style: .continuous), tint: fill, interactive: true) { label in
                    if soft {
                        let shape = SurfaceShape(cornerRadius: large ? 13 : 11, style: .continuous)
                        label.background {
                            if configuration.isPressed {
                                SoftSurface.recessed(shape, fill: fill.opacity(0.92), depth: .pressed)
                            } else {
                                SoftSurface.raised(shape, fill: fill, elevation: .control)
                            }
                        }
                    } else {
                        label.background(fill.opacity(configuration.isPressed ? 0.8 : 1), in: SurfaceShape(cornerRadius: 8))
                    }
                }
                .scaleEffect(configuration.isPressed ? (soft ? 0.985 : 0.97) : 1)
                .animation(Motion.press, value: configuration.isPressed)
        }
    }
}

struct PixelButtonStyle: ButtonStyle {
    var color: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, color: color)
    }

    private struct Content: View {
        let configuration: Configuration
        let color: Color
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        /// The 3 pt block: the shadow peeks out below at rest, and the label drops into it when
        /// pressed. With Reduce Motion neither moves — the press is then a colour-only state.
        private var shadowOffset: CGFloat { reduceMotion || configuration.isPressed ? 0 : 3 }
        private var labelOffset: CGFloat { reduceMotion ? 0 : (configuration.isPressed ? 3 : 0) }

        var body: some View {
            let shape = SurfaceShape(cornerRadius: 6)
            configuration.label
                .foregroundStyle(color.isDarkForeground(in: colorScheme) ? Color.white : Color.black)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(shape.fill(color))
                .background(shape.fill(Color.black.opacity(0.35)).offset(y: shadowOffset))
                .offset(y: labelOffset)
                .animation(Motion.pixelPress, value: configuration.isPressed)
        }
    }
}

extension Color {
    /// Whether white text reads better than black on this color in the given color scheme.
    /// Dynamic colors (themes that follow system light / dark mode) are resolved against
    /// `colorScheme` rather than the ambient drawing appearance, which may not match the view.
    func isDarkForeground(in colorScheme: ColorScheme) -> Bool {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        var isDark = false
        let evaluate = {
            let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
            let l = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
            isDark = l < 0.55
        }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(evaluate)
        } else {
            evaluate()
        }
        return isDark
    }
}

enum Host {
    static let modelName: String = {
        if DemoData.snapshot { return DemoData.demoModelName }
        let model = sysctl("hw.model"), chip = sysctl("machdep.cpu.brand_string")
        return chip.isEmpty ? model : "\(chip) (\(model))"
    }()

    private static func sysctl(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buf, &size, nil, 0)
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static let osVersion: String = {
        if DemoData.snapshot { return DemoData.demoOSVersion }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)"
    }()

    static var uptime: String {
        Duration.seconds(DemoData.snapshot ? DemoData.demoUptime : ProcessInfo.processInfo.systemUptime)
            .formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
    }
}

/// Row highlight on hover, slight shrink on press.
struct RowHoverStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hover ? Palette.inset.opacity(0.6) : .clear)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(Motion.hover, value: hover)
            .animation(Motion.press, value: configuration.isPressed)
            .onHover { hover = $0 }
    }
}

/// Lifts a card slightly on hover and press.
struct HoverCardButtonStyle: ButtonStyle {
    var accent: Color
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(SurfaceShape(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(accent.opacity(hovering ? 0.55 : 0), lineWidth: 1.5))
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(Motion.hover, value: hovering)
            .animation(Motion.press, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

// MARK: - Processes

struct TopProcesses: View {
    let store: MonitorStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Processes").font(Theme.heading).foregroundStyle(Palette.text)
            HairlinePanel(columns: 2, minColumnWidth: 360) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Top processes by CPU").font(Theme.label).foregroundStyle(Palette.textMuted)
                    ProcessTable(items: Array((store.processes?.byCPU ?? []).prefix(8)), sort: .cpu)
                }
                .padding(16)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Top processes by memory").font(Theme.label).foregroundStyle(Palette.textMuted)
                    ProcessTable(items: Array((store.processes?.byMemory ?? []).prefix(8)), sort: .memory)
                }
                .padding(16)
            }
        }
    }
}

/// App icons for processes, cached (NSWorkspace icon lookups are not free).
@MainActor
enum ProcessIcon {
    private static var cache: [String: NSImage] = [:]
    static func icon(for p: ProcessUsage) -> NSImage { icon(appPath: p.appPath) }
    static func icon(for p: GPUProcessUsage) -> NSImage { icon(appPath: p.appPath) }

    static func icon(appPath: String?) -> NSImage {
        let key = appPath ?? "exec"
        if let i = cache[key] { return i }
        let i = appPath.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: .unixExecutable)
        cache[key] = i
        return i
    }
}

// MARK: - Health score

extension HealthScore.Level {
    var status: StatusLevel {
        switch self {
        case .good: .good
        case .attention: .attention
        case .critical: .critical
        }
    }
}

/// The health score inside a ring filled to the score, green when good, yellow or red when not.
struct HealthScoreRing: View {
    let score: HealthScore
    var size: CGFloat = 92
    var lineWidth: CGFloat = 8
    @Environment(\.animatesReadings) private var animatesReadings

    var color: Color {
        switch score.level {
        case .good: Theme.mint
        case .attention: Theme.amber
        case .critical: Theme.rose
        }
    }

    var body: some View {
        let fraction = Double(score.value) / 100
        ZStack {
            if ThemeStore.shared.isPixel {
                PixelRing(fraction: fraction, color: color, track: Palette.inset, lineWidth: lineWidth)
            } else if ThemeStore.shared.isSoft {
                Circle().stroke(SoftSurface.ringTrackStyle, lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.001))
                    .stroke(color, style: StrokeStyle(lineWidth: max(lineWidth - 2, 4), lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.28), radius: 2, y: 1)
                    .animation(animatesReadings ? Motion.meter(0.6) : nil, value: fraction)
            } else {
                Circle().stroke(Palette.inset, lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.001))
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(animatesReadings ? Motion.meter(0.6) : nil, value: fraction)
            }
            Text(verbatim: "\(score.value)")
                .font(.display(size * 0.36, weight: .bold).monospacedDigit())
                .foregroundStyle(Palette.text)
                .contentTransition(animatesReadings && Motion.meter(0.3) != nil ? .numericText(value: Double(score.value)) : .identity)
                .animation(animatesReadings ? Motion.meter(0.3) : nil, value: score.value)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Health score"))
        .accessibilityValue(Text(verbatim: "\(score.value)"))
    }
}

/// The health score next to the headline; opens Health Check, which lists what lowers it.
struct HealthScoreBadge: View {
    let score: HealthScore
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                HealthScoreRing(score: score)
                Text("Health score").font(.mhCaption).foregroundStyle(hovering ? Palette.text : Palette.textMuted)
                    .animation(Motion.hover, value: hovering)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(score.deductions.isEmpty ? String(localized: "Nothing lowers the score.")
              : score.deductions.map { "−\($0.points)  \($0.title)" }.joined(separator: "\n"))
    }
}
