import AppKit

/// What a handle drag does with no modifier key held, chosen from the menu inside the transform box — Photoshop's
/// right-click menu. Free is the ordinary scale and rotate; the others are what Cmd, Cmd-Shift and Cmd-Option-Shift
/// do while they are held.
enum TransformGesture: String, CaseIterable {
    case free, rotate, skew, distort, perspective
}

extension EditorSession {
    /// Remembers the transform as it stands, so Undo during a transform takes back the next handle adjustment
    /// (Photoshop's Edit › Undo while the box is up). `field`: the Move bar field a value is being typed or dragged in,
    /// which is remembered once, before its first change, until it is done with (`endTransformField`).
    func recordTransformStep(field: String? = nil) {
        guard var edit = transformEdit else { return }
        if let field, edit.openField == field { return }
        edit.openField = field
        edit.history.append(TransformEdit.Snapshot(draft: edit.draft, corners: edit.corners, pivot: edit.pivot, mesh: edit.mesh,
                                                   skew: edit.skew))
        if edit.history.count > 64 { edit.history.removeFirst() }
        transformEdit = edit
    }

    /// A Move bar field is done with its value: whatever changes next is a step of its own.
    func endTransformField() {
        if transformEdit?.openField != nil { transformEdit?.openField = nil }
    }

    /// Takes back the last handle adjustment of the transform in progress. False when there is none to take back.
    @discardableResult
    func undoTransformStep() -> Bool {
        guard var edit = transformEdit, let last = edit.history.popLast() else { return false }
        edit.draft = last.draft
        edit.corners = last.corners
        edit.pivot = last.pivot
        edit.mesh = last.mesh
        edit.skew = last.skew
        edit.openField = nil
        transformEdit = edit
        return true
    }

    /// Puts the reference point where the Move bar's nine-place locator or a drag on the canvas asks for it.
    func setTransformPivot(_ unit: CGPoint) {
        guard transformEdit != nil, transformEdit?.mesh == nil else { return }
        recordTransformStep()
        transformEdit?.pivot = unit
    }

    /// Turns the transform in progress about its reference point — the box menu's Rotate 90° and 180°.
    func rotateTransform(by degrees: CGFloat) {
        guard let edit = transformEdit, edit.mesh == nil, edit.draft.isValid else { return }
        recordTransformStep()
        guard let edit = transformEdit else { return }
        let anchor = edit.anchor
        guard let corners = edit.corners else {
            previewTransform(edit.draft.rotated(by: degrees, about: edit.pivot))
            return
        }
        // Each corner keeps its place in the picture, so turning the shape turns what is in it.
        let angle = degrees * .pi / 180
        let turned = corners.map { corner -> CGPoint in
            let dx = corner.x - anchor.x, dy = corner.y - anchor.y
            return CGPoint(x: anchor.x + dx * cos(angle) - dy * sin(angle), y: anchor.y + dx * sin(angle) + dy * cos(angle))
        }
        previewCorners(turned)
    }

    /// Mirrors the transform in progress about the line through its reference point — the box menu's flips.
    func flipTransform(horizontal: Bool) {
        guard let edit = transformEdit, edit.mesh == nil, edit.draft.isValid else { return }
        recordTransformStep()
        guard let edit = transformEdit else { return }
        let anchor = edit.anchor
        guard let corners = edit.corners else {
            previewTransform(horizontal ? edit.draft.flippedHorizontally(about: edit.pivot) : edit.draft.flippedVertically(about: edit.pivot))
            // The box turned over: the place the reference point holds on the document is the mirrored one in the box.
            transformEdit?.pivot = horizontal ? CGPoint(x: 1 - edit.pivot.x, y: edit.pivot.y) : CGPoint(x: edit.pivot.x, y: 1 - edit.pivot.y)
            return
        }
        // Each corner mirrors about the line through the reference point and keeps its place in the picture, so the
        // picture mirrors with the shape; a distortion may be wound either way. Swapping the corners round as well
        // would turn the picture back.
        previewCorners(corners.map { horizontal ? CGPoint(x: 2 * anchor.x - $0.x, y: $0.y) : CGPoint(x: $0.x, y: 2 * anchor.y - $0.y) })
    }

