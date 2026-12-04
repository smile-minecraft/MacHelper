import FanControl
import SwiftUI

struct FanAutoSwitchSection: View {
    @Bindable var switcher: FanAutoSwitcher

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Switch profiles automatically", isOn: $switcher.enabled).font(.mhHeadline)
                Spacer()
                Menu("Add Rule") {
                    Button("When an App Is Running…") { switcher.addAppRule() }
                    Button("On Battery") { switcher.addPowerRule(battery: true) }
                    Button("On the Power Adapter") { switcher.addPowerRule(battery: false) }
                }
                .fixedSize()
            }
            Text("The first matching rule wins. When none matches, the setting you applied above is used.")
                .font(.mhCaption).foregroundStyle(Palette.textMuted)
            VStack(alignment: .leading, spacing: 8) {
                ForEach($switcher.rules) { $rule in
                    HStack {
                        Image(systemName: switcher.activeRule?.id == rule.id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(switcher.activeRule?.id == rule.id ? Theme.mint : Palette.textMuted)
                        Text(rule.trigger.title)
                        Spacer()
                        Picker("Profile", selection: $rule.target) {
                            ForEach(FanAutoRule.Target.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().frame(width: 140)
                        Button { switcher.rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                    }
                    .font(.mhCallout)
                    // Rules read as off while automatic switching is off; the tone change is a
                    // state change, so it fades with the same curve as the caption instead of
                    // snapping, and only the row that changed is asked.
                    .opacity(switcher.enabled ? 1 : 0.5)
                    .animatesStateChanges(switcher.enabled)
                    .transition(Motion.swap)
                }
            }
            // Adding or removing a rule is a row appearing or leaving; a rule that only changes
            // its profile is not animated here. The stack above is always on screen, so it is the
            // one that owns the transaction that plays the insert and the removal.
            .animatesStateChanges(switcher.rules.map(\.id))
            Group {
                if let active = switcher.activeRule {
                    Text("Now: \(active.target.title) (\(active.trigger.title))").font(.mhCaption).foregroundStyle(Theme.mint)
                }
            }
            .transition(Motion.stateSwap)
            if let e = switcher.lastError { Text(e).font(.mhCaption).foregroundStyle(Theme.orange) }
        }
        // The rule that is active changes as apps open and close; that is a caption appearing or
        // being replaced, and a small fade keeps it readable without moving the rows below it.
        .animatesStateChanges(switcher.activeRule?.id)
    }
}
