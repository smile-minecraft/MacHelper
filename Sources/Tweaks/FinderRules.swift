import CoreGraphics
import Foundation

/// The rules behind the Finder tweaks that run on the event tap's thread. They are pure so they can
/// be tested on a Mac without Accessibility permission, and so the tap callback stays cheap.
public enum FinderRules {
    public static let bundleID = "com.apple.finder"

    // Virtual key codes (ANSI layout), the same values CGEvent reports.
    public static let keyX: UInt16 = 7
    public static let keyC: UInt16 = 8
    public static let keyV: UInt16 = 9
    public static let keyN: UInt16 = 45
    public static let keyReturn: UInt16 = 36
    public static let keyEscape: UInt16 = 53

    // MARK: - Focus

    /// Accessibility roles that mean the caret is in text: renaming a file, the search field, the
    /// path bar. Keys typed there belong to the text, never to a file move.
    ///
    /// A missing role (Finder did not answer within the timeout) counts as text as well: leaving
    /// ⌘X/⌘V alone is always safe, moving files the person did not mean to move is not.
    public static func isTextFocus(_ role: String?) -> Bool {
        switch role {
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField", "AXWebArea":
            true
        case nil:
            true
        default:
            false
        }
    }

    /// Whether ⌘X should start a cut, from the number of items selected in the focused Finder view
    /// (nil when Finder did not say). With nothing selected Finder copies nothing, and a cut armed
    /// over an unchanged clipboard could pair with whatever writes the clipboard next, so ⌘X is
    /// left to Finder. An unknown count falls back to the clipboard check at paste time.
    public static func shouldArmCut(selectedCount: Int?) -> Bool {
        selectedCount != 0
    }

    // MARK: - Chords

    public enum Chord: Equatable, Sendable {
        case cut, copy, paste, escape
    }

    /// The plain-⌘ chords the tweak replaces. Modified variants (⇧⌘X, ⌥⌘V, ⌃⌘V) keep their meaning.
    /// Escape disarms whatever is left of a cut even when it carries modifiers.
    public static func chord(keyCode: UInt16, flags: UInt64) -> Chord? {
        if keyCode == keyEscape { return .escape }
        guard flags & TweakRules.commandFlag != 0,
              flags & (TweakRules.shiftFlag | TweakRules.alternateFlag | TweakRules.controlFlag) == 0 else { return nil }
        switch keyCode {
        case keyX: return .cut
        case keyC: return .copy
        case keyV: return .paste
        default: return nil
        }
    }
}

/// What the tweak remembers between ⌘X and ⌘V. Finder has no cut of its own, so ⌘X is sent on as a
/// copy and the next plain ⌘V in Finder is sent on as ⌥⌘V.
///
/// The session only lives for a moment (30 s) and is cancelled by Escape, by a new copy, and by
/// switching to another app: after any of those, the clipboard is no longer what the person cut.
public struct FinderCutSession: Equatable, Sendable {
    public static let lifetime: TimeInterval = 30
    private var armedAt: Date?
    /// The clipboard change counts that still hold what was cut. A paste only moves while the
    /// clipboard is one of them: anything else (a copy from a menu, a clipboard manager, Universal
    /// Clipboard, or a ⌘X with nothing selected) means ⌘V would move files the person only copied.
    private var clipboard: ClosedRange<Int>?

    public init() {}

    public var isArmed: Bool { armedAt != nil }

    /// `clipboard` nil leaves the change count unchecked.
    public mutating func arm(at date: Date, clipboard: ClosedRange<Int>? = nil) {
        armedAt = date
        self.clipboard = clipboard
    }

    public mutating func disarm() { armedAt = nil; clipboard = nil }

    /// Whether the clipboard still holds the cut items.
    public func holdsCut(changeCount: Int) -> Bool {
        clipboard.map { $0.contains(changeCount) } ?? true
    }

    public func isArmed(at now: Date) -> Bool {
        guard let armedAt else { return false }
        let elapsed = now.timeIntervalSince(armedAt)
        return elapsed >= 0 && elapsed <= Self.lifetime
    }

    /// Takes an armed session for the paste that is about to happen: a move ends the cut, exactly
    /// like moving a file ends a cut in Finder. An expired session is not taken.
    public mutating func consume(now: Date, changeCount: Int? = nil) -> Bool {
        defer { disarm() }
        guard isArmed(at: now) else { return false }
        if let changeCount, !holdsCut(changeCount: changeCount) { return false }
        return true
    }
}


/// The pure cut-display state: which files are currently cut and whether anything should be shown.
///
/// This type only decides display. It never touches the clipboard, Finder, or the file system, and
/// it does not replace FinderCutSession: the session still owns whether the paste really moves files.
/// Every path that ends a cut (paste, Escape, copy, app switch, timeout) funnels through clear(),
/// so the badge and the hint cannot outlive the cut they describe.
public struct FinderCutDisplay: Equatable, Sendable {
    /// Files currently shown as cut. Empty means nothing to show.
    public private(set) var paths: [String]
    /// Whether the user has turned the badge on. Kept here so option-off is a display decision
    /// testable without AppKit, while the badge channel itself stays presentation-only.
    public private(set) var badgeEnabled: Bool

