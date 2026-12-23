import Foundation
import Testing
@testable import MacHelper

/// Help → Report a Problem… hands exactly one thing to the outside world: this URL. Every
/// expectation below is about what can, and cannot, end up in it.
///
/// The field ids are shared with `.github/ISSUE_TEMPLATE/bug_report.yml`: GitHub copies a query
/// parameter into the form field with the same id, so the two lists have to stay identical.
@Suite struct ProblemReportTests {
    private static let facts = ProblemReport.Facts(appVersion: "0.9.2",
                                                  buildNumber: "7",
                                                  macOSVersion: "14.5.0",
                                                  chipFamily: "Apple M4 Pro")

    /// The query as GitHub reads it, decoded.
    private static func query(of url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }

    @Test func theURLIsTheNewIssueFormOfTheRepository() throws {
        let url = try #require(ProblemReport.issueURL(facts: Self.facts))
        #expect(url.scheme == "https")
        #expect(url.host() == "github.com")
        #expect(url.path() == "/smile-minecraft/MacHelper/issues/new")
    }

    @Test func theFormIsSelectedAndEveryFactIsFilledIn() throws {
        let url = try #require(ProblemReport.issueURL(facts: Self.facts))
        let query = Self.query(of: url)
        #expect(query["template"] == "bug_report.yml")
        #expect(query["app_version"] == "0.9.2")
        #expect(query["build_number"] == "7")
        #expect(query["macos_version"] == "14.5.0")
        #expect(query["chip_family"] == "Apple M4 Pro")
    }

    @Test func theQueryCarriesNothingButTheTemplateAndTheFourFields() throws {
        let url = try #require(ProblemReport.issueURL(facts: Self.facts))
        // One parameter too many would be a field the form does not have — and, more importantly,
        // one more fact leaving the Mac than this feature promises.
        #expect(Set(Self.query(of: url).keys) == Set(["template"] + ProblemReport.Field.allCases.map(\.rawValue)))
        #expect(ProblemReport.Field.allCases.map(\.rawValue)
                == ["app_version", "build_number", "macos_version", "chip_family"])
    }

    @Test func valuesWithReservedCharactersKeepTheirPlace() throws {
        let facts = ProblemReport.Facts(appVersion: "0.9.2 (beta+1)",
                                        buildNumber: "7",
                                        macOSVersion: "14.5.0",
                                        chipFamily: "Unknown (Intel(R) Core & Co % = +)")
        let url = try #require(ProblemReport.issueURL(facts: facts))
        let query = Self.query(of: url)
        // The ampersand inside the chip name must not start a second parameter.
        #expect(query.count == 5)
        #expect(query["chip_family"] == "Unknown (Intel(R) Core & Co % = +)")
        #expect(query["app_version"] == "0.9.2 (beta+1)")
        // Encoded in the URL text itself, not only for the form.
        #expect(url.absoluteString.contains("%20"))
        #expect(!url.absoluteString.contains("&Co"))
    }

    @Test func theDefaultFactsAreTheBuildAndTheMac() {
        let facts = ProblemReport.currentFacts(
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 1),
            chipFamily: "Apple M4",
            infoDictionary: ["CFBundleShortVersionString": "9.9.9", "CFBundleVersion": "42"])
        #expect(facts == ProblemReport.Facts(appVersion: "9.9.9", buildNumber: "42",
                                            macOSVersion: "14.5.1", chipFamily: "Apple M4"))
    }

    @Test func aMissingBundleValueSaysUnknownInsteadOfNothing() {
        let facts = ProblemReport.currentFacts(
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0),
            chipFamily: "Apple M1",
            infoDictionary: [:])
        // A blank field in the form would say less than "unknown" does.
        #expect(facts.appVersion == "unknown")
        #expect(facts.buildNumber == "unknown")
    }

    @Test func noUserNameNoHomeNoHostNameReachesTheURL() throws {
        let url = try #require(ProblemReport.issueURL(facts: ProblemReport.currentFacts()))
        // The repository path is a fixed constant and its owner ("smile-minecraft") can share a
        // word with a developer's user name (for example "smile"), so only the URL prefix is
        // pinned and the machine details are checked against the query alone.
        #expect(url.scheme == "https")
        #expect(url.host() == "github.com")
        #expect(url.path() == "/smile-minecraft/MacHelper/issues/new")
        #expect(url.fragment == nil)
        let rawQuery = try #require(url.query)
        let decodedValues = Self.query(of: url).values.joined(separator: "\n")
        for text in [rawQuery, decodedValues] {
            #expect(!text.contains(NSUserName()))
            #expect(!text.contains(FileManager.default.homeDirectoryForCurrentUser.path))
            #expect(!text.contains(ProcessInfo.processInfo.hostName))
            #expect(!text.contains("/Users/"))
        }
    }
}
