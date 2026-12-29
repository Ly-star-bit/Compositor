import CoreGraphics
import Foundation
import simd

/// What Guided Upright adds to Geometry's sliders. `tilt` is the perspective of level lines, which no slider has.
nonisolated struct CameraRawUprightCorrection: Equatable, Sendable {
    var vertical = 0.0, horizontal = 0.0, rotate = 0.0, tilt = 0.0
}

nonisolated extension CameraRawGeometrySettings {
    /// The corners the picture's own go to, from the upper-left clockwise, y upward: by the sliders on top of the guides. Where
    /// the two together would fold the picture over, the guides do less.
    func corners(width: Int, height: Int) -> [CGPoint] {
        let guided = upright == .guided ? guidedCorrection(width: width, height: height) : CameraRawUprightCorrection()
        func corners(_ share: Double) -> [CGPoint] {
            outputCorners(width: width, height: height, vertical: vertical + guided.vertical * share, horizontal: horizontal + guided.horizontal * share,
                          rotation: rotate + guided.rotate, tilt: guided.tilt * share)
        }
        return [1, 0.75, 0.5, 0.25].lazy.map(corners).first(where: Self.isWhole) ?? corners(0)
    }

    /// Whether four corners make a shape that isn't folded or flat.
    private static func isWhole(_ corners: [CGPoint]) -> Bool {
        let turns = corners.indices.map { index -> Double in
            let a = corners[index], b = corners[(index + 1) % 4], c = corners[(index + 2) % 4]
            return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
        }
        return turns.allSatisfy { $0 < 0 } || turns.allSatisfy { $0 > 0 }
    }

    /// What makes the lines drawn level or upright, whichever each is nearer. One line only turns the picture. Two or more also
    /// take its perspective out, half at each end so that the middle keeps its size, as far as they ask for it: a little less
    /// than all of it, so that lines that hardly tell don't bend the picture out of shape.
    func guidedCorrection(width: Int, height: Int) -> CameraRawUprightCorrection {
        let w = Double(width), h = Double(height)
        // Across and up the picture, 0…1.
        let lines = guides.compactMap { guide -> (start: SIMD3<Double>, end: SIMD3<Double>, isLevel: Bool)? in
            let across = guide.endX - guide.startX, down = guide.endY - guide.startY
            guard across.isFinite, down.isFinite, hypot(across, down) > 0.01 else { return nil }
            return (SIMD3(guide.startX, 1 - guide.startY, 1), SIMD3(guide.endX, 1 - guide.endY, 1), abs(down) * h <= abs(across) * w)
        }
        guard !lines.isEmpty, w > 0, h > 0 else { return CameraRawUprightCorrection() }
        // As it is before the sliders that go on top. Aspect and Scale leave level and upright lines so.
        var bare = self
        bare.aspect = 0
        bare.scale = 0

        /// Keystone and tilt run on without end here and only near the sliders' most there; then the turn, in radians.
        func correction(_ x: SIMD3<Double>) -> CameraRawUprightCorrection {
            let keystone = 100 * x[0] / (1 + x[0] * x[0]).squareRoot(), tilt = 100 * x[1] / (1 + x[1] * x[1]).squareRoot()
            return .init(vertical: keystone, horizontal: -keystone * w / h, rotate: x[2] * 180 / .pi, tilt: tilt)
        }
        let restraint = 0.02
        /// How far each line leans, as a sine, and how far the perspective goes.
        func errors(_ x: SIMD3<Double>) -> [Double] {
            let by = correction(x)
            let warp = Self.warp(to: bare.outputCorners(width: width, height: height, vertical: by.vertical, horizontal: by.horizontal, rotation: by.rotate, tilt: by.tilt))
            return lines.map { line in
                let a = warp * line.start, b = warp * line.end
                let across = b.x / b.z - a.x / a.z, up = b.y / b.z - a.y / a.z, length = hypot(across, up)
                return length > 0 ? (line.isLevel ? up : across) / length : 1
            } + [x[0] * restraint, x[1] * restraint]
        }
        func cost(_ errors: [Double]) -> Double { errors.reduce(0) { $0 + $1 * $1 } }

        // Least squares by Levenberg and Marquardt's steps.
        let free = lines.count > 1 ? [0, 1, 2] : [2]
        func solved(from start: SIMD3<Double>) -> (x: SIMD3<Double>, cost: Double) {
            var x = start, now = errors(x), damping = 1e-6
            for _ in 0..<60 {
                var slopes = [[Double]](repeating: [Double](repeating: 0, count: now.count), count: 3)
                for index in free {
                    var ahead = x, behind = x
                    ahead[index] += 1e-5; behind[index] -= 1e-5
                    slopes[index] = zip(errors(ahead), errors(behind)).map { ($0 - $1) / 2e-5 }
                }
                var square = matrix_identity_double3x3, toward = SIMD3<Double>()
                for row in free {
                    toward[row] = -zip(slopes[row], now).reduce(0) { $0 + $1.0 * $1.1 }
                    for column in free { square[column][row] = zip(slopes[row], slopes[column]).reduce(0) { $0 + $1.0 * $1.1 } }
                }
                var steps = square
                for index in free { steps[index][index] += damping * max(square[index][index], 1e-9) }
                let step = steps.inverse * toward
                guard step.x.isFinite, step.y.isFinite, step.z.isFinite, simd_length(step) > 1e-10 else { break }
                let next = errors(x + step)
                if cost(next) < cost(now) { x += step; now = next; damping = max(1e-9, damping / 10) } else { damping *= 10 }
                if damping > 1e6 { break }
            }
            return (x, cost(now))
        }
        var best = solved(from: SIMD3())
        // Three lines or more may not all fit, and then there can be several nearly best ways to turn them.
        if lines.count > 2 {
            for keystone in [-0.6, 0, 0.6] { for tilt in [-0.6, 0, 0.6] where keystone != 0 || tilt != 0 {
                let other = solved(from: SIMD3(keystone, tilt, 0))
                if other.cost < best.cost * 0.9 { best = other }
            } }
        }
        return correction(best.x)
    }

    /// What takes a place in the picture, 0…1 across and up it, to where it goes with `corners`, as Core Image's perspective does.
    static func warp(to corners: [CGPoint]) -> simd_double3x3 {
        let (topLeft, topRight, bottomRight, bottomLeft) = (corners[0], corners[1], corners[2], corners[3])
        let dx1 = bottomRight.x - topRight.x, dx2 = topLeft.x - topRight.x, sx = bottomLeft.x - bottomRight.x + topRight.x - topLeft.x
        let dy1 = bottomRight.y - topRight.y, dy2 = topLeft.y - topRight.y, sy = bottomLeft.y - bottomRight.y + topRight.y - topLeft.y
        let whole = dx1 * dy2 - dx2 * dy1, g = (sx * dy2 - dx2 * sy) / whole, i = (dx1 * sy - sx * dy1) / whole
        return simd_double3x3(rows: [
            SIMD3(bottomRight.x - bottomLeft.x + g * bottomRight.x, topLeft.x - bottomLeft.x + i * topLeft.x, bottomLeft.x),
            SIMD3(bottomRight.y - bottomLeft.y + g * bottomRight.y, topLeft.y - bottomLeft.y + i * topLeft.y, bottomLeft.y),
            SIMD3(g, i, 1)])
    }
}