    public init(badgeEnabled: Bool = true) {
        paths = []
        self.badgeEnabled = badgeEnabled
    }

    public var isShowing: Bool { !paths.isEmpty }
    public var itemCount: Int { paths.count }

    /// Paths the Finder extension should badge right now. Empty when nothing is cut or the option is off.
    public var badgePaths: [String] { badgeEnabled ? paths : [] }

    /// Options changes: turning the badge off drops it from `badgePaths` at once, so a stale
    /// scissor cannot linger, while the hint for the cut in progress stays.
    public mutating func setBadgeEnabled(_ enabled: Bool) {
        badgeEnabled = enabled
    }

    /// A new cut replaces the previous one (a second cut replaces the first, like real Finder).
    public mutating func showCut(paths newPaths: [String]) {
        paths = Self.normalized(newPaths)
    }

    /// Every cut-ending event lands here: paste, Escape, copy, app switch, timeout.
    public mutating func clear() { paths = [] }

    private static func normalized(_ input: [String]) -> [String] {
        var seen = Set<String>()
        return input.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// What travels between the app and the Finder extension for the cut badge.
///
/// The app posts the whole state as the distributed notification's `object` string (JSON); a
/// string object is the one payload a sandboxed extension reliably receives, and no App Group is
/// needed, which a Developer ID build without a provisioning profile could not use. The extension
/// asks for the current state with `requestNotification` when it starts, so a late-starting or
/// restarted extension still converges on the app's latest cut. The newest revision wins; an
/// answer to the extension's request repeats the current revision and is accepted as well.
public struct FinderCutBadgeState: Codable, Equatable, Sendable {
    /// Caps on untrusted (distributed-notification) input: a forged state must not be able to
    /// freeze the extension's revision or stall its main thread with an unbounded path list.
    public static let maxPaths = 500
    /// Largest plausible jump between two legitimate revisions. Revisions are milliseconds
    /// since 2001, so a day of slack covers a paused app, a long extension run and clock steps;
    /// anything beyond it (e.g. `Int64.max`) is treated as forged and dropped.
    public static let maxRevisionJump = 86_400_000

    public var revision: Int
    public var paths: [String]

    public init(revision: Int = 0, paths: [String] = []) {
        self.revision = revision
        self.paths = paths
    }

    /// Normalized paths worth badging: absolute, at most `maxPaths`, and outside system areas a
    /// forged notification must never be able to spoof or stall (exact prefix + "/" boundary).
    public static func badgeablePaths(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for path in raw where out.count < maxPaths {
            let normalized = Self.normalized(path)
            guard normalized.hasPrefix("/"), seen.insert(normalized).inserted,
                  !isSystemPath(normalized) else { continue }
            out.append(normalized)
        }
        return out
    }

    private static func isSystemPath(_ normalized: String) -> Bool {
        Self.excludedSystemPrefixes.contains { prefix in
            normalized == prefix || normalized.hasPrefix(prefix + "/")
        }
    }

    private static let excludedSystemPrefixes = ["/System", "/usr", "/Library", "/bin", "/sbin",
                                                 "/etc", "/var", "/private/var", "/private/etc",
                                                 "/dev", "/proc"]

    /// Whether `revision` may replace `current`: never backwards, and never by an implausible
    /// jump. Overflow-safe so `Int64.max` cannot wrap around into looking small.
    public static func isAcceptableRevision(_ revision: Int, after current: Int) -> Bool {
        guard revision >= current, revision < Int.max else { return false }
        let (jump, overflow) = revision.subtractingReportingOverflow(current)
        return !overflow && jump <= maxRevisionJump
    }

    /// One spelling for a path on both sides: symlinks resolved (/var → /private/var) and no
    /// trailing slash, so the app's clipboard paths match the URLs Finder asks the extension about.
    public static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// A revision that keeps growing across app restarts, so the extension can drop a stale or
    /// repeated notification: milliseconds since 2001, never less than the previous revision + 1.
    public static func nextRevision(after previous: Int, now: Date = Date()) -> Int {
        max(previous + 1, Int(now.timeIntervalSinceReferenceDate * 1_000))
    }

    /// App → extension: `object` is `encoded()`.
    public static let changeNotification = "com.machelper.MacHelper.finderCutBadge.changed"
    /// Extension → app: no payload; the app answers with `changeNotification`.
    public static let requestNotification = "com.machelper.MacHelper.finderCutBadge.request"

    public func encoded() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Nil for anything that is not a state the app posted, or that no legitimate app could
    /// have posted (negative revision, more than `maxPaths` paths, non-absolute entries). The
    /// revision-jump check needs the receiver's current revision, so it lives in
    /// `isAcceptableRevision` and is applied by the extension before adopting a state.
    public static func decode(_ object: Any?) -> FinderCutBadgeState? {
        guard let text = object as? String,
              let state = try? JSONDecoder().decode(FinderCutBadgeState.self, from: Data(text.utf8)),
              state.revision >= 0, state.paths.count <= maxPaths,
              state.paths.allSatisfy({ $0.hasPrefix("/") }) else { return nil }
        return state
    }
}
