import Cocoa
import FinderSync
import Tweaks

/// The Finder Sync extension: it offers menu items and badges cut files.
/// Every menu action travels to the app as a `machelper://finder/…` URL, because the extension
/// is sandboxed and the app is the process that validates the paths and does the work.
/// The cut badge is the one exception: the app writes the cut list to the shared App Group
/// container and posts a distributed notification; this extension only reads and badges.
/// Badging is display-only: any failure here leaves cut/paste untouched.
final class FinderSync: FIFinderSync {
    /// Which menu was asked for last. A right-click on a folder's background acts on the folder,
    /// whatever happens to be selected in another pane.
    private var askedKind: FIMenuKind = .contextualMenuForItems
    /// Badge identifier registered with Finder once (scissor glyph, no text label).
    private static let cutBadgeID = "com.machelper.cut"
    /// Currently badged paths from the shared container. Kept so a directory becoming visible
    /// later can be re-badged (requestBadgeIdentifier only works for observed, visible items).
    private var cutPaths: [String] = []

    override init() {
        super.init()
        // One extension for every folder: the menu items have to appear wherever a person
        // right-clicks, not only in a configured list of folders.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
        registerCutBadgeImage()
        refreshCutPathsFromContainer()
        observeCutBadgeChanges()
    }

    /// Registers the scissor badge image once. Uses the system cut glyph when available so it
    /// matches what a person expects next to a cut file, without drawing our own artwork.
    private func registerCutBadgeImage() {
        let controller = FIFinderSyncController.default()
        if let image = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil) {
            controller.setBadgeImage(image, label: "", forBadgeIdentifier: Self.cutBadgeID)
        } else {
            controller.setBadgeImage(NSImage(), label: "", forBadgeIdentifier: Self.cutBadgeID)
        }
    }

    private func observeCutBadgeChanges() {
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(FinderCutBadgeState.changeNotification), object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshCutPathsFromContainer()
        }
    }

    private func refreshCutPathsFromContainer() {
        guard let directory = FinderCutBadgeState.containerURL(),
              let state = FinderCutBadgeState.read(from: directory) else { return }
        let removed = cutPaths.filter { !state.paths.contains($0) }
        cutPaths = state.paths
        clearBadges(for: removed)
        applyCutBadges()
    }

    /// Clears badges for paths no longer cut. setBadgeIdentifier(nil) removes the badge; Finder
    /// drops it anyway when the window closes, but an explicit clear keeps a paste/Esc instant.
    private func clearBadges(for paths: [String]) {
        let controller = FIFinderSyncController.default()
        for path in paths {
            controller.setBadgeIdentifier(nil, for: URL(fileURLWithPath: path))
        }
    }

    /// Re-applies badges for the current cut list. requestBadgeIdentifier only answers for items
    /// in directories this extension is observing and that are visible, so a file scrolled into
    /// view after the cut gets its badge when its directory becomes visible.
    private func applyCutBadges() {
        let controller = FIFinderSyncController.default()
        for path in cutPaths {
            let url = URL(fileURLWithPath: path)
            _ = controller.requestBadgeIdentifier(for: url)
            controller.setBadgeIdentifier(Self.cutBadgeID, for: url)
        }
    }


    override func beginObservingDirectory(at url: URL) {
        super.beginObservingDirectory(at: url)
        applyCutBadges()
    }


    override func endObservingDirectory(at url: URL) {
        super.endObservingDirectory(at: url)
    }


    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        askedKind = menuKind
        switch menuKind {
        case .contextualMenuForItems, .contextualMenuForContainer:
            return makeMenu(for: menuKind)
        default:
            return nil
        }
    }

    private func makeMenu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")
        menu.addItem(newFileItem())
        menu.addItem(item(String(localized: "New Folder"), #selector(newFolder(_:))))
        menu.addItem(item(String(localized: "Copy Path"), #selector(copyPath(_:))))
        menu.addItem(item(String(localized: "Open in Terminal"), #selector(openTerminal(_:))))
        // Cut only makes sense on items; on a folder's background `send` acts on the folder, so
        // offering Cut there would cut the folder itself.
        if menuKind == .contextualMenuForItems,
           !(FIFinderSyncController.default().selectedItemURLs() ?? []).isEmpty {
            menu.addItem(item(String(localized: "Cut"), #selector(cut(_:))))
        }
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        // The action has to come back to this object even when the item sits in a submenu.
        item.target = self
        return item
    }

    private func newFileItem() -> NSMenuItem {
        let parent = NSMenuItem(title: String(localized: "New File"), action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: String(localized: "New File"))
        for template in FinderFileTemplate.allCases {
            let item = NSMenuItem(title: title(for: template), action: #selector(newFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = template.rawValue
            submenu.addItem(item)
        }
        parent.submenu = submenu
        return parent
    }

    private func title(for template: FinderFileTemplate) -> String {
        switch template {
        case .text: String(localized: "Plain Text")
        case .markdown: String(localized: "Markdown")
        case .rtf: String(localized: "Rich Text")
        case .custom: String(localized: "Custom Extension")
        }
    }

    // MARK: - Actions

    @objc private func newFile(_ sender: NSMenuItem) {
        let template = (sender.representedObject as? String).flatMap(FinderFileTemplate.init(rawValue:))
        send(.newFile, template: template)
    }

    @objc private func newFolder(_ sender: NSMenuItem) { send(.newFolder) }
    @objc private func copyPath(_ sender: NSMenuItem) { send(.copyPath) }
    @objc private func openTerminal(_ sender: NSMenuItem) { send(.openTerminal) }
    @objc private func cut(_ sender: NSMenuItem) { send(.cut) }

    /// The extension never acts on its own: it hands Finder's selection to the app.
    private func send(_ action: FinderMenuAction, template: FinderFileTemplate? = nil) {
        let controller = FIFinderSyncController.default()
        let selected = askedKind == .contextualMenuForContainer ? [] : (controller.selectedItemURLs() ?? [])
        let targets: [URL]
        if action == .newFile || action == .newFolder, let folder = controller.targetedURL() {
            // A new file goes into the folder the window shows, also when the right-click landed
            // on a file: the selection names items, not the place to create one.
            targets = [folder]
        } else {
            targets = selected.isEmpty ? [controller.targetedURL()].compactMap { $0 } : selected
        }
        let paths = targets.map(\.path)
        guard !paths.isEmpty else { return }
        let request = FinderMenuRequest(action: action, paths: paths, template: template)
        guard let url = FinderMenuURL.make(request) else { return }
        // The app must not come to the front: the person stays in Finder, and an activation would
        // also read as switching apps, which ends a cut.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.open(url, configuration: configuration)
    }
}
