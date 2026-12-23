import AppKit
import CoreImage
import ImageIO
import Testing
@testable import Compositor

/// The Crop tool's Straighten: the picture turned under an upright frame, never with an empty corner in it, and the whole
/// document turned with it once it's applied.
@MainActor
struct CropStraightenTests {
    private static let width = 480, height = 320

    /// A soft picture with nothing alike in any two places, clear nowhere.
    private func scene(_ width: Int = Self.width, _ height: Int = Self.height, phase: Double = 0) throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = bytes + y * context.bytesPerRow + x * 4, u = Double(x), v = Double(y)
                pixel[0] = UInt8(128 + 100 * sin(u / 41 + phase) * cos(v / 67))
                pixel[1] = UInt8(40 + 170 * u / Double(width))
                pixel[2] = UInt8(40 + 170 * v / Double(height))
                pixel[3] = 255
            }
        }
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Scene")
    }
    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        session.insert(try scene())
        return session
    }
    private func mask(_ width: Int, _ height: Int, _ gray: (Double, Double) -> Double) throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width { bytes[y * context.bytesPerRow + x] = UInt8(255 * min(1, max(0, gray(Double(x) / Double(width), Double(y) / Double(height))))) }
        }
        return try LayerMask.asset(from: try #require(context.makeImage()))
    }

    /// Premultiplied RGBA, 0–255.
    private struct Picture {
        let width: Int, height: Int
        var values: [UInt8]
        subscript(x: Int, y: Int) -> [Int] { (0..<4).map { Int(values[(y * width + x) * 4 + $0]) } }
    }
    private func picture(_ image: CGImage) throws -> Picture {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return withExtendedLifetime(context) {
            Picture(width: image.width, height: image.height,
                    values: (0..<image.height).flatMap { y in (0..<image.width * 4).map { bytes[y * context.bytesPerRow + $0] } })
        }
    }
    private func flattened(_ session: EditorSession) throws -> CGImage { try SnapshotCompositor.composite(try #require(session.projectSnapshot())) }
    /// The flattened document turned and cropped as a picture, for what the layers should come to.
    private func turned(_ image: CGImage, _ turn: CropTurn, to frame: CGRect) throws -> Picture {
        let context = try BrushRaster.context(width: Int(frame.width), height: Int(frame.height), mask: false)
        context.interpolationQuality = .high
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.concatenate(turn.map)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        return try picture(try #require(context.makeImage()))
    }
    /// The mean difference, and the share of the pixels more than 24 apart.
    private func difference(_ a: Picture, _ b: Picture, border: Int = 0) -> (mean: Double, far: Double) {
        guard a.width == b.width, a.height == b.height else { return (999, 1) }
        var sum = 0, far = 0, count = 0
        for y in border..<a.height - border {
            for x in border..<a.width - border {
                let apart = zip(a[x, y], b[x, y]).map { abs($0 - $1) }.max() ?? 0
                sum += apart; count += 1
                if apart > 24 { far += 1 }
            }
        }
        return (Double(sum) / Double(count), Double(far) / Double(count))
    }

    // MARK: Frames

    @Test func noFrameHasAnEmptyCorner() {
        for canvas in [CGSize(width: 900, height: 600), CGSize(width: 601, height: 1203), CGSize(width: 4000, height: 1000), CGSize(width: 60, height: 41)] {
            for angle in [-45, -30.5, -7, -0.05, 0.3, 2, 12.75, 45] as [Double] {
                let turn = CropTurn(canvas: canvas, angle: angle)
                for ratio in [1, 1.5, 2.0 / 3, 16.0 / 9, 9.0 / 16, 3] as [CGFloat] {
                    let frame = turn.largest(ratio)
                    #expect(turn.holds(frame, spare: 0.5), "\(canvas) at \(angle)°, \(ratio): \(frame)")
                    #expect(frame == frame.integral)
                    // There's no room for a larger one.
                    #expect(!turn.holds(frame.insetBy(dx: -4 * max(1, ratio), dy: -4 * max(1, 1 / ratio))), "\(canvas) at \(angle)°, \(ratio): \(frame)")
                    // Nor does one drawn anywhere, however large.
                    for (x, y, share) in [(0.1, 0.2, 0.3), (0.95, 0.9, 0.5), (0.5, 0, 0.8), (-0.3, 1.4, 2)] as [(CGFloat, CGFloat, CGFloat)] {
                        let around = turn.fitted(CGSize(width: canvas.width * share, height: canvas.width * share / ratio), around: CGPoint(x: canvas.width * x, y: canvas.height * y))
                        #expect(turn.holds(around, spare: 0.5) && around == around.integral, "\(canvas) at \(angle)°, \(ratio) at \(x), \(y): \(around)")
                    }
                }
            }
        }
    }

    @Test func aDragStopsAtTheTurnedPicturesEdges() {
        let turn = CropTurn(canvas: CGSize(width: 900, height: 600), angle: 10), start = turn.fitted(CGSize(width: 200, height: 150), around: CGPoint(x: 450, y: 300))
        #expect(start == CGRect(x: 350, y: 225, width: 200, height: 150))
        // Inside, it goes where it's asked to.
        let near = CGRect(x: 350, y: 225, width: 260, height: 180)
        #expect(turn.kept(near, from: start, slides: true) == near)
        for (dx, dy) in [(900, 900), (900, 0), (-900, 40), (0, -900), (-900, -900)] as [(CGFloat, CGFloat)] {
            let asked = CGRect(x: start.minX + min(0, dx), y: start.minY + min(0, dy), width: 200 + abs(dx), height: 150 + abs(dy))
            for slides in [true, false] {
                let kept = turn.kept(asked, from: start, slides: slides)
                #expect(turn.holds(kept, spare: 0.9) && kept.contains(start) && kept == kept.integral, "\(dx), \(dy): \(kept)")
                // The corner across from the one dragged stays where it is.
                #expect(dx >= 0 ? kept.minX == start.minX : kept.maxX == start.maxX)
                #expect(dy >= 0 ? kept.minY == start.minY : kept.maxY == start.maxY)
            }
            #expect(turn.kept(asked, from: start, slides: true).width >= turn.kept(asked, from: start, slides: false).width)
        }
        // A new frame starts on the picture wherever the button goes down.
        #expect(turn.holds(CGRect(origin: turn.clamped(CGPoint(x: -500, y: -500)), size: .zero)))
    }

    @Test func aLineIsTakenToTheNearestOfLevelAndUpright() {
        var turn = CropTurn(canvas: CGSize(width: 900, height: 600))
        func angle(_ x: Double, _ y: Double) -> Double { turn.straightening(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100 + x, y: 100 + y)) }
        // A horizon falling to the right needs the picture turned counterclockwise, whichever way it's drawn.
        #expect(abs(angle(100, 5) + 2.862) < 0.01 && abs(angle(-100, -5) + 2.862) < 0.01)
        #expect(abs(angle(100, -5) - 2.862) < 0.01)
        // A wall leaning to the right at its top.
        #expect(abs(angle(5, -100) + 2.862) < 0.01 && abs(angle(-5, 100) + 2.862) < 0.01)
        #expect(angle(100, 0) == 0 && abs(angle(0, 100)) < 1e-9)
        // What's drawn is on the picture as it's shown, turned already.
        turn.angle = 10
        #expect(abs(angle(100, 5) - 7.138) < 0.01)
        turn.angle = -44
        #expect(angle(100, 40) == -45)
    }

    @Test func turningKeepsWhatIsInTheFrameAndTurningBackKeepsTheFrame() throws {
        let session = try session()
        session.selectTool(.crop)
        let frame = CGRect(x: 40, y: 200, width: 160, height: 100)
        session.cropRect = frame
        session.turnCrop(to: 5)
        let turn = try #require(session.cropTurn), shown = try #require(session.cropRect)
        #expect(turn.angle == 5 && turn.holds(shown))
        // Near the canvas's corner it had to move in a little, no more than that.
        let middle = CGPoint(x: shown.midX, y: shown.midY).applying(turn.map.inverted())
        #expect(hypot(middle.x - frame.midX, middle.y - frame.midY) < 15 && shown.width > 150, "\(shown), \(middle)")
        for angle in [12, -45, 45, 0.01] { session.turnCrop(to: angle) }
        session.turnCrop(to: 0)
        #expect(session.cropRect == frame && session.cropTurn == nil)
        // The whole canvas comes back as the whole canvas, in a ratio too.
        session.cancelCrop()
        session.turnCrop(to: 8)
        #expect(session.cropRect != nil && session.cropRect?.width ?? 999 < 480)
        session.turnCrop(to: 0)
        #expect(session.cropRect == CGRect(x: 0, y: 0, width: 480, height: 320))
        session.turnCrop(to: 8)
        session.cropRatioChoice = "1:1"
        session.changeCropRatio()
        let square = try #require(session.cropRect), size = square.width
        #expect(abs(square.width - square.height) <= 1 && size > 240 && size < 320, "\(square)")
        session.turnCrop(to: 0)
        #expect(session.cropRect == CGRect(x: 80, y: 0, width: 320, height: 320))
        // A size typed while it's turned stays on the picture as well.
        session.turnCrop(to: 20)
        session.resizeCrop(width: 2000)
        let wide = try #require(session.cropRect)
        #expect(session.cropTurn?.holds(wide) == true)
        // Canceled, or taken into Perspective, it's upright again.
        session.cropRatioChoice = "Perspective"
        session.changeCropRatio()
        #expect(session.cropAngle == 0)
        session.cropRatioChoice = "Free"
        session.turnCrop(to: 3)
        session.cancelCrop()
        #expect(session.cropAngle == 0 && session.cropRect == nil && session.visibleCropRect == CGRect(x: 0, y: 0, width: 480, height: 320))
    }

    // MARK: The document

    @Test func aLineAlongTheHorizonMakesItLevel() async throws {
        let session = EditorSession()
        session.createDocument(width: 480, height: 320)
        let context = try BrushRaster.context(width: 480, height: 320, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
        // Sea below a horizon that falls 48 pixels to the right.
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.addLines(between: [CGPoint(x: 0, y: 136), CGPoint(x: 480, y: 184), CGPoint(x: 480, y: 320), CGPoint(x: 0, y: 320)])
        context.fillPath()
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Sea"))
        let before = try #require(session.document)
        session.selectTool(.crop)
        session.cropStraightens = true
        // A click has no direction, and leaves Straighten waiting for a line.
        session.cropLine = (CGPoint(x: 10, y: 10), CGPoint(x: 10.5, y: 10))
        session.finishCropLine()
        #expect(session.cropStraightens && session.cropAngle == 0 && session.cropLine == nil)
        session.cropLine = (CGPoint(x: 60, y: 142), CGPoint(x: 420, y: 178))
        session.finishCropLine()
        #expect(!session.cropStraightens && session.cropAngle == -5.71)
        #expect(session.document == before, "nothing is turned until it's applied")
        await session.commitCrop()
        let after = try picture(try flattened(session))
        func shore(_ x: Int) -> Int { (0..<after.height).first { after[x, $0][0] < 128 } ?? -1 }
        #expect(after.width > 380 && abs(shore(2) - shore(after.width - 3)) <= 1, "\(shore(2)), \(shore(after.width - 3))")
        for (x, y) in [(0, 0), (after.width - 1, 0), (0, after.height - 1), (after.width - 1, after.height - 1)] { #expect(after[x, y][3] == 255, "\(x), \(y)") }
        // The layer's own pixels are as they were, and all of it is one step.
        #expect(session.document?.layers.first?.asset?.image === image)
        #expect(session.cropAngle == 0 && session.cropRect == nil)
        session.undo()
        #expect(session.document == before)
        session.redo()
        #expect(session.document?.width == after.width)
    }

    @Test func layersMasksFoldersAndAdjustmentsTurnAsOne() async throws {
        let session = try session()
        // A smaller layer, mirrored and turned already, with a mask of its own.
        session.insert(try scene(160, 120, phase: 2))
        var index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].transform = LayerTransform(origin: CGPoint(x: 90, y: 60), size: CGSize(width: 200, height: 140), rotation: 25, flipX: true)
        session.document?.layers[index].mask = LayerMask(asset: try mask(160, 120) { x, y in 1.6 - 2 * hypot(x - 0.5, y - 0.4) })
        // An Invert whose mask fades across the page, and one whose mask lies somewhere of its own.
        session.addAdjustment(.invert)
        index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].mask = LayerMask(asset: try mask(480, 320) { x, y in x * 1.4 - y * 0.6 })
        session.addAdjustment(.invert)
        index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].mask = LayerMask(asset: try mask(60, 60) { x, y in 1.3 - 2.6 * hypot(x - 0.5, y - 0.5) })
        session.document?.layers[index].mask?.isLinked = false
        session.document?.layers[index].mask?.placement = LayerTransform(origin: CGPoint(x: 260, y: 120), size: CGSize(width: 150, height: 120))
        let before = try flattened(session)
        for angle in [6.0, -17] {
            session.selectTool(.crop)
            session.turnCrop(to: angle)
            let turn = try #require(session.cropTurn), frame = try #require(session.cropRect)
            await session.commitCrop()
            #expect(session.document?.size == frame.size)
            let after = try picture(try flattened(session)), apart = difference(after, try turned(before, turn, to: frame))
            #expect(apart.mean < 2 && apart.far < 0.002, "\(angle)°: \(apart)")
            #expect((0..<after.width * after.height).allSatisfy { after.values[$0 * 4 + 3] == 255 }, "\(angle)°: something shows through")
            session.undo()
            session.selectTool(.move)
        }
    }

    /// All a layer has that isn't a place on the canvas is as an upright crop to the same frame leaves it.
    @Test func nothingButPlacesChanges() async throws {
        let session = try session()
        let photo = try #require(session.document?.layers.first?.id)
        session.addAdjustment(.curves, opensEditor: false)
        var index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].maskSourceID = photo
        session.document?.layers[index].opacity = 0.4
        session.document?.layers[index].isVisible = false
        session.insert(try scene(100, 60, phase: 1))
        index = try #require(session.document?.layers.indices.last)
        let words = try #require(session.document?.layers[index].asset?.image)
        var style = LayerTextStyle()
        style.content = "Kept"
        session.document?.layers[index].text = LayerText(style: style, image: words)
        session.document?.layers[index].blendMode = .multiply
        session.document?.layers[index].effects = LayerEffects(shadow: ShadowEffect())
        session.document?.layers[index].mask = LayerMask(asset: try mask(100, 60) { x, _ in x })
        session.document?.layers[index].mask?.isEnabled = false
        session.document?.layers[index].mask?.isLinked = false
        var folder = ImageLayer(name: "Folder", blankSize: CGSize(width: Self.width, height: Self.height))
        folder.isGroup = true
        folder.mask = LayerMask(asset: try mask(48, 32) { _, y in y })
        session.document?.layers.insert(folder, at: index)
        session.document?.layers[index + 1].parentID = folder.id
        session.document?.photo = PhotoMetadata(properties: [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCaptionAbstract: "Kept"]])
        let snapshot = try #require(session.projectSnapshot()), turn = CropTurn(canvas: CGSize(width: Self.width, height: Self.height), angle: 4)
        let frame = turn.largest(1.5), turned = try turn.crop(snapshot, to: frame)
        let upright = try await CanvasResizer.shared.resize(snapshot, to: CanvasSizeOptions(width: Int(frame.width), height: Int(frame.height),
            contentOffset: CGPoint(x: -frame.minX, y: -frame.minY)))
        func rest(_ snapshot: ProjectSnapshot) throws -> [[String: AnyHashable]] {
            try snapshot.manifest.layers.map { layer in
                let record = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(layer)) as? [String: AnyHashable])
                return record.filter { !["transform", "maskPlacement"].contains($0.key) }
            }
        }
        #expect(try rest(turned) == rest(upright))
        #expect(turned.manifest.layers.count == 4 && Set(turned.images.keys) == Set(upright.images.keys) && Set(turned.masks.keys) == Set(upright.masks.keys))
        #expect(turned.manifest.documentID == upright.manifest.documentID && turned.manifest.resolution == upright.manifest.resolution)
        #expect(turned.manifest.width == upright.manifest.width && turned.manifest.height == upright.manifest.height)
        session.selectTool(.crop)
        session.turnCrop(to: 4)
        await session.commitCrop()
        #expect(session.document?.photo != nil && session.document?.layers.count == 4)
    }

    /// The angle belongs to the frame it was set for, and to the canvas under it.
    @Test func theAngleEndsWithTheCrop() async throws {
        let session = try session(), whole = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        for ending in ["tool", "undo", "size", "rotation"] {
            session.selectTool(.move)
            session.nudgeLayer(dx: 0, dy: 0)
            session.document?.layers[0].opacity = 1
            session.beginEdit("Opacity"); session.document?.layers[0].opacity = 0.5; session.endEdit()
            session.selectTool(.crop)
            session.turnCrop(to: 8)
            #expect(session.cropTurn != nil && session.cropRect != whole)
            switch ending {
            case "tool": session.selectTool(.move); session.selectTool(.crop)
            case "undo": session.undo()
            case "size":
                let resized = try await ImageResizer.shared.resize(try #require(session.projectSnapshot()), to: ImageSizeOptions(width: 240, height: 160, resolution: 72))
                session.applyImageSize(resized)
            default: session.rotateCanvas(clockwise: true)
            }
            #expect(session.cropAngle == 0 && session.cropTurn == nil && !session.cropStraightens, "\(ending)")
            let size = try #require(session.document?.size)
            #expect(session.visibleCropRect == CGRect(origin: .zero, size: size), "\(ending)")
            if ending == "size" { session.undo() }
        }
    }

    /// A picture with a Liquify layer over it, and that layer's index.
    private func warped() throws -> (session: EditorSession, index: Int) {
        let session = try session()
        session.addAdjustment(.liquify, opensEditor: false)
        let index = try #require(session.document?.layers.indices.last)
        var settings = LiquifyLayerSettings(canvas: CGSize(width: 480, height: 320))
        // Pushed to the right by up to 30 pixels, above the middle and to its left.
        let across = 480 / Double(settings.columns)
        var moves = [Float](repeating: 0, count: settings.columns * settings.rows * 2)
        for cell in 0..<settings.columns * settings.rows {
            let far = hypot(Double(cell % settings.columns) * across - 200, Double(cell / settings.columns) * across - 130) / 90
            if far < 1 { moves[cell * 2] = Float(30 / across * (1 - far * far) * (1 - far * far)) }
        }
        settings.setBrush(LiquifyField(columns: settings.columns, rows: settings.rows, values: moves))
        session.document?.layers[index].adjustment?.liquifySettings = settings
        return (session, index)
    }

    @Test func aWarpTurnsWithItsPicture() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let (session, index) = try warped()
        let before = try flattened(session)
        session.document?.layers[index].isVisible = false
        #expect(difference(try picture(before), try picture(try flattened(session))).mean > 1, "the warp shows")
        session.document?.layers[index].isVisible = true
        session.selectTool(.crop)
        session.turnCrop(to: 9)
        let turn = try #require(session.cropTurn), frame = try #require(session.cropRect)
        await session.commitCrop()
        let apart = difference(try picture(try flattened(session)), try turned(before, turn, to: frame), border: 3)
        #expect(apart.mean < 2 && apart.far < 0.005, "\(apart)")
    }

    /// A turned warp keeps its direction and its place at another size too: an Output Size, or Image Size later on.
    @Test(arguments: ["output size", "image size", "quarter turn", "mirrored"]) func aTurnedWarpKeepsItsDirectionAtAnotherSize(_ way: String) async throws {
        guard MetalWarp.pipelines != nil else { return }
        let (session, index) = try warped()
        var before = try flattened(session), map: CGAffineTransform
        func resize(_ width: Int, _ height: Int) async throws {
            before = try flattened(session)
            session.applyImageSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()), to: ImageSizeOptions(width: width, height: height, resolution: 72)))
            map = CGAffineTransform(scaleX: CGFloat(width) / CGFloat(before.width), y: CGFloat(height) / CGFloat(before.height))
        }
        map = .identity
        switch way {
        case "quarter turn":
            session.rotateCanvas(clockwise: true)
            try await resize(160, 240)
        case "mirrored":
            session.document?.layers[index].transform.flipX = true
            try await resize(240, 160)
        default:
            session.selectTool(.crop)
            session.turnCrop(to: 9)
            if way == "image size" {
                await session.commitCrop()
                try await resize(200, 150)
            } else {
                session.cropRatioChoice = "Output Size"
                session.changeCropRatio()
                session.setCropOutput(width: 240)
                session.setCropOutput(height: 160)
                let turn = try #require(session.cropTurn), frame = try #require(session.cropRect)
                await session.commitCrop()
                map = turn.map.concatenating(CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
                    .concatenating(CGAffineTransform(scaleX: 240 / frame.width, y: 160 / frame.height))
            }
        }
        let made = try flattened(session), context = try BrushRaster.context(width: made.width, height: made.height, mask: false)
        context.interpolationQuality = .high
        context.concatenate(map)
        BrushRaster.draw(before, in: CGRect(x: 0, y: 0, width: before.width, height: before.height), mask: false, context: context)
        let wanted = try picture(try #require(context.makeImage())), apart = difference(try picture(made), wanted, border: 4)
        session.document?.layers[index].isVisible = false
        let without = difference(try picture(try flattened(session)), wanted, border: 4)
        // Shrunk after warping or warped after shrinking, the same picture but for resampling.
        #expect(apart.mean < without.mean / 2 && apart.far == 0, "\(way): \(apart), without the warp \(without)")
    }

    @Test func textStaysTextAndGuidesStayUpright() async throws {
        let session = try session()
        var style = LayerTextStyle()
        style.content = "Straight"
        let words = try scene(100, 40, phase: 1)
        session.insert(words)
        let index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].text = LayerText(style: style, image: words.image)
        session.document?.guides = [CanvasGuide(id: UUID(), axis: .vertical, position: 240), CanvasGuide(id: UUID(), axis: .horizontal, position: 100)]
        session.selectTool(.crop)
        session.turnCrop(to: 7)
        let turn = try #require(session.cropTurn), frame = try #require(session.cropRect), before = try #require(session.document?.layers[index].transform)
        await session.commitCrop()
        let layer = try #require(session.document?.layers[index])
        #expect(layer.liveText?.style == style && layer.asset?.image === words.image)
        #expect(layer.transform.rotation == 7 && layer.transform.size == before.size)
        let middle = before.center.applying(turn.map)
        #expect(hypot(layer.transform.center.x - middle.x + frame.minX, layer.transform.center.y - middle.y + frame.minY) < 0.001)
        // Each stays on what it crosses halfway along the canvas.
        let guides = try #require(session.document?.guides)
        #expect(abs(guides[0].position - Double(240 - frame.minX)) < 0.001)
        #expect(abs(guides[1].position - Double(CGPoint(x: 240, y: 100).applying(turn.map).y - frame.minY)) < 0.001)
    }

    @Test func aCameraRawGradientTurnsAndCanStillBeChanged() async throws {
        let session = try session()
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let index = try #require(session.document?.layers.indices.last), size = CGSize(width: 480, height: 320)
        var source = CameraRawMaskSource.starting(.linear, on: size)
        (source.start, source.end) = (CGPoint(x: 240, y: 60), CGPoint(x: 240, y: 260))
        session.document?.layers[index].adjustment?.cameraRawMask = source
        session.document?.layers[index].mask = LayerMask(asset: try #require(try source.gradient(over: size)))
        session.document?.layers[index].transform = LayerTransform(origin: .zero, size: size)
        session.selectTool(.crop)
        session.turnCrop(to: 10)
        let turn = try #require(session.cropTurn), frame = try #require(session.cropRect)
        await session.commitCrop()
        let layer = try #require(session.document?.layers[index]), kept = try #require(layer.adjustment?.cameraRawMask)
        let end = source.end.applying(turn.map)
        #expect(kept.kind == .linear && hypot(kept.end.x - end.x + frame.minX, kept.end.y - end.y + frame.minY) < 0.01)
        #expect(layer.transform == LayerTransform(origin: .zero, size: frame.size, sampling: layer.transform.sampling) && layer.mask?.placement == nil)
        // It fades along the turned line: the same all along a row at right angles to it.
        let drawn = try #require(layer.mask?.asset.image)
        #expect(drawn.width == Int(frame.width) && drawn.height == Int(frame.height))
        // A round one keeps its proportions; squeezed or in perspective, it could no longer be drawn.
        var round = CameraRawMaskSource.starting(.radial, on: size)
        (round.radiusX, round.radiusY) = (80, 40)
        let moved = try #require(round.moved(by: CanvasMove(turn.map), turns: true))
        #expect(abs(moved.radiusX - 80) < 0.001 && abs(moved.radiusY - 40) < 0.001 && abs(moved.rotation + 10) < 0.001)
        #expect(round.moved(by: CanvasMove(turn.map.scaledBy(x: 2, y: 1)), turns: true) == nil)
        #expect(round.moved(by: CanvasMove(upright: [.zero, CGPoint(x: 400, y: 20), CGPoint(x: 380, y: 300), CGPoint(x: 0, y: 320)], to: size), turns: true) == nil)
    }

    // MARK: The canvas

    /// What the canvas shows inside the frame is what applying the crop makes, on the graphics card and without it.
    @Test(arguments: [false, true], [1, 2] as [CGFloat]) func theCanvasShowsThePictureTurnedAsItWillBeCropped(onGPU: Bool, scale: CGFloat) async throws {
        let session = try session()
        session.addAdjustment(.invert)
        let index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].mask = LayerMask(asset: try mask(480, 320) { x, _ in x * 2 - 0.7 })
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 560, height: 400)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        session.zoom(to: 1)
        session.selectTool(.crop)
        session.turnCrop(to: 11)
        canvas.synchronizeDisplay()
        let frame = try #require(session.cropRect), size = CGSize(width: 560 * scale, height: 400 * scale)
        let shot: CGImage
        if onGPU {
            let renderer = try #require(GPUCanvasRenderer.shared), drawn = try #require(canvas.gpuFrame(size: size))
            let upright = drawn.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
            shot = try #require(renderer.context.createCGImage(upright, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: renderer.space))
        } else {
            canvas.allowsGPU = false
            canvas.subviews.forEach { $0.isHidden = true }
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB))
            rep.size = canvas.bounds.size
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            shot = try #require(rep.cgImage)
        }
        let corner = session.viewport.viewPoint(from: frame.origin, documentSize: CGSize(width: 480, height: 320))
        #expect(session.viewport.pointsPerPixel * scale == 1)
        let shown = try picture(try #require(shot.cropping(to: CGRect(origin: CGPoint(x: corner.x * scale, y: corner.y * scale), size: frame.size))))
        await session.commitCrop()
        let apart = difference(shown, try picture(try flattened(session)), border: 1)
        #expect(apart.mean < 2 && apart.far < 0.002, "\(scale)x: \(apart)")
        withExtendedLifetime(window) {}
    }

    /// Enlarged, with much of the picture past the view, the view is still filled to its corners, the same both ways.
    @Test(arguments: [1, 2] as [CGFloat]) func aCornerOfTheViewIsNeverLeftEmptyWhenZoomedIn(scale: CGFloat) throws {
        let session = try session(), canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 360 / scale, height: 260 / scale)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        session.selectTool(.crop)
        session.turnCrop(to: 30)
        let renderer = try #require(GPUCanvasRenderer.shared)
        for zoom in [1.5, 3] as [CGFloat] {
            session.zoom(to: zoom)
            canvas.synchronizeDisplay()
            let drawn = try #require(canvas.gpuFrame(size: CGSize(width: 360, height: 260))).transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 260))
            let onGPU = try picture(try #require(renderer.context.createCGImage(drawn, from: CGRect(x: 0, y: 0, width: 360, height: 260), format: .RGBA8, colorSpace: renderer.space)))
            // What lies under each point of the view, worked out from the picture itself.
            let turn = try #require(session.cropTurn), document = CGSize(width: Self.width, height: Self.height)
            let source = try picture(try flattened(session))
            var far = 0, inside = 0
            for y in stride(from: 0, to: 260, by: 3) {
                for x in stride(from: 0, to: 360, by: 3) {
                    let point = session.viewport.documentPoint(from: CGPoint(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale), documentSize: document).applying(turn.map.inverted())
                    guard point.x > 2, point.y > 2, point.x < 478, point.y < 318 else { continue }
                    inside += 1
                    if zip(onGPU[x, y], source[Int(point.x), Int(point.y)]).contains(where: { abs($0 - $1) > 12 }) { far += 1 }
                }
            }
            #expect(inside > 8000 && far == 0, "\(zoom): \(far) of \(inside)")
        }
        withExtendedLifetime(window) {}
    }

    @Test(arguments: [1, 2] as [CGFloat]) func theMouseDrawsTheLineAndKeepsFramesOnThePicture(scale: CGFloat) throws {
        let session = try session()
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 560, height: 400)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        // A pixel to a point, whatever the screen.
        session.zoom(to: scale)
        session.selectTool(.crop)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: canvas.bounds.height - y), modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        func drag(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat)) throws {
            canvas.mouseDown(with: try event(.leftMouseDown, from.0, from.1))
            canvas.mouseDragged(with: try event(.leftMouseDragged, (from.0 + to.0) / 2, (from.1 + to.1) / 2))
            canvas.mouseDragged(with: try event(.leftMouseDragged, to.0, to.1))
            canvas.mouseUp(with: try event(.leftMouseUp, to.0, to.1))
        }
        session.cropStraightens = true
        try drag((100, 200), (400, 230))
        #expect(session.cropAngle == -5.71 && !session.cropStraightens && session.cropLine == nil)
        let turn = try #require(session.cropTurn), full = try #require(session.cropRect)
        #expect(turn.holds(full))
        // The next drag is the frame's again: a corner pulled in and then far out, and a new frame from off the picture.
        let corner = session.viewport.viewPoint(from: CGPoint(x: full.maxX, y: full.maxY), documentSize: CGSize(width: 480, height: 320))
        try drag((corner.x, corner.y), (corner.x - 100, corner.y - 80))
        #expect(session.cropRect == CGRect(x: full.minX, y: full.minY, width: full.width - 100, height: full.height - 80))
        try drag((corner.x - 100, corner.y - 80), (555, 395))
        let pulled = try #require(session.cropRect)
        #expect(turn.holds(pulled) && pulled.origin == full.origin && pulled.width >= full.width - 40, "\(pulled) in \(full)")
        session.cropRect = CGRect(x: 200, y: 140, width: 40, height: 40)
        try drag((3, 3), (300, 200))
        let drawn = try #require(session.cropRect)
        #expect(turn.holds(drawn) && drawn.width > 150, "\(drawn)")
        // Moved toward a corner, it keeps its size and stops at the edge.
        try drag((250, 180), (555, 395))
        let moved = try #require(session.cropRect)
        #expect(turn.holds(moved) && moved.size == drawn.size && moved.minX > drawn.minX, "\(moved)")
    }

    /// A click beside the frame leaves the picture turned under the largest frame there's room for, which Return applies.
    @Test func aClickBesideTheFrameLeavesOneToApply() async throws {
        let session = try session(), canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 560, height: 400)
        let window = CanvasWindow(canvas, scale: 1)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.selectTool(.crop)
        for ratio in ["Free", "1:1"] {
            session.cropRatioChoice = ratio
            session.changeCropRatio()
            session.turnCrop(to: 8)
            let largest = try #require(session.cropRect)
            session.cropRect = CGRect(x: 200, y: 140, width: 40, height: 40)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 6, y: 394), modifierFlags: [], timestamp: 0,
                                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
            #expect(session.cropRect == largest && session.cropAngle == 8, "\(ratio)")
            // C once more changes nothing.
            session.selectTool(.crop)
            #expect(session.cropRect == largest, "\(ratio)")
        }
        let frame = try #require(session.cropRect)
        await session.commitCrop()
        #expect(session.document?.size == frame.size && session.cropAngle == 0)
        withExtendedLifetime(window) {}
    }
}
