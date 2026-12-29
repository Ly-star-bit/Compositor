import CoreGraphics
import Foundation
import simd

/// Where a change to the whole canvas (Crop, Canvas Size, Image Size, Perspective Crop, Rotate or Flip Canvas) takes what
/// lies on it, for the positions, angles and sizes an adjustment layer keeps, which no pixels or placement of its own
/// carry along.
nonisolated struct CanvasMove {
    /// The change as a projective map of document points; Perspective Crop's is the only one that isn't affine.
    fileprivate let map: simd_double3x3
    /// A point that stays in front of the horizon, where a perspective is measured for angles; nil: the same everywhere.
    private let middle: CGPoint?
    /// How much a size in pixels, such as a blur's radius, grows.
    let scale: Double

    init(_ transform: CGAffineTransform, scale: Double = 1) {
        map = simd_double3x3(rows: [SIMD3(transform.a, transform.c, transform.tx), SIMD3(transform.b, transform.d, transform.ty), SIMD3(0, 0, 1)])
        middle = nil
        self.scale = scale
    }

    /// Perspective Crop's: `corners` (its order) taken to an upright `size`. Sizes stay, as the layers' effects do.
    init(upright corners: [CGPoint], to size: CGSize) {
        // Each set of four corners as a map from the same basis.
        func basis(_ corners: [CGPoint]) -> simd_double3x3 {
            let c = corners.map { SIMD3(Double($0.x), Double($0.y), 1) }
            let weights = simd_double3x3(c[0], c[1], c[2]).inverse * c[3]
            return simd_double3x3(c[0] * weights.x, c[1] * weights.y, c[2] * weights.z)
        }
        let rect = [CGPoint.zero, CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height), CGPoint(x: 0, y: size.height)]
        let middle = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
        let map = basis(rect) * basis(corners).inverse
        // Scaled so depth is 1 in the middle.
        self.map = map * (1 / (map * SIMD3(Double(middle.x), Double(middle.y), 1)).z)
        self.middle = middle
        scale = 1
    }

    fileprivate init(_ map: simd_double3x3, middle: CGPoint? = nil, scale: Double = 1) {
        self.map = map
        self.middle = middle
        self.scale = scale
    }

    /// This change and then `next`, as one: Crop's to an output size.
    func then(_ next: CanvasMove) -> CanvasMove { CanvasMove(next.map * map, middle: middle, scale: scale * next.scale) }

    private func projected(_ point: CGPoint) -> SIMD3<Double> { map * SIMD3(Double(point.x), Double(point.y), 1) }

    /// `point`, or, for one at a perspective's horizon or past it, which has no place in the upright picture, the last one
    /// on the way there from the middle that does.
    private func inFront(_ point: CGPoint) -> CGPoint {
        let nearest = 0.05, depth = projected(point).z
        guard let middle, depth < nearest else { return point }
        let share = (1 - nearest) / (1 - depth)
        return CGPoint(x: middle.x + (point.x - middle.x) * share, y: middle.y + (point.y - middle.y) * share)
    }

    /// Back again: from the canvas after the change to the one before it.
    var inverse: CanvasMove { CanvasMove(map.inverse, middle: middle.map(point)) }

    func point(_ point: CGPoint) -> CGPoint {
        let p = projected(inFront(point))
        return CGPoint(x: p.x / p.z, y: p.y / p.z)
    }

    /// How the picture right around `point` is stretched and turned.
    private func linear(at point: CGPoint) -> simd_double2x2 {
        let p = projected(inFront(point)), rows = map.transpose
        let x = (rows[0] - rows[2] * (p.x / p.z)) / p.z, y = (rows[1] - rows[2] * (p.y / p.z)) / p.z
        return simd_double2x2(rows: [SIMD2(x.x, x.y), SIMD2(y.x, y.y)])
    }

    /// A distance measured in the picture from `point`.
    func length(_ length: Double, at point: CGPoint) -> Double { length * abs(linear(at: point).determinant).squareRoot() }

    /// Degrees counterclockwise from right, as every angle an adjustment keeps is, within ±180, or ±90 for a line that
    /// points both ways.
    func angle(_ angle: Double, line: Bool = false) -> Double {
        let radians = angle * .pi / 180
        // The document's y runs down.
        let direction = linear(at: middle ?? .zero) * SIMD2(cos(radians), -sin(radians))
        var turned = atan2(-direction.y, direction.x) * 180 / .pi
        if line, turned > 90 { turned -= 180 } else if line, turned < -90 { turned += 180 }
        // Whole pixels stretch a resized picture a hair more one way than the other; that turns nothing.
        guard abs((turned - angle).remainder(dividingBy: line ? 180 : 360)) > 0.1 else { return angle }
        return (turned * 1e6).rounded() / 1e6
    }
}

/// Where a document's canvas has come since it was opened: every change to the whole canvas, one after the other. Undo
/// brings back the one there was, so what lay where at some earlier moment can be told from where the canvas stood then
/// and stands now, whatever was done and undone in between. Not saved.
nonisolated struct CanvasPlace: Equatable, Sendable {
    /// Another each time a document is made or read: places in different ones can't be compared.
    private let opened = UUID()
    private var map = matrix_identity_double3x3

    func moved(by move: CanvasMove?) -> CanvasPlace {
        guard let move else { return self }
        var result = self
        result.map = move.map * map
        return result
    }

    /// What happened to the canvas between `earlier` and now; nil when the document has been opened again since.
    func move(since earlier: CanvasPlace) -> CanvasMove? {
        guard opened == earlier.opened else { return nil }
        return CanvasMove(map == earlier.map ? matrix_identity_double3x3 : map * earlier.map.inverse)
    }

    /// Equal where nothing has moved, as documents read from the same file are.
    static func == (a: Self, b: Self) -> Bool { a.map == b.map }
}

