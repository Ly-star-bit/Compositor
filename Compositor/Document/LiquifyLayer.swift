import CoreGraphics
import Foundation

/// A grid of moves over a liquify layer's box: for each cell, where the pixels there come from, less where they are, in
/// cells. Never changed once made, so layers, undo steps and snapshots share one, and it is told apart from any other by
/// which one it is.
nonisolated final class LiquifyField: Sendable, CustomStringConvertible {
    let id = UUID()
    let columns: Int
    let rows: Int
    /// Two floats a cell, row by row from the top.
    let values: [Float]
    /// The longest move, in cells.
    let reach: Float

    init(columns: Int, rows: Int, values: [Float]) {
        precondition(columns > 0 && rows > 0 && values.count == columns * rows * 2)
        self.columns = columns
        self.rows = rows
        self.values = values
        var longest: Float = 0
        values.withUnsafeBufferPointer { values in
            var index = 0
            while index < values.count {
                longest = max(longest, values[index] * values[index] + values[index + 1] * values[index + 1])
                index += 2
            }
        }
        reach = longest.squareRoot()
    }

    /// Adjustments are told apart by their description where the canvas keeps what it made of one.
    var description: String { "field \(id)" }
    var isStill: Bool { reach == 0 }
    var bytes: Int { values.count * MemoryLayout<Float>.stride }

    private static let magic = Data("CWF1".utf8)

    /// The field as a project keeps it: "CWF1", its columns and rows, and the floats, compressed (most are zero).
    func fileData() throws -> Data {
        var data = Self.magic
        for size in [UInt32(columns), UInt32(rows)] { withUnsafeBytes(of: size.littleEndian) { data.append(contentsOf: $0) } }
        let floats = values.withUnsafeBufferPointer { Data(buffer: $0) }
        data.append(try (floats as NSData).compressed(using: .zlib) as Data)
        return data
    }

    static func read(_ data: Data) throws -> LiquifyField {
        let data = Data(data)
        guard data.count > 12, data.prefix(4) == magic else { throw ProjectError.invalid }
        func number(_ offset: Int) -> Int {
            Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
        }
        let columns = number(4), rows = number(8)
        guard (1...LiquifyLayerSettings.maxSide).contains(columns), (1...LiquifyLayerSettings.maxSide).contains(rows) else {
            throw ProjectError.invalid
        }
        let floats = try (data.subdata(in: 12..<data.count) as NSData).decompressed(using: .zlib) as Data
        guard floats.count == columns * rows * 2 * MemoryLayout<Float>.stride else { throw ProjectError.invalid }
        let values = floats.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard values.allSatisfy({ $0.isFinite && abs($0) <= 100_000 }) else { throw ProjectError.invalid }
        return LiquifyField(columns: columns, rows: rows, values: values)
    }
}

/// Face-Aware Liquify as a liquify layer keeps it, to open its sliders again: the faces found, in the field's cells, and
/// each one's sliders.
nonisolated struct FaceWarp: Codable, Equatable, Sendable {
    var faces: [FaceLandmarks]
    var adjustments: [FaceAdjustments]

    var primitives: [warp_primitive] {
        var settings = FaceLiquifySettings()
        settings.faces = adjustments
        return FaceLiquify.primitives(settings, faces: faces)
    }

    var isValid: Bool {
        faces.count <= 100 && faces.count == adjustments.count && adjustments.allSatisfy { $0 == $0.normalized }
            && faces.allSatisfy { face in
                let lines = [face.leftEye, face.rightEye, face.leftBrow, face.rightBrow, face.nose, face.outerLips, face.contour, face.innerLips]
                let points = lines.flatMap { $0 } + [face.leftPupil, face.rightPupil].compactMap { $0 }
                    + [face.bounds.origin, CGPoint(x: face.bounds.width, y: face.bounds.height)]
                return face.yaw.isFinite && lines.allSatisfy { $0.count <= 1000 } && points.allSatisfy(LiquifyLayerSettings.isPlausible)
            }
    }
}

