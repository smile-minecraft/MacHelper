import AppKit
import SwiftUI
import Tweaks

/// A shortcut field you fill by pressing the shortcut, instead of typing its spelling.
///
/// Clicking starts recording; the next key pressed together with ⌘, ⌃ or ⌥ is saved as the
/// canonical text both shortcut parsers accept, and Esc cancels. A bare key is refused: as a
/// global shortcut it would take the key away from every app. Clearing writes the default back,
/// which for the menu-bar hotkey means no shortcut at all.
struct ShortcutRecorder: View {
    let label: LocalizedStringKey
    /// The stored text, exactly as tweaks.json holds it.
    let value: String
    /// The default text for this option, offered as the reset target.
    let defaultValue: String
    /// Which parser the saved text must round-trip through.
    let kind: Kind
    let save: (String) -> Void

    @State private var recording = false
    @State private var monitor: Any?
    /// Identifies this recorder when it announces that it started recording.
    @State private var recorderID = UUID()

    /// Posted when a recorder starts recording. Only one recorder records at a time: two local
    /// monitors would both see the next key, and the first one to answer would save it to its own
    /// option even when the person meant the other one.
    private static let didStartRecording = Notification.Name("MacHelper.ShortcutRecorder.didStartRecording")

    enum Kind {
        case finderNewFile, windowSwitcherMenu

        /// The stored text as the tweak's runtime reads it, so the field shows symbols.
        func displayText(for stored: String) -> String? {
            switch self {
            case .finderNewFile: TweakShortcut.parse(stored)?.description
            case .windowSwitcherMenu: HotKeyShortcut.parse(stored).map { hotKeyDisplay($0) }
            }
        }

        /// Formats a recorded combination, then re-parses it with the tweak's own parser so a
        /// combination the runtime cannot use is never saved. Nil also for a bare key.
        func format(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> String? {
            let relevant: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
            let flags = modifierFlags.intersection(relevant)
            switch self {
            case .finderNewFile:
                guard let cgFlags = Self.cgFlags(for: flags),
                      let text = TweakShortcut.format(keyCode: keyCode, flags: cgFlags),
                      TweakShortcut.parse(text) != nil else { return nil }
                return text
            case .windowSwitcherMenu:
                let carbon = Self.carbonModifiers(for: flags)
                guard let text = HotKeyShortcut.format(keyCode: keyCode, carbonModifiers: carbon),
                      HotKeyShortcut.parse(text) != nil else { return nil }
                return text
            }
        }

        private func hotKeyDisplay(_ hotkey: HotKeyShortcut) -> String {
            var text = ""
            if hotkey.carbonModifiers & HotKeyShortcut.controlMask != 0 { text += "⌃" }
            if hotkey.carbonModifiers & HotKeyShortcut.optionMask != 0 { text += "⌥" }
            if hotkey.carbonModifiers & HotKeyShortcut.shiftMask != 0 { text += "⇧" }
            if hotkey.carbonModifiers & HotKeyShortcut.commandMask != 0 { text += "⌘" }
            return text + hotkey.key.uppercased()
        }

        private static func cgFlags(for flags: NSEvent.ModifierFlags) -> UInt64? {
            var cgFlags: UInt64 = 0
            if flags.contains(.command) { cgFlags |= TweakRules.commandFlag }
            if flags.contains(.control) { cgFlags |= TweakRules.controlFlag }
            if flags.contains(.option) { cgFlags |= TweakRules.alternateFlag }
            if flags.contains(.shift) { cgFlags |= TweakRules.shiftFlag }
            return cgFlags == 0 ? nil : cgFlags
        }

        private static func carbonModifiers(for flags: NSEvent.ModifierFlags) -> UInt32 {
            var carbon: UInt32 = 0
            if flags.contains(.command) { carbon |= HotKeyShortcut.commandMask }
            if flags.contains(.control) { carbon |= HotKeyShortcut.controlMask }
            if flags.contains(.option) { carbon |= HotKeyShortcut.optionMask }
            if flags.contains(.shift) { carbon |= HotKeyShortcut.shiftMask }
            return carbon
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.mhCallout)
                Button {
                    if recording { stopRecording(saveResult: false) } else { startRecording() }
                } label: {
                    Text(buttonTitle)
                        .font(.mhCallout)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text(recording ? String(localized: "Stop recording shortcut") : String(localized: "Record shortcut")))
                if !recording {
                    if value != defaultValue {
                        Button(String(localized: "Reset to default")) { save(defaultValue) }
                            .buttonStyle(.link)
                            .font(.mhCaption)
                    }
                }
            }
            Text(recording
                 ? String(localized: "Press a modifier and a key. Esc cancels.")
                 : captionText)
                .settingsCaption(recording ? Theme.amber : Palette.textMuted)
        }
        // Leaving the view mid-recording must not leave a monitor behind that swallows keys.
        .onDisappear { stopRecording(saveResult: false) }
        // Another recorder started: this one stops, so the next key has a single owner.
        .onReceive(NotificationCenter.default.publisher(for: Self.didStartRecording)) { note in
            if recording, note.object as? UUID != recorderID { stopRecording(saveResult: false) }
        }
    }

    private var buttonTitle: String {
        if recording { return String(localized: "Press a shortcut…") }
        return kind.displayText(for: value) ?? String(localized: "No shortcut")
    }

    private var captionText: String {
        if let display = kind.displayText(for: value) {
            return String(localized: "\(display) is stored as \(value)")
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? String(localized: "Click Record, then press a modifier and a key.")
            : String(localized: "This shortcut is not recognized: \(trimmed)")
    }

    private func startRecording() {
        stopRecording(saveResult: false)
        NotificationCenter.default.post(name: Self.didStartRecording, object: recorderID)
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
        }
    }

    private func stopRecording(saveResult: Bool) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        recording = false
    }

    /// Returns nil to swallow the key once recording ends, the event itself while recording
    /// continues (a bare key or an unrecognized key), so typing elsewhere is untouched.
    private func handle(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53 { // Esc
            stopRecording(saveResult: false)
            return nil
        }
        guard let text = kind.format(keyCode: event.keyCode, modifierFlags: event.modifierFlags) else {
            return event
        }
        stopRecording(saveResult: true)
        save(text)
        return nil
    }
}
