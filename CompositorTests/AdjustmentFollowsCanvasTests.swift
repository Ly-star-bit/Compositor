import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Adjustment layers' stored positions, angles and sizes after the canvas is cropped, resized, turned or mirrored: the
/// picture is the one there was, cut, turned or mirrored with the canvas.
@MainActor
struct AdjustmentFollowsCanvasTests {
    private static let width = 240, height = 160

    private func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let at = y * context.bytesPerRow + x * 4
            let inside = hypot(Double(x) - 80, Double(y) - 60) < 25 || (150..<180).contains(x) && (70..<130).contains(y)
            pixels[at] = inside ? 235 : UInt8(60 + 50 * sin(Double(x) / 11) * cos(Double(y) / 9))
            pixels[at + 1] = inside ? 210 : UInt8(80 + x / 4); pixels[at + 2] = inside ? 190 : UInt8(70 + y / 3); pixels[at + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    static let adjustments: [(String, LayerAdjustment)] = {
        func layer(_ kind: AdjustmentKind, _ change: (inout LayerAdjustment) -> Void) -> LayerAdjustment {
            var adjustment = LayerAdjustment(kind: kind)
            change(&adjustment)
            return adjustment
        }
        func split(radial: Bool) -> LayerAdjustment {
            layer(.rgbSplit) {
                $0.filterLayer.rgbSplitRadial = radial; $0.filterLayer.rgbSplitDistance = 12; $0.filterLayer.rgbSplitAngle = 35
                $0.filterLayer.rgbSplitCenter = CGPoint(x: 70, y: 60); $0.filterLayer.rgbSplitReach = 120
            }
        }
        func lens(_ effect: LensEffect) -> LayerAdjustment {
            layer(.lensEffects) {
                var lens = LensEffectSettings()
                lens.effect = effect; lens.prismAngle = 40; lens.prismOffset = 4; lens.prismCopies = 2; lens.starAngle = 10; lens.threshold = 60
                $0.filterLayer.lens = lens
            }
        }
        let line = layer(.progressiveBlur) {
            $0.filterLayer.progressiveTo = 6
            $0.filterLayer.progressiveStart = CGPoint(x: 60, y: 50); $0.filterLayer.progressiveEnd = CGPoint(x: 170, y: 110)
        }
        var round = line
        round.filterLayer.progressiveRadial = true
        return [("line", line), ("round", round), ("unplaced", layer(.progressiveBlur) { $0.filterLayer.progressiveTo = 6 }),
                ("split", split(radial: false)), ("radial split", split(radial: true)),
                ("motion", layer(.motionBlur) { $0.resolvedMotionAngle = 30; $0.resolvedMotionDistance = 16 }),
                ("prism", lens(.prism)), ("star", lens(.starburst))]
    }()

    func session(_ adjustment: LayerAdjustment) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let photo = try photo()
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        session.addAdjustment(adjustment.kind, opensEditor: false)
        session.updateAdjustment(try #require(session.activeLayerID), value: adjustment)
        #expect(session.activeLayer?.adjustment == adjustment)
        return session
    }

    func shown(_ session: EditorSession) throws -> CGImage {
        try SnapshotCompositor.composite(try #require(session.projectSnapshot()))
    }

    private func bytes(_ image: CGImage) throws -> (at: (Int, Int, Int) -> Int, width: Int, height: Int) {
        let context = try BrushRaster.copy(image), data = Data(bytes: try #require(context.data), count: context.bytesPerRow * image.height)
        let row = context.bytesPerRow
        return ({ x, y, c in Int(data[y * row + x * 4 + c]) }, image.width, image.height)
    }

    /// How far `after` is from `before`, each of whose pixels `place` gives for one of `after`'s, at worst and on average,
    /// `margin` from the edges, where a crop leaves nothing for a blur to read.
    func off(_ after: CGImage, _ before: CGImage, margin: Int, place: (Int, Int) -> (Int, Int)) throws -> (worst: Int, mean: Double) {
        let a = try bytes(after), b = try bytes(before)
        var worst = 0, sum = 0, count = 0
        for y in margin..<a.height - margin { for x in margin..<a.width - margin {
            let (u, v) = place(x, y)
            for c in 0..<3 { let off = abs(a.at(x, y, c) - b.at(u, v, c)); worst = max(worst, off); sum += off; count += 1 }
        } }
        return (worst, Double(sum) / Double(max(1, count)))
    }

    var changes: [(String, (EditorSession) -> Void, (Int, Int) -> (Int, Int))] {
        let w = Self.width, h = Self.height
        return [
            ("clockwise", { $0.rotateCanvas(clockwise: true) }, { x, y in (y, h - 1 - x) }),
            ("counterclockwise", { $0.rotateCanvas(clockwise: false) }, { x, y in (w - 1 - y, x) }),
            ("horizontal", { $0.flipCanvas(horizontally: true) }, { x, y in (w - 1 - x, y) }),
            ("vertical", { $0.flipCanvas(horizontally: false) }, { x, y in (x, h - 1 - y) }),
        ]
    }

    @Test(arguments: Self.adjustments) func turnedAndMirroredWithTheCanvas(_ name: String, _ adjustment: LayerAdjustment) throws {
        for (change, make, place) in changes {
            let session = try session(adjustment), before = try shown(session)
            make(session)
            #expect(session.document?.layers.last?.adjustment?.isValid == true)
            let (worst, mean) = try off(try shown(session), before, margin: 2, place: place)
            #expect(mean < 0.6, "\(name), \(change): at worst \(worst), \(mean)")
            session.undo()
            #expect(session.document?.layers.last?.adjustment == adjustment)
        }
    }

    /// Not Starburst, whose spikes reach in from lights the crop leaves out.
    @Test(arguments: Self.adjustments.filter { $0.0 != "star" }) func croppedWithTheCanvas(_ name: String, _ adjustment: LayerAdjustment) async throws {
        // A lens measures itself by the canvas, whose longer side stays here.
        let lens = adjustment.kind == .lensEffects, crop = lens ? CGRect(x: 0, y: 20, width: 240, height: 120) : CGRect(x: 30, y: 20, width: 180, height: 120)
        for change in ["crop", "canvas"] {
            let session = try session(adjustment), before = try shown(session)
            if change == "crop" {
                session.selectTool(.crop)
                session.cropRect = crop
                await session.commitCrop()
            } else {
                let options = CanvasSizeOptions(width: Int(crop.width), height: Int(crop.height), anchor: 4)
                session.applyDocumentSize(try await CanvasResizer.shared.resize(try #require(session.projectSnapshot()), to: options), actionName: "Canvas Size")
            }
            let after = try shown(session)
            #expect(after.width == Int(crop.width))
            let (worst, mean) = try off(after, before, margin: lens ? 55 : 26) { x, y in (x + Int(crop.minX), y + Int(crop.minY)) }
            // RGB Split scatters its samples by where a pixel is on the canvas.
            #expect(mean < (adjustment.kind == .progressiveBlur ? 0.3 : 1), "\(name), \(change): at worst \(worst), \(mean)")
        }
    }

    @Test func imageSizeScalesPositionsAndSizes() async throws {
        for (name, adjustment) in Self.adjustments {
            let session = try session(adjustment)
            let twice = try await ImageResizer.shared.resize(try #require(session.projectSnapshot()),
                to: ImageSizeOptions(width: Self.width * 2, height: Self.height * 2, resolution: 72))
            let result = try #require(twice.manifest.layers.last?.adjustment), old = adjustment.filterLayer, new = result.filterLayer
            #expect(result.isValid)
            switch adjustment.kind {
            case .progressiveBlur:
                #expect(new.progressiveStart == CGPoint(x: (old.progressiveStart?.x ?? 120) * 2, y: (old.progressiveStart?.y ?? 0) * 2), "\(name)")
                #expect(new.progressiveEnd == CGPoint(x: (old.progressiveEnd?.x ?? 120) * 2, y: (old.progressiveEnd?.y ?? 160) * 2))
                #expect(new.progressiveTo == 12)
            case .rgbSplit:
                #expect(new.rgbSplitCenter == CGPoint(x: 140, y: 120))
                #expect(abs(new.rgbSplitReach - 240) < 1e-9 && new.rgbSplitDistance == 24 && new.rgbSplitAngle == 35)
            case .motionBlur: #expect(result.resolvedMotionDistance == 32 && result.resolvedMotionAngle == 30)
            default: #expect(result == adjustment)
            }
        }
        // Sizes alone, and within what their sliders take however large the picture gets.
        for (kind, size) in [(AdjustmentKind.gaussianBlur, \LayerAdjustment.gaussianRadius), (.grain, \.grain.size), (.bloomGlow, \.filterLayer.bloomRadius),
                             (.tonalContrast, \.filterLayer.resolvedTonal.radius), (.sharpen, \.filterLayer.resolvedSharpen.radius)] as [(AdjustmentKind, KeyPath<LayerAdjustment, Double>)] {
            let adjustment = LayerAdjustment(kind: kind), canvas = CGSize(width: 100, height: 100)
            #expect(adjustment.moved(by: CanvasMove(CGAffineTransform(scaleX: 2, y: 2), scale: 2), canvas: canvas)[keyPath: size] == adjustment[keyPath: size] * 2)
            for factor in [1000, 0.0001] {
                #expect(adjustment.moved(by: CanvasMove(CGAffineTransform(scaleX: factor, y: factor), scale: factor), canvas: canvas).isValid, "\(kind)")
            }
            // Nothing written where nothing changes, so a project saves as it did.
            #expect(adjustment.moved(by: CanvasMove(CGAffineTransform(translationX: 5, y: 6)), canvas: canvas) == adjustment)
        }
    }

    @Test func perspectiveCropTakesPositionsUpright() throws {
        let corners = [CGPoint(x: 40, y: 20), CGPoint(x: 200, y: 40), CGPoint(x: 220, y: 150), CGPoint(x: 20, y: 130)]
        let size = try #require(PerspectiveCrop.size(of: corners)), move = CanvasMove(upright: corners, to: size)
        let onto = DistortWarp.homography(corners)
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 0.3, y: 0.6)] {
            let back = move.point(onto(point))
            #expect(abs(back.x - point.x * size.width) < 1e-6 && abs(back.y - point.y * size.height) < 1e-6, "\(point): \(back)")
        }
        // The shape's middle row, tilted, comes out level; so does an angle along it.
        let left = onto(CGPoint(x: 0.4, y: 0.5)), right = onto(CGPoint(x: 0.6, y: 0.5))
        #expect(abs(move.angle(atan2(-(right.y - left.y), right.x - left.x) * 180 / .pi)) < 1.5)
        // A point at the horizon or behind it, which no upright picture shows, still has a place to be saved at.
        let steep = [CGPoint(x: 90, y: 20), CGPoint(x: 110, y: 20), CGPoint(x: 200, y: 150), CGPoint(x: 0, y: 150)]
        let steepMove = CanvasMove(upright: steep, to: try #require(PerspectiveCrop.size(of: steep)))
        for y in stride(from: 20.0, through: -400, by: -7) {
            let point = steepMove.point(CGPoint(x: 100, y: y))
            #expect(point.x.isFinite && point.y.isFinite && point.y <= 1 && abs(point.x - steepMove.point(CGPoint(x: 100, y: 100)).x) < 1e-6)
        }
        for (name, adjustment) in Self.adjustments {
            let session = try session(adjustment)
            let cropped = try PerspectiveCrop.crop(try #require(session.projectSnapshot()), corners: corners)
            let result = try #require(cropped.manifest.layers.last?.adjustment)
            #expect(result.isValid, "\(name)")
            if let start = adjustment.filterLayer.progressiveStart { #expect(result.filterLayer.progressiveStart == move.point(start)) }
        }
    }
}