/// Body Liquify as a liquify layer keeps it: the bodies found, in the field's cells, and the sliders.
nonisolated struct BodyWarp: Codable, Equatable, Sendable {
    var bodies: [BodyPose]
    var adjustments: BodyAdjustments

    var primitives: [warp_primitive] { BodyLiquify.primitives(adjustments, bodies: bodies) }

    var isValid: Bool {
        bodies.count <= 100 && adjustments == adjustments.normalized && bodies.allSatisfy {
            (0...1).contains($0.share) && $0.joints.values.allSatisfy(LiquifyLayerSettings.isPlausible)
        }
    }
}

/// A liquify layer's settings: the moves its brush has made, and Face-Aware and Body Liquify over them, each kept apart to
/// be taken back or set again. The layers below are never changed: the three are made into one field (`drawn`), and what
/// lies under the layer is drawn through it.
nonisolated struct LiquifyLayerSettings: Codable, Equatable, Sendable {
    /// The longest side of a new field: a cell to every pixel up to this, coarser beyond, which a warp's smoothness hides.
    static let side = 2048
    static let maxSide = 4096

    private(set) var columns: Int
    private(set) var rows: Int
    /// `<layer UUID>.liquify` under images/, the brush's moves; absent when it has made none.
    var fieldFile: String?
    private(set) var face: FaceWarp?
    private(set) var body: BodyWarp?
    /// The brush's moves. Not in the manifest: a file of its own.
    private(set) var brush: LiquifyField?
    /// The brush's moves over the face's over the body's, as they're drawn; nil when nothing moves. Worked out from them.
    private(set) var drawn: LiquifyField?
    /// The field's cells into the document, set by the layer that is being drawn (`ImageLayer.drawnAdjustment`).
    var placement: CGAffineTransform?

    private enum CodingKeys: String, CodingKey { case columns, rows, fieldFile, face, body }

    /// A still field over a canvas.
    init(canvas: CGSize) {
        let factor = min(1, CGFloat(Self.side) / max(1, max(canvas.width, canvas.height)))
        columns = max(1, Int((canvas.width * factor).rounded()))
        rows = max(1, Int((canvas.height * factor).rounded()))
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        columns = try values.decode(Int.self, forKey: .columns)
        rows = try values.decode(Int.self, forKey: .rows)
        fieldFile = try values.decodeIfPresent(String.self, forKey: .fieldFile)
        face = try values.decodeIfPresent(FaceWarp.self, forKey: .face)
        body = try values.decodeIfPresent(BodyWarp.self, forKey: .body)
        // Sizes and points are checked before anything is made from them (`isValid`).
        if isValid { rebuild() }
    }

    static func == (a: Self, b: Self) -> Bool {
        a.columns == b.columns && a.rows == b.rows && a.fieldFile == b.fieldFile && a.face == b.face && a.body == b.body
            && a.brush === b.brush && a.placement == b.placement
    }

    /// A point a face or body could be at: what's read from a file is made into pushes only when all of it is.
    static func isPlausible(_ point: CGPoint) -> Bool { abs(point.x) <= 1_000_000 && abs(point.y) <= 1_000_000 }

    var isValid: Bool {
        (1...Self.maxSide).contains(columns) && (1...Self.maxSide).contains(rows)
            && (face?.isValid ?? true) && (body?.isValid ?? true)
            && (brush.map { $0.columns == columns && $0.rows == rows } ?? true)
    }

    mutating func setBrush(_ field: LiquifyField?) {
        precondition(field.map { $0.columns == columns && $0.rows == rows } ?? true)
        brush = field.flatMap { $0.isStill ? nil : $0 }
        rebuild()
    }

    mutating func setFace(_ value: FaceWarp?) {
        guard value != face else { return }
        face = value
        rebuild()
    }

    mutating func setBody(_ value: BodyWarp?) {
        guard value != body else { return }
        body = value
        rebuild()
    }

    private mutating func rebuild() {
        let facePushes = face?.primitives ?? [], bodyPushes = body?.primitives ?? []
        guard !facePushes.isEmpty || !bodyPushes.isEmpty else {
            drawn = brush
            return
        }
        var values = [Float](repeating: 0, count: columns * rows * 2)
        let columns = Int32(columns), rows = Int32(rows), brush = brush?.values
        func box(_ pushes: [warp_primitive]) -> [Float] {
            let reach = pushes.isEmpty ? .zero : FaceLiquify.reach(of: pushes)
            guard !reach.isNull else { return [0, 0, 0, 0] }
            return [reach.minX - 1, reach.minY - 1, reach.maxX + 1, reach.maxY + 1].map { Float($0) }
        }
        let faceBox = box(facePushes), bodyBox = box(bodyPushes)
        values.withUnsafeMutableBufferPointer { combined in
            bodyPushes.withUnsafeBufferPointer { body in
                facePushes.withUnsafeBufferPointer { face in
                    func compose(_ moves: UnsafePointer<Float>?) {
                        warp_grid_compose(combined.baseAddress, moves, columns, rows, body.baseAddress, Int32(body.count), bodyBox,
                                          face.baseAddress, Int32(face.count), faceBox)
                    }
                    if let brush { brush.withUnsafeBufferPointer { compose($0.baseAddress) } } else { compose(nil) }
                }
            }
        }
        let made = LiquifyField(columns: self.columns, rows: self.rows, values: values)
        drawn = made.isStill ? nil : made
    }

    // MARK: Where the field lies

    /// The field's cells into the document, for a layer placed by `transform`.
    func placement(_ transform: LayerTransform) -> CGAffineTransform {
        CGAffineTransform(scaleX: 1 / CGFloat(columns), y: 1 / CGFloat(rows)).concatenating(transform.unitToDocument)
    }

    /// `placement`, or over the whole of `canvas` when no layer has said where the field lies.
    func placed(over canvas: CGSize) -> CGAffineTransform {
        placement ?? CGAffineTransform(scaleX: canvas.width / CGFloat(columns), y: canvas.height / CGFloat(rows))
    }

    /// Whether a layer placed by `transform` lies upright over the whole canvas, so a brush anywhere on it is kept.
    static func covers(_ transform: LayerTransform, canvas: CGSize) -> Bool {
        let box = CGRect(origin: .zero, size: canvas).applying(transform.unitToDocument.inverted())
        return transform.radians == 0 && !transform.flipX && !transform.flipY
            && CGRect(x: -0.0001, y: -0.0001, width: 1.0002, height: 1.0002).contains(box)
    }

    /// The same warp on a new field over `canvas`. `old` is where the present one lies; `back` takes a point of the new
    /// canvas to the old document and `forward` the other way, both the identity when the canvas hasn't changed.
    func regridded(over canvas: CGSize, from old: CGAffineTransform,
                   back: (CGPoint) -> CGPoint = { $0 }, forward: (CGPoint) -> CGPoint = { $0 }) -> LiquifyLayerSettings {
        var result = LiquifyLayerSettings(canvas: canvas)
        let new = result.placed(over: canvas), toNew = new.inverted(), toOld = old.inverted()
        // A point of the old grid in the new one.
        func moved(_ point: CGPoint) -> CGPoint { forward(point.applying(old)).applying(toNew) }
        if var face {
            face.faces = face.faces.map { $0.mapped(moved) }
            result.face = face
        }
        if var body {
            body.bodies = body.bodies.map { $0.mapped(moved) }
            result.body = body
        }
        if let brush {
            var values = [Float](repeating: 0, count: result.columns * result.rows * 2)
            brush.values.withUnsafeBufferPointer { source in
                for row in 0..<result.rows {
                    for column in 0..<result.columns {
                        let here = CGPoint(x: CGFloat(column) + 0.5, y: CGFloat(row) + 0.5)
                        let cell = back(here.applying(new)).applying(toOld)
                        guard cell.x >= 0, cell.y >= 0, cell.x <= CGFloat(columns), cell.y <= CGFloat(rows) else { continue }
                        var x: Float = 0, y: Float = 0
                        warp_grid_sample(source.baseAddress, Int32(columns), Int32(rows), Float(cell.x), Float(cell.y), &x, &y)
                        guard x != 0 || y != 0 else { continue }
                        let from = moved(CGPoint(x: cell.x + CGFloat(x), y: cell.y + CGFloat(y)))
                        values[(row * result.columns + column) * 2] = Float(from.x - here.x)
                        values[(row * result.columns + column) * 2 + 1] = Float(from.y - here.y)
                    }
                }
            }
            let field = LiquifyField(columns: result.columns, rows: result.rows, values: values)
            result.brush = field.isStill ? nil : field
        }
        result.rebuild()
        return result
    }

    // MARK: The brush

    /// The brush's moves over `canvas`, two floats a pixel, in pixels: what a stroke goes on from. Nil when it has none.
    func brushMoves(over canvas: CGSize) -> [Float]? {
        guard let brush else { return nil }
        let width = Int(canvas.width), height = Int(canvas.height)
        let map = placed(over: canvas)
        let toCell = Self.six(map.inverted()), fromCell = Self.four(map)
        var moves = [Float](repeating: 0, count: width * height * 2)
        brush.values.withUnsafeBufferPointer { field in
            moves.withUnsafeMutableBufferPointer { out in
                warp_grid_spread(field.baseAddress, Int32(columns), Int32(rows), toCell, fromCell, out.baseAddress,
                                 Int32(width), Int32(height))
            }
        }
        return moves
    }

    /// Takes the brush's moves in `region` of `canvas` (whole pixels, two floats each, in pixels) into the field's cells
    /// there; the cells elsewhere keep theirs.
    mutating func takeBrushMoves(_ moves: [Float], region: CGRect, canvas: CGSize) {
        let width = Int(region.width), height = Int(region.height)
        guard width > 0, height > 0, moves.count == width * height * 2 else { return }
        let map = placed(over: canvas)
        let toPixel = Self.six(map), toCellMove = Self.four(map.inverted())
        var values = brush?.values ?? [Float](repeating: 0, count: columns * rows * 2)
        values.withUnsafeMutableBufferPointer { field in
            moves.withUnsafeBufferPointer { source in
                warp_grid_gather(field.baseAddress, Int32(columns), Int32(rows), toPixel, toCellMove, source.baseAddress,
                                 Int32(region.minX), Int32(region.minY), Int32(width), Int32(height))
            }
        }
        setBrush(LiquifyField(columns: columns, rows: rows, values: values))
    }

    static func six(_ t: CGAffineTransform) -> [Double] { [t.a, t.b, t.c, t.d, t.tx, t.ty].map { Double($0) } }
    static func four(_ t: CGAffineTransform) -> [Double] { [t.a, t.b, t.c, t.d].map { Double($0) } }
}

