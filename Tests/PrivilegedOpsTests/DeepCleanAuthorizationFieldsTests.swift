import Foundation
import Testing
@testable import PrivilegedOps

/// Anyone may add a right that does not exist yet, so the Helper rewrites the deep-clean right
/// unless the stored rule has exactly the shape it wrote. These checks pin the fields a planted
/// rule can use to outlive or dodge an administrator password.
@Suite struct DeepCleanAuthorizationFieldsTests {
    private var definition: [String: Any] { DeepCleanAuthorization.definition }

    @Test func theWrittenDefinitionIsExpected() {
        #expect(DeepCleanAuthorization.isExpected(definition))
    }

    @Test func anyTimeoutFieldIsRejected() {
        for timeout in [0, 0.0, -1, 300, 86_400, Double.nan] as [Any] {
            var planted = definition
            planted["timeout"] = timeout
            #expect(!DeepCleanAuthorization.isExpected(planted), "timeout \(timeout) was accepted")
        }
        var number = definition
        number["timeout"] = NSNumber(value: 0)
        #expect(!DeepCleanAuthorization.isExpected(number))
    }

    @Test func sessionOwnerIsRejected() {
        for owner in [true, NSNumber(value: 1)] as [Any] {
            var planted = definition
            planted["session-owner"] = owner
            #expect(!DeepCleanAuthorization.isExpected(planted), "session-owner \(owner) was accepted")
        }
        // A rule that does not demand the session owner is not a way around the password.
        var explicit = definition
        explicit["session-owner"] = false
        #expect(DeepCleanAuthorization.isExpected(explicit))
    }

    @Test func otherPlantedFieldsAreStillRejected() {
        for (key, value) in [("shared", true), ("allow-root", true), ("k-of-n", 1), ("group", "admin")] as [(String, Any)] {
            var planted = definition
            planted[key] = value
            #expect(!DeepCleanAuthorization.isExpected(planted), "\(key) was accepted")
        }
        var renamed = definition
        renamed["rule"] = "authenticate-user"
        #expect(!DeepCleanAuthorization.isExpected(renamed))
    }
}
