import Foundation
import Testing
import Tweaks

/// The conditional options on the Tweaks page: an option is shown only while it means
/// something for the settings the person has picked, and everything else stays put.
@Suite struct TweakOptionVisibilityTests {
    @Test func holdSecondsShowsOnlyInHoldMode() throws {
        var settings = TweakSettings()
        #expect(TweakOptionVisibility.isVisible("holdSeconds", for: .inputQuitGuard, settings: settings),
                "the default mode is hold, so the slider starts on screen")

        settings.setValue("mode", for: .inputQuitGuard, to: .string("doublePress"))
        #expect(!TweakOptionVisibility.isVisible("holdSeconds", for: .inputQuitGuard, settings: settings),
                "double-press has no hold time to offer")

        settings.setValue("mode", for: .inputQuitGuard, to: .string("hold"))
        #expect(TweakOptionVisibility.isVisible("holdSeconds", for: .inputQuitGuard, settings: settings))
    }

    @Test func customExtensionShowsOnlyForTheCustomTemplate() throws {
        var settings = TweakSettings()
        #expect(!TweakOptionVisibility.isVisible("customExtension", for: .finderNewFile, settings: settings),
                "the default template is plain text, which carries its own extension")

        for template in FinderFileTemplate.allCases.filter({ $0 != .custom }) {
            settings.setValue("template", for: .finderNewFile, to: .string(template.rawValue))
            #expect(!TweakOptionVisibility.isVisible("customExtension", for: .finderNewFile, settings: settings),
                    "\(template.rawValue) files do not ask for a custom extension")
        }

        settings.setValue("template", for: .finderNewFile, to: .string(FinderFileTemplate.custom.rawValue))
        #expect(TweakOptionVisibility.isVisible("customExtension", for: .finderNewFile, settings: settings))
    }

    /// Every other option of every tweak keeps showing, whatever the governing settings are:
    /// hiding one by accident would take a working setting off the page.
    @Test func everyOtherOptionAlwaysShows() throws {
        var settings = TweakSettings()
        settings.setValue("mode", for: .inputQuitGuard, to: .string("doublePress"))
        settings.setValue("template", for: .finderNewFile, to: .string(FinderFileTemplate.text.rawValue))

        for definition in TweakCatalog.all {
            for option in definition.options {
                let conditional = (definition.id == .inputQuitGuard && option.id == "holdSeconds")
                    || (definition.id == .finderNewFile && option.id == "customExtension")
                #expect(TweakOptionVisibility.isVisible(option.id, for: definition.id, settings: settings) || conditional,
                        "\(definition.id.rawValue)/\(option.id) must stay visible")
            }
        }
    }

    @Test func theGoverningOptionsThemselvesStayVisible() throws {
        var settings = TweakSettings()
        settings.setValue("mode", for: .inputQuitGuard, to: .string("doublePress"))
        settings.setValue("template", for: .finderNewFile, to: .string(FinderFileTemplate.custom.rawValue))
        #expect(TweakOptionVisibility.isVisible("mode", for: .inputQuitGuard, settings: settings))
        #expect(TweakOptionVisibility.isVisible("template", for: .finderNewFile, settings: settings))
    }
}
