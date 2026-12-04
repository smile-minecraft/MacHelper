import Foundation
import Testing
@testable import CleanEngine

/// The text list reads the catalog Homebrew already has on disk: it no longer runs `brew update`
/// on its own, so it has to say how to get a fresher catalog.
@Suite struct BrewCatalogHintTests {
    @Test func aListWithoutRefreshSaysHowToRefresh() {
        let hint = HomebrewUpdates.catalogHint(refresh: false, json: false)
        #expect(hint?.contains("--refresh") == true)
        #expect(hint?.localizedCaseInsensitiveContains("catalog") == true)
    }

    @Test func aRefreshedListCarriesNoHint() {
        #expect(HomebrewUpdates.catalogHint(refresh: true, json: false) == nil)
    }

    @Test func jsonOutputKeepsItsShapeWithoutTheHint() {
        #expect(HomebrewUpdates.catalogHint(refresh: false, json: true) == nil)
        #expect(HomebrewUpdates.catalogHint(refresh: true, json: true) == nil)
    }
}
