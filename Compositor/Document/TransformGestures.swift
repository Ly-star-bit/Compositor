import AppKit

/// What a handle drag does with no modifier key held, chosen from the menu inside the transform box — Photoshop's
/// right-click menu. Free is the ordinary scale and rotate; the others are what Cmd, Cmd-Shift and Cmd-Option-Shift
/// do while they are held.
enum TransformGesture: String, CaseIterable {
    case free, rotate, skew, distort, perspective
}

extension EditorSession {
    /// Remembers the transform as it stands, so Undo during a transform takes back the next handle adjustment
    /// (Photoshop's Edit › Undo while the box is up).
    func recordTransformStep() {
        guard var edit = transformEdit else { return }
        edit.history.append(TransformEdit.Snapshot(draft: edit.draft, corners: edit.corners, pivot: edit.pivot, mesh: edit.mesh))
        if edit.history.count > 64 { edit.history.removeFirst() }
        transformEdit = edit
    }

    /// Takes back the last handle adjustment of the transform in progress. False when there is none to take back.
    @discardableResult
    func undoTransformStep() -> Bool {
        guard var edit = transformEdit, let last = edit.history.popLast() else { return false }
        edit.draft = last.draft
        edit.corners = last.corners
        edit.pivot = last.pivot
        edit.mesh = last.mesh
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
        let anchor = edit.draft.point(edit.pivot)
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
        let anchor = edit.draft.point(edit.pivot)
        guard let corners = edit.corners else {
            previewTransform(horizontal ? edit.draft.flippedHorizontally(about: edit.pivot) : edit.draft.flippedVertically(about: edit.pivot))
            return
        }
        // The shape mirrors about the line through the reference point, and the corners swap places with it, so the
        // picture mirrors too.
        let mirrored = corners.map { horizontal ? CGPoint(x: 2 * anchor.x - $0.x, y: $0.y) : CGPoint(x: $0.x, y: 2 * anchor.y - $0.y) }
        previewCorners([mirrored[1], mirrored[0], mirrored[3], mirrored[2]])
    }

    /// Skews the transform in progress to the angles given, in degrees: the box becomes a parallelogram, through the
    /// corners a distortion uses (Layer transforms are affine, so the pixels are resampled on Apply, as Photoshop does).
    /// An angle left out keeps the one the fields last set; a new angle replaces the one before it, so the shape comes
    /// out at that angle from the box it started as.
    func skewTransform(horizontal: CGFloat? = nil, vertical: CGFloat? = nil) {
        guard let edit = transformEdit, edit.mesh == nil, edit.draft.isValid else { return }
        let horizontal = horizontal ?? edit.skew.x, vertical = vertical ?? edit.skew.y
        guard horizontal != edit.skew.x || vertical != edit.skew.y else { return }
        recordTransformStep()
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
