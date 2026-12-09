import Foundation

/// Whether an option is worth showing for the settings a tweak currently has.
///
/// The rule is a pure function of the stored settings, so the Tweaks page and the tests agree
/// on it without opening the page. Options that do not depend on another option are always
/// shown; only the two below are conditional today.
public enum TweakOptionVisibility {
    public static func isVisible(_ optionID: String, for tweakID: TweakID, settings: TweakSettings) -> Bool {
        switch (tweakID, optionID) {
        case (.inputQuitGuard, "holdSeconds"):
            // The hold time only means something while the guard waits for a held press.
            settings.string("mode", for: .inputQuitGuard) == "hold"
        case (.finderNewFile, "customExtension"):
            // A custom extension is only read when the template is a custom file.
            settings.string("template", for: .finderNewFile) == FinderFileTemplate.custom.rawValue
        default:
            true
        }
    }
}
