import Foundation

/// The custom curve the app keeps in the settings domain.
///
/// The stored shape is a `FanCurve`, the same as a policy's, so points arrive sorted and clamped.
/// Builds before this one wrote a bare `[FanCurve.Point]` under the same key; that shape still
/// loads, so upgrading keeps the user's curve instead of silently resetting it.
public enum StoredFanCurve {
    public static func encode(_ points: [FanCurve.Point]) throws -> Data {
        try JSONEncoder().encode(FanCurve(points: points))
    }

    /// The saved points, or `nil` when the data is neither a stored curve nor a legacy array.
    public static func decode(_ data: Data) -> [FanCurve.Point]? {
        if let curve = try? JSONDecoder().decode(FanCurve.self, from: data) {
            return curve.points
        }
        guard let legacy = try? JSONDecoder().decode([FanCurve.Point].self, from: data) else { return nil }
        return FanCurve(points: legacy).points
    }
}
