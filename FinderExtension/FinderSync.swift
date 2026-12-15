import Cocoa
import FinderSync
import Tweaks

/// The Finder Sync extension: it offers menu items and badges cut files.
/// Every menu action travels to the app as a `machelper://finder/…` URL, because the extension
/// is sandboxed and the app is the process that validates the paths and does the work.
/// The cut badge is the one exception: the app posts the cut list as a distributed notification
/// (see `FinderCutBadgeState`); this extension only listens and badges.
/// Badging is display-only: any failure here leaves cut/paste untouched.
final class FinderSync: FIFinderSync {
    /// Which menu was asked for last. A right-click on a folder's background acts on the folder,
    /// whatever happens to be selected in another pane.
    private var askedKind: FIMenuKind = .contextualMenuForItems
    /// Badge identifier registered with Finder once (scissor glyph, no text label).
    private static let cutBadgeID = "com.machelper.cut"
    /// The paths the app last reported as cut. Finder asks for each visible item's badge through
    /// `requestBadgeIdentifier(for:)`, so a file scrolled into view after the cut still gets one.
    private var cutPaths: Set<String> = []
    private var cutRevision = 0

    override init() {
        super.init()
        // One extension for every folder: the menu items have to appear wherever a person
        // right-clicks, not only in a configured list of folders.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
        registerCutBadgeImage()
        observeCutBadgeChanges()
        // A cut made before this extension started: ask the app for its current state.
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(FinderCutBadgeState.requestNotification), object: nil, userInfo: nil,
            deliverImmediately: true)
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
        ) { [weak self] note in
            guard let state = FinderCutBadgeState.decode(note.object) else { return }
            self?.apply(state)
        }
    }

    private func apply(_ state: FinderCutBadgeState) {
        // A late or repeated notification never replaces a newer cut; the app's answer to a
        // request repeats the current revision, which applies again harmlessly. The jump cap
        // matters just as much: this notification is unauthenticated, so a forged
        // `Int64.max` revision would otherwise pin `cutRevision` forever and no real badge
        // state could ever be applied again.
        guard FinderCutBadgeState.isAcceptableRevision(state.revision, after: cutRevision) else { return }
        cutRevision = state.revision
        let next = Set(FinderCutBadgeState.badgeablePaths(state.paths))
        let controller = FIFinderSyncController.default()
        // An empty identifier removes the badge.
        for path in cutPaths.subtracting(next) {
            controller.setBadgeIdentifier("", for: URL(fileURLWithPath: path))
        }
        for path in next.subtracting(cutPaths) {
            controller.setBadgeIdentifier(Self.cutBadgeID, for: URL(fileURLWithPath: path))
        }
        cutPaths = next
    }

    /// Finder asks for the badge of each item as it comes into view.
    override func requestBadgeIdentifier(for url: URL) {
        guard !cutPaths.isEmpty else { return }
        let path = FinderCutBadgeState.normalized(url.path)
        guard cutPaths.contains(path) else { return }
        FIFinderSyncController.default().setBadgeIdentifier(Self.cutBadgeID, for: url)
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
