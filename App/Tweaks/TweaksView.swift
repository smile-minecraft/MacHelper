import Permissions
import SwiftUI
import Tweaks

struct TweaksView: View {
    @Bindable var model: TweakSettingsModel
    /// The explanation shown before macOS asks for Accessibility, as on the Permissions tab.
    @State private var prePrompt: PermissionID?

    var body: some View {
        Form {
            Section {
                Text("Changes are saved to tweaks.json and applied by MacHelper while it is running.")
                    .settingsCaption()
                if model.status?.isAppRunning == false {
                    Text("MacHelper is not running; changes take effect when you open it.")
                        .settingsCaption(Theme.amber)
                }
            }
            ForEach(TweakCategory.allCases, id: \.self) { category in
                Section(LocalizedStringKey(category.title)) {
                    ForEach(TweakCatalog.ids(in: category)) { definition in
                        tweakRow(definition)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .settingsSurface()
        .navigationTitle(Text("Tweaks"))
        .sheet(item: $prePrompt) { id in PermissionPrePromptSheet(id: id) }
        // Tweaks has no page commands; an empty set withdraws the previous page's.
        .focusedSceneValue(\.pageCommands, PageCommands())
    }

    @ViewBuilder
    private func tweakRow(_ definition: TweakDefinition) -> some View {
        let enabled = model.settings.isEnabled(definition.id)
        let state = model.status?.tweaks[definition.id.rawValue]?.kind
        let needsAccessibility = definition.permissions.contains(.accessibility)
            && model.status?.accessibilityGranted != true
        let restartRequired = needsAccessibility && enabled && model.status?.accessibilityRestartRequired == true
        let visibleOptions = definition.options.filter {
            TweakOptionVisibility.isVisible($0.id, for: definition.id, settings: model.settings)
        }
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { enabled },
                set: { model.setEnabled(definition.id, $0) }
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(definition.title))
                        .font(.mh(size: 13.5, weight: .semibold))
                    Text(LocalizedStringKey(definition.detail))
                        .settingsCaption()
                    HStack(spacing: 8) {
                        // The state in words replaces itself in place whenever MacHelper reports a new
                        // runtime state: cross-fade the glyphs instead of cutting.
                        Text(restartRequired && state == .needsPermission
                             ? String(localized: "Restart required")
                             : stateLabel(definition, state))
                            .settingsCaption(stateColor(definition, state))
                            .animatesTextChanges(restartRequired)
                            .animation(Motion.stateChange, value: state)
                        if restartRequired {
                            Button("Restart MacHelper") { AppRelauncher.relaunch() }
                                .buttonStyle(.link)
                                .font(.mhCaption)
                        } else if needsAccessibility {
                            Button(Self.grantAccessibilityTitle) {
                                Task { await PermissionFlow.shared.start(.accessibility) { prePrompt = $0 } }
                            }
                                .buttonStyle(.link)
                                .font(.mhCaption)
                        }
                        if definition.permissions.contains(.finderExtension) {
                            Text("Requires Finder extension").settingsCaption()
                            if enabled, model.status?.finderExtensionEnabled == false {
                                Button("Turn On Finder Extension") {
                                    Task { await PermissionFlow.shared.start(.finderExtension) { prePrompt = $0 } }
                                }
                                    .buttonStyle(.link)
                                    .font(.mhCaption)
                            }
                        }
                        if definition.permissions.contains(.automationFinder) {
                            Text("Requires Finder automation").settingsCaption()
                            // The tweak's own button: before, the only way to the Finder prompt was the
                            // Permissions tab.
                            if enabled, model.status?.automationFinderGranted != true {
                                Button("Allow Finder Control") {
                                    Task { await PermissionFlow.shared.start(.finderAutomation) { prePrompt = $0 } }
                                }
                                    .buttonStyle(.link)
                                    .font(.mhCaption)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            // The options live below the switch, outside its label: tapping one adjusts a setting
            // instead of flipping the tweak, and each option is its own control. The group is always
            // on screen, so it owns the transaction that plays the insert and the removal when the
            // switch is flipped or a governing option changes which options are shown.
            Group {
                if definition.implemented, enabled {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(visibleOptions, id: \.id) { option in
                            optionRow(option, id: definition.id)
                        }
                    }
                    .padding(10)
                    .background(Palette.inset, in: SurfaceShape(cornerRadius: Theme.cardRadius, style: .continuous))
                    .overlay(SurfaceShape(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Palette.stroke))
                }
            }
            .transition(Motion.swap)
        }
        // Turning a tweak on or off replaces its options and the buttons that only apply while it
        // is on, and a governing option (mode, template) adds or removes the options it governs.
        // The key covers the whole row, the switch and the panel below it, so they animate together.
        .animatesStateChanges("\(enabled)|\(definition.implemented)|\(visibleOptions.map(\.id))")
        .disabled(!definition.implemented)
    }

    @ViewBuilder
    private func optionRow(_ option: TweakOptionDefinition, id: TweakID) -> some View {
        switch option.kind {
        case .bool:
            Toggle(LocalizedStringKey(optionLabel(option.id)),
                   isOn: Binding(get: { model.settings.bool(option.id, for: id) },
                                 set: { model.setValue(option.id, for: id, to: .bool($0)) }))
                .font(.mhCallout)
        case .int:
            Stepper(value: Binding(get: { model.settings.int(option.id, for: id) },
                                   set: { model.setValue(option.id, for: id, to: .int($0)) }),
                    in: Int(option.minimum ?? 0)...Int(option.maximum ?? 100)) {
                Text("\(model.settings.int(option.id, for: id))").font(.mhCallout)
            }
        case .double:
            VStack(alignment: .leading, spacing: 2) {
                Text("\(String(localized: String.LocalizationValue(optionLabel(option.id)))): \(model.settings.double(option.id, for: id), specifier: "%.1f") s")
                    .font(.mhCallout)
                Slider(value: Binding(get: { model.settings.double(option.id, for: id) },
                                      set: { model.setValue(option.id, for: id, to: .double($0)) }),
                       in: (option.minimum ?? 0)...(option.maximum ?? 1), step: 0.1)
            }
        case .string:
            if option.id == "shortcut" || option.id == "folderShortcut" || option.id == "hotkey" {
                ShortcutRecorder(label: LocalizedStringKey(optionLabel(option.id)),
                                 value: model.settings.string(option.id, for: id),
                                 defaultValue: option.defaultValue.stringValue ?? "",
                                 kind: id == .finderNewFile ? .finderNewFile : .windowSwitcherMenu,
                                 save: { model.setValue(option.id, for: id, to: .string($0)) })
            } else {
                TextField(LocalizedStringKey(optionLabel(option.id)),
                          text: Binding(get: { model.settings.string(option.id, for: id) },
                                        set: { model.setValue(option.id, for: id, to: .string($0)) }))
                    .font(.mhCallout)
            }
        case .enumeration:
            Picker(LocalizedStringKey(optionLabel(option.id)), selection: Binding(
                get: { model.settings.string(option.id, for: id) },
                set: { model.setValue(option.id, for: id, to: .string($0)) }
            )) {
                ForEach(option.allowedValues ?? [], id: \.self) { value in
                    Text(LocalizedStringKey(optionLabel(value))).tag(value)
                }
            }
            .font(.mhCallout)
        case .appList:
            AppListField(label: LocalizedStringKey(optionLabel(option.id)),
                         stored: model.settings.stringList(option.id, for: id),
                         save: { model.setValue(option.id, for: id, to: .stringList($0)) })
        }
    }

    /// macOS 27 calls the Accessibility list "Device Control and Data Access".
    private static var grantAccessibilityTitle: LocalizedStringKey {
        AccessibilityGrant.usesDeviceControlName
            ? "Grant Device Control and Data Access"
            : "Grant Accessibility"
    }

    private func stateLabel(_ definition: TweakDefinition, _ state: TweakRuntimeStatus.TweakState.Kind?) -> String {
        if !definition.implemented {
            // A tweak that cannot be offered says why; the rest are simply not written yet.
            return definition.unavailableReason.map { NSLocalizedString($0, comment: "") }
                ?? String(localized: "Coming soon")
        }
        guard let state else { return String(localized: "Waiting for MacHelper") }
        switch state {
        case .active: return String(localized: "Active")
        case .off: return String(localized: "Off")
        case .needsPermission: return String(localized: "Needs permission")
        case .unavailable: return String(localized: "Unavailable")
        }
    }

    private func stateColor(_ definition: TweakDefinition, _ state: TweakRuntimeStatus.TweakState.Kind?) -> Color {
        if !definition.implemented { return Palette.textFaint }
        switch state {
        case .active: return Theme.mint
        case .needsPermission: return Theme.amber
        case .unavailable: return Theme.rose
        default: return Palette.textMuted
        }
    }

    private func optionLabel(_ id: String) -> String {
        switch id {
        case "replacementBundleID": "Replacement app bundle id"
        case "mode": "Guard mode"
        case "hold": "Hold"
        case "holdSeconds": "Hold duration"
        case "doublePress": "Double press"
        case "guardCloseWindow": "Also guard ⌘W"
        case "excludedApps": "Excluded app bundle ids"
        case "action": "Click action"
        case "cycleWindows": "Cycle windows"
        case "closeAction": "Close button"
        case "minimizeAction": "Minimize button"
        case "zoomAction": "Zoom button"
        case "showIcons": "Show app icons"
        case "hotkey": "Global shortcut"
        case "buttons": "Buttons to show"
        case "hide": "Hide app"
        case "minimize": "Minimize windows"
        case "shortcut": "Shortcut"
        case "template": "Template"
        case "text": "Plain text"
        case "markdown": "Markdown"
        case "rtf": "Rich text"
        case "custom": "Custom extension"
        case "baseName": "File name"
        case "folderShortcut": "New folder shortcut"
        case "folderBaseName": "Folder name"
        case "showCutBadge": "Show a badge on cut items"
        case "customExtension": "Custom extension"
        case "terminalBundleID": "Terminal app bundle id"
        case "quit": "Quit app on the last window"
        case "close": "Close the window"
        case "fullScreen": "Enter full screen"
        case "fill": "Fill the screen"
        case "zoom": "System zoom"
        default: id
        }
    }
}

/// A comma-separated list of bundle ids, saved when editing ends.
///
/// Saving on every keystroke cannot work for a list: the stored value is split and joined again, so
/// the comma that starts the next id vanished the moment it was typed and only one app could ever
/// be entered.
private struct AppListField: View {
    let label: LocalizedStringKey
    let stored: [String]
    let save: ([String]) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $draft)
            .font(.mhCallout)
            .focused($focused)
            .onSubmit(commit)
            .onAppear { draft = TweakListText.format(stored) }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            // A change from the CLI or a reset shows up unless the person is typing.
            .onChange(of: stored) { _, value in if !focused { draft = TweakListText.format(value) } }
            .onDisappear(perform: commit)
    }

    private func commit() {
        let parsed = TweakListText.parse(draft)
        if parsed != stored { save(parsed) }
    }
}
