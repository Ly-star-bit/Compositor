import CoreGraphics
import Foundation

nonisolated enum LayerSampling: String, CaseIterable, Codable, Sendable {
    case nearest = "Nearest"
    case smooth = "Smooth"
    case high = "High quality"
    var title: String { rawValue.localized }
    var quality: CGInterpolationQuality {
        switch self {
        case .nearest: return .none
        case .smooth: return .low
        case .high: return .high
        }
    }
}

/// Unrotated bounds in document pixels; rotation is clockwise around their center.
nonisolated struct LayerTransform: Equatable, Codable, Sendable {
    var origin: CGPoint
    var size: CGSize
    var rotation: CGFloat = 0
    var flipX = false
    var flipY = false
    var sampling: LayerSampling = .high
    var center: CGPoint { CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2) }
    var radians: CGFloat { rotation.truncatingRemainder(dividingBy: 360) * .pi / 180 }
    var isValid: Bool {
        [origin.x, origin.y, size.width, size.height, rotation].allSatisfy(\.isFinite)
            && (1...300_000).contains(size.width) && (1...300_000).contains(size.height)
            && abs(origin.x) <= 1_000_000 && abs(origin.y) <= 1_000_000
    }
    func point(_ unit: CGPoint) -> CGPoint {
        let x = (unit.x - 0.5) * size.width, y = (unit.y - 0.5) * size.height
        return CGPoint(x: center.x + x * cos(radians) - y * sin(radians),
                       y: center.y + x * sin(radians) + y * cos(radians))
    }
    func contains(_ point: CGPoint) -> Bool {
        let x = point.x - center.x, y = point.y - center.y
        return abs(x * cos(radians) + y * sin(radians)) <= size.width / 2
            && abs(-x * sin(radians) + y * cos(radians)) <= size.height / 2
    }
    /// The unit point a document position falls on in this box — `point(_:)` read backwards.
    func unit(_ point: CGPoint) -> CGPoint {
        let x = point.x - center.x, y = point.y - center.y
        return CGPoint(x: (x * cos(radians) + y * sin(radians)) / size.width + 0.5,
                       y: (-x * sin(radians) + y * cos(radians)) / size.height + 0.5)
    }
    /// Turned by `degrees` about the unit point `pivot`, which stays where it is on the document.
    func rotated(by degrees: CGFloat, about pivot: CGPoint) -> LayerTransform {
        let anchor = point(pivot), angle = degrees * .pi / 180
        var result = self
        result.rotation += degrees
        let dx = center.x - anchor.x, dy = center.y - anchor.y
        let moved = CGPoint(x: anchor.x + dx * cos(angle) - dy * sin(angle),
                            y: anchor.y + dx * sin(angle) + dy * cos(angle))
        result.origin = CGPoint(x: moved.x - size.width / 2, y: moved.y - size.height / 2)
        return result
    }
    /// Mirrored left to right about the vertical line through the unit point `pivot`: the box turns over as it
    /// mirrors, so a rotated one comes out turned the other way.
    func flippedHorizontally(about pivot: CGPoint) -> LayerTransform {
        var result = self
        result.flipX.toggle()
        result.rotation = -rotation
        result.origin.x = 2 * point(pivot).x - center.x - size.width / 2
        return result
    }
    /// Mirrored top to bottom about the horizontal line through the unit point `pivot`.
    func flippedVertically(about pivot: CGPoint) -> LayerTransform {
        var result = self
        result.flipY.toggle()
        result.rotation = -rotation
        result.origin.y = 2 * point(pivot).y - center.y - size.height / 2
        return result
    }
    /// Both sides multiplied by their factors, with the unit point `pivot` staying where it is on the document.
    func scaled(width widthFactor: CGFloat, height heightFactor: CGFloat, about pivot: CGPoint) -> LayerTransform {
        let anchor = point(pivot)
        var result = self
        result.size = CGSize(width: max(1, size.width * widthFactor), height: max(1, size.height * heightFactor))
        let x = (pivot.x - 0.5) * result.size.width, y = (pivot.y - 0.5) * result.size.height
        let dx = x * cos(radians) - y * sin(radians), dy = x * sin(radians) + y * cos(radians)
        result.origin = CGPoint(x: anchor.x - dx - result.size.width / 2, y: anchor.y - dy - result.size.height / 2)
        return result
    }
    /// Width as a percentage of the `pixelSize` it places (100% draws them 1:1).
    func scalePercent(pixelSize: CGSize) -> CGFloat { size.width / max(1, pixelSize.width) * 100 }
    /// Both sides set to `percent` of `pixelSize`, keeping the center (and rotation and flips).
    func scaled(toPercent percent: CGFloat, pixelSize: CGSize) -> LayerTransform {
        var result = self
        result.size = CGSize(width: pixelSize.width * percent / 100, height: pixelSize.height * percent / 100)
        result.origin = CGPoint(x: center.x - result.size.width / 2, y: center.y - result.size.height / 2)
        return result
    }
    /// Whole pixels and whole degrees: what dragging, scaling and rotating leave behind. Typed values are used
    /// as they are, so a fraction can still be asked for by hand.
    func rounded() -> LayerTransform {
        var result = self
        result.origin = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
        result.size = CGSize(width: max(1, size.width.rounded()), height: max(1, size.height.rounded()))
        result.rotation = rotation.rounded()
        return result
    }
    /// The unit square (0…1, y down) mapped where this transform places a layer on the document.
    var unitToDocument: CGAffineTransform { BrushRaster.pixelToDocument(self, width: 1, height: 1) }
    /// A transform placing the unit square as `map` does — a rotated, maybe flipped rectangle (shear, which only
    /// uneven scaling of something rotated adds, is dropped). Keeps this transform's sampling.
    func placing(_ map: CGAffineTransform) -> LayerTransform {
        // Kept horizontal flip and the rotation nearest this one's, so the numbers stay familiar.
        let sign: CGFloat = flipX ? -1 : 1
        let angle = atan2(map.b * sign, map.a * sign)
        let along = -map.c * sin(angle) + map.d * cos(angle)
        let middle = CGPoint(x: 0.5, y: 0.5).applying(map)
        var result = self
        result.size = CGSize(width: hypot(map.a, map.b), height: abs(along))
        let degrees = angle * 180 / .pi
        result.rotation = degrees + ((rotation - degrees) / 360).rounded() * 360
        result.flipY = along < 0
        result.origin = CGPoint(x: middle.x - result.size.width / 2, y: middle.y - result.size.height / 2)
        return result
    }
    /// This placement carried along as a layer moves from `old` to `new`.
    func following(from old: LayerTransform, to new: LayerTransform) -> LayerTransform {
        guard old != new else { return self }
        // A plain move carries exactly.
        if old.size == new.size, old.rotation == new.rotation, old.flipX == new.flipX, old.flipY == new.flipY {
            var moved = self
            moved.origin.x += new.origin.x - old.origin.x
            moved.origin.y += new.origin.y - old.origin.y
            return moved
        }
        return placing(unitToDocument.concatenating(old.unitToDocument.inverted()).concatenating(new.unitToDocument))
    }
    /// The same place on the document, whatever the sampling.
    func samePlacement(as other: LayerTransform) -> Bool {
        var copy = self
        copy.sampling = other.sampling
        return copy == other
    }
    static let handles = [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 0),
                          CGPoint(x: 1, y: 0.5), CGPoint(x: 1, y: 1), CGPoint(x: 0.5, y: 1),
                          CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0.5)]
}