nonisolated extension BodyPose {
    func mapped(_ map: (CGPoint) -> CGPoint) -> BodyPose {
        BodyPose(joints: joints.mapValues(map), share: share)
    }
}

nonisolated extension LayerAdjustment {
    /// This adjustment as a layer placed by `transform` draws it: a liquify layer's field lies where the layer does.
    func placed(by transform: LayerTransform) -> LayerAdjustment {
        guard kind == .liquify, var settings = liquifySettings else { return self }
        settings.placement = settings.placement(transform)
        var result = self
        result.liquifySettings = settings
        return result
    }
}

extension ImageLayer {
    var drawnAdjustment: LayerAdjustment? { adjustment?.placed(by: transform) }
    var isLiquifyLayer: Bool { adjustment?.kind == .liquify }
}

nonisolated extension ProjectLayerRecord {
    var drawnAdjustment: LayerAdjustment? { adjustment?.placed(by: transform) }
}

nonisolated extension LayerAdjustment {
    /// A liquify layer's warp of `image`, which shows `region` of the document: each pixel drawn from where the field says.
    /// A moved pixel may come from outside a part of the picture, which then needs `samplingMargin` around it.
    func liquify(_ image: CGImage, region: CGRect?, document: CGSize?) throws -> CGImage {
        guard let settings = liquifySettings, let field = settings.drawn, image.width >= 2, image.height >= 2 else { return image }
        let width = image.width, height = image.height
        let region = region ?? CGRect(x: 0, y: 0, width: width, height: height)
        guard region.width > 0, region.height > 0 else { return image }
        let toDocument = CGAffineTransform(a: region.width / CGFloat(width), b: 0, c: 0, d: region.height / CGFloat(height),
                                           tx: region.minX, ty: region.minY)
        let cells = settings.placed(over: document ?? region.size), toPixels = toDocument.inverted()
        let toCell = LiquifyLayerSettings.six(toDocument.concatenating(cells.inverted()))
        let fromCell = LiquifyLayerSettings.four(cells.concatenating(toPixels))
        // Sampling is held to the canvas, whose edge pixels carry on past it rather than pulling clear ones in.
        var inside = CGRect(x: 0, y: 0, width: width, height: height)
        if let document {
            let canvas = CGRect(origin: .zero, size: document).applying(toPixels)
            let whole = inside.intersection(CGRect(x: (canvas.minX - 0.01).rounded(.up), y: (canvas.minY - 0.01).rounded(.up),
                                                   width: (canvas.width + 0.02).rounded(.down), height: (canvas.height + 0.02).rounded(.down)))
            if !whole.isNull, whole.width >= 1, whole.height >= 1 { inside = whole }
        }
        let moved = CGRect(x: 0, y: 0, width: field.columns, height: field.rows).applying(cells.concatenating(toPixels))
            .integral.intersection(inside)
        guard !moved.isNull, !moved.isEmpty else { return image }
        return try WarpPixels.rewrite(image) { source, destination, rowBytes, format in
            field.values.withUnsafeBufferPointer { values in
                warp_grid(source, destination, rowBytes, Int32(width), Int32(height), format, values.baseAddress,
                          Int32(field.columns), Int32(field.rows), toCell, fromCell,
                          Int32(inside.minX), Int32(inside.minY), Int32(inside.maxX) - 1, Int32(inside.maxY) - 1,
                          Int32(moved.minX), Int32(moved.minY), Int32(moved.maxX), Int32(moved.maxY))
            }
        }
    }
}

