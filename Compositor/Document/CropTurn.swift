import CoreGraphics

/// The canvas turned about its middle under the Crop tool's upright frame (Straighten), and the frames that fit on it:
/// none of them has an empty corner. At no angle, simply the frames that fit inside the canvas.
nonisolated struct CropTurn: Equatable, Sendable {
    let canvas: CGSize
    /// Degrees clockwise.
    var angle = 0.0
    static let range: ClosedRange<Double> = -45...45

    /// Where the turn takes a point of the document.
    var map: CGAffineTransform { turning(about: CGPoint(x: canvas.width / 2, y: canvas.height / 2)) }
    /// The same turn wherever the canvas's middle is drawn, y running down.
    func turning(about middle: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: middle.x, y: middle.y).rotated(by: angle * .pi / 180).translatedBy(x: -middle.x, y: -middle.y)
    }
    /// How far a turned frame stays from the canvas's edges: a pixel there is only partly covered. The rest of it makes
    /// up for the frame's whole pixels.
    private var spare: CGFloat { angle == 0 ? 0 : min(2.5, min(canvas.width, canvas.height) * 0.1) }

    /// How far a frame reaches to either side of its middle, along the canvas's own sides.
    private func reach(_ size: CGSize) -> CGSize {
        let along = abs(cos(angle * .pi / 180)), across = abs(sin(angle * .pi / 180))
        return CGSize(width: (size.width * along + size.height * across) / 2, height: (size.width * across + size.height * along) / 2)
    }
    /// Whether `frame` lies on the turned canvas, `spare` or more from its edges.
    func holds(_ frame: CGRect, spare: CGFloat = 0) -> Bool {
        let middle = CGPoint(x: frame.midX, y: frame.midY).applying(map.inverted()), reach = reach(frame.size)
        return abs(middle.x - canvas.width / 2) + reach.width <= canvas.width / 2 - spare + 0.0001
            && abs(middle.y - canvas.height / 2) + reach.height <= canvas.height / 2 - spare + 0.0001
    }

    /// A frame of `size` around `middle`, made smaller in proportion if it's too large for the turned canvas and moved in
    /// from its edges. On whole pixels.
    func fitted(_ size: CGSize, around middle: CGPoint) -> CGRect {
        func reaches(_ size: CGSize) -> CGSize {
            let reach = reach(size)
            return CGSize(width: reach.width + spare, height: reach.height + spare)
        }
        let whole = reach(size)
        let scale = min(1, (canvas.width / 2 - spare) / max(whole.width, 0.0001), (canvas.height / 2 - spare) / max(whole.height, 0.0001))
        let size = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale)), needed = reaches(size)
        var inside = middle.applying(map.inverted())
        inside.x = canvas.width < needed.width * 2 ? canvas.width / 2 : min(canvas.width - needed.width, max(needed.width, inside.x))
        inside.y = canvas.height < needed.height * 2 ? canvas.height / 2 : min(canvas.height - needed.height, max(needed.height, inside.y))
        return Self.whole(size, around: inside.applying(map))
    }
    /// The largest frame of a ratio, in the middle.
    func largest(_ ratio: CGFloat) -> CGRect {
        let long = (canvas.width + canvas.height) * 2
        return fitted(ratio > 1 ? CGSize(width: long, height: long / ratio) : CGSize(width: long * ratio, height: long),
                      around: CGPoint(x: canvas.width / 2, y: canvas.height / 2))
    }
    /// Origin and size rounded each on its own, so a half-pixel origin can't add a pixel to either side.
    static func whole(_ size: CGSize, around middle: CGPoint) -> CGRect {
        let width = max(1, size.width.rounded()), height = max(1, size.height.rounded())
        return CGRect(x: (middle.x - width / 2).rounded(), y: (middle.y - height / 2).rounded(), width: width, height: height)
    }

    /// `point`, or the nearest one a frame can start from.
    func clamped(_ point: CGPoint) -> CGPoint {
        let inside = point.applying(map.inverted()), spare = min(1, canvas.width / 4, canvas.height / 4)
        return CGPoint(x: min(canvas.width - spare, max(spare, inside.x)), y: min(canvas.height - spare, max(spare, inside.y))).applying(map)
    }
    /// The frame a drag asks for, stopped where one of its corners would leave the turned canvas. With `slides`, its
    /// sides then go on each by itself as far as they can.
    func kept(_ frame: CGRect, from start: CGRect, slides: Bool) -> CGRect {
        func between(_ a: CGRect, _ b: CGRect, _ share: CGFloat) -> CGRect {
            CGRect(x: a.minX + (b.minX - a.minX) * share, y: a.minY + (b.minY - a.minY) * share,
                   width: a.width + (b.width - a.width) * share, height: a.height + (b.height - a.height) * share)
        }
        func toward(_ target: CGRect, from: CGRect) -> CGRect {
            if holds(target, spare: 1) { return target }
            var low: CGFloat = 0, high: CGFloat = 1
            for _ in 0..<30 {
                let middle = (low + high) / 2
                if holds(between(from, target, middle), spare: 1) { low = middle } else { high = middle }
            }
            return between(from, target, low)
        }
        var result = toward(frame, from: start)
        if slides, result != frame {
            result = toward(CGRect(x: frame.minX, y: result.minY, width: frame.width, height: result.height), from: result)
            result = toward(CGRect(x: result.minX, y: frame.minY, width: result.width, height: frame.height), from: result)
        }
        // Rounded inward: a rectangle inside one that fits does too.
        let left = result.minX.rounded(.up), top = result.minY.rounded(.up)
        return CGRect(x: left, y: top, width: max(1, result.maxX.rounded(.down) - left), height: max(1, result.maxY.rounded(.down) - top))
    }

    /// The angle that makes a line drawn over the picture level, or upright, whichever is nearer.
    func straightening(from start: CGPoint, to end: CGPoint) -> Double {
        let slope = (atan2(end.y - start.y, end.x - start.x) * 180 / .pi).remainder(dividingBy: 90)
        return min(Self.range.upperBound, max(Self.range.lowerBound, angle - Double(slope)))
    }

    /// The document cropped to `frame` with everything on it turned, as Rotate Canvas turns it: layers, text, shapes,
    /// animations and masks are placed anew rather than resampled, so nothing loses detail and all of it stays editable.
    func crop(_ snapshot: ProjectSnapshot, to frame: CGRect) throws -> ProjectSnapshot {
        let old = snapshot.manifest, size = frame.size
        let map = map.concatenating(CGAffineTransform(translationX: -frame.minX, y: -frame.minY)), move = CanvasMove(map)
        let cover = { (sampling: LayerSampling) in LayerTransform(origin: .zero, size: size, sampling: sampling) }
        var manifest = ProjectManifest(resolution: old.resolution, documentID: old.documentID, width: Int(size.width), height: Int(size.height),
                                       activeLayerID: old.activeLayerID, layers: old.layers, guides: old.guides?.map(moved), photo: old.photo)
        var masks = snapshot.masks
        func moved(_ guide: CanvasGuide) -> CanvasGuide {
            // Guides can only be upright: one stays on what it crosses halfway along the canvas.
            let point = guide.axis == .vertical ? CGPoint(x: guide.position, y: canvas.height / 2) : CGPoint(x: canvas.width / 2, y: guide.position)
            var guide = guide
            guide.position = Double(guide.axis == .vertical ? point.applying(map).x : point.applying(map).y)
            return guide
        }
        for index in manifest.layers.indices {
            let layer = manifest.layers[index]
            var transform = layer.transform.turned(by: angle, map), placement = layer.maskPlacement?.turned(by: angle, map)
            let adjustment = layer.adjustment?.moved(by: move, canvas: canvas)
            if let drawn = try adjustment?.cameraRawMask?.gradient(over: size), masks[layer.id] != nil {
                // A gradient is drawn again, upright.
                masks[layer.id] = drawn
                (transform, placement) = (cover(transform.sampling), nil)
            } else if layer.imageFile == nil, layer.maskFile == nil, adjustment?.kind != .liquify {
                transform = cover(transform.sampling)
            }
            guard transform.isValid, placement?.isValid != false else { throw ProjectError.tooLarge }
            manifest.layers[index] = ProjectLayerRecord(id: layer.id, name: layer.name, isVisible: layer.isVisible, transform: transform,
                imageFile: layer.imageFile, parentID: layer.parentID, isGroup: layer.isGroup, opacity: layer.opacity, blendMode: layer.blendMode,
                maskFile: layer.maskFile, maskEnabled: layer.maskEnabled, maskSourceID: layer.maskSourceID, adjustment: adjustment,
                maskPlacement: placement, maskLinked: layer.maskLinked, shape: layer.shape, effects: layer.effects, text: layer.text,
                gif: layer.gif, movie: layer.movie)
        }
        return ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: masks, animations: snapshot.animations, move: move)
    }
}