nonisolated extension CanvasMove {
    static let none = CanvasMove(CGAffineTransform.identity)

    /// The change without a perspective, as all but Perspective Crop's are; otherwise nil.
    var affine: CGAffineTransform? {
        let m = map * (1 / map[2][2])
        // What inverting left of a whole number, which would blur a layer lying on whole pixels.
        func clean(_ value: Double) -> CGFloat { abs(value - value.rounded()) < 1e-6 ? value.rounded() : value }
        let transform = CGAffineTransform(a: clean(m[0][0]), b: clean(m[0][1]), c: clean(m[1][0]), d: clean(m[1][1]), tx: clean(m[2][0]), ty: clean(m[2][1]))
        return abs(m[0][2]) < 1e-12 && abs(m[1][2]) < 1e-12 ? transform : nil
    }
    /// The change, when it takes upright rectangles to upright rectangles, as all but Perspective Crop and a straightened
    /// Crop do; otherwise nil.
    var rectangular: CGAffineTransform? {
        guard let transform = affine, transform.a == 0 && transform.d == 0 || transform.b == 0 && transform.c == 0 else { return nil }
        return transform
    }
}

nonisolated extension LayerAdjustment {
    /// This adjustment after `move` changed the canvas, `canvas` its size before: its positions and angles stay on the same
    /// content and its sizes grow with it, each within the range its slider has. Grain and noise are patterns of the canvas
    /// itself, a lens's streaks and Vignette proportions of it: those start over on the new one. A liquify layer's field
    /// rides on its layer's placement, which moves with it; Perspective Crop, which places the layer anew, regrids it.
    func moved(by move: CanvasMove, canvas: CGSize) -> LayerAdjustment {
        var result = self
        func scaled(_ size: inout Double) { size *= move.scale }
        result.cameraRawMask = cameraRawMask?.moved(by: move, turns: true)
        switch kind {
        case .gaussianBlur where move.scale != 1:
            result.gaussianRadius = min(250, max(0.1, gaussianRadius * move.scale))
        case .motionBlur:
            let angle = move.angle(resolvedMotionAngle, line: true)
            if angle != resolvedMotionAngle { result.resolvedMotionAngle = angle }
            if move.scale != 1 { result.resolvedMotionDistance = min(2000, max(1, resolvedMotionDistance * move.scale)) }
        case .grain where move.scale != 1:
            scaled(&result.grain.size)
            result.grain = result.grain.normalized
        case .progressiveBlur:
            // One never placed runs down the whole canvas (see `PixelFilter`).
            result.filterLayer.progressiveStart = move.point(filterLayer.progressiveStart ?? CGPoint(x: canvas.width / 2, y: 0))
            result.filterLayer.progressiveEnd = move.point(filterLayer.progressiveEnd ?? CGPoint(x: canvas.width / 2, y: canvas.height))
            scaled(&result.filterLayer.progressiveFrom)
            scaled(&result.filterLayer.progressiveTo)
            result.filterLayer = FilterLayerSettings(result.filterLayer.applied(to: FilterSettings()))
        case .rgbSplit:
            let center = filterLayer.rgbSplitCenter ?? CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            result.filterLayer.rgbSplitCenter = move.point(center)
            result.filterLayer.rgbSplitReach = move.length(filterLayer.rgbSplitReach, at: center)
            result.filterLayer.rgbSplitAngle = move.angle(filterLayer.rgbSplitAngle)
            scaled(&result.filterLayer.rgbSplitDistance)
            scaled(&result.filterLayer.rgbSplitBlur)
            result.filterLayer = FilterLayerSettings(result.filterLayer.applied(to: FilterSettings()))
        case .bloomGlow where move.scale != 1:
            scaled(&result.filterLayer.bloomRadius)
            result.filterLayer = FilterLayerSettings(result.filterLayer.applied(to: FilterSettings()))
        case .tonalContrast where move.scale != 1:
            var tonal = filterLayer.resolvedTonal
            scaled(&tonal.radius)
            result.filterLayer.tonal = TonalLayerSettings(tonal.applied(to: FilterSettings()))
        case .sharpen where move.scale != 1:
            var sharpen = filterLayer.resolvedSharpen
            scaled(&sharpen.radius)
            result.filterLayer.sharpen = SharpenLayerSettings(sharpen.applied(to: FilterSettings()))
        case .cameraRaw where move.scale != 1 || cameraRaw.skinTone?.group != nil:
            // Perspective Crop draws whose each place is anew, as it does a liquify layer's field.
            result.cameraRaw = cameraRaw.sized(by: move.scale).moved(by: move.affine ?? .identity).asLayer
        case .lighting:
            result.lighting = lighting.moved(canvas: canvas, move.point)
        case .lensEffects:
            guard let lens = filterLayer.lens else { break }
            result.filterLayer.lens?.starAngle = move.angle(lens.starAngle)
            result.filterLayer.lens?.prismAngle = move.angle(lens.prismAngle)
        default: break
        }
        return result
    }
}
