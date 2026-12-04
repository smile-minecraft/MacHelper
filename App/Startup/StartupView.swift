import CleanEngine
import SwiftUI

struct StartupView: View {
    @Bindable var model: StartupModel
    @State private var removing: StartupItem?
    @State private var disablingDaemon: StartupItem?
    @State private var selectedID: StartupItem.ID?
    /// Half a screen stacks the tab filters and narrows the item list.
    @Environment(\.isCompactPage) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the pane under the header shows. One value for the three states, so the pane is
    /// asked to animate once per real change instead of two overlapping implicit animations
    /// (tab, loading) fighting over the same subtree.
    enum Pane: Equatable {
        case background
        case loading
        case items
    }

    private var pane: Pane {
        if model.tab == .background { return .background }
        if model.loading && model.items.isEmpty { return .loading }
        return .items
    }

    /// The pane change is a whole page's content being replaced: `pageIn`, whose outgoing state
    /// leaves at once so two heavy panes (a list of hundreds of items, the background list) are
    /// never composited on top of each other. Reduce Motion keeps the plain fade.
    static func paneKind(reduced: Bool) -> Motion.TransitionKind { Motion.pageInKind(reduced: reduced) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                // The group is always on screen, so it is the one that owns the transaction that
                // plays the pane replace.
                Group {
                    switch pane {
                    case .background:
                        BackgroundItemsList(model: model)
                    case .loading:
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .items:
                        // Two panes: a compact list on the left, everything about the selected item on the right.
                        HStack(spacing: 0) {
                            List(selection: $selectedID) {
                                ForEach(StartupItem.Scope.allCases, id: \.self) { scope in
                                    let group = model.visible.filter { $0.scope == scope }
                                    if !group.isEmpty {
                                        Section {
                                            ForEach(group) { item in compactRow(item).tag(item.id) }
                                        } header: {
                                            Text(scope.title).font(.mh(size: 12, weight: .semibold)).foregroundStyle(Palette.textMuted)
                                        }
                                    }
                                }
                            }
                            .scrollContentBackground(.hidden)
                            // Delete does what the row's own control does, after the same confirmation.
                            .onDeleteCommand { deleteSelected() }
                            .frame(minWidth: 200, idealWidth: 300, maxWidth: 440)
                            Rectangle().fill(Palette.hairline).frame(width: 1)
                            Group {
                                if let item = model.items.first(where: { $0.id == selectedID }) {
                                    detail(item)
                                } else {
                                    Text("Select an item to see what it runs and when.")
                                        .font(.mhCallout).foregroundStyle(Palette.textMuted)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .transition(Self.paneKind(reduced: reduceMotion || Motion.reduced).anyTransition)
            }
            .frame(maxHeight: .infinity)
            // The tab and the first load end in different panes, but they are the same replacement:
            // one animation keyed on the pane, so a refresh that finishes while the tab changes
            // does not animate twice. `animatesStateChanges`, so Reduce Motion still cross-fades
            // the panes rather than cutting between them.
            .animatesStateChanges(pane)
            .actionBar {
                if let m = model.message { Text(m).font(.mhCaption).foregroundStyle(Theme.orange).lineLimit(2) }
                Spacer(minLength: 8)
                Text("Background items that apps register themselves are managed in Login Items.")
                    .font(.mhCaption).foregroundStyle(Palette.textMuted)
                Button("Open Login Items") { model.openLoginItems() }
            }
        }
        .task { await model.load() }
        .task(id: model.tab) { if model.tab == .background && model.backgroundGroups.isEmpty { await model.loadBackground() } }
        // The search sits in the window toolbar (⌘F); the list reload sits beside it.
        .searchable(text: $model.search, placement: .toolbar, prompt: Text("Search"))
        .focusedSceneValue(\.pageCommands, PageCommands(refresh: PageCommand(id: "refresh", title: "Refresh",
                                                                            systemImage: "arrow.clockwise",
                                                                            isEnabled: !model.refreshing) {
            Task { if model.tab == .launchd { await model.load(forceRefresh: true) } else { await model.loadBackground(forceRefresh: true) } }
        }).withSearch())
        .confirmationDialog("Remove \(removing?.label ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Stop and Move to Trash", role: .destructive) {
                if let item = removing { Task { await model.remove(item) } }
            }
        } message: {
            Text("The job is stopped and its plist goes to the Trash. The app that installed it may add it again.")
        }
        .confirmationDialog("Disable \(disablingDaemon?.label ?? "")?", isPresented: Binding(get: { disablingDaemon != nil }, set: { if !$0 { disablingDaemon = nil } }),
                            titleVisibility: .visible) {
            Button("Disable") {
                if let item = disablingDaemon { Task { await model.setEnabled(item, false) } }
            }
        } message: {
            Text("This system daemon is stopped for all users and won’t start again until you enable it here. The app that installed it may stop working properly (for example its updater, VPN or network helper). The plist isn’t changed or removed.")
        }
    }

    /// The tab switch and its filter. Half a screen keeps the long filter label on its own
    /// line under the tab switch instead of pushing the refresh spinner out of the window.
    @ViewBuilder private var header: some View {
        if compact {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    viewPicker
                    Spacer()
                    refreshingHint
                }
                filterToggle
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            // The tab switch replaces the filter beside it; cross-fade the new one in place so the
            // header does not widen and narrow in a single frame. One key for the tab and the
            // refresh spinner, so the two never run over the header at once.
            .animatesStateChanges(headerChangeKey)
        } else {
            HStack(spacing: 10) {
                viewPicker
                filterToggle
                Spacer()
                refreshingHint
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            .animatesStateChanges(headerChangeKey)
        }
    }

    /// What the header's two conditional views show, so one change is one animation.
    private var headerChangeKey: String { "\(model.tab)|\(model.refreshing)" }

    private var viewPicker: some View {
        Picker("View", selection: $model.tab) {
            Text("Launch Agents").tag(StartupModel.Tab.launchd)
            Text("Login & Background Items").tag(StartupModel.Tab.background)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    @ViewBuilder private var filterToggle: some View {
        // The group is always on screen, so it is the one that owns the transaction that plays the
        // replace of one filter with the other when the tab changes.
        Group {
            if model.tab == .launchd {
                Toggle("Only items whose program is missing", isOn: $model.onlyBroken).toggleStyle(.checkbox)
            } else {
                Toggle("Show disabled", isOn: $model.showDisabledBackground).toggleStyle(.checkbox)
            }
        }
        .transition(Motion.stateSwap)
    }

    @ViewBuilder private var refreshingHint: some View {
        Group {
            if model.refreshing {
                ProgressView().controlSize(.small).help("Updating startup items…")
            }
        }
        .transition(Motion.stateSwap)
    }

    /// Delete acts like the item's own control, after the same confirmation: Remove… for your own
    /// agents, Disable for a system daemon the Helper can switch. Items without such an action do
    /// nothing, matching the buttons those cases disable.
    private func deleteSelected() {
        guard let item = model.items.first(where: { $0.id == selectedID }) else { return }
        if item.scope.canRemove {
            removing = item
        } else if item.scope == .systemDaemon, !item.isDisabled, model.canToggle(item) {
            disablingDaemon = item
        }
    }

    private func note(for scope: StartupItem.Scope) -> String? {
        switch scope {
        case .userAgent: nil
        case .systemAgent: String(localized: "Switching affects only your account; can’t be removed")
        case .systemDaemon: model.helperEnabled
            ? String(localized: "Switched by the Helper for all users; can’t be removed")
            : String(localized: "Enable the Helper in Settings to switch these")
        }
    }

    private func toggle(_ item: StartupItem) -> some View {
        Toggle("Enabled", isOn: Binding(get: { !item.isDisabled }, set: { on in
            if !on && item.scope == .systemDaemon { disablingDaemon = item } else { Task { await model.setEnabled(item, on) } }
        }))
        .toggleStyle(.switch).labelsHidden().controlSize(.small)
        .disabled(!model.canToggle(item))
    }

    private func compactRow(_ item: StartupItem) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: model.icon(for: item)).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.ownerName ?? item.label).font(.mhBody.weight(.medium)).lineLimit(1).foregroundStyle(Palette.text)
                HStack(spacing: 6) {
                    StateBadge(item: item)
                    if item.programMissing {
                        Label("Program missing", systemImage: "exclamationmark.triangle.fill")
                            .font(.mhCaption2).foregroundStyle(Theme.orange).labelStyle(.titleAndIcon)
                    }
                }
            }
            Spacer(minLength: 4)
            if !item.isProtected { toggle(item) }
        }
        .padding(.vertical, 2)
        .contextMenu { menu(item) }
    }

    @ViewBuilder private func menu(_ item: StartupItem) -> some View {
        Button("Show in Finder") { model.reveal(item.plistPath) }
        Button("Copy Label") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.label, forType: .string)
        }
        if item.scope.canRemove {
            Divider()
            Button("Remove…", role: .destructive) { removing = item }
        }
    }

    private func detail(_ item: StartupItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(nsImage: model.icon(for: item)).resizable().frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.ownerName ?? item.label).font(Theme.heading).foregroundStyle(Palette.text)
                        HStack(spacing: 6) {
                            StateBadge(item: item)
                            Text(item.scope.title).font(.mhCaption).foregroundStyle(Palette.textMuted)
                        }
                    }
                    Spacer()
                    if !item.isProtected { toggle(item).controlSize(.regular) }
                }
                if item.programMissing {
                    Label("The program this item starts no longer exists, so it does nothing. It is usually left over from an app you removed.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.mhCallout).foregroundStyle(Theme.orange)
                }
                if let note = note(for: item.scope) {
                    Text(note).font(.mhCaption).foregroundStyle(Palette.textMuted)
                }
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 10) {
                    field("When it runs", schedule(item))
                    field("Label", item.label, mono: true)
                    field("Runs", item.commandLine, mono: true)
                    field("Settings file", item.plistPath, mono: true)
                    if let owner = item.ownerPath { field("Belongs to", owner, mono: true) }
                }
                .card(padding: 14)
                HStack {
                    Button("Show in Finder") { model.reveal(item.plistPath) }
                    Button("Copy Label") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.label, forType: .string)
                    }
                    Spacer()
                    if item.scope.canRemove { Button("Remove…", role: .destructive) { removing = item } }
                }
            }
            .padding(20)
        }
    }

    private func field(_ title: LocalizedStringKey, _ value: String, mono: Bool = false) -> some View {
        GridRow {
            Text(title).font(.mhCaption.weight(.semibold)).foregroundStyle(Palette.textMuted).gridColumnAlignment(.trailing)
            Text(value).font(mono ? .mh(size: 11.5, design: .monospaced) : .mhCallout).foregroundStyle(Palette.text)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func schedule(_ item: StartupItem) -> String {
        var parts: [String] = []
        if item.runAtLoad { parts.append(String(localized: "Starts at login")) }
        if item.keepAlive { parts.append(String(localized: "Kept running")) }
        if let s = item.interval { parts.append(String(localized: "Every \(Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))")) }
        return parts.isEmpty ? String(localized: "Starts on demand") : parts.joined(separator: " · ")
    }
}

private struct StateBadge: View {
    let item: StartupItem
    var body: some View {
        let (text, color): (String, Color) =
            if item.isDisabled { (String(localized: "Disabled"), Palette.textMuted) }
            else if item.pid != nil { (String(localized: "Running"), Theme.mint) }
            else if item.isLoaded { (String(localized: "Loaded"), Theme.blue) }
            else { (String(localized: "Not loaded"), Palette.textMuted) }
        Text(text)
            .font(.mhCaption2.bold())
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.15), in: SurfaceShape.capsule)
            .foregroundStyle(color)
    }
}

