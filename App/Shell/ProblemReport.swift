import AppKit
import Foundation
import SMCKit

/// The prefilled GitHub issue form behind Help → Report a Problem….
///
/// The URL is a pure function of `Facts`, so the only information that can reach the form is what
/// this file puts into it: the app version, the build number, the macOS version and the chip family.
/// A user name, host name, path or serial number is never read, let alone sent. The person can still
/// type anything they like into the form by hand, which is why the template asks them to read it
/// once more before sending.
enum ProblemReport {
    /// The repository that hosts the issue forms.
    static let repository = "https://github.com/smile-minecraft/MacHelper"

    /// The form the URL selects. Its field ids live in `.github/ISSUE_TEMPLATE/bug_report.yml`;
    /// GitHub copies a query parameter with a matching name into that field.
    static let template = "bug_report.yml"

    /// The prefilled fields, in the order they are appended to the query.
    enum Field: String, CaseIterable {
        case appVersion = "app_version"
        case buildNumber = "build_number"
        case macOSVersion = "macos_version"
        case chipFamily = "chip_family"
    }

    /// The environment facts the form is filled with. Every value is a plain string so the report
    /// reads the same whatever the caller knows.
    struct Facts: Equatable, Sendable {
        var appVersion: String
        var buildNumber: String
        var macOSVersion: String
        var chipFamily: String

        func value(for field: Field) -> String {
            switch field {
            case .appVersion: appVersion
            case .buildNumber: buildNumber
            case .macOSVersion: macOSVersion
            case .chipFamily: chipFamily
            }
        }
    }

    /// This app's facts, in the same words the About window shows.
    ///
    /// - Parameters:
    ///   - operatingSystemVersion: Injected for tests.
    ///   - chipFamily: Injected for tests; the app passes `ChipFamily.current.description`.
    ///   - infoDictionary: Injected for tests; the shipped app reads its own Info.plist.
    static func currentFacts(operatingSystemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                             chipFamily: String = ChipFamily.current.description,
                             infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> Facts {
        // A missing key is reported as `unknown` rather than left blank, so a form field never
        // arrives empty and unreadable.
        let version = (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let build = (infoDictionary?["CFBundleVersion"] as? String) ?? "unknown"
        let system = "\(operatingSystemVersion.majorVersion).\(operatingSystemVersion.minorVersion).\(operatingSystemVersion.patchVersion)"
        return Facts(appVersion: version, buildNumber: build, macOSVersion: system, chipFamily: chipFamily)
    }

    /// The issue form URL, or `nil` when the repository URL cannot be split into components.
    static func issueURL(facts: Facts,
                         base: String = ProblemReport.repository,
                         form: String = ProblemReport.template) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        components.path += "/issues/new"
        // The query is set through `percentEncodedQuery`; see `queryString(for:form:)`.
        components.percentEncodedQuery = queryString(for: facts, form: form)
        return components.url
    }

    /// `template` plus one `name=value` pair per field, with each value percent-encoded.
    ///
    /// `URLComponents.queryItems` leaves `&`, `=` and `+` unescaped inside a value, so a value
    /// that contains an ampersand would silently become a second field. Encoding every value with
    /// the unreserved set of RFC 3986 keeps one value per parameter, whatever the chip name says.
    static func queryString(for facts: Facts, form: String = ProblemReport.template) -> String {
        var pairs = ["template=\(percentEncoded(form))"]
        for field in Field.allCases {
            pairs.append("\(field.rawValue)=\(percentEncoded(facts.value(for: field)))")
        }
        return pairs.joined(separator: "&")
    }

    /// The unreserved characters of RFC 3986 §2.3: everything else is percent-encoded.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func percentEncoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Opens the form in the browser. Help → Report a Problem… is the only caller.
    @MainActor
    static func open(facts: Facts = ProblemReport.currentFacts()) {
        guard let url = issueURL(facts: facts) else { return }
        NSWorkspace.shared.open(url)
    }
}
