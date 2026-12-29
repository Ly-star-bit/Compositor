import AppKit
import Testing
@testable import Compositor

/// Camera Raw's masks as pictures: the gradients and ranges, how two go together, and what a project keeps of them.
struct CameraRawMaskTests {
    private func grays(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: true)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: true, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height))
    }
    private func mask(_ shape: CameraRawMaskSource, _ width: Int, _ height: Int, picture: CameraRawMaskPicture? = nil) throws -> [UInt8] {
        let size = CGSize(width: width, height: height)
        let image = try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(shape: shape), size: size,
                                                              place: LayerTransform(origin: .zero, size: size), picture: picture))
        #expect(LayerMask.isValid(image) && image.width == width && image.height == height)
        return try grays(image)
    }
    /// A picture of columns, each a color.
    static func columns(_ colors: [(Int, Int, Int)], width: Int = 10, height: Int = 20) throws -> CGImage {
        let context = try BrushRaster.context(width: colors.count * width, height: height, mask: false)
        for (index, color) in colors.enumerated() {
            context.setFillColor(CGColor(srgbRed: CGFloat(color.0) / 255, green: CGFloat(color.1) / 255, blue: CGFloat(color.2) / 255, alpha: 1))
            context.fill(CGRect(x: index * width, y: 0, width: width, height: height))
        }
        return try #require(context.makeImage())
    }

    @Test func aLinearGradientIsWholeBeforeItsStartAndGoneAfterItsEnd() throws {
        var shape = CameraRawMaskSource(kind: .linear)
        shape.start = CGPoint(x: 20, y: 0); shape.end = CGPoint(x: 80, y: 0)
        let shown = try mask(shape, 100, 10)
        #expect((0..<20).allSatisfy { shown[$0] == 255 } && (80..<100).allSatisfy { shown[$0] == 0 })
        #expect(abs(Int(shown[50]) - 127) < 6)
        #expect((21..<80).allSatisfy { Int(shown[$0]) <= Int(shown[$0 - 1]) + 1 })
        // Eased at both ends: a quarter of the way in, more than three quarters still shows.
        #expect(shown[35] > 200 && shown[65] < 55)
        shape.isInverted = true
        let other = try mask(shape, 100, 10)
        #expect(zip(shown, other).allSatisfy { abs(255 - Int($0) - Int($1)) <= 1 })
        // Turned a quarter: down the rows.
        shape.isInverted = false
        shape.start = CGPoint(x: 0, y: 2); shape.end = CGPoint(x: 0, y: 8)
        let down = try mask(shape, 10, 10)
        #expect(down[0] == 255 && down[99] == 0 && down[5 * 10] == down[5 * 10] && down[30] > down[60])
    }

    /// A gradient far longer than there are levels: its steps are broken up rather than running across as lines.
    @Test func aLongGradientHasNoSteps() throws {
        var shape = CameraRawMaskSource(kind: .linear)
        shape.start = CGPoint(x: 0, y: 0); shape.end = CGPoint(x: 8000, y: 0)
        let width = 8000, height = 8, shown = try mask(shape, width, height)
        // Around the middle a level lasts some 20 pixels. Averaged down a few rows, the way there is smooth.
        let row = (0..<width).map { x in (0..<height).reduce(0) { $0 + Double(shown[$1 * width + x]) } / Double(height) }
        let smooth = stride(from: 3000, to: 5000, by: 4).map { x in row[x..<(x + 4)].reduce(0, +) / 4 }
        let ideal = stride(from: 3000, to: 5000, by: 4).map { x -> Double in
            let t = (Double(x) + 2) / 8000
            return 255 * (1 - t * t * (3 - 2 * t))
        }
        let worst = zip(smooth, ideal).map { abs($0 - $1) }.max() ?? 9
        #expect(worst < 0.2, "a step stands out by \(worst) of a level")
    }

    @Test func aRadialGradientTakesItsRadiiTurnAndFeather() throws {
        var shape = CameraRawMaskSource(kind: .radial)
        shape.center = CGPoint(x: 50, y: 50); shape.radiusX = 40; shape.radiusY = 10; shape.feather = 0
        var shown = try mask(shape, 100, 100)
        func at(_ x: Int, _ y: Int) -> Int { Int(shown[y * 100 + x]) }
        #expect(at(50, 50) == 255 && at(85, 50) == 255 && at(93, 50) == 0 && at(50, 57) == 255 && at(50, 63) == 0)
        shape.rotation = 90
        shown = try mask(shape, 100, 100)
        #expect(at(50, 85) == 255 && at(50, 93) == 0 && at(57, 50) == 255 && at(63, 50) == 0)
        // Counterclockwise: 45° points up and to the right.
        shape.rotation = 45
        shown = try mask(shape, 100, 100)
        #expect(at(72, 28) == 255 && at(28, 28) == 0)
        shape.rotation = 0; shape.radiusY = 40; shape.feather = 50
        shown = try mask(shape, 100, 100)
        #expect(at(50, 50) == 255 && at(68, 50) == 255 && at(80, 50) < 200 && at(80, 50) > 50 && at(91, 50) == 0)
    }

    @Test func aLuminanceRangeFadesOutPastItsEnds() throws {
        let picture = CameraRawMaskPicture(try Self.columns([0, 64, 102, 128, 153, 191, 255].map { ($0, $0, $0) }))
        var shape = CameraRawMaskSource(kind: .luminance)
        shape.low = 40; shape.high = 60
        func tones() throws -> [Int] {
            let shown = try mask(shape, 70, 20, picture: picture)
            return (0..<7).map { Int(shown[10 * 70 + $0 * 10 + 5]) }
        }
        #expect(try tones() == [0, 0, 255, 255, 255, 0, 0])
        shape.lowSmoothness = 30; shape.highSmoothness = 30
        let soft = try tones()
        #expect(soft[0] == 0 && soft[1] > 90 && soft[1] < 165 && soft[3] == 255 && soft[5] > 90 && soft[5] < 165 && soft[6] == 0)
        shape.low = 0; shape.high = 100
        #expect(try tones() == Array(repeating: 255, count: 7))
        // Counted as light, not as an average of the channels: green is far brighter than blue.
        let colors = CameraRawMaskPicture(try Self.columns([(0, 255, 0), (0, 0, 255)]))
        shape.low = 50; shape.lowSmoothness = 0
        let shown = try mask(shape, 20, 20, picture: colors)
        #expect(shown[5] == 255 && shown[15] == 0)
    }

    @Test func aColorRangeTakesTheColorInLightAndShadeAndNoOther() throws {
        let picture = CameraRawMaskPicture(try Self.columns([(200, 60, 50), (150, 40, 35), (60, 90, 200), (128, 128, 128), (215, 140, 115)]))
        var shape = CameraRawMaskSource(kind: .color)
        shape.color = AdjustmentColor(red: 200 / 255, green: 60 / 255, blue: 50 / 255)
        shape.tolerance = 20; shape.smoothness = 0
        func colors() throws -> [Int] {
            let shown = try mask(shape, 50, 20, picture: picture)
            return (0..<5).map { Int(shown[10 * 50 + $0 * 10 + 5]) }
        }
        #expect(try colors() == [255, 255, 0, 0, 0])
        shape.smoothness = 40
        let soft = try colors()
        #expect(soft[0] == 255 && soft[4] > 20 && soft[4] < 255 && soft[2] == 0, "\(soft)")
        shape.tolerance = 0; shape.smoothness = 0
        #expect(try colors() == [255, 0, 0, 0, 0])
        #expect(try picture.color(at: CGPoint(x: 5, y: 5)) == shape.color)
        #expect(try picture.color(at: CGPoint(x: 500, y: 5)) == nil)
    }

    @Test func shapesGoTogetherWithTheMaskThatWasThere() throws {
        let size = CGSize(width: 40, height: 40), place = LayerTransform(origin: .zero, size: size)
        let context = try BrushRaster.context(width: 40, height: 40, mask: true)
        context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
        let base = LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
        var shape = CameraRawMaskSource(kind: .linear)
        shape.start = CGPoint(x: 0, y: 19.9); shape.end = CGPoint(x: 0, y: 20.1)
        func corners(_ recipe: CameraRawMaskRecipe) throws -> [Int] {
            let shown = try grays(try #require(try CameraRawMaskRender.mask(recipe, size: size, place: place, picture: nil)))
            return [(5, 5), (35, 5), (5, 35), (35, 35)].map { Int(shown[$0.1 * 40 + $0.0]) }
        }
        var recipe = CameraRawMaskRecipe(base: base, shape: shape, combination: .add)
        #expect(try corners(recipe) == [255, 255, 255, 0])
        recipe.combination = .subtract
        #expect(try corners(recipe) == [0, 0, 255, 0])
        recipe.combination = .intersect
        #expect(try corners(recipe) == [255, 0, 0, 0])
        recipe.isInverted = true
        #expect(try corners(recipe) == [0, 255, 255, 255])
        // Only the shape alone is a source the layer can keep.
        #expect(recipe.source == nil && CameraRawMaskRecipe(shape: shape).source == shape)
        // A mask lying elsewhere, half the size: laid out over the document, hiding past its pixels.
        var moved = base
        moved.placement = LayerTransform(origin: CGPoint(x: 20, y: 0), size: CGSize(width: 20, height: 20))
        #expect(try corners(CameraRawMaskRecipe(base: moved, isInverted: true)) == [255, 255, 255, 255])
        let laid = try grays(try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(base: moved, isInverted: true), size: size, place: place, picture: nil)))
        #expect(laid[5 * 40 + 25] == 0 && laid[5 * 40 + 15] == 255 && laid[25 * 40 + 25] == 255)
    }

    @Test func aSourceIsReadWithWhatItLacksAndRefusedWhenItsWrong() throws {
        func read(_ text: String) throws -> CameraRawMaskSource { try JSONDecoder().decode(CameraRawMaskSource.self, from: Data(text.utf8)) }
        let few = try read(#"{"kind": "Radial Gradient", "center": [10, 20], "future": 3}"#)
        #expect(few.center == CGPoint(x: 10, y: 20) && few.radiusX == 100 && few.feather == 50 && few.isValid && !few.isInverted)
        #expect(throws: (any Error).self) { try read(#"{"kind": "Sky"}"#) }
        #expect(throws: (any Error).self) { try read(#"{"center": [10, 20]}"#) }
        for kind in CameraRawMaskSource.Kind.allCases {
            var source = CameraRawMaskSource.starting(kind, on: CGSize(width: 600, height: 400))
            source.isInverted = true
            if kind.readsPicture { source.picture = Data(repeating: 7, count: CameraRawMaskPicture.sampleLength) }
            #expect(source.isValid)
            #expect(try JSONDecoder().decode(CameraRawMaskSource.self, from: JSONEncoder().encode(source)) == source)
        }
        func broken(_ change: (inout CameraRawMaskSource) -> Void) -> Bool {
            var source = CameraRawMaskSource(kind: .radial)
            change(&source)
            var adjustment = LayerAdjustment(kind: .cameraRaw)
            adjustment.cameraRawMask = source
            return !source.isValid && adjustment.invalidField == "cameraRawMask"
        }
        #expect(broken { $0.center.x = .nan })
        #expect(broken { $0.start.y = 1e12 })
        #expect(broken { $0.end.y = -.infinity })
        #expect(broken { $0.end.x = 1e300 } && broken { $0.center.y = -1e300 })
        #expect(broken { $0.radiusX = 0 } && broken { $0.radiusX = -5 } && broken { $0.radiusY = 1e300 } && broken { $0.radiusY = .infinity })
        #expect(broken { $0.radiusY = 1e9 })
        #expect(broken { $0.rotation = 1e9 })
        #expect(broken { $0.feather = 101 })
        #expect(broken { $0.low = 60; $0.high = 40 })
        #expect(broken { $0.color = AdjustmentColor(red: 2, green: 0, blue: 0) })
        #expect(broken { $0.tolerance = -1 })
        #expect(broken { $0.picture = Data([1, 2, 3]) })
        // A file's numbers can't make drawing it fail either.
        var far = CameraRawMaskSource(kind: .linear)
        far.start = CGPoint(x: -1_000_000, y: 1_000_000)
        #expect(try mask(far, 20, 20).count == 400)
    }

    @Test func aSampleTellsAChangedPictureFromTheSameOne() throws {
        let gray = try Self.columns([(100, 100, 100), (180, 180, 180)], width: 64, height: 128)
        let sample = try CameraRawMaskPicture(gray).sample()
        #expect(sample.count == CameraRawMaskPicture.sampleLength)
        #expect(try CameraRawMaskPicture.matches(sample, CameraRawMaskPicture(gray).sample()))
        #expect(try !CameraRawMaskPicture.matches(sample, CameraRawMaskPicture(Self.columns([(100, 100, 100), (184, 180, 180)], width: 64, height: 128)).sample()))
        // Smaller than the sample itself.
        #expect(try CameraRawMaskPicture(Self.columns([(9, 9, 9)], width: 3, height: 2)).sample().count == CameraRawMaskPicture.sampleLength)
    }

    @Test func theRedCoversHalfWhereTheMaskShows() throws {
        var shape = CameraRawMaskSource(kind: .linear)
        shape.start = CGPoint(x: 9.9, y: 0); shape.end = CGPoint(x: 10.1, y: 0)
        let size = CGSize(width: 20, height: 4)
        let image = try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(shape: shape), size: size, place: LayerTransform(origin: .zero, size: size), picture: nil))
        let red = try BrushRaster.copy(CameraRawMaskRender.overlay(image))
        let bytes = try #require(red.data).assumingMemoryBound(to: UInt8.self)
        #expect((0..<4).map { bytes[$0] } == [127, 0, 0, 127] && (0..<4).map { bytes[19 * 4 + $0] } == [0, 0, 0, 0])
    }

    /// Vision's subject fades over the picture's last pixels, which would leave a line where the frame cuts someone off.
    @Test func aCutoutReachesTheBorder() throws {
        let context = try BrushRaster.context(width: 400, height: 400, mask: true)
        context.setFillColor(gray: 0.6, alpha: 1)
        context.fill(CGRect(x: 100, y: 100, width: 300, height: 300))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 100, y: 100, width: 299, height: 299))
        let mask = try grays(CameraRawMaskCutout.bordered(try #require(context.makeImage())))
        #expect(mask[399 * 400 + 200] == 255 && mask[200 * 400 + 399] == 255 && mask[399 * 400 + 399] == 255)
        #expect(mask[200 * 400] == 0 && mask[200] == 0 && mask[98 * 400 + 200] == 0)
    }

    /// Vision leaves next to nothing on the border of a subject that ends before it: that one isn't carried on to it, and one
    /// that's cut off is, however large the picture.
    @Test(arguments: [100, 400, 1500]) func aSubjectNearTheBorderStaysAsItIs(side: Int) throws {
        /// White from `gap` pixels above the lower border, which it fades to over `fade` pixels, down to `edge` there.
        func mask(gap: Int, fade: Int, edge: Double) -> [UInt8] {
            (0..<side * side).map { index in
                let up = side - gap - 1 - index / side, across = index % side
                guard up >= 0, across >= side / 4, across < side / 4 + side / 2 else { return 0 }
                return UInt8(255 * (up >= fade ? 1 : edge + (1 - edge) * Double(up) / Double(fade)))
            }
        }
        func bordered(_ mask: [UInt8]) throws -> [UInt8] {
            let context = try BrushRaster.context(width: side, height: side, mask: true), bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            for index in mask.indices { bytes[index / side * context.bytesPerRow + index % side] = mask[index] }
            return try grays(CameraRawMaskCutout.bordered(try #require(context.makeImage())))
        }
        let fade = side / 300 + 1
        for gap in 1...(side / 200 + 1) {
            let near = mask(gap: gap, fade: fade, edge: 0.05)
            #expect(try bordered(near) == near, "\(gap) from the border")
        }
        let cut = try bordered(mask(gap: 0, fade: fade, edge: 0.45))
        #expect((side - 10..<side).allSatisfy { cut[$0 * side + side / 2] == 255 })
        #expect(cut[(side - 1) * side + side / 4 - 1] == 0 && cut[side / 2] == 255, "no wider, and as it was at the other end")
    }

    /// Dark hair before a dark backdrop has the backdrop's colors, so an edge found by color can drop a whole head of it.
    @Test func anEdgeThatLosesAWholeStretchStaysAsItWasFound() throws {
        func disc(_ inset: CGFloat, strands: Bool = false) throws -> CGImage {
            let context = try BrushRaster.context(width: 400, height: 400, mask: true)
            context.setFillColor(gray: 1, alpha: 1)
            context.fillEllipse(in: CGRect(x: 100, y: 100, width: 200, height: 200).insetBy(dx: inset, dy: inset))
            // Three rows shown and one not, out to the found edge.
            if strands { for y in stride(from: 180, to: 220, by: 4) { context.fill(CGRect(x: 100, y: y, width: 100, height: 3)) } }
            return try #require(context.makeImage())
        }
        let found = try disc(0), row = 200 * 400
        let lost = try grays(CameraRawMaskCutout.settled(disc(9), found: found, radius: 10))
        #expect(lost[row + 104] > 200 && lost[row + 200] == 255 && lost[row + 90] == 0, "\((96..<116).map { lost[row + $0] })")
        // Strands with the backdrop between them are what it's for.
        let strands = try grays(CameraRawMaskCutout.settled(disc(9, strands: true), found: found, radius: 10))
        #expect(strands[row + 104] == 255 && strands[203 * 400 + 106] < 80, "\((196..<206).map { strands[$0 * 400 + 106] })")
    }
}