nonisolated extension LayerAdjustment {
    /// Whether there's something to open for this adjustment: a liquify layer has sliders only for the warps it holds.
    var opensEditor: Bool {
        kind.isEditable || kind == .liquify && (liquifySettings?.face != nil || liquifySettings?.body != nil)
    }

    /// The liquify layer's settings with the sliders of the panel that was setting them: its faces' or its bodies'. All
    /// at 0, the layer holds no warp of that kind, and the next time finds the faces or bodies anew.
    mutating func take(_ settings: FilterSettings, kind: FilterKind, faces: [FaceLandmarks], bodies: [BodyPose]) {
        guard var liquify = liquifySettings else { return }
        if kind == .faceLiquify {
            let adjustments = settings.faceLiquify.normalized.faces
            liquify.setFace(adjustments.allSatisfy { $0 == FaceAdjustments() } || adjustments.count != faces.count
                            ? nil : FaceWarp(faces: faces, adjustments: adjustments))
        } else {
            let adjustments = settings.bodyLiquify.normalized
            liquify.setBody(adjustments.isNeutral ? nil : BodyWarp(bodies: bodies, adjustments: adjustments))
        }
        liquifySettings = liquify
    }
}

extension EditorSession {
    /// Whether Face-Aware or Body Liquify would set the active liquify layer's own warp, of the picture under it.
    func canSetLiquifyLayer(_ kind: FilterKind) -> Bool {
        _ = showsBusy
        guard kind == .faceLiquify || kind == .bodyLiquify, let layer = activeLayer, layer.isLiquifyLayer, canEditLayers,
              selectedLayerIDs.count == 1, textDraft == nil, brushStroke == nil, pixelMove == nil,
              document?.effectiveVisibleIDs.contains(layer.id) == true else { return false }
        return true
    }

