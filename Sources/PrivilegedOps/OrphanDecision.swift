import Foundation

/// Decides whether the root Helper has been orphaned: the app bundle it was launched from is gone
/// for good, so it must hand the fans back and exit.
///
/// Pure state machine: no file system, no clock, no logging. The caller feeds one presence check
/// and a monotonic timestamp at a time and acts on the verdict.
///
/// Triggering is deliberately slow. Sparkle and Homebrew both replace the app by moving the old
/// bundle away before putting the new one in place, and a check that lands in that window must not
/// count as the app having been removed. Both conditions have to hold at the same time: enough
/// consecutive misses *and* enough time since the first one.
public struct OrphanDecision: Sendable {
    /// How much absence it takes before the Helper believes the app is gone.
    public struct Thresholds: Sendable, Equatable {
        /// Consecutive checks that have to report the bundle missing.
        public var consecutiveMisses: Int
        /// Time that has to pass between the first miss and the verdict.
        public var gracePeriod: Duration

        public init(consecutiveMisses: Int = 5, gracePeriod: Duration = .seconds(300)) {
            self.consecutiveMisses = max(1, consecutiveMisses)
            self.gracePeriod = gracePeriod
        }
    }

    public enum Verdict: Sendable, Equatable {
        /// Not enough evidence yet; the Helper keeps running its policy.
        case keepRunning
        /// The app is gone for good: hand the fans back, clean up and exit.
        case orphaned
    }

    public let thresholds: Thresholds

    /// Length of the current unbroken absence streak.
    public private(set) var consecutiveMisses = 0
    /// Monotonic timestamp of the first miss of the current streak, nil when the app is present.
    public private(set) var firstMissAt: Duration?
    /// Set once the verdict is `orphaned`. The Helper has already given the fans back at that
    /// point, so it does not go back to running a policy even if the bundle shows up again.
    public private(set) var isOrphaned = false

    public init(thresholds: Thresholds = Thresholds()) {
        self.thresholds = thresholds
    }

    /// Feeds one check of the app bundle. `present` is the result of looking for the bundle at the
    /// path the Helper fixed at launch; `uptime` must come from a clock that does not advance
    /// while the Mac sleeps, so time spent asleep neither counts towards the grace period nor
    /// restarts it.
    @discardableResult
    public mutating func record(present: Bool, at uptime: Duration) -> Verdict {
        if isOrphaned { return .orphaned }
        guard !present else {
            // The app is back: an absence streak only counts while it is unbroken, and the grace
            // period starts over with the next miss.
            consecutiveMisses = 0
            firstMissAt = nil
            return .keepRunning
        }
        consecutiveMisses += 1
        let start = firstMissAt ?? uptime
        firstMissAt = start
        // A timestamp below the first miss (a clock that should not go backwards) counts as no
        // time passing rather than as a satisfied grace period.
        let elapsed = uptime >= start ? uptime - start : .zero
        guard consecutiveMisses >= thresholds.consecutiveMisses, elapsed >= thresholds.gracePeriod else {
            return .keepRunning
        }
        isOrphaned = true
        return .orphaned
    }
}

/// Whether the Helper may delete its own settings after it decided to leave.
///
/// The fans always go back to the firmware. The policy file is a different question: an app on an
/// external disk that is simply not mounted right now still exists, so its settings stay until the
/// disk comes back. Only a bundle that is genuinely gone takes its settings with it.
public enum OrphanSettingsPolicy {
    public enum Action: Sendable, Equatable {
        /// Leave the policy file and its folder alone.
        case keep
        /// Delete the policy file, and the folder if that leaves it empty.
        case remove
    }

    /// `/Volumes/<Name>` when `path` sits on an external volume, nil for anything else.
    public static func volumeMountPoint(ofAppAt path: String) -> String? {
        let prefix = "/Volumes/"
        guard path.hasPrefix(prefix) else { return nil }
        let rest = path.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let name = rest[rest.startIndex..<slash]
        // Something has to live below the volume: the volume root itself is never an app bundle.
        let below = rest[rest.index(after: slash)...]
        guard !name.isEmpty, !below.isEmpty else { return nil }
        return prefix + name
    }

    /// `volumeIsMounted` answers for a `/Volumes/<Name>` mount point and is only asked for apps on
    /// external volumes.
    public static func action(appAt path: String, volumeIsMounted: (String) -> Bool) -> Action {
        guard let mountPoint = volumeMountPoint(ofAppAt: path) else { return .remove }
        return volumeIsMounted(mountPoint) ? .remove : .keep
    }
}