/// Several layers transformed together: the upright box around them when the edit began (what the draft edits),
/// and each one's transform then.
struct TransformGroup {
    let box: LayerTransform
    let originals: [UUID: LayerTransform]
    /// The layer each adjustment among them stays with, by id, where there is telling (`maskedAdjustments`).
    var companions: [UUID: UUID] = [:]
}

struct TransformEdit {
    /// The edit as it stood before a handle adjustment, so Undo during a transform takes back the last one.
    struct Snapshot {
        var draft: LayerTransform
        var corners: [CGPoint]?
        var pivot: CGPoint
        var mesh: WarpMesh?
        var skew: CGPoint
    }
    let layerID: UUID
    var draft: LayerTransform
    let persistent: Bool
    /// Set when transforming selected pixels (Cmd-T with a selection) rather than a layer.
    var floating: FloatingTransform? = nil
    /// Set once a handle is Cmd-dragged: the four corners (document pixels, handle order) move
    /// freely, and Apply resamples the pixels into that shape.
    var corners: [CGPoint]? = nil
    /// Set when an unlinked mask is selected: the edit places the mask alone (its `placement`).
    var mask = false
    /// Set when several layers are selected: the draft is the box around them all, and each follows it.
    var group: TransformGroup? = nil
    /// Opened by the Move bar's fields, for a value being typed or dragged: applied, one undo step, once they're done
    /// with it — the drag let go, or the field left.
    var fromFields = false
    var mesh: WarpMesh? = nil
    /// Reference point: what rotation, typed scale and flips turn about, in the box's unit coordinates. The middle, as
    /// Photoshop starts it; a drag on the canvas or the Move bar's locator moves it.
    var pivot = CGPoint(x: 0.5, y: 0.5)
    /// The skew the Move bar's fields last applied, in degrees (horizontal, vertical), so typing another angle adds
    /// the difference rather than the whole angle again.
    var skew = CGPoint.zero
    /// The edit as it stood before each handle adjustment, oldest first — Photoshop's Edit › Undo during a transform.
    var history: [Snapshot] = []
    /// What a handle drag does with no modifier key held, as the box's menu chose it: each transform starts free.
    var gesture: TransformGesture = .free
    /// The Move bar's field whose value is still being typed or dragged: its changes are one step, not one a keystroke.
    var openField: String? = nil
}