/// Read-only view of the Background Task Management list (System Settings → Login Items).
private struct BackgroundItemsList: View {
    let model: StartupModel

    var body: some View {
        if model.loadingBackground && model.backgroundGroups.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.backgroundError, model.backgroundGroups.isEmpty {
            Text("Couldn’t read the login items list: \(error)")
                .font(.mhCallout).foregroundStyle(Theme.amber).textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
        } else {
            List {
                Section {
                    ForEach(model.visibleBackgroundGroups) { group in GroupRow(group: group) }
                } header: {
                    Text("What macOS has registered to run at login or in the background, including items apps add themselves. This list is read-only; change it in Login Items.")
                        .font(.mhCaption).foregroundStyle(Palette.textMuted).textCase(nil)
                }
            }
            .scrollContentBackground(.hidden)
        }
    }
}

private struct GroupRow: View {
    let group: BackgroundItemGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(group.title).bold().foregroundStyle(Palette.text).lineLimit(1)
                if let developer = group.parent?.developerName, developer != group.title {
                    Text(developer).font(.mhCaption).foregroundStyle(Palette.textMuted).lineLimit(1)
                }
                if !group.enabled {
                    Text("Off").font(.mhCaption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Palette.textMuted.opacity(0.15), in: SurfaceShape.capsule).foregroundStyle(Palette.textMuted)
                }
            }
            ForEach(group.items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(kindLabel(item.kind)).font(.mhCaption2.bold()).foregroundStyle(Palette.textMuted).frame(width: 96, alignment: .leading)
                    Text(item.displayName).font(.mhCaption).foregroundStyle(item.isActive ? Palette.text : Palette.textMuted)
                    if item.uid != Int(getuid()) { Text("All users").font(.mhCaption2).foregroundStyle(Palette.textFaint) }
                    if item.enabled && !item.allowed { Text("Not allowed").font(.mhCaption2).foregroundStyle(Theme.amber) }
                    else if !item.enabled { Text("Disabled").font(.mhCaption2).foregroundStyle(Palette.textMuted) }
                    Spacer(minLength: 4)
                    if let path = item.executablePath ?? item.url {
                        Text(path).font(.mhCaption2.monospaced()).foregroundStyle(Palette.textFaint)
                            .lineLimit(1).truncationMode(.middle).help(path).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .opacity(group.enabled ? 1 : 0.6)
    }

    private func kindLabel(_ kind: BackgroundItem.Kind) -> String {
        switch kind {
        case .loginItem: String(localized: "Login item")
        case .agent, .legacyAgent: String(localized: "Agent")
        case .daemon, .legacyDaemon: String(localized: "Daemon")
        case .backgroundTask: String(localized: "Background task")
        case .app, .developer, .other: String(localized: "Other")
        }
    }
}
