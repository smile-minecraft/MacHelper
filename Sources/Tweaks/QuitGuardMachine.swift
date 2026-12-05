import CoreGraphics
import Foundation

/// Whether a guarded ⌘Q / ⌘W press is let through, and what has to happen for it to happen.
///
/// The guard has two modes and both are stateful: `hold` swallows a key-down until the same key has
/// been held long enough, `doublePress` lets the second deliberate press through. The state lives
/// here, as plain values, because the surrounding behaviour runs on the event tap's thread and can
/// only be tested through it; every rule below is decided by a value.
///
/// The one thing a person must never see is the guard acting on a press it did not guard: a press in
/// an excluded app, a press of MacHelper itself, and a modified variant such as ⇧⌘Q all pass straight
/// to the app, and none of them may count as one half of a double press. Pressing ⌘Q, then ⇧⌘Q (Log
/// Out), then ⌘Q is one deliberate quit and one system command, not two deliberate presses.
///
/// States:
/// - `idle`: nothing is being held.
/// - `holding`: a key-down was swallowed and its timer is running under `token`.
///
/// Legal transitions:
/// - `keyDown` of a plain guarded key while `idle` (hold mode) → `holding`, answer `suppress`.
/// - `holdElapsed(token)` for the current token → `idle`, answer `repost(token)` once.
/// - `keyUp` of the held key → `idle`, answer `suppress` with the "hold" hint.
/// - `flagsChanged` to a chord that is no longer plain ⌘Q/⌘W → `idle`, pass on.
/// - `frontmostChanged` to another process → `idle`, and the previous press is forgotten.
/// - any guarded-key press that is not guarded (modified, excluded app, own process) → `idle`, pass
///   on: it is a different command and it also cancels a pending double press.
public struct QuitGuardMachine: Equatable, Sendable {
    /// Everything the guard reads from settings and the workspace.
    public struct Config: Equatable, Sendable {
        public var enabled: Bool
        public var doublePress: Bool
        public var holdSeconds: Double
        public var guardCloseWindow: Bool
        public var excludedApps: [String]
        public var frontmostBundleID: String?
        public var ownBundleID: String

        public init(enabled: Bool = false, doublePress: Bool = false, holdSeconds: Double = 0.6,
                    guardCloseWindow: Bool = false, excludedApps: [String] = [],
                    frontmostBundleID: String? = nil,
                    ownBundleID: String = "com.machelper.MacHelper") {
            self.enabled = enabled
            self.doublePress = doublePress
            self.holdSeconds = holdSeconds
            self.guardCloseWindow = guardCloseWindow
            self.excludedApps = excludedApps
            self.frontmostBundleID = frontmostBundleID
            self.ownBundleID = ownBundleID
        }

        public init(enabled: Bool, settings: TweakSettings, frontmostBundleID: String?,
                    ownBundleID: String = "com.machelper.MacHelper") {
            self.init(
                enabled: enabled,
                doublePress: settings.string("mode", for: .inputQuitGuard) == "doublePress",
                holdSeconds: settings.double("holdSeconds", for: .inputQuitGuard),
                guardCloseWindow: settings.bool("guardCloseWindow", for: .inputQuitGuard),
                excludedApps: settings.stringList("excludedApps", for: .inputQuitGuard),
                frontmostBundleID: frontmostBundleID,
                ownBundleID: ownBundleID)
        }
    }

    /// One input, as the event tap sees it.
    public enum Input: Equatable, Sendable {
        case keyDown(keyCode: UInt16, flags: UInt64, autorepeat: Bool)
        case keyUp(keyCode: UInt16)
        case flagsChanged(flags: UInt64)
        case holdElapsed(token: UInt64)
        case frontmostChanged(bundleID: String?, pid: pid_t)
        case reset
    }

    /// What the tap should do with the event.
    public enum Output: Equatable, Sendable {
        /// Let the app see the event.
        case pass
        /// Swallow the event, optionally saying why.
        case suppress(hint: TweakRules.GuardHint?)
        /// The hold completed: post the key-down that was swallowed under `token`, once.
        case repost(token: UInt64)
    }

    /// How long two deliberate presses may be apart.
    public static let doublePressInterval: TimeInterval = 0.4
    /// The smallest hold the guard will wait for, whatever the setting says.
    public static let minimumHold: TimeInterval = 0.2

    /// A swallowed key-down waiting for its hold, with the token that identifies it.
    public struct Holding: Equatable, Sendable {
        public var keyCode: UInt16
        public var token: UInt64