/// The parts of a transform in progress that stay the same from one step of a drag to the next.
struct TransformPhase: Equatable {
    let isActive: Bool
    /// Waits for Apply or Cancel.
    let isPersistent: Bool
    /// Has corners moved freely (see `TransformEdit.corners`).
    let isDistorted: Bool
    /// Has an adjustment of its own for Undo to take back (see `TransformEdit.history`).
    let canStepBack: Bool
    /// Moves selected pixels rather than a layer.
    let isFloating: Bool
    /// Has Warp's mesh over it.
    let hasMesh: Bool
    /// Places the layer's mask alone (see `TransformEdit.mask`).
    let placesMask: Bool
    let layerID: UUID?

    init(_ edit: TransformEdit?) {
        isActive = edit != nil
        isPersistent = edit?.persistent == true
        isDistorted = edit?.corners != nil
        canStepBack = edit?.history.isEmpty == false
        isFloating = edit?.floating != nil
        hasMesh = edit?.mesh != nil
        placesMask = edit?.mask == true
        layerID = edit?.layerID
    }
}

struct TransformDrag {
    enum Mode: Equatable { case move, resize(Int), rotate, distort(Int), skew(Int), perspective(Int), pivot }
    let original: LayerTransform
    let start: CGPoint
    let mode: Mode
    /// The distortion's corners when the drag began; nil for an ordinary transform.
    var originalCorners: [CGPoint]? = nil
    var meshDrag: (mesh: WarpMesh, target: WarpMesh.DragTarget)? = nil
    /// The reference point the edit turns about, in the box's unit coordinates.
    var pivot = CGPoint(x: 0.5, y: 0.5)

    /// Corners after dragging to `point`: a corner handle moves its corner, an edge handle both of
    /// that edge's corners, and the body the whole shape. Nil when the drag isn't distorting.
    func corners(to point: CGPoint, shift: Bool = false) -> [CGPoint]? {
        guard var result = originalCorners else { return nil }
        var dx = point.x - start.x, dy = point.y - start.y
        // Shift keeps what's being dragged on one axis.
        if shift, abs(dx) >= abs(dy) { dy = 0 } else if shift { dx = 0 }
        switch mode {
        case .distort(let index):
            let moved = index.isMultiple(of: 2) ? [index / 2] : [index / 2, (index / 2 + 1) % 4]
            for corner in moved { result[corner].x += dx; result[corner].y += dy }
        case .move:
            for corner in result.indices { result[corner].x += dx; result[corner].y += dy }
        case .skew(let index):
            // A side handle slides its edge along its own direction and the opposite edge holds, as Photoshop's skew does.
            guard !index.isMultiple(of: 2) else { return nil }
            let a = index / 2, b = (index / 2 + 1) % 4
            let ex = result[b].x - result[a].x, ey = result[b].y - result[a].y
            let length = hypot(ex, ey)
            guard length > 0.001 else { return nil }
            let along = (dx * ex + dy * ey) / length
            for corner in [a, b] { result[corner].x += ex / length * along; result[corner].y += ey / length * along }
        case .perspective(let index):
            // A corner drags its opposite with it, mirrored through the reference point, as Photoshop's perspective does.
            guard index.isMultiple(of: 2) else { return nil }
            let corner = index / 2, opposite = (corner + 2) % 4
            result[corner].x += dx
            result[corner].y += dy
            let anchor = original.point(pivot)
            result[opposite] = CGPoint(x: 2 * anchor.x - result[corner].x, y: 2 * anchor.y - result[corner].y)
        default: return nil
        }
        return result
    }

