import CoreGraphics
import Foundation

/// What the running app should do with the settings and the permissions it can observe: which tweaks
/// are live, which input the shared event tap must carry, and what the status file says.
///
/// One value decides all of it, so the tap, the behaviours and the status file cannot disagree: the
/// tap exists exactly while a granted tweak reads input, and a tweak reports itself active only when
/// every permission it needs is known to be granted.
public struct TweakActivation: Equatable, Sendable {
    /// What this process knows about its Accessibility grant. macOS 27 keeps answering a running
    /// process with the value it read first, so a grant made afterwards is only visible to a new
    /// process (see `AccessibilityGrant`).
    public enum Permission: Equatable, Sendable {
        case granted
        case restartRequired
        case notGranted

        public init(_ grant: AccessibilityGrant) {
            switch grant {
            case .granted: self = .granted
            case .restartRequired: self = .restartRequired
            case .notGranted: self = .notGranted
            }
        }
    }

    /// The Finder-side answers the app polls while a Finder tweak is on. Automation is a tri-state in
    /// the app; only a denial changes what a tweak reports.
    public struct FinderStatus: Equatable, Sendable {
        public var automationDenied: Bool
        /// Nil until the extension check ran, or when this build never checked it.
        public var extensionEnabled: Bool?

        public init(automationDenied: Bool = false, extensionEnabled: Bool? = nil) {
            self.automationDenied = automationDenied
            self.extensionEnabled = extensionEnabled
        }
    }

    public var settings: TweakSettings
    public var permission: Permission
    public var finder: FinderStatus
    /// A reason the window switcher's configured shortcut does nothing, when macOS refused it.
    public var switcherHotKeyProblem: String?
    /// The System Settings list that holds the Accessibility grant in this macOS version.
    public var settingsListName: String

    public init(settings: TweakSettings, permission: Permission, finder: FinderStatus = FinderStatus(),
                switcherHotKeyProblem: String? = nil,
                settingsListName: String = AccessibilityGrant.settingsListName) {
        self.settings = settings
        self.permission = permission
        self.finder = finder
        self.switcherHotKeyProblem = switcherHotKeyProblem
        self.settingsListName = settingsListName
    }

    /// The inputs the event tap carries. Only the types an enabled behaviour actually reads reach the
    /// tap: with just the quit guard on, mouse events never pass through MacHelper at all.
    public var wantsKeyEvents: Bool {
        settings.isEnabled(.inputQuitGuard) || settings.isEnabled(.finderCutPaste) || settings.isEnabled(.finderNewFile)
    }

    public var wantsClickEvents: Bool {
        settings.isEnabled(.dockClickAction) || settings.isEnabled(.windowTrafficLights)
    }

    /// The tap exists exactly while the grant allows it and an enabled behaviour reads input.
    public var wantsEventTap: Bool {
        accessibilityGranted && (wantsKeyEvents || wantsClickEvents)
    }

    public var eventTapMask: CGEventMask {
        Self.eventMask(keys: wantsKeyEvents, clicks: wantsClickEvents)
    }

    public static func eventMask(keys: Bool, clicks: Bool) -> CGEventMask {
        func bit(_ type: CGEventType) -> CGEventMask { CGEventMask(1) << CGEventMask(type.rawValue) }
        var mask: CGEventMask = 0
        if keys { mask |= bit(.keyDown) | bit(.keyUp) | bit(.flagsChanged) }
        if clicks { mask |= bit(.leftMouseDown) | bit(.leftMouseUp) }
        return mask
    }

    public var accessibilityGranted: Bool { permission == .granted }
    public var restartRequired: Bool { permission == .restartRequired }

    /// Whether an enabled tweak needs the grant. The fresh-process probe only runs while this is true.
    public var hasEnabledTweakNeedingAccessibility: Bool { Self.needsAccessibility(settings) }

    /// System Settings state is only read while a Finder tweak needs it.
    public var wantsFinderStatus: Bool { Self.needsFinderStatus(settings) }

    public static func needsAccessibility(_ settings: TweakSettings) -> Bool {
        TweakCatalog.all.contains {
            $0.implemented && $0.permissions.contains(.accessibility) && settings.isEnabled($0.id)
        }
    }

    public static func needsFinderStatus(_ settings: TweakSettings) -> Bool {
        settings.isEnabled(.finderNewFile) || settings.isEnabled(.finderContextMenu)
    }

    /// What the status file says about one tweak. The order of the checks is the order of the
    /// answers a person needs: unavailable first, then off, then the permission that blocks it.
    public func state(for id: TweakID) -> TweakRuntimeStatus.TweakState {
        let definition = TweakCatalog.definition(for: id)
        if !definition.implemented {
            return .unavailable(definition.unavailableReason ?? "Coming soon")
        }
        guard settings.isEnabled(id) else { return .off }
        if definition.permissions.contains(.accessibility), !accessibilityGranted {
            return restartRequired
                ? .needsPermission("Restart MacHelper to use the \(settingsListName) permission")
                : .needsPermission
        }
        if id == .windowSwitcherMenu, let switcherHotKeyProblem {
            // The menu still works; only the configured shortcut does not.
            return TweakRuntimeStatus.TweakState(.active, reason: switcherHotKeyProblem)
        }
        if id == .finderNewFile, finder.automationDenied {
            return .needsPermission(
                "Allow MacHelper to control Finder in System Settings › Privacy & Security › Automation")
        }
        if id == .finderContextMenu, finder.extensionEnabled == false {
            return .needsPermission(
                "Enable the MacHelper Finder extension in System Settings › General › Login Items & Extensions")
        }
        return .active
    }

    public var states: [String: TweakRuntimeStatus.TweakState] {
        var states: [String: TweakRuntimeStatus.TweakState] = [:]
        for definition in TweakCatalog.all {
            states[definition.id.rawValue] = state(for: definition.id)
        }
        return states
    }
}
