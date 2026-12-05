import Cable
import SwiftUI

struct CableView: View {
    let app: AppModel
    @Bindable var model: CableModel
    @State private var isOnScreen = false
    /// Half a screen: the four summary cards read as a two-by-two grid.
    @Environment(\.isCompactPage) private var compact

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeStore.shared.isSoft ? 22 : 20) {
                header
                // The group is always on screen, so it is the one that owns the transaction that
                // plays the insert and the removal: the placeholder gives way to the report as one
                // state instead of each section animating on its own.
                Group {
                    if let content = model.content {
                        contentSections(content)
                    } else {
                        loadingPlaceholder
                    }
                }
                .transition(Motion.pageIn)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
            // The old state leaves at once and the new one fades in (`pageIn`): a cross-fade of
            // two heavy trees (cards, grids, lists) re-renders both on every frame of the fade.
            // Readings that arrive later update the same rows in place and are not animated here.
            // `animatesStateChanges`, so Reduce Motion still cross-fades the two states.
            .animatesStateChanges(model.content == nil)
        }
        .onAppear {
            isOnScreen = true
            model.setVisible(app.hasVisibleMainWindow)
        }
        .onDisappear {
            isOnScreen = false
            model.setVisible(false)
        }
        .onChange(of: app.hasVisibleMainWindow) { _, visible in
            model.setVisible(isOnScreen && visible)
        }
        // Re-reading the ports sits in the window toolbar and the Actions menu (⌘R).
        .focusedSceneValue(\.pageCommands, PageCommands(refresh: PageCommand(id: "refresh", title: "Refresh",
                                                                           systemImage: "arrow.clockwise",
                                                                           isEnabled: !model.refreshing) {
            model.refreshNow()
        }))
    }

    // MARK: - Header

    /// The header's state: a refresh spinner, the Live pill, or neither. Two of the three are
    /// reachable in sequence (`refreshing` and `isMonitoring` can both be true and both false), so
    /// a merged `refreshing || isMonitoring` never changes when the pill replaces the spinner and
    /// the swap played as a cut. The three states are one value here, so every change animates.
    static func statusKey(refreshing: Bool, isMonitoring: Bool) -> Int {
        refreshing ? 0 : (isMonitoring ? 1 : 2)
    }

    private var statusKey: Int { Self.statusKey(refreshing: model.refreshing, isMonitoring: model.isMonitoring) }

    private var header: some View {
        PageHeader(
            section: .cable,
            subtitle: String(localized: "USB-C and Thunderbolt ports, cable ratings, charging diagnostics, devices and displays.")
        ) {
            HStack(spacing: 10) {
                // The refresh spinner and the Live pill replace each other while a sample runs:
                // cross-fade them, so the header never blinks between two different controls.
                // The group is always on screen, so it is the one that owns the transaction that
                // plays the insert and the removal.
                Group {
                    if model.refreshing {
                        ProgressView().controlSize(.small)
                        .transition(Motion.stateSwap)
                    } else if model.isMonitoring {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Theme.mint)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            Text("Live")
                                .font(.mhCaption.weight(.medium))
                                .foregroundStyle(Palette.textMuted)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background {
                            if ThemeStore.shared.isSoft {
                                SoftSurface.recessed(SurfaceShape.capsule, depth: .meter)
                            } else {
                                SurfaceShape.capsule.fill(Palette.inset)
                            }
                        }
                        .transition(Motion.stateSwap)
                    }
                }
            }
            .animatesStateChanges(statusKey)
        }
    }

    // MARK: - Summary strip

    /// The report's sections, in reading order, as one view so the page can transition them
    /// together.
    @ViewBuilder
    private func contentSections(_ content: CableSnapshotContent) -> some View {
        summaryStrip(content)
        portsSection(content)
        ChargingDiagnosticsSection(power: content.power, findings: content.findings)
        DevicesSection(portGroups: content.portGroups, thunderboltDevices: content.thunderboltDevices)
        DisplaysSection(displays: content.displays)
    }

    private func summaryStrip(_ content: CableSnapshotContent) -> some View {
        let connectedCount = content.connectedPorts.count
        let totalPorts = content.ports.count
        let peakCable = content.strongestConnectedCable
        let peakValue: String = {
            if let watts = peakCable?.maxWatts {
                return "\(watts) W"
            }
            if let gbps = peakCable?.speed.gigabitsPerSecond {
                return "\(Int(gbps)) Gbps"
            }
            return "—"
        }()
        let peakDetail: String = {
            guard let peakCable else { return String(localized: "No e-marked cable") }
            var parts: [String] = []
            if let gbps = peakCable.speed.gigabitsPerSecond {
                parts.append("\(Int(gbps)) Gbps")
            }
            if let current = CableFormatting.cableCurrentLabel(peakCable.current) {
                parts.append(current)
            }
            return parts.isEmpty ? CableFormatting.cableKindLabel(peakCable.kind) : parts.joined(separator: " · ")
        }()

        let totalDevices = content.visibleUSBDeviceCount + content.thunderboltDevices.count
        let deviceDetail: String = {
            if content.thunderboltDevices.isEmpty {
                return String(localized: "\(content.visibleUSBDeviceCount) USB")
            }
            return String(localized: "\(content.thunderboltDevices.count) Thunderbolt · \(content.visibleUSBDeviceCount) USB")
        }()

        let displayDetail: String = {
            guard let first = content.displays.first else { return String(localized: "None detected") }
            if let w = first.width, let h = first.height {
                if let hz = first.refreshHz {
                    return "\(w)×\(h) · \(CableFormatting.refreshRate(hz))"
                }
                return "\(w)×\(h)"
            }
            return first.name
        }()

        return Group {
            if compact {
                // Half a screen: two columns of two, so each card keeps a readable value.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2),
                          alignment: .leading, spacing: 12) {
                    cards(connectedCount: connectedCount, totalPorts: totalPorts, peakValue: peakValue,
                          peakDetail: peakDetail, peakCable: peakCable, totalDevices: totalDevices,
                          deviceDetail: deviceDetail, displayDetail: displayDetail, content: content)
                }
            } else {
                HStack(spacing: ThemeStore.shared.isSoft ? 14 : 12) {
                    cards(connectedCount: connectedCount, totalPorts: totalPorts, peakValue: peakValue,
                          peakDetail: peakDetail, peakCable: peakCable, totalDevices: totalDevices,
                          deviceDetail: deviceDetail, displayDetail: displayDetail, content: content)
                }
            }
        }
    }

    @ViewBuilder
    private func cards(connectedCount: Int, totalPorts: Int, peakValue: String, peakDetail: String,
                       peakCable: CableSpec?, totalDevices: Int, deviceDetail: String,
                       displayDetail: String, content: CableSnapshotContent) -> some View {
        StatCard(
            title: "USB-C Ports",
            value: "\(connectedCount) / \(totalPorts)",
            detail: String(localized: "\(connectedCount) connected"),
            detailColor: connectedCount > 0 ? Theme.mint : Palette.textMuted,
            accent: Theme.blue,
            symbol: "cable.connector",
            compact: true
        )
        StatCard(
            title: "Top Cable Rating",
            value: peakValue,
            detail: peakDetail,
            detailColor: peakCable != nil ? Palette.textMuted : Palette.textFaint,
            accent: Theme.amber,
            symbol: "bolt.fill",
            compact: true
        )
        StatCard(
            title: "Connected Devices",
            value: "\(totalDevices)",
            detail: deviceDetail,
            accent: Theme.cyan,
            symbol: "point.3.connected.trianglepath.dotted",
            compact: true
        )
        StatCard(
            title: "Displays",
            value: "\(content.displays.count)",
            detail: displayDetail,
            accent: Theme.violet,
            symbol: "display",
            compact: true
        )
    }

    // MARK: - Ports

    private func portsSection(_ content: CableSnapshotContent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CableSectionHeader(
                title: "USB-C & Thunderbolt Ports",
                trailing: String(localized: "\(content.connectedPorts.count) of \(content.ports.count) connected")
            )
            // Each condition below has its own group that is always on screen, so every group
            // owns the transaction that plays its own insert and removal. Nesting one condition's
            // transition inside another condition would never run: the inner view is inserted
            // together with the outer one, and its animation has nothing to observe.
            Group {
                if content.ports.isEmpty {
                    Text("No USB-C or Thunderbolt ports reported on this Mac.")
                        .font(.mhCallout)
                        .foregroundStyle(Palette.textMuted)
                        .card()
                }
            }
            .transition(Motion.swap)

            Group {
                if !content.connectedPorts.isEmpty {
                    VStack(spacing: ThemeStore.shared.isSoft ? 12 : 10) {
                        ForEach(content.connectedPorts, id: \.id) { port in
                            ConnectedPortRow(port: port,
                                             attachedDevices: port.number.map(content.attachedDeviceNames(port:)) ?? [])
                                .transition(Motion.swap)
                        }
                    }
                }
            }
            .transition(Motion.swap)

            Group {
                if !content.unconnectedPorts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Unused Ports")
                            .font(.mh(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.textMuted)
                        let compactColumns = [GridItem(.adaptive(minimum: 205, maximum: 260), spacing: 8, alignment: .top)]
                        LazyVGrid(columns: compactColumns, alignment: .leading, spacing: 8) {
                            ForEach(content.unconnectedPorts, id: \.id) { port in
                                EmptyPortChip(port: port)
                                    .transition(Motion.swap)
                            }
                        }
                    }
                    .padding(.top, content.connectedPorts.isEmpty ? 0 : 2)
                }
            }
            .transition(Motion.swap)
        }
        // Plugging a cable in or out makes one row appear or leave, and that is the only change
        // this animates: rows are keyed by port, so a reading that only updates the numbers on
        // screen writes into the existing rows without a transaction here. One key for the three
        // groups, so a reading that changes two of them is one animation.
        .animatesStateChanges(portsChangeKey(content))
    }

    /// Which ports and rows the section shows, so one reading is one animation.
    private func portsChangeKey(_ content: CableSnapshotContent) -> String {
        "\(content.ports.map(\.id))|\(content.connectedPorts.map(\.id))|\(content.unconnectedPorts.map(\.id))"
    }

    // MARK: - Loading placeholder

    private var loadingPlaceholder: some View {
        VStack(alignment: .leading, spacing: 14) {
            SkeletonRows(count: 4).card()
            SkeletonRows(count: 3).card()
        }
    }
}

/// Consistent section heading across the Cable page.
struct CableSectionHeader: View {
    let title: LocalizedStringKey
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(Theme.heading)
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.mhCaption)
                    .foregroundStyle(Palette.textMuted)
            }
        }
    }
}
