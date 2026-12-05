import Cable
import SwiftUI

/// One connected USB-C / Thunderbolt port as a full-width row: which port, which device, the
/// negotiated link, and what the cable reports about itself. A row keeps every label on one
/// line at the window's real width, where a grid of cards squeezed long values and left the
/// ports with little to say half empty.
struct ConnectedPortRow: View {
    let port: PortStatus
    /// Devices a person plugged in behind this port, in tree order. The hubs that only carry
    /// them are left out, and the device on the port itself is already the row's title.
    var attachedDevices: [String] = []

    @Environment(\.isCompactPage) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            metrics
            if let cable = port.cable {
                CableSpecStrip(cable: cable, needsEMarker: needsEMarker)
            }
        }
        .card()
    }

    /// An e-marked cable is only required for links faster than USB 2 or for more than 3 A, so a
    /// hub or a keyboard on a USB 2 port without one is normal and not worth an amber warning.
    private var needsEMarker: Bool {
        let highSpeed: Set<Transport> = [.cio, .usb3, .displayPort, .pcie]
        if port.activeTransports.contains(where: highSpeed.contains) { return true }
        guard let contract = port.powerContract else { return false }
        if let amps = contract.amps, amps > 3 { return true }
        return (contract.watts ?? 0) > 60
    }

    @ViewBuilder private var header: some View {
        if compact {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    portIconBadge
                    identity
                    Spacer(minLength: 4)
                    Pill(text: String(localized: "Connected"), color: Theme.mint)
                }
                transportBadges
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                portIconBadge
                identity
                Spacer(minLength: 8)
                transportBadges
                Pill(text: String(localized: "Connected"), color: Theme.mint)
            }
        }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(CableFormatting.portDisplayTitle(port))
                    .font(.mh(size: 13.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text(port.deviceName ?? String(localized: "Connected device"))
                    .font(.mh(size: 12.5, weight: .medium))
                    .foregroundStyle(port.deviceName != nil ? Palette.textMuted : Palette.textFaint)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(port.id)
                    .font(.mh(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.textFaint)
                // A flipped plug is worth knowing about (it changes the SuperSpeed lanes); a
                // normal one is what everyone assumes.
                if port.orientation == .flipped,
                   let orientation = CableFormatting.orientationLabel(port.orientation) {
                    Text("·").foregroundStyle(Palette.textFaint)
                    Text(orientation)
                        .font(.mhCaption2)
                        .foregroundStyle(Palette.textFaint)
                }
            }
        }
    }

    @ViewBuilder private var transportBadges: some View {
        if !displayTransports.isEmpty {
            HStack(spacing: 6) {
                ForEach(displayTransports, id: \.self) { transport in
                    TransportBadge(transport: transport)
                }
            }
        }
    }

    @ViewBuilder private var metrics: some View {
        let items = metricItems
        if !items.isEmpty {
            if compact {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.label)
                                .font(.mhCaption)
                                .foregroundStyle(Palette.textMuted)
                                .frame(width: 92, alignment: .leading)
                            Text(item.value)
                                .font(item.monospaced ? .mh(size: 12, weight: .medium, design: .monospaced)
                                                      : .mh(size: 12, weight: .medium))
                                .foregroundStyle(item.tint ?? Palette.text)
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 26) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label)
                                .font(.mhCaption)
                                .foregroundStyle(Palette.textMuted)
                            Text(item.value)
                                .font(item.monospaced ? .mh(size: 12, weight: .medium, design: .monospaced)
                                                      : .mh(size: 12, weight: .medium))
                                .foregroundStyle(item.tint ?? Palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private struct Metric: Identifiable {
        let id: String
        let label: LocalizedStringKey
        let value: String
        var tint: Color?
        var monospaced = false
    }

    private var metricItems: [Metric] {
        var items: [Metric] = []
        if let speed = port.negotiatedSpeed {
            items.append(Metric(id: "link", label: "Link", value: speed))
        }
        if let contractText = powerContractSummary {
            items.append(Metric(id: "power", label: "Power", value: contractText, tint: Theme.amber, monospaced: true))
        }
        if let partner = partnerSummary {
            items.append(Metric(id: "partner", label: "Partner", value: partner, monospaced: true))
        }
        if !attachedDevices.isEmpty {
            items.append(Metric(id: "devices", label: "Connected Devices",
                                value: attachedDevices.joined(separator: " · ")))
        }
        return items
    }

    private var portIconBadge: some View {
        let isThunderbolt = port.activeTransports.contains(.cio)
        let tint = isThunderbolt ? Theme.violet : Theme.blue
        let shape = SurfaceShape(cornerRadius: ThemeStore.shared.isSoft ? 10 : 8)
        return Image(systemName: isThunderbolt ? "bolt.horizontal.fill" : "cable.connector")
            .font(.mh(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background {
                if ThemeStore.shared.isSoft {
                    ZStack {
                        SoftSurface.recessed(shape, depth: .meter)
                        shape.fill(tint.opacity(0.10))
                    }
                } else {
                    shape.fill(tint.opacity(0.14))
                }
            }
            .accessibilityHidden(true)
    }

    private var displayTransports: [Transport] {
        // Put data/video transports before CC so the primary link stands out first.
        let order: [Transport] = [.cio, .displayPort, .pcie, .usb3, .usb2, .cc, .other]
        return order.filter { port.activeTransports.contains($0) }
    }

    private var powerContractSummary: String? {
        guard let contract = port.powerContract else { return nil }
        var parts: [String] = []
        if let watts = contract.watts { parts.append(String(format: "%.1f W", watts)) }
        if let volts = contract.volts { parts.append(String(format: "%.1f V", volts)) }
        if let amps = contract.amps { parts.append(String(format: "%.2f A", amps)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The device on the other end of the cable. The row's label already reads "Partner", so this
    /// is only its name and IDs.
    private var partnerSummary: String? {
        guard let partner = port.partner else { return nil }
        var parts: [String] = []
        if let name = partner.productName, !name.isEmpty, name != port.deviceName {
            parts.append(name)
        }
        if let vid = partner.vendorID {
            let vidText = CableFormatting.hexID(vid)
            if let pid = partner.productID {
                parts.append("\(vidText):\(CableFormatting.hexID(pid))")
            } else {
                parts.append(vidText)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// What the cable itself reports: the decoded e-marker ratings on one line, or the explicit
/// notice that the cable has none.
struct CableSpecStrip: View {
    let cable: CableSpec
    /// Whether this link needs a cable with an e-marker at all.
    var needsEMarker = true

    /// The three versions of the strip replace one another in place, on the shared swap curve.
    /// Reduce Motion keeps the cross-fade and drops the few points of rise.
    static func replacesInPlaceKind(reduced: Bool) -> Motion.TransitionKind {
        Motion.stateSwapKind(reduced: reduced)
    }

    var body: some View {
        let shape = SurfaceShape(cornerRadius: ThemeStore.shared.isSoft ? 12 : 8)
        Group {
            if cable.kind == .absent {
                noEmarkerContent
            } else if cable.kind == .unknown && cable.maxWatts == nil && cable.speed == .unknown {
                unknownCableContent
            } else {
                decodedCableContent
            }
        }
        // A cable reports itself when it is plugged in: the three versions of the strip replace
        // one another in place. The group is always on screen, so it is the one that owns the
        // transaction that plays the replace; Reduce Motion keeps the fade and drops the rise.
        .transition(Motion.stateSwap)
        .animatesStateChanges(kindKey)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if ThemeStore.shared.isSoft {
                SoftSurface.recessed(shape, depth: .track)
            } else {
                shape.fill(Palette.inset.opacity(0.7))
                    .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 1))
            }
        }
    }

    /// Which of the three strips is drawn, so the cross-fade runs only when that changes.
    private var kindKey: String {
        let version = cable.kind == .absent ? "absent"
            : (cable.kind == .unknown && cable.maxWatts == nil && cable.speed == .unknown ? "unknown" : "decoded")
        return "\(version)|\(cable.speed)|\(cable.current)|\(cable.maxWatts ?? -1)|\(cable.eprCapable == true)"
    }

    private var noEmarkerContent: some View {
        let tone = needsEMarker ? Theme.amber : Palette.textMuted
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: needsEMarker ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.mh(size: 12))
                .foregroundStyle(tone)
                .accessibilityHidden(true)
            Text("No e-marker: up to 3 A / 60 W, data rate unknown.")
                .font(.mhCaption)
                .foregroundStyle(needsEMarker ? Palette.textMuted : Palette.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unknownCableContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "questionmark.circle")
                .font(.mh(size: 12))
                .foregroundStyle(Palette.textFaint)
                .accessibilityHidden(true)
            Text("Cable identity unknown")
                .font(.mhCaption)
                .foregroundStyle(Palette.textMuted)
        }
    }

    private var decodedCableContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                    .font(.mh(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                    .accessibilityHidden(true)
                Text(CableFormatting.cableKindLabel(cable.kind))
                    .font(.mh(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.text)
                if cable.eprCapable == true {
                    Pill(text: "EPR", color: Theme.amber)
                }
                if let plug = CableFormatting.cablePlugLabel(cable.plug) {
                    Text(plug)
                        .font(.mhCaption2)
                        .foregroundStyle(Palette.textFaint)
                }
                Spacer(minLength: 4)
                if let vid = cable.vendorID {
                    Text(String(localized: "Vendor \(CableFormatting.hexID(vid))"))
                        .font(.mh(size: 10.5, design: .monospaced))
                        .foregroundStyle(Palette.textMuted)
                }
            }
            Text(specLine)
                .font(.mhCaption)
                .foregroundStyle(Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One line: the rated data rate first, then current, power, latency and the rest.
    private var specLine: String {
        var parts: [String] = ["\(String(localized: "Data Rate")) \(CableFormatting.cableSpeedLabel(cable.speed))"]
        if let current = CableFormatting.cableCurrentLabel(cable.current) { parts.append(current) }
        if let maxWatts = cable.maxWatts {
            let wattsText = "\(maxWatts) W"
            parts.append(CableFormatting.cableVoltageLabel(cable.voltage).map { "\(wattsText) (\($0))" } ?? wattsText)
        }
        if let latency = CableFormatting.cableLatencyLabel(cable.latency) {
            parts.append(String(localized: "Latency \(latency)"))
        }
        if let pid = cable.productID {
            parts.append(String(localized: "Product \(CableFormatting.hexID(pid))"))
        }
        if let active = cable.active {
            if let copper = active.copper { parts.append(copper ? String(localized: "Copper") : String(localized: "Optical")) }
            if let retimer = active.retimer { parts.append(retimer ? String(localized: "Retimer") : String(localized: "Redriver")) }
            if let maxTemp = active.maximumOperatingCelsius { parts.append(String(localized: "Max \(maxTemp) °C")) }
        }
        return parts.joined(separator: " · ")
    }
}

/// Compact pill-card for an unconnected USB-C port so unused ports never clutter the layout.
struct EmptyPortChip: View {
    let port: PortStatus

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Palette.textFaint.opacity(0.45))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(CableFormatting.portDisplayTitle(port))
                .font(.mh(size: 12, weight: .medium))
                .foregroundStyle(Palette.textMuted)
            Text(port.id)
                .font(.mh(size: 10, design: .monospaced))
                .foregroundStyle(Palette.textFaint)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(port.connected == false ? String(localized: "Empty") : String(localized: "Unknown"))
                .font(.mhCaption)
                .foregroundStyle(Palette.textFaint)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
        .opacity(0.85)
    }
}

/// Compact transport protocol badge (Thunderbolt/USB4, USB 3, USB 2, DisplayPort, PCIe, PD).
struct TransportBadge: View {
    let transport: Transport

    var body: some View {
        Pill(text: CableFormatting.transportLabel(transport), color: tint)
    }

    private var tint: Color {
        switch transport {
        case .cio: Theme.violet
        case .usb3: Theme.blue
        case .usb2: Theme.cyan
        case .displayPort: Theme.mint
        case .pcie: Theme.orange
        case .cc, .other: Palette.textMuted
        }
    }
}
