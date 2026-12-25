import AppKit
import Testing
@testable import Compositor

/// What the waveform, the parade and the vectorscope count of a picture, and how that is painted.
@MainActor struct ScopeCountTests {
    typealias Pixel = (UInt8, UInt8, UInt8, UInt8)
    nonisolated static func image(_ width: Int, _ height: Int, _ color: (Int, Int) -> Pixel) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false), data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * context.bytesPerRow + x * 4, pixel = color(x, y)
            (data[at], data[at + 1], data[at + 2], data[at + 3]) = pixel
        } }
        return try #require(context.makeImage())
    }
    private static let halves: (Int, Int) -> Pixel = { x, _ in x < 120 ? (64, 64, 64, 255) : (200, 100, 50, 255) }
    private func count(_ image: CGImage, _ modes: Set<CameraRawScopeMode>, zoom: Int = 1, _ coverage: ScopeCoverage? = nil) throws -> CameraRawScope {
        try #require(CameraRawScope.make(image, step: 1, for: ScopeRequest(modes: modes, zoom: zoom, coverage: coverage)))
    }
    /// How much there is at `level` of `channel` in `column`.
    private func cell(_ waves: ScopeWaves, _ level: Int, _ column: Int, _ channel: Int) -> UInt32 { waves.cells[((255 - level) * waves.columns + column) * 4 + channel] }

    @Test func eachColumnOfTheWaveformHasItsOwnTones() throws {
        let scope = try count(Self.image(240, 100, Self.halves), [.waveform]), waves = try #require(scope.waves)
        #expect(scope.colors == nil && waves.columns == 240 && waves.full.allSatisfy { $0 == 100 * 255 } && waves.gain == 1)
        for channel in 0..<4 { #expect(cell(waves, 64, 10, channel) == 100 * 255 && cell(waves, 64, 200, channel) == 0) }
        #expect(cell(waves, 200, 200, 0) == 100 * 255 && cell(waves, 100, 200, 1) == 100 * 255 && cell(waves, 50, 200, 2) == 100 * 255)
        #expect(cell(waves, 118, 200, 3) == 100 * 255, "0.2126 of the red, 0.7152 of the green and 0.0722 of the blue")
        let all: Int = waves.cells.reduce(0) { $0 + Int($1) }
        #expect(all == 240 * 100 * 255 * 4, "and nothing else")
    }

    /// A picture wider than the scope, one narrower than anything, and a large one of which only some pixels are read: every
    /// column has something, and all of them the same.
    @Test(arguments: [(1000, 40), (3, 50), (2400, 1600), (385, 7), (1, 1)]) func everyColumnIsFilled(width: Int, height: Int) throws {
        let waves = try #require(count(Self.image(width, height) { _, _ in (30, 30, 30, 255) }, [.parade]).waves)
        #expect(waves.columns == min(width, 384) || width == 2400 && waves.columns == 384)
        #expect(waves.full.count == waves.columns && waves.full.allSatisfy { $0 > 0 })
        for column in 0..<waves.columns { #expect(cell(waves, 30, column, 0) == waves.full[column]) }
        if width <= 1000 { #expect(waves.full.reduce(0) { $0 + Int($1) } == width * height * 255, "each pixel once") }
    }

    @Test func clearPixelsCountByTheirCoverageWithTheirOwnColor() throws {
        // Half covered, 200 100 50 underneath.
        let image = try Self.image(64, 10) { x, _ in x < 32 ? (100, 50, 25, 128) : (0, 0, 0, 0) }, scope = try count(image, [.waveform, .vectorscope])
        let waves = try #require(scope.waves), colors = try #require(scope.colors)
        #expect(cell(waves, 199, 3, 0) == 10 * 128 && cell(waves, 100, 3, 1) == 10 * 128 && (0..<256).allSatisfy { cell(waves, $0, 40, 3) == 0 })
        let counted: Double = scope.red.reduce(0, +), wanted = Double(32 * 10 * 128)
        #expect(colors.total == wanted && abs(counted - wanted / 255) < 0.01)
    }

    /// A small layer is read whole: of one eight pixels high, two rows would be too few.
    @Test func aSmallPictureIsReadWhole() throws {
        let strip = try #require(CameraRawScope.make(Self.image(900, 8) { _, y in y == 2 ? (255, 255, 255, 255) : (90, 90, 90, 255) }))
        #expect(strip.red[255] == 900 && strip.red[90] == 900 * 7 && abs(strip.highlightClipping - 0.125) < 1e-9)
        #expect(try CameraRawScope.make(Self.image(600, 420) { _, _ in (90, 90, 90, 255) })?.red[90] == 150 * 105)
    }

    /// Kept to part of the picture, all of the scopes count that part and no more, softly where it's soft.
    @Test func onlyWhatIsCoveredCounts() throws {
        var plane = MaskPlane(width: 24, height: 10)
        for y in 0..<10 { for x in 0..<24 { plane.data[y * 24 + x] = x < 12 ? 0 : x < 18 ? 255 : 51 } }
        let scope = try count(Self.image(240, 100, Self.halves), [.waveform, .vectorscope], ScopeCoverage(plane))
        let waves = try #require(scope.waves), colors = try #require(scope.colors)
        #expect(scope.red[64] == 0 && abs(scope.red[200] - (60 * 100 + 60 * 100 * 0.2)) < 0.5)
        #expect(cell(waves, 64, 10, 0) == 0 && cell(waves, 200, 130, 0) == 100 * 255 && cell(waves, 200, 230, 0) == 100 * 51)
        #expect(waves.full.allSatisfy { $0 == 100 * 255 } && abs(waves.gain - 240 / 72) < 0.01 && colors.total == Double(60 * 100 * 255 + 60 * 100 * 51))
        #expect(try count(Self.image(240, 100, Self.halves), [.waveform], ScopeCoverage(MaskPlane(width: 4, height: 4))).peak == 0)
    }

    /// So is a small part of a large picture, which would come to a few hundred pixels at the picture's own step.
    @Test func aSmallPartOfALargePictureIsReadWhole() throws {
        let image = try Self.image(2400, 1800) { x, y in (UInt8((x + y) % 200), 90, 90, 255) }
        var plane = MaskPlane(width: 24, height: 18)
        plane.data[9 * 24 + 12] = 255
        let request = ScopeRequest(modes: Set(CameraRawScopeMode.allCases), coverage: ScopeCoverage(plane)), scope = try #require(CameraRawScope.make(image, for: request))
        #expect(scope.green[90] == 100 * 100 && scope.red.filter { $0 > 0 }.count == 199 && scope.colors?.total == Double(100 * 100 * 255))
        let waves = try #require(scope.waves)
        #expect(waves.columns == ScopeWaves.columns && (0..<waves.columns).reduce(0) { $0 + Int(cell(waves, 90, $1, 1)) } == 100 * 100 * 255)
        // All of it is read as before, and half of it no more closely than a picture of that size.
        #expect(try #require(CameraRawScope.make(image)).green[90] == 300 * 225)
        plane.data = plane.data.indices.map { $0 % 24 < 12 ? 255 : 0 }
        #expect(CameraRawScope.make(image, for: ScopeRequest(coverage: ScopeCoverage(plane)))?.green[90] ?? 0 == 300 * 450)
    }

    private func angle(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        let place = ScopeColors.place(red / 255, green / 255, blue / 255), degrees = atan2(place.up, place.across) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }
    /// As video has it: red near the top, then around through magenta, blue, cyan, green and yellow; skin between red and yellow.
    @Test func colorsLieWhereVideoHasThem() throws {
        let around = [angle(255, 0, 0), angle(255, 255, 0), angle(0, 255, 0), angle(0, 255, 255), angle(0, 0, 255), angle(255, 0, 255)]
        for (made, wanted) in zip(around, [102.9, 174.8, 229.7, 282.9, 354.8, 49.7]) { #expect(abs(made - wanted) < 0.5, "\(around)") }
        for skin in [(224.0, 172.0, 150.0), (198, 134, 106), (141, 85, 60), (92, 56, 42)] {
            #expect(abs(angle(skin.0, skin.1, skin.2) - ScopeColors.skin.middle) < ScopeColors.skin.spread, "\(skin): \(angle(skin.0, skin.1, skin.2))")
        }
        let gray = ScopeColors.place(0.4, 0.4, 0.4)
        #expect(abs(gray.across) < 1e-9 && abs(gray.up) < 1e-9)
        for level in [0.0, 1] { for green in [0.0, 1] { for blue in [0.0, 1] {
            let place = ScopeColors.place(level, green, blue)
            #expect(hypot(place.across, place.up) < ScopeColors.reach, "nothing falls off the edge")
        } } }
    }
    /// The count puts a color where `place` says it is, at every enlargement; what lies past the edge is still in the total.
    @Test(arguments: [1, 2, 4]) func theCountAgreesWithTheMarks(zoom: Int) throws {
        for color in [(200, 100, 50), (128, 128, 128), (150, 140, 160), (255, 0, 0)] as [(UInt8, UInt8, UInt8)] {
            let colors = try #require(count(Self.image(40, 40) { _, _ in (color.0, color.1, color.2, 255) }, [.vectorscope], zoom: zoom).colors)
            #expect(colors.zoom == zoom && colors.reach == 0.6 / Double(zoom) && colors.total == 1600 * 255)
            let place = ScopeColors.place(Double(color.0) / 255, Double(color.1) / 255, Double(color.2) / 255), half = Double(ScopeColors.side) / 2
            let column = Int(half + place.across / colors.reach * half), row = Int(half - place.up / colors.reach * half)
            guard max(abs(place.across), abs(place.up)) < colors.reach else { #expect(colors.cells.allSatisfy { $0 == 0 }); continue }
            #expect(colors.cells[row * ScopeColors.side + column] == 1600 * 255, "\(color)")
        }
    }

    private func bytes(_ image: CGImage?) throws -> [UInt8] {
        let context = try BrushRaster.copy(try #require(image)), data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: data, count: context.bytesPerRow * context.height))
    }
    /// How strongly a trace is drawn goes by a fixed rule: the same picture larger looks the same, and so does what is there
    /// already when something else comes to be in the picture.
    @Test func theTraceIsAsStrongWhateverElseThereIs() throws {
        let ramp: (Int, Int) -> Pixel = { x, y in (UInt8(y % 100 + 20), UInt8(y % 100 + 20), UInt8(y % 100 + 20), 255) }
        func painted(_ image: CGImage) throws -> [UInt8] { try bytes(count(image, [.waveform]).waves?.image(3, color: [1, 1, 1])) }
        let small = try painted(Self.image(384, 100, ramp)), large = try painted(Self.image(384, 400, ramp))
        #expect(zip(small, large).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        // White in the right half, where the trace was, changes nothing at the left.
        let spiked = try painted(Self.image(384, 100) { x, y in x < 192 ? ramp(x, y) : (255, 255, 255, 255) })
        for y in 0..<256 { #expect(Array(small[(y * 384 * 4)..<(y * 384 * 4 + 192 * 4)]) == Array(spiked[(y * 384 * 4)..<(y * 384 * 4 + 192 * 4)])) }
    }
    @Test func tracesArePaintedInTheirColorsAndNowhereElse() throws {
        let scope = try count(Self.image(240, 100, Self.halves), [.parade, .vectorscope])
        let waves = try #require(scope.waves), colors = try #require(scope.colors)
        let red = try bytes(waves.image(0, color: [1, 0.5, 0]))
        func pixel(_ image: [UInt8], _ x: Int, _ y: Int, _ width: Int) -> [Int] { (0..<4).map { Int(image[(y * width + x) * 4 + $0]) } }
        let lit = pixel(red, 200, 255 - 200, 240)
        #expect(lit[3] > 150 && lit[0] == lit[3] && abs(lit[1] * 2 - lit[3]) <= 1 && lit[2] == 0, "\(lit)")
        #expect(pixel(red, 200, 255 - 64, 240) == [0, 0, 0, 0] && pixel(red, 10, 255 - 64, 240)[3] > 150)
        let place = ScopeColors.place(200 / 255, 100 / 255, 50 / 255), side = ScopeColors.side
        let x = Int(128 + place.across / 0.6 * 128), y = Int(128 - place.up / 0.6 * 128)
        let own = pixel(try bytes(colors.image(brightness: 0.8)), x, y, side), only = pixel(try bytes(colors.image(brightness: 0.8, only: [0, 0, 1])), x, y, side)
        #expect(own[3] > 100 && own[0] > own[1] && own[1] > own[2], "orange: \(own)")
        #expect(only[3] == own[3] && only[2] == only[3] && only[0] == 0, "\(only)")
        #expect(try bytes(colors.image(brightness: 0.8))[3] == 0)
        #expect(try bytes(ScopeColors(cells: [UInt32](repeating: 0, count: side * side), total: 0, zoom: 1).image(brightness: 1)).allSatisfy { $0 == 0 })
    }

    /// The marks lie on what they mark: a level's row in the trace, a color's cell in the vectorscope.
    @Test func marksLieOnTheTrace() {
        let waveform = ScopeLayout(mode: .waveform, size: CGSize(width: 400, height: 160)), plot = waveform.plots[0]
        #expect(plot.minX == 26 && waveform.plots.count == 1)
        #expect(abs(waveform.height(of: 1, in: plot) - (plot.minY + plot.height / 512)) < 0.01 && abs(waveform.height(of: 0, in: plot) - (plot.maxY - plot.height / 512)) < 0.01)
        let parade = ScopeLayout(mode: .parade, size: CGSize(width: 200, height: 100)).plots
        #expect(parade.count == 3 && parade[0].minX == 0 && abs(parade[2].maxX - 200) < 0.01 && parade[1].minX > parade[0].maxX, "no levels beside a small one")
        let layout = ScopeLayout(mode: .vectorscope, size: CGSize(width: 300, height: 208)), square = layout.square
        #expect(square == CGRect(x: 50, y: 4, width: 200, height: 200))
        let inside = layout.place((0.3, 0.15), reach: 0.6), outside = layout.place((0.3, 0.15), reach: 0.15)
        #expect(inside.isInside && inside.point == CGPoint(x: 200, y: 79) && !outside.isInside && outside.point == CGPoint(x: 250, y: 54), "past the edge it stays in its direction")
    }

    @Test func aScopeKnowsWhatItHas() throws {
        let plain = try #require(CameraRawScope.make(try Self.image(20, 20, Self.halves)))
        #expect(plain.has([.histogram]) && !plain.has([.waveform]) && !plain.has([.histogram, .vectorscope]))
        let all = try count(Self.image(20, 20, Self.halves), Set(CameraRawScopeMode.allCases))
        let bare = try count(Self.image(20, 20, Self.halves), [])
        #expect(all.has(Set(CameraRawScopeMode.allCases)) && all.red == bare.red)
    }
}