    /// The panel for a liquify layer's faces or bodies, opening on the picture under it (`beginAdjustmentEditing`):
    /// with the faces and sliders it holds, or what is found there now.
    func liquifyEdit(for original: LayerAdjustment, of record: ProjectLayerRecord, on layer: ImageLayer, kind: FilterKind,
                     canvas: CGSize) throws -> FilterEdit? {
        guard var liquify = original.liquifySettings, let image = layer.asset?.image else { return nil }
        liquify.placement = liquify.placement(record.transform)
        let toDocument = liquify.placed(over: canvas), toCells = toDocument.inverted()
        var settings = FilterSettings()
        var faces: [FaceLandmarks] = [], bodies: [BodyPose] = []
        if kind == .faceLiquify {
            if let stored = liquify.face {
                faces = stored.faces
                settings.faceLiquify.faces = stored.adjustments
            } else {
                faces = try FaceLiquify.detect(in: image).map { $0.mapped { $0.applying(toCells) } }
                guard !faces.isEmpty else {
                    brushError = String(localized: "No face found under this layer. The faces in the picture below should be large enough to see clearly, and not turned far away.")
                    return nil
                }
                settings.faceLiquify = FaceLiquifySettings(faces: faces.count)
            }
        } else {
            if let stored = liquify.body {
                bodies = stored.bodies
                settings.bodyLiquify = stored.adjustments
            } else {
                bodies = try BodyLiquify.detect(in: image).map { $0.mapped { $0.applying(toCells) } }
                guard !bodies.isEmpty else {
                    brushError = String(localized: "No body found under this layer. The person in the picture below should show at least their shoulders or hips clearly.")
                    return nil
                }
            }
        }
        let edit = try FilterEdit(kind: kind, layer: layer, selection: nil, settings: settings)
        edit.liquifyFaces = faces
        edit.liquifyBodies = bodies
        // The panel and the canvas's outlines work on the picture's own pixels.
        edit.faces = faces.map { $0.mapped { $0.applying(toDocument) } }
        edit.bodies = bodies.map { $0.mapped { $0.applying(toDocument) } }
        return edit
    }
}