        public init(keyCode: UInt16, token: UInt64) {
            self.keyCode = keyCode
            self.token = token
        }
    }

    /// The last deliberate press, for the double-press mode.
    public struct LastPress: Equatable, Sendable {
        public var keyCode: UInt16
        public var at: Date

        public init(keyCode: UInt16, at: Date) {
            self.keyCode = keyCode
            self.at = at
        }
    }

    public private(set) var config = Config()
    /// The swallowed key-down waiting for its hold, with the token that identifies it.
    public private(set) var holding: Holding?
    /// The last deliberate press, for the double-press mode.
    public private(set) var lastPress: LastPress?
    /// The process the pending press belongs to.
    public private(set) var frontmostPID: pid_t?
    private var nextToken: UInt64 = 0

    public init(config: Config = Config()) {
        self.config = config
    }

    /// The delay before the hold completes, never shorter than `minimumHold`.
    public var holdDelay: TimeInterval { max(config.holdSeconds, Self.minimumHold) }

    public mutating func configure(_ config: Config) {
        // Turning the guard off drops everything it remembered: a press that started before the
        // setting changed must not complete (or count) afterwards.
        if self.config.enabled, !config.enabled { holding = nil; lastPress = nil }
        self.config = config
    }

    public mutating func handle(_ input: Input, at now: Date) -> Output {
        switch input {
        case .reset:
            holding = nil
            lastPress = nil
            return .pass

        case .frontmostChanged(let bundleID, let pid):
            // A pending press belongs to the app that was in front when it went down; switching apps
            // drops it, so the hold can never complete on a different app. Compared by process, so
            // two apps without a bundle id still count as a switch.
            if frontmostPID != pid { holding = nil; lastPress = nil }
            frontmostPID = pid
            config.frontmostBundleID = bundleID
            return .pass

        case .flagsChanged(let flags):
            // Releasing ⌘, or adding ⇧/⌥/⌃, before the hold completes cancels the pending quit: the
            // shortcut being held is no longer plain ⌘Q / ⌘W.
            if let holding, !TweakRules.isGuardedKey(keyCode: holding.keyCode, flags: flags, guardCloseWindow: true) {
                self.holding = nil
            }
            return .pass

        case .keyUp(let keyCode):
            guard config.enabled else { return .pass }
            // The release of a press still waiting means it was let go too early, whatever the
            // modifiers or the frontmost app are by now.
            if let holding, holding.keyCode == keyCode {
                self.holding = nil
                return .suppress(hint: TweakRules.guardHint(keyCode: keyCode, doublePress: false))
            }
            return .pass

        case .holdElapsed(let token):
            guard let holding, holding.token == token else { return .pass }
            self.holding = nil
            return .repost(token: token)

        case .keyDown(let keyCode, let flags, let autorepeat):
            guard config.enabled else { return .pass }
            let guarded = TweakRules.isGuardedKey(keyCode: keyCode, flags: flags, guardCloseWindow: config.guardCloseWindow)
            let quitKey = keyCode == TweakRules.keyQ || keyCode == TweakRules.keyW
            guard guarded else {
                // A modified variant (⇧⌘Q), or a key the guard does not cover. It is a different
                // command, so it also ends a double press: two ⌘Q presses with another ⌘-command in
                // between are not one deliberate double press.
                if quitKey { lastPress = nil }
                return .pass
            }
            guard TweakRules.shouldGuardQuit(bundleID: config.frontmostBundleID, excludedApps: config.excludedApps,
                                             ownBundleID: config.ownBundleID) else {
                // MacHelper itself and the excluded apps are never guarded; a press there is not half
                // of a double press either.
                lastPress = nil
                return .pass
            }
            // Auto-repeat is not a second deliberate press.
            if autorepeat { return .suppress(hint: nil) }

            if config.doublePress {
                if let last = lastPress, last.keyCode == keyCode,
                   TweakRules.doublePressAllowed(previousPressAt: last.at, now: now, interval: Self.doublePressInterval) {
                    lastPress = nil
                    return .pass
                }
                lastPress = LastPress(keyCode: keyCode, at: now)
                return .suppress(hint: TweakRules.guardHint(keyCode: keyCode, doublePress: true))
            }

            // A second key-down while the first is still held: the first press owns the timer, and
            // the second is swallowed so the app cannot see half of a guarded shortcut.
            if holding != nil { return .suppress(hint: nil) }
            nextToken &+= 1
            let token = nextToken
            holding = Holding(keyCode: keyCode, token: token)
            return .suppress(hint: nil)
        }
    }
}
