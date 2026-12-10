import Foundation
import Tweaks

/// App-side writer for the cut badge channel.
///
/// Writes the current cut paths to the shared App Group container and posts a distributed
/// notification (revision only). The Finder extension reads the container itself. Every failure
/// here is swallowed on purpose: the badge is display-only, so a missing container, a disabled
/// extension, or a failed post must never break cut/copy/paste. The container directory can be
/// injected for tests.
@MainActor
enum FinderCutBadgeBridge {
    private static var revision = 0

    /// Test seam: where the state file lives. Nil means the real App Group container.
    static var containerOverride: URL?

    static func publish(paths: [String]) {
        revision += 1
        let state = FinderCutBadgeState(revision: revision, paths: paths)
        guard let directory = containerOverride ?? FinderCutBadgeState.containerURL()
        else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? state.write(to: directory)
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(FinderCutBadgeState.changeNotification), object: nil, userInfo: nil, deliverImmediately: true)
    }

    static func clear() { publish(paths: []) }
}