private extension LayerTransform {
    /// Where `map`, a turn by `angle` degrees and a move, takes this placement.
    nonisolated func turned(by angle: Double, _ map: CGAffineTransform) -> LayerTransform {
        var result = self
        let middle = center.applying(map)
        result.origin = CGPoint(x: middle.x - size.width / 2, y: middle.y - size.height / 2)
        result.rotation = (rotation + angle).truncatingRemainder(dividingBy: 360)
        return result
    }
}

extension EditorSession {
    /// The turn the picture is shown and will be cropped with; nil while it's upright.
    var cropTurn: CropTurn? {
        guard tool == .crop, cropAngle != 0, let document else { return nil }
        return CropTurn(canvas: document.size, angle: cropAngle)
    }

    /// Straighten: turns the picture under the frame, which keeps what is in its middle there and gets no larger than
    /// leaves its corners filled. Turned back, the frame is as it was.
    func turnCrop(to value: Double) {
        guard tool == .crop, let document, let shown = visibleCropRect, value.isFinite else { return }
        let angle = min(CropTurn.range.upperBound, max(CropTurn.range.lowerBound, (value * 100).rounded() / 100))
        guard angle != cropAngle else { return }
        let before = CropTurn(canvas: document.size, angle: cropAngle), after = CropTurn(canvas: document.size, angle: angle)
        if cropFillsCanvas {
            cropAngle = angle
            fillCrop()
        } else {
            var kept = cropBeforeTurn ?? (shown, .zero, .zero)
            if kept.shown != shown || cropBeforeTurn == nil {
                kept = (shown, CGPoint(x: shown.midX, y: shown.midY).applying(before.map.inverted()), shown.size)
            }
            let middle = kept.middle.applying(after.map)
            kept.shown = angle == 0 ? CropTurn.whole(kept.size, around: middle) : after.fitted(kept.size, around: middle)
            cropBeforeTurn = kept
            cropRect = kept.shown
        }
        cropAngle = angle
    }

    /// The frame as large as the canvas has room for as it's turned now, in the ratio in force.
    func fillCrop() {
        guard let document else { return }
        cropBeforeTurn = nil
        cropFilled = CropTurn(canvas: document.size, angle: cropAngle).largest(cropRatio ?? document.size.width / document.size.height)
        cropRect = cropFilled
    }

    /// Straighten's line has been drawn: the picture turns so that it's level or upright. One too short to have a
    /// direction leaves everything as it is.
    func finishCropLine() {
        guard let line = cropLine, let document else { return }
        cropLine = nil
        guard hypot(line.end.x - line.start.x, line.end.y - line.start.y) * viewport.pointsPerPixel >= 10 else { return }
        cropStraightens = false
        turnCrop(to: CropTurn(canvas: document.size, angle: cropAngle).straightening(from: line.start, to: line.end))
    }
}
