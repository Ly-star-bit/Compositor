import AppKit

/// Camera Raw's before and after, drawn by the canvas while its panel is open: the picture as it was on the left of a
/// divider, or above it, or all over while the panel's button or the backslash is held. Only the canvas knows of it, so
/// it is never in what OK makes, an export or a thumbnail, and it goes with the panel.
nonisolated struct CameraRawCompare: Equatable, Sendable {
    enum Split: String, CaseIterable, Sendable {
        case off, vertical, horizontal
    }
    var split = Split.off
    /// Where the divider stands across the part of the picture in view, 0–1, or down it: always within reach, however
    /// far the picture is zoomed in or panned.
    var position: CGFloat = 0.5
    /// Held: the whole picture as it was.
    var showsBefore = false

    var isOn: Bool { showsBefore || split != .off }
    var hasDivider: Bool { !showsBefore && split != .off }

    /// How far from its line the divider can be picked up, and the radius of the grip in its middle, in points.
    static let reach: CGFloat = 5
    static let gripRadius: CGFloat = 13
    /// The backslash, as in Lightroom: the key the canvas shows a photo without its retouch layers with.
    static let keyCode: UInt16 = 42

    /// The divider's place along the axis it moves on, on a whole point so the two sides meet at a sharp edge.
    func divider(in area: CGRect) -> CGFloat {
        let along = min(1, max(0, position))
        return (split == .horizontal ? area.minY + area.height * along : area.minX + area.width * along).rounded()
    }

    /// The middle of the divider, where its grip is.
    func grip(in area: CGRect) -> CGPoint {
        split == .horizontal ? CGPoint(x: area.midX, y: divider(in: area)) : CGPoint(x: divider(in: area), y: area.midY)
    }

    /// Whether `point` picks up the divider.
    func isHit(_ point: CGPoint, in area: CGRect) -> Bool {
        guard hasDivider else { return false }
        let grip = grip(in: area)
        if hypot(point.x - grip.x, point.y - grip.y) <= Self.gripRadius { return true }
        if split == .horizontal { return abs(point.y - grip.y) <= Self.reach && point.x >= area.minX && point.x <= area.maxX }
        return abs(point.x - grip.x) <= Self.reach && point.y >= area.minY && point.y <= area.maxY
    }

    /// The divider brought to `point`, held within the picture.
    mutating func move(to point: CGPoint, in area: CGRect) {
        let length = split == .horizontal ? area.height : area.width
        guard length > 0 else { return }
        position = min(1, max(0, (split == .horizontal ? point.y - area.minY : point.x - area.minX) / length))
    }

    /// `view` divided into what shows the picture as it was and what shows it changed.
    func parts(of view: CGRect, in area: CGRect) -> [(rect: CGRect, isBefore: Bool)] {
        guard !showsBefore else { return [(view, true)] }
        guard split != .off else { return [(view, false)] }
        let edge: CGRectEdge = split == .horizontal ? .minYEdge : .minXEdge
        let (before, after) = view.divided(atDistance: divider(in: area) - (split == .horizontal ? view.minY : view.minX), from: edge)
        return [(before, true), (after, false)].filter { !$0.0.isEmpty }
    }
}

extension EditorSession {
    /// What Camera Raw's panel compares on the canvas, nil when it compares nothing. With Preview off the canvas shows the
    /// picture as it was everywhere, so there is nothing to compare.
    var cameraRawCompare: CameraRawCompare? {
        guard let edit = filterEdit, edit.kind == .cameraRaw, edit.preview, edit.compare.isOn, document != nil else { return nil }
        return edit.compare
    }

    /// The part of the canvas view the comparison goes across: the layer the panel works on (for a Camera Raw layer, the
    /// document) as far as it's in view.
    var cameraRawCompareArea: CGRect? {
        guard let edit = filterEdit, let document else { return nil }
        let page = CGRect(origin: .zero, size: document.size)
        let view = CGRect(origin: .zero, size: viewport.viewSize)
        func inView(_ rect: CGRect) -> CGRect? {
            let corner = viewport.viewPoint(from: rect.origin, documentSize: document.size)
            let shown = CGRect(x: corner.x, y: corner.y, width: rect.width * viewport.pointsPerPixel, height: rect.height * viewport.pointsPerPixel)
                .intersection(view)
            return shown.isNull || shown.width < 1 || shown.height < 1 ? nil : shown
        }
        if !editsCameraRawLayer {
            let unit = CGRect(x: 0, y: 0, width: edit.original.image.width, height: edit.original.image.height)
            let layer = unit.applying(edit.mapping).intersection(page)
            if !layer.isNull, let shown = inView(layer) { return shown }
        }
        return inView(page)
    }

    /// Whether the divider can be picked up at all. Whatever else a press on the picture is for just then — an eyedropper,
    /// a line being drawn, the curve worked on the picture — keeps it.
    var takesCameraRawDivider: Bool {
        guard let edit = filterEdit, cameraRawCompare?.hasDivider == true, colorPicker == nil,
              !edit.samplesWhiteBalance, !edit.samplesPointColor, !edit.samplesDefringe, !edit.picksSkinTone, !edit.drawingCameraRawGeometryGuide,
              !edit.targetsCameraRawCurve, !edit.targetsCameraRawMixer, edit.cameraRawMask?.samplesColor != true else { return false }
        return true
    }