    /// Skews the transform in progress to the angles given, in degrees: the box becomes a parallelogram, through the
    /// corners a distortion uses (Layer transforms are affine, so the pixels are resampled on Apply, as Photoshop does).
    /// An angle left out keeps the one the fields last set; a new angle replaces the one before it, so the shape comes
    /// out at that angle from the box it started as.
    /// `field`: the Move bar field the angle is being typed or dragged in (`recordTransformStep(field:)`).
    func skewTransform(horizontal: CGFloat? = nil, vertical: CGFloat? = nil, field: String? = nil) {
        guard let edit = transformEdit, edit.mesh == nil, edit.draft.isValid else { return }
        let horizontal = horizontal ?? edit.skew.x, vertical = vertical ?? edit.skew.y
        guard horizontal != edit.skew.x || vertical != edit.skew.y else { return }
        guard edit.corners != nil || canDistort(edit) else { NSSound.beep(); return }
        recordTransformStep(field: field)
        if transformEdit?.corners == nil { beginDistort() }
        guard let draft = transformEdit?.draft, let corners = transformEdit?.corners else { return }
        // Sheared in the box's own frame: the bottom leans by the horizontal angle along the box's width, the right side
        // by the vertical angle along its height. The shear the fields applied before is taken off first, as two
        // shears in a row add up to their tangents, which is not the angle typed.
        let before = CGPoint(x: tan(edit.skew.x * .pi / 180), y: tan(edit.skew.y * .pi / 180))
        let after = CGPoint(x: tan(horizontal * .pi / 180), y: tan(vertical * .pi / 180))
        let determinant = 1 - before.x * before.y
        guard abs(determinant) > 0.0001 else { return }
        let sheared = corners.map { corner -> CGPoint in
            let u = draft.unit(corner)
            let x = u.x - 0.5, y = u.y - 0.5
            let upright = CGPoint(x: (x - before.x * y) / determinant, y: (y - before.y * x) / determinant)
            return draft.point(CGPoint(x: 0.5 + upright.x + after.x * upright.y, y: 0.5 + upright.y + after.y * upright.x))
        }
        guard DistortWarp.isUsable(sheared) else { return }
        previewCorners(sheared)
        transformEdit?.skew = CGPoint(x: horizontal, y: vertical)
    }
}

extension TransformEdit {
    /// Where the reference point is on the document: in the box, or, once distorted, at the same place in the shape
    /// the corners make, as the overlay draws it there.
    var anchor: CGPoint { corners.map { Self.point(pivot, in: $0) } ?? draft.point(pivot) }

    /// A unit point of the box at the same place in the shape `corners` make (top-left, top-right, bottom-right,
    /// bottom-left), along both pairs of its sides: the middle is the middle of the corners.
    static func point(_ unit: CGPoint, in corners: [CGPoint]) -> CGPoint {
        guard corners.count == 4 else { return .zero }
        let u = unit.x, v = unit.y
        let top = CGPoint(x: corners[0].x + (corners[1].x - corners[0].x) * u, y: corners[0].y + (corners[1].y - corners[0].y) * u)
        let bottom = CGPoint(x: corners[3].x + (corners[2].x - corners[3].x) * u, y: corners[3].y + (corners[2].y - corners[3].y) * u)
        return CGPoint(x: top.x + (bottom.x - top.x) * v, y: top.y + (bottom.y - top.y) * v)
    }

    /// `point(_:in:)` read backwards: the unit point that lands on `point` in the shape, by Newton's method from the
    /// middle. A shape folded over can have two; this finds the one nearer the middle.
    static func unit(_ point: CGPoint, in corners: [CGPoint]) -> CGPoint {
        guard corners.count == 4 else { return CGPoint(x: 0.5, y: 0.5) }
        let c = corners
        var u: CGFloat = 0.5, v: CGFloat = 0.5
        for _ in 0..<16 {
            let p = Self.point(CGPoint(x: u, y: v), in: c)
            let ex = p.x - point.x, ey = p.y - point.y
            guard ex * ex + ey * ey > 1e-12 else { break }
            // How the point moves with u and with v, there.
            let du = CGPoint(x: (1 - v) * (c[1].x - c[0].x) + v * (c[2].x - c[3].x), y: (1 - v) * (c[1].y - c[0].y) + v * (c[2].y - c[3].y))
            let dv = CGPoint(x: (1 - u) * (c[3].x - c[0].x) + u * (c[2].x - c[1].x), y: (1 - u) * (c[3].y - c[0].y) + u * (c[2].y - c[1].y))
            let determinant = du.x * dv.y - du.y * dv.x
            guard abs(determinant) > 1e-9 else { break }
            u -= (ex * dv.y - ey * dv.x) / determinant
            v -= (du.x * ey - du.y * ex) / determinant
        }
        return u.isFinite && v.isFinite ? CGPoint(x: u, y: v) : CGPoint(x: 0.5, y: 0.5)
    }
}