/// Where what Camera Raw shows was before it moved it: back through Distortion, Geometry and a picked lens's correction.
/// Places are in pixels from the picture's upper-left corner.
nonisolated struct CameraRawMoves {
    private let size: CGSize
    /// `lens_distort`'s.
    private let bend: Double
    /// From the shown picture, y upward, to the one Geometry is given, 0…1 across and up it.
    private var back: simd_double3x3?
    /// What Constrain Crop kept, and where it put it.
    private var crop: (kept: CGRect, shown: CGRect)?
    private let lens: CameraRawLensProfile.Correction?

    /// Those of `settings` on `picture`.
    init(_ settings: CameraRawSettings, of picture: CGImage) throws {
        let settings = settings.normalized, width = picture.width, height = picture.height
        size = CGSize(width: width, height: height)
        lens = settings.optics.lensCorrection
        bend = (settings.optics.usesLens ? settings.optics.withoutLens : settings.optics).distortionK(profileStrength: PixelFilter.lensStrength)
        guard settings.adjustsGeometry else { return }
        back = CameraRawGeometrySettings.warp(to: settings.geometry.corners(width: width, height: height)).inverse
        if settings.geometry.constrainCrop, let kept = try CameraRawGeometrySettings.trim(of: settings.geometry.warped(picture)) {
            crop = (kept, CameraRawGeometrySettings.fitted(kept, width: width, height: height))
        }
    }

    /// Where the pixel shown at `point` was in the picture Geometry is given; nil past its edges.
    func beforeGeometry(_ point: CGPoint) -> CGPoint? {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2), dx = point.x - middle.x, dy = point.y - middle.y
        let scale = 1 - bend * (dx * dx + dy * dy) / (middle.x * middle.x + middle.y * middle.y)
        var place = CGPoint(x: middle.x + dx * scale, y: middle.y + dy * scale)
        guard let back else { return inside(place) }
        if let crop {
            place = CGPoint(x: crop.kept.minX + (place.x - crop.shown.minX) / crop.shown.width * crop.kept.width,
                            y: crop.kept.minY + (place.y - crop.shown.minY) / crop.shown.height * crop.kept.height)
        }
        let from = back * SIMD3(place.x, size.height - place.y, 1)
        return inside(CGPoint(x: from.x / from.z * size.width, y: (1 - from.y / from.z) * size.height))
    }

    /// Where it was in the photo itself: with the red and the blue a lens spreads, where the green was.
    func origin(of point: CGPoint) -> CGPoint? {
        guard let place = beforeGeometry(point), let lens else { return beforeGeometry(point) }
        return inside(lens.origin(of: place, in: size))
    }

    private func inside(_ point: CGPoint) -> CGPoint? { CGRect(origin: .zero, size: size).contains(point) ? point : nil }
}