    /// Whether a press at `point`, in the canvas view, picks up the divider: not where a handle of the layer's mask lies.
    func hitsCameraRawDivider(at point: CGPoint) -> Bool {
        guard takesCameraRawDivider, let compare = cameraRawCompare, let area = cameraRawCompareArea else { return false }
        return compare.isHit(point, in: area) && !hitsCameraRawMaskHandle(at: point)
    }

    /// The divider dragged to `point`. Only what the canvas draws where changes: nothing is worked out again.
    func moveCameraRawDivider(to point: CGPoint) {
        guard let area = cameraRawCompareArea, filterEdit?.compare.hasDivider == true else { return }
        filterEdit?.compare.move(to: point, in: area)
    }

    /// Whether `point`, in document pixels, is on the side showing the picture as it was.
    func showsCameraRawBefore(at point: CGPoint) -> Bool {
        guard let compare = cameraRawCompare, let area = cameraRawCompareArea, let document else { return false }
        let place = viewport.viewPoint(from: point, documentSize: document.size)
        return compare.parts(of: CGRect(origin: .zero, size: viewport.viewSize), in: area).first { $0.rect.contains(place) }?.isBefore == true
    }

    /// The backslash held over the canvas or the panel shows the picture as it was, and let go, as it is. Returns whether
    /// the key was used, which it isn't while something is `typing`, or with a modifier key.
    func holdsCameraRawBefore(_ event: NSEvent, typing: Bool = false) -> Bool {
        guard let edit = filterEdit, edit.kind == .cameraRaw, event.keyCode == CameraRawCompare.keyCode else { return false }
        if event.type == .keyUp {
            guard edit.compare.showsBefore else { return false }
            edit.compare.showsBefore = false
            return true
        }
        guard event.type == .keyDown, !typing, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        if !event.isARepeat { edit.compare.showsBefore = true }
        return true
    }
}

extension CameraRawCompare {
    /// The divider with its grip, and the names of the two sides at the ends of the picture away from it. A side too small
    /// for its name goes without.
    @MainActor func draw(in area: CGRect, context: CGContext) {
        if showsBefore {
            name(String(localized: "Before"), context: context) { size in
                CGRect(origin: CGPoint(x: area.minX + 10, y: area.minY + 10), size: size)
            }
            return
        }
        guard hasDivider else { return }
        let middle = grip(in: area), across = split == .horizontal
        context.saveGState()
        let line = CGMutablePath()
        line.move(to: across ? CGPoint(x: area.minX, y: middle.y) : CGPoint(x: middle.x, y: area.minY))
        line.addLine(to: across ? CGPoint(x: area.maxX, y: middle.y) : CGPoint(x: middle.x, y: area.maxY))
        // Drawn over a dark line, so it shows on light pictures and dark ones.
        for (width, color) in [(3.5, CGColor(gray: 0, alpha: 0.4)), (1.5, CGColor(gray: 1, alpha: 0.95))] {
            context.addPath(line)
            context.setLineWidth(width)
            context.setStrokeColor(color)
            context.strokePath()
        }
        let grip = CGRect(x: middle.x, y: middle.y, width: 0, height: 0).insetBy(dx: -Self.gripRadius + 2, dy: -Self.gripRadius + 2)
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 4, color: CGColor(gray: 0, alpha: 0.5))
        context.setFillColor(CGColor(gray: 1, alpha: 0.95))
        context.fillEllipse(in: grip)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        // An arrowhead to each side.
        let arrows = CGMutablePath()
        for side in [-1.0, 1.0] {
            func place(_ along: CGFloat, _ off: CGFloat) -> CGPoint {
                across ? CGPoint(x: middle.x + off, y: middle.y + side * along) : CGPoint(x: middle.x + side * along, y: middle.y + off)
            }
            arrows.move(to: place(3, -3.5)); arrows.addLine(to: place(6.5, 0)); arrows.addLine(to: place(3, 3.5))
        }
        context.addPath(arrows)
        context.setLineWidth(1.5); context.setLineCap(.round); context.setLineJoin(.round)
        context.setStrokeColor(CGColor(gray: 0.2, alpha: 1))
        context.strokePath()
        context.restoreGState()
        let sides = parts(of: area, in: area)
        for side in sides {
            let room = side.rect
            name(side.isBefore ? String(localized: "Before") : String(localized: "After"), context: context) { size in
                guard room.width >= size.width + 20 + (across ? 0 : Self.gripRadius), room.height >= size.height + 20 else { return nil }
                return CGRect(origin: CGPoint(x: across || side.isBefore ? room.minX + 10 : room.maxX - 10 - size.width,
                                              y: across && !side.isBefore ? room.maxY - 10 - size.height : room.minY + 10), size: size)
            }
        }
    }

    /// A small name on a dark pill, where `place` puts one of its size.
    @MainActor private func name(_ text: String, context: CGContext, place: (CGSize) -> CGRect?) {
        let shown = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
        let size = shown.size()
        guard let pill = place(CGSize(width: ceil(size.width) + 16, height: ceil(size.height) + 6)) else { return }
        context.setFillColor(CGColor(gray: 0, alpha: 0.55))
        context.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        context.fillPath()
        shown.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 3))
    }
}