    func updated(to point: CGPoint, lockRatio: Bool, shift: Bool, option: Bool = false) -> LayerTransform {
        var result = original
        switch mode {
        case .distort, .skew, .perspective, .pivot: break
        case .move:
            var dx = point.x - start.x, dy = point.y - start.y
            if shift {
                if abs(dx) >= abs(dy) { dy = 0 } else { dx = 0 }
            }
            result.origin.x += dx
            result.origin.y += dy
        case .rotate:
            let center = original.point(pivot)
            let delta = atan2(point.y - center.y, point.x - center.x)
                - atan2(start.y - center.y, start.x - center.x)
            var rotation = original.rotation + delta * 180 / .pi
            if shift { rotation = (rotation / 15).rounded() * 15 }
            // Turned about the reference point, which stays where it is, as the angle is measured round it.
            result = original.rotated(by: rotation - original.rotation, about: pivot)
        case .resize(let index):
            let handle = LayerTransform.handles[index]
            let anchorUnit = option ? CGPoint(x: 0.5, y: 0.5) : CGPoint(x: 1 - handle.x, y: 1 - handle.y)
            let anchor = original.point(anchorUnit)
            // Use the initial handle plus pointer delta to avoid a jump on grab.
            let initialHandle = original.point(handle)
            let dx = initialHandle.x + point.x - start.x - anchor.x
            let dy = initialHandle.y + point.y - start.y - anchor.y
            // Center-to-handle distances cover half the size on each axis.
            let span: CGFloat = option ? 2 : 1
            let localX = (dx * cos(original.radians) + dy * sin(original.radians)) * span
            let localY = (-dx * sin(original.radians) + dy * cos(original.radians)) * span
            let sx = handle.x * 2 - 1, sy = handle.y * 2 - 1
            // Dragging a handle past the opposite side turns the layer over rather than stopping at nothing:
            // the size stays positive and the layer is flipped on that axis, as a negative scale would.
            let rawWidth = sx == 0 ? original.size.width : localX * sx
            let rawHeight = sy == 0 ? original.size.height : localY * sy
            let mirroredX = rawWidth < 0, mirroredY = rawHeight < 0
            var width = max(1, abs(rawWidth))
            var height = max(1, abs(rawHeight))
            if lockRatio != shift {
                let factor: CGFloat
                if sx == 0 { factor = height / original.size.height }
                else if sy == 0 { factor = width / original.size.width }
                else {
                    // Project onto the original diagonal for proportional scaling.
                    factor = max(1 / min(original.size.width, original.size.height),
                        (localX * sx * original.size.width + localY * sy * original.size.height)
                        / (original.size.width * original.size.width + original.size.height * original.size.height))
                }
                width = original.size.width * factor
                height = original.size.height * factor
            }
            result.size = CGSize(width: width, height: height)
            if mirroredX { result.flipX.toggle() }
            if mirroredY { result.flipY.toggle() }
            // Turned over, the box lies on the other side of the anchor.
            let offsetX = (0.5 - anchorUnit.x) * width * (mirroredX ? -1 : 1)
            let offsetY = (0.5 - anchorUnit.y) * height * (mirroredY ? -1 : 1)
            let center = CGPoint(x: anchor.x + offsetX * cos(original.radians) - offsetY * sin(original.radians),
                                 y: anchor.y + offsetX * sin(original.radians) + offsetY * cos(original.radians))
            result.origin = CGPoint(x: center.x - width / 2, y: center.y - height / 2)
        }
        return result.isValid ? result : original
    }
}

/// Moving a layer snaps its edges and center to the canvas and to the other layers. The pull is a fixed distance
/// on screen, so it feels the same at any zoom, and small enough to slide past without a fight.
nonisolated enum TransformSnap {
    /// How close, in screen points, a guide comes before it snaps.
    static let distance: CGFloat = 10

    /// `box` moved so that whichever of its left, center or right lands nearest an `xs` target does, and the same
    /// vertically — each axis on its own, and only within `tolerance` document pixels. The targets it landed on
    /// come back too, to draw a line along.
    static func offset(for box: CGRect, xs: [CGFloat], ys: [CGFloat],
                       tolerance: CGFloat) -> (offset: CGSize, x: CGFloat?, y: CGFloat?) {
        let horizontal = shift([box.minX, box.midX, box.maxX], to: xs, tolerance: tolerance)
        let vertical = shift([box.minY, box.midY, box.maxY], to: ys, tolerance: tolerance)
        return (CGSize(width: horizontal.move, height: vertical.move), horizontal.target, vertical.target)
    }
    /// The smallest move that puts one of `guides` on one of `targets`, and the target it met.
    private static func shift(_ guides: [CGFloat], to targets: [CGFloat],
                              tolerance: CGFloat) -> (move: CGFloat, target: CGFloat?) {
        var best: (move: CGFloat, target: CGFloat)?
        for guideValue in guides {
            for target in targets {
                let move = target - guideValue
                guard abs(move) <= tolerance else { continue }
                if let current = best, abs(current.move) <= abs(move) { continue }
                best = (move, target)
            }
        }
        return (best?.move ?? 0, best?.target)
    }
}
