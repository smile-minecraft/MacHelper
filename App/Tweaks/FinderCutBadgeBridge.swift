import Foundation
import Tweaks

/// App-side sender for the cut badge channel.
///
/// Posts the current cut paths as a distributed notification whose `object` is the JSON state, and
/// answers the extension's request for the latest state. Nothing here can fail loudly: the badge is
/// display-only, so a disabled extension or a dropped notification never affects cut and paste.
@MainActor
enum FinderCutBadgeBridge {
    private static var state = FinderCutBadgeState()
    private static var requestObserver: NSObjectProtocol?

    /// Answers an extension that starts (or restarts) after the cut with the current state.
    static func install() {
        guard requestObserver == nil else { return }
        requestObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(FinderCutBadgeState.requestNotification), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { post() }
        }
        // A fresh app has no cut: an extension still running from before the restart drops any
        // badge it kept, since this revision is newer than anything the earlier run posted.
        state = FinderCutBadgeState(revision: FinderCutBadgeState.nextRevision(after: 0), paths: [])
        post()
    }

    static func publish(paths: [String]) {
        // An unchanged list is not re-sent: the display sink fires on every cut-related key.
        guard paths.map(FinderCutBadgeState.normalized) != state.paths else { return }
        state = FinderCutBadgeState(revision: FinderCutBadgeState.nextRevision(after: state.revision),
                                    paths: paths.map(FinderCutBadgeState.normalized))
        post()
    }

    static func clear() { publish(paths: []) }

    private static func post() {
        guard let object = state.encoded() else { return }
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(FinderCutBadgeState.changeNotification), object: object, userInfo: nil,
            deliverImmediately: true)
    }
}
