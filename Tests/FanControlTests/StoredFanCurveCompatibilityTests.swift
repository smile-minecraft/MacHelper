import Foundation
import Testing
@testable import FanControl

/// The custom curve is stored in the settings domain. It is untrusted input on the way back in:
/// a hand-edited or corrupted domain must not reach the Helper as a NaN speed or a fraction above
/// 1, and a curve saved by an older build (a bare point array) must still load.
@Suite struct StoredFanCurveCompatibilityTests {
    @Test func decodingClampsFractionsIntoTheCurveRange() throws {
        let high = try JSONDecoder().decode(
            FanCurve.Point.self, from: Data(#"{"celsius": 90, "fraction": 1.5}"#.utf8))
        #expect(high.fraction == 1)
        let low = try JSONDecoder().decode(
            FanCurve.Point.self, from: Data(#"{"celsius": 90, "fraction": -0.4}"#.utf8))
        #expect(low.fraction == 0)
        #expect(low.celsius == 90)
    }

    @Test func decodingRejectsNonFiniteValues() {
        for field in ["celsius", "fraction"] {
            let value = field == "celsius" ? "nan" : "infinity"
            #expect(throws: DecodingError.self) {
                _ = try PropertyListDecoder().decode(FanCurve.Point.self, from: Self.plist(field: field, value: value))
            }
        }
    }

    @Test func legacyPointArrayStillLoads() throws {
        // What the app wrote before the stored shape became a curve: a bare, unsorted array.
        let legacy = try JSONEncoder().encode([
            FanCurve.Point(celsius: 100, fraction: 1),
            FanCurve.Point(celsius: 40, fraction: 0),
        ])
        let points = try #require(StoredFanCurve.decode(legacy))
        #expect(points.map(\.celsius) == [40, 100])
        #expect(points.map(\.fraction) == [0, 1])
        #expect(StoredFanCurve.decode(Data("not json".utf8)) == nil)
    }

    @Test func storedCurveRoundTripsAsACurve() throws {
        let points = [FanCurve.Point(celsius: 55, fraction: 0.2), FanCurve.Point(celsius: 85, fraction: 0.9)]
        let data = try StoredFanCurve.encode(points)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["points"] != nil, "the stored shape is a curve, not a bare array")
        #expect(StoredFanCurve.decode(data) == points)
    }

    private static func plist(field: String, value: String) -> Data {
        let other = field == "celsius" ? "<key>fraction</key><real>0.5</real>" : "<key>celsius</key><real>80</real>"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>\(field)</key><real>\(value)</real>\(other)</dict></plist>
        """
        return Data(xml.utf8)
    }
}