nonisolated extension CameraRawLensProfile.Correction {
    /// Where in the photo the straightened picture's `point` comes from, as `lens_profile_correct` finds it.
    func origin(of point: CGPoint, in size: CGSize) -> CGPoint {
        let bend = lens.distortion.map { $0 * distorts }
        guard bend.count == 4, bend.contains(where: { $0 != 0 }) else { return point }
        let scale = lens_profile_scale(Int(size.width), Int(size.height), bend)
        let dx = (point.x - size.width / 2) * scale, dy = (point.y - size.height / 2) * scale
        let radius = hypot(dx, dy) / (hypot(size.width, size.height) / 2)
        let factor = 1 + radius * (bend[0] + radius * (bend[1] + radius * (bend[2] + radius * bend[3])))
        return CGPoint(x: size.width / 2 + dx * factor, y: size.height / 2 + dy * factor)
    }
}

extension EditorSession {
    /// How what the canvas shows at `point`, in document pixels, was moved; nil where everything shows where it was: with nothing
    /// that moves pixels, Preview off, or on the side showing the picture as it was, or outside the selection.
    func cameraRawMoves(at point: CGPoint) -> CameraRawMoves? {
        guard let edit = filterEdit, edit.preview, !showsCameraRawBefore(at: point) else { return nil }
        if edit.selection != nil, let selection, !selection.path.contains(point, using: .winding) { return nil }
        let settings = edit.renderSettings().cameraRaw
        return settings.keepsPixelsInPlace ? nil : try? CameraRawMoves(settings, of: edit.previewSource)
    }

    /// Where in the document the pixel shown at `point` was before Camera Raw moved it; nil where none is shown.
    func cameraRawOrigin(of point: CGPoint) -> CGPoint? {
        guard let edit = filterEdit, let moves = cameraRawMoves(at: point) else { return point }
        return moves.origin(of: point.applying(edit.previewMapping.inverted()))?.applying(edit.previewMapping)
    }
}
