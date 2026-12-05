import SwiftUI

/// A compact, high-contrast warning at the top of the detail area. It explains what
/// happened in plain language and offers the one action that can fix it. Dismissing it
/// only hides the banner for this session; the sidebar indicator keeps warning.
struct HelperRecoveryBanner: View {
    @Bindable private var monitor = HelperHealthMonitor.shared

    /// Whether the banner is on screen. The page above moves down by the banner's measured height
    /// in the same update (see `MainView`), so the banner itself only has to arrive: the shared
    /// `stateSwap` cross-fades it and rises it a few points, and Reduce Motion keeps the fade and
    /// drops the rise. A slide from the top edge would need a marker `Motion` does not have yet.
    static var entryTransition: AnyTransition { Motion.stateSwap }

    var body: some View {
        // The stack is always on screen, so it is the one that owns the transaction that plays the
        // banner's insert and removal; the transition itself belongs to the card inside it. A
        // zero-height stack measures as 0 and takes no space.
        VStack(alignment: .leading, spacing: 0) {
            if monitor.shouldShowBanner {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.mhCallout)
                            .foregroundStyle(accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(monitor.bannerTitle)
                                .font(.mhCallout.weight(.semibold))
                                .foregroundStyle(Palette.text)
                            Text(monitor.bannerMessage)
                                .font(.mhCaption)
                                .foregroundStyle(Palette.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                            if let error = monitor.repairError {
                                Text(error)
                                    .font(.mhCaption)
                                    .foregroundStyle(Theme.rose)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityLabel("Repair error: \(error)")
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 8) {
                        if monitor.state.isRepairable {
                            Button {
                                Task { await monitor.reinstallNow() }
                            } label: {
                                HStack(spacing: 6) {
                                    if monitor.isRepairing { ProgressView().controlSize(.small) }
                                    Text("Repair Helper")
                                }
                            }
                            .disabled(monitor.isRepairing)
                        }
                        // Opens Login Items with the floating guide beside it.
                        Button("Open Login Items") { PermissionFlow.shared.openGuided(.helper) }
                        Button("Permission Details…") { PermissionFlow.shared.showInSettings(.helper) }
                        Spacer()
                        Button("Dismiss") { monitor.dismissBanner() }
                    }
                    .font(.mhCaption.weight(.medium))
                }
                .padding(14)
                .background(Palette.card)
                .surface()
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(accent)
                        .frame(width: 3)
                        .accessibilityHidden(true)
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
                // The card carries the transition; the stack around it is on screen the whole time,
                // so a transition attached there is never played and the banner appeared as a cut.
                .transition(Self.entryTransition)
            }
        }
        .animatesStateChanges(monitor.shouldShowBanner)
    }

    private var accent: Color {
        switch monitor.footerTone {
        case .alert: Theme.rose
        case .warning: Theme.amber
        case .healthy, .neutral: Theme.amber
        }
    }
}