/// The pixels a warp reads and writes, in the layouts the C warps take.
nonisolated enum WarpPixels {
    /// A copy of `image` that `warp` has redrawn parts of: it is given the image's bytes, the copy's to write, the bytes a
    /// row and which layout they're in (`warp_field_8`, `_16` or `_half`). 8- and 16-bit and HDR pixels stay as they are.
    static func rewrite(_ image: CGImage, _ warp: (UnsafeRawPointer, UnsafeMutableRawPointer, Int, Int32) -> Void) throws -> CGImage {
        let width = image.width, height = image.height
        let float = image.bitmapInfo.contains(.floatComponents)
        let littleSixteen = image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little
        var source = image
        let format: Int32
        if image.bitsPerComponent == 8, image.bitsPerPixel == 32, !float {
            format = Int32(warp_field_8)
        } else if image.bitsPerComponent == 16, image.bitsPerPixel == 64, littleSixteen {
            format = Int32(float ? warp_field_half : warp_field_16)
        } else if image.bitsPerComponent == 16 {
            // Another 16-bit layout: put into the one a 16-bit layer uses.
            guard let drawn = try DeepLayer.canonical(image).makeImage() else { throw ExportError.render }
            source = drawn
            format = Int32(warp_field_16)
        } else {
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
            guard let drawn = context.makeImage() else { throw ExportError.render }
            source = drawn
            format = Int32(warp_field_8)
        }
        let rowBytes = source.bytesPerRow
        guard let provided = source.dataProvider?.data, let bytes = CFDataGetBytePtr(provided),
              CFDataGetLength(provided) >= rowBytes * height else { throw ExportError.render }
        let output = NSMutableData(bytes: bytes, length: rowBytes * height)
        warp(bytes, output.mutableBytes, rowBytes, format)
        guard let provider = CGDataProvider(data: output),
              let result = CGImage(width: width, height: height, bitsPerComponent: source.bitsPerComponent,
                                   bitsPerPixel: source.bitsPerPixel, bytesPerRow: rowBytes,
                                   space: source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: source.bitmapInfo,
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ExportError.render }
        return result
    }
}
