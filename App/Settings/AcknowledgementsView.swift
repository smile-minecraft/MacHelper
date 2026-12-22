import AppKit
import SwiftUI

/// The bundled licence notices: every third-party component MacHelper ships, with the full text of
/// its licence, read from `ThirdPartyNotices.txt` in `App/Resources` (bundled into the app's
/// Resources folder next to the pixel font and its own licence file).
enum ThirdPartyNotices {
    static let resourceName = "ThirdPartyNotices"
    static let resourceExtension = "txt"

    /// What the reader found: the text, or nothing at all.
    enum Content: Equatable {
        case text(String)
        case missing
    }

    /// - Parameter bundle: Injected for tests; the app reads its own bundle.
    static func load(bundle: Bundle = .main) -> Content {
        guard let url = bundle.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return .missing }
        return .text(text)
    }
}

/// Help → Acknowledgements. Plain, selectable monospaced text: a licence has to stay copyable, and
/// its wrapping must not depend on the interface language.
struct AcknowledgementsView: View {
    private let content = ThirdPartyNotices.load()

    var body: some View {
        Group {
            switch content {
            case .text(let text):
                ScrollView([.vertical, .horizontal]) {
                    Text(text)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            case .missing:
                // A build without the resource says so instead of showing an empty window.
                Text("The licence notices are missing from this build. Reinstalling MacHelper restores them.")
                    .settingsCaption()
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .background(Palette.base)
    }
}

/// The single Acknowledgements window.
///
/// A plain `NSWindow` rather than a `Window` scene: SwiftUI restores a scene window that was open
/// when the app quit, and this one may only ever appear when someone picks it from Help. It takes no
/// part in the Dock policy either — `AppDelegate` and `AppModel` recognise the main window by the
/// identifier prefix `main`, which this identifier deliberately avoids.
@MainActor
final class AcknowledgementsWindow: NSObject {
    static let shared = AcknowledgementsWindow()

    /// Never starts with `main`: that prefix means "the app's main window".
    static let identifier = "acknowledgements"

    private var window: NSWindow?

    /// Shows the window, creating it on first use.
    func show() {
        let window = self.window ?? makeWindow()
        // A `never` Dock app has no Dock icon to click, so it has to be brought forward by hand;
        // the same reason `AppModel.showSettings()` sets the policy before presenting.
        if AppModel.dockMode != .never { NSApp.setActivationPolicy(.regular) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: AcknowledgementsView()))
        window.identifier = NSUserInterfaceItemIdentifier(Self.identifier)
        window.title = String(localized: "Acknowledgements")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.contentMinSize = NSSize(width: 520, height: 360)
        // Help is the only entry point: macOS must not bring the window back on its own after a
        // relaunch, so it is neither restorable nor released while the app keeps it.
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 780, height: 640))
        window.center()
        self.window = window
        return window
    }
}
