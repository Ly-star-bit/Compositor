import Foundation

/// What holds for every curve's points, in Image › Curves and in Camera Raw, whatever moves them (a drag, a key, a field,
/// the picture, a file): they keep their order, at least one level apart, from black to white. The first and last are the
/// curve's black and white points, which may move in from their corners; past them the curve stays level, and new points
/// go between them.
nonisolated struct CurveRule: Equatable, Sendable {
    /// White in the curve's own units.
    let white: Double
    /// The most points a curve takes.
    let most: Int
    static let curves = Self(white: 255, most: 32)
    static let cameraRaw = Self(white: 1, most: 16)

    /// The least the inputs of two neighbors differ by: one level.
    var gap: Double { white / 255 }
    /// `value` in whole levels, 0…255, as the fields show it.
    func level(_ value: Double) -> Double { (value / white * 255).rounded() }
    func value(atLevel level: Double) -> Double { level * white / 255 }

    /// `points` with the one at `index` put at `place`, or as near it as its neighbors let it come. No other point moves.
    func moving(_ index: Int, to place: CurvePoint, in points: [CurvePoint]) -> [CurvePoint] {
        guard points.indices.contains(index), place.x.isFinite, place.y.isFinite else { return points }
        let low = index == 0 ? 0 : points[index - 1].x + gap
        let high = index == points.count - 1 ? white : points[index + 1].x - gap
        var result = points
        result[index].y = min(white, max(0, place.y))
        // Neighbors closer than this rule has them, from elsewhere, leave no room: the point stays between them.
        if low <= high { result[index].x = min(high, max(low, place.x)) }
        return result
    }

    /// `points` with one more between the ends, and where it went; nil where there's no room for it.
    func adding(_ point: CurvePoint, to points: [CurvePoint]) -> (points: [CurvePoint], index: Int)? {
        guard points.count < most, point.x.isFinite, point.y.isFinite, let index = points.firstIndex(where: { $0.x > point.x }), index > 0,
              point.x - points[index - 1].x >= gap - Self.slack, points[index].x - point.x >= gap - Self.slack else { return nil }
        var result = points
        result.insert(CurvePoint(x: point.x, y: min(white, max(0, point.y))), at: index)
        return (result, index)
    }

    /// `points` without the one at `index`; nil for the ends, which every curve keeps.
    func removing(_ index: Int, from points: [CurvePoint]) -> [CurvePoint]? {
        guard index > 0, index < points.count - 1 else { return nil }
        var result = points
        result.remove(at: index)
        return result
    }

    /// `points` as this rule has them: those that keep to it already come back untouched, and ones too close together are
    /// moved apart, never dropped. Nil with fewer than two to go by.
    func repaired(_ points: [CurvePoint]) -> [CurvePoint]? {
        var result = points.filter { $0.x.isFinite && $0.y.isFinite }.sorted { $0.x < $1.x }
        guard result.count >= 2 else { return nil }
        if result.count > Self.mostRead {
            let all = result
            result = (0..<Self.mostRead).map { all[$0 * (all.count - 1) / (Self.mostRead - 1)] }
        }
        for index in result.indices { result[index] = CurvePoint(x: min(white, max(0, result[index].x)), y: min(white, max(0, result[index].y))) }
        for index in result.indices.dropFirst() where result[index].x - result[index - 1].x < gap - Self.slack {
            result[index].x = result[index - 1].x + gap
        }
        // Pushed past white, the last ones come back, each a level below the next.
        if result[result.count - 1].x > white { result[result.count - 1].x = white }
        for index in result.indices.dropLast().reversed() where result[index + 1].x - result[index].x < gap - Self.slack {
            result[index].x = result[index + 1].x - gap
        }
        return result
    }

    /// The curve through `points` at `x`.
    func output(at x: Double, _ points: [CurvePoint]) -> Double {
        guard points.count >= 2 else { return x }
        var curve = CurvesSettings()
        curve.channels[0] = white == 255 ? points : points.map { CurvePoint(x: $0.x * 255 / white, y: $0.y * 255 / white) }
        return curve.value(x * 255 / white, channel: 0) * white / 255
    }

    /// Two points a level apart, once divided by 255, may be a hair less than that.
    private static let slack = 1e-9
    /// More points than either curve takes, from a file, are thinned to this many.
    private static let mostRead = 32
}
