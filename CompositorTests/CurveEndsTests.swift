import AppKit
import CoreImage
import Testing
@testable import Compositor

/// Curves whose black or white point is moved in from its corner: they look alike however they're drawn, and curves that
/// keep their corners are left as they were.
@MainActor struct CurveEndsTests {
    /// Pairs of black and white points, gentle to steep, one upside down.
    private static let ends: [[(Double, Double)]] = [[(20, 0), (235, 255)], [(60, 0), (255, 255)], [(0, 0), (200, 230)], [(100, 0), (155, 255)],
                                                      [(40, 255), (90, 30)], [(30, 10), (90, 120), (180, 160), (220, 250)], [(127, 0), (128, 255)]]
    private static func curves(_ points: [(Double, Double)]) -> CurvesSettings {
        var result = CurvesSettings()
        result.channels[0] = points.map { CurvePoint(x: $0.0, y: $0.1) }
        return result
    }
    private static func raw(_ points: [(Double, Double)]) -> CameraRawSettings {
        var result = CameraRawSettings()
        result.curve.rgb = points.map { CurvePoint(x: $0.0 / 255, y: $0.1 / 255) }
        return result
    }

    /// Every 8-bit gray, 4 rows of them.
    private static func grays() throws -> CGImage {
        let context = try BrushRaster.context(width: 256, height: 4, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<4 { for x in 0..<256 {
            for channel in 0..<3 { bytes[y * context.bytesPerRow + x * 4 + channel] = UInt8(x) }
            bytes[y * context.bytesPerRow + x * 4 + 3] = 255
        } }
        return try #require(context.makeImage())
    }
    /// Grays as `rise` steps to a level at 16 bits, 0…255 across.
    private static func deepGrays(rise: Int, hdr: Bool) throws -> CGImage {
        let width = 255 * rise + 1
        let context = try DeepLayer.context(width: width, height: 2, hdr: hdr), row = context.bytesPerRow / 2
        let data = try #require(context.data)
        for y in 0..<2 { for x in 0..<width { for channel in 0..<4 {
            let value = channel == 3 ? 1 : Double(x) / Double(width - 1), at = y * row + x * 4 + channel
            if hdr { data.assumingMemoryBound(to: Float16.self)[at] = Float16(value) }
            else { data.assumingMemoryBound(to: UInt16.self)[at] = UInt16((value * 65535).rounded()) }
        } } }
        return try #require(context.makeImage())
    }
    /// The first row's reds, as levels 0…255.
    private static func reds(_ image: CGImage) throws -> [Double] {
        if image.bitsPerComponent == 8 {
            let context = try BrushRaster.copy(image)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return (0..<image.width).map { Double(bytes[$0 * 4]) }
        }
        let data = try #require(image.dataProvider?.data) as Data
        return data.withUnsafeBytes { raw in
            (0..<image.width).map {
                DeepLayer.isHDR(image) ? Double(raw.bindMemory(to: Float16.self)[$0 * 4]) * 255 : Double(raw.bindMemory(to: UInt16.self)[$0 * 4]) / 257
            }
        }
    }
    private static func furthest(_ values: [Double], from curve: CurvesSettings) -> Double {
        values.indices.map { abs(values[$0] - curve.value(Double($0) * 255 / Double(values.count - 1), channel: 0)) }.max() ?? 0
    }

    private static func shown(_ image: CIImage, width: Int) throws -> CGImage {
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf])
        return try #require(context.createCGImage(image, from: CGRect(x: 0, y: 0, width: width, height: 1), format: .RGBA16,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
    }

    @Test func movedEndsLookAlikeInEveryPath() throws {
        let grays = try Self.grays(), deep = try Self.deepGrays(rise: 16, hdr: false), hdr = try Self.deepGrays(rise: 4, hdr: true)
        for points in Self.ends {
            let curve = Self.curves(points), layer = LayerAdjustment(kind: .curves, curves: curve), raw = Self.raw(points)
            #expect(curve.movesEnds && curve.isValid && raw.curve.movesEnds)
            let canvas = try #require(GPUAdjustment.apply(layer, to: CIImage(cgImage: grays), scale: 1, mapping: .identity))
            let bright = try #require(GPUAdjustment.apply(layer, to: CIImage(cgImage: grays), scale: 1, mapping: .identity, hdr: true))
            var rawLayer = LayerAdjustment(kind: .cameraRaw)
            rawLayer.cameraRawSettings = raw
            var light = raw; light.whites = 0; light.mixer.hue[1] = 20
            var refined = raw; refined.curve.refineSaturation = 30
            let found: [(String, CGImage)] = try [
                ("curves 8", curve.apply(grays)), ("curves 16", layer.applySixteenBit(deep)), ("curves hdr", layer.applySixteenBit(hdr)),
                ("curves canvas", Self.shown(canvas, width: 256)), ("curves canvas hdr", Self.shown(bright, width: 256)),
                ("raw layer 8", rawLayer.apply(grays)), ("raw layer 16", rawLayer.applySixteenBit(deep)), ("raw layer hdr", rawLayer.applySixteenBit(hdr)),
                ("raw 8", raw.apply(grays)), ("raw 8 gpu", raw.apply(grays, usesGPU: true)), ("raw 16", raw.apply(deep, sixteenBit: true)),
                ("raw hdr", raw.apply(hdr, sixteenBit: true)), ("raw with a mixer", light.apply(grays)), ("raw refined", refined.apply(grays))]
            for (name, image) in found {
                #expect(Self.furthest(try Self.reds(image), from: curve) <= 1, "\(name) \(points)")
            }
            let table = raw.curve.toneTable().map { Double($0) * 255 }
            #expect(Self.furthest(table, from: curve) < 0.001)
        }
    }

    /// OK writes the layer, and its thumbnail shows it.
    @Test(arguments: [FilterKind.curves, .cameraRaw]) func theLayerAndItsThumbnailHaveTheCurve(kind: FilterKind) async throws {
        let session = EditorSession(), grays = try Self.grays(), points: [(Double, Double)] = [(100, 0), (155, 255)]
        session.createDocument(width: 256, height: 4)
        session.insert(ImportedImage(image: grays, thumbnail: grays, name: "Grays"))
        session.beginFilter(kind)
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        if kind == .curves { settings.curves = Self.curves(points) } else { settings.cameraRaw = Self.raw(points) }
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        let asset = try #require(session.activeLayer?.asset)
        #expect(Self.furthest(try Self.reds(asset.image), from: Self.curves(points)) <= 1)
        let small = try Self.reds(asset.thumbnail)
        // Clear of the slope, where a thumbnail's own scaling blends its neighbors.
        #expect(small[small.count / 3] == 0 && small[small.count * 2 / 3] == 255, "\(small.count) across")
    }

    /// Half see-through pixels and highlights brighter than white: the canvas shows what a merge or an export makes.
    @Test func theCanvasMatchesExportWhereItIsSeeThroughOrBright() throws {
        var curve = Self.curves([(60, 0), (120, 90), (210, 255)])
        curve.channels[1] = [CurvePoint(x: 0, y: 30), CurvePoint(x: 180, y: 220)]
        curve.channels[3] = [CurvePoint(x: 40, y: 255), CurvePoint(x: 200, y: 0)]
        let layer = LayerAdjustment(kind: .curves, curves: curve)
        let context = try BrushRaster.context(width: 256, height: 1, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for x in 0..<256 {
            let color = [x, 255 - x, x / 2]
            for channel in 0..<3 { bytes[x * 4 + channel] = UInt8(color[channel] * 160 / 255) }
            bytes[x * 4 + 3] = 160
        }
        let faint = try #require(context.makeImage())
        let shown = try BrushRaster.copy(Self.shown(try #require(GPUAdjustment.apply(layer, to: CIImage(cgImage: faint), scale: 1, mapping: .identity)), width: 256))
        let made = try BrushRaster.copy(curve.apply(faint))
        let a = try #require(shown.data).assumingMemoryBound(to: UInt8.self), b = try #require(made.data).assumingMemoryBound(to: UInt8.self)
        // Coverage of 160 keeps 160 levels, so a color's own step is over one.
        #expect((0..<1024).allSatisfy { abs(Int(a[$0]) - Int(b[$0])) <= 2 })

        let deep = try DeepLayer.context(width: 256, height: 1, hdr: true)
        let halves = try #require(deep.data).assumingMemoryBound(to: Float16.self)
        for x in 0..<256 { for channel in 0..<4 { halves[x * 4 + channel] = channel == 3 ? 1 : Float16(Double(x) / 255 * [4, 2, 1][channel]) } }
        let bright = try #require(deep.makeImage())
        let merged = try #require(layer.applySixteenBit(bright).dataProvider?.data) as Data
        let canvas = try #require(GPUAdjustment.apply(layer, to: CIImage(cgImage: bright, options: [.colorSpace: NSNull()]), scale: 1, mapping: .identity, hdr: true))
        var floats = [Float](repeating: 0, count: 1024)
        CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf])
            .render(canvas, toBitmap: &floats, rowBytes: 4096, bounds: CGRect(x: 0, y: 0, width: 256, height: 1), format: .RGBAf, colorSpace: nil)
        let furthest = merged.withUnsafeBytes { raw in
            (0..<1024).map { abs(Double(raw.bindMemory(to: Float16.self)[$0]) - Double(floats[$0])) }.max() ?? 1
        }
        #expect(furthest < 4 * 1.5 / 255, "\(furthest)")
    }

    /// `CameraRawCurveSettings.repair` as it was: what it made of a curve is what every project and preset holds, and the
    /// one rule there is now changes none of it.
    @Test func curvesThatKeepTheirCornersComeBackUntouched() {
        func old(_ points: [CurvePoint]) -> [CurvePoint] {
            var sorted = points.sorted { $0.x < $1.x }
            sorted[0] = CurvePoint(x: 0, y: min(1, max(0, sorted[0].y)))
            sorted[sorted.count - 1] = CurvePoint(x: 1, y: min(1, max(0, sorted[sorted.count - 1].y)))
            var kept = [sorted[0]]
            for point in sorted.dropFirst().dropLast() {
                let x = min(0.99, max(0.01, point.x))
                guard x > kept[kept.count - 1].x + 0.01 else { continue }
                kept.append(CurvePoint(x: x, y: min(1, max(0, point.y))))
            }
            return kept + [sorted[sorted.count - 1]]
        }
        for _ in 0..<2000 {
            var curve = CameraRawCurveSettings()
            curve.rgb = old((0..<Int.random(in: 2...16)).map { _ in CurvePoint(x: .random(in: -0.1...1.1), y: .random(in: -0.1...1.1)) })
            curve.blue = old([CurvePoint(x: 0, y: 1), CurvePoint(x: 0.0100001, y: 0.3), CurvePoint(x: 0.99, y: 0.2), CurvePoint(x: 1, y: 0)])
            #expect(curve.normalized == curve && !curve.movesEnds)
        }
        #expect(!LayerAdjustment(kind: .curves, curves: CurvesSettings()).needsVersion28)
        #expect(LayerAdjustment(kind: .curves, curves: Self.curves([(1, 0), (255, 255)])).needsVersion28)
    }

    // MARK: Photoshop files

    private static func block(_ points: [(Int, Int)]) -> Data {
        func short(_ value: Int) -> Data { Data([UInt8(value >> 8), UInt8(value & 255)]) }
        return Data([0]) + short(1) + Data([0, 0, 0, 1]) + short(points.count) + points.reduce(Data()) { $0 + short($1.1) + short($1.0) }
    }
    /// How Photoshop draws points: a natural cubic spline through them, level past its ends.
    private static func photoshop(_ p: [(Int, Int)]) -> [Double] {
        let x = p.map { Double($0.0) }, y = p.map { Double($0.1) }, n = p.count
        // Its second derivatives, by plain elimination.
        var rows = (0..<n).map { i in (0...n).map { $0 == i ? 1.0 : 0 } }
        for i in 1..<max(1, n - 1) where n > 2 {
            rows[i] = [Double](repeating: 0, count: n + 1)
            rows[i][i - 1] = (x[i] - x[i - 1]) / 6; rows[i][i] = (x[i + 1] - x[i - 1]) / 3; rows[i][i + 1] = (x[i + 1] - x[i]) / 6
            rows[i][n] = (y[i + 1] - y[i]) / (x[i + 1] - x[i]) - (y[i] - y[i - 1]) / (x[i] - x[i - 1])
        }
        for i in 0..<n {
            let pivot = rows[i][i]
            for k in 0...n { rows[i][k] /= pivot }
            for j in 0..<n where j != i { let share = rows[j][i]; for k in 0...n { rows[j][k] -= share * rows[i][k] } }
        }
        let bend = rows.map { $0[n] }
        return (0...255).map { level in
            let at = min(x[n - 1], max(x[0], Double(level))), i = min(n - 2, x.lastIndex { $0 <= at } ?? 0), h = x[i + 1] - x[i]
            let a = (x[i + 1] - at) / h, b = 1 - a
            let sway: Double = (a * a * a - a) * bend[i] + (b * b * b - b) * bend[i + 1]
            let straight: Double = a * y[i] + b * y[i + 1]
            return min(255, max(0, straight + sway * h * h / 6))
        }
    }

    /// Photoshop's file keeps only the points; a level one was added at each side here, which eased the curve into its own
    /// ends. As they are, they come nearer to how Photoshop draws them.
    @Test func photoshopsMovedEndsAreReadAsTheyAre() throws {
        // The furthest either reading is off, summed: 4 levels as they are and 26 with the level points, on average.
        var kept = 0.0, eased = 0.0, better = 0, count = 0
        for black in [10, 40, 80] { for white in [170, 215, 250] { for middle in [nil, 60, 128, 190] as [Int?] {
            let points = [(black, 0)] + (middle.map { [((black + white) / 2, $0)] } ?? []) + [(white, 255)]
            let read = try #require(PSDAdjustments.parse(["curv": Self.block(points)])?.adjustment).curves
            #expect(read.channels[0] == points.map { CurvePoint(x: Double($0.0), y: Double($0.1)) } && read.isValid)
            var level = read
            level.channels[0] = [CurvePoint(x: 0, y: 0)] + read.channels[0] + [CurvePoint(x: 255, y: 255)]
            let drawn = Self.photoshop(points)
            func off(_ curve: CurvesSettings) -> Double { drawn.indices.map { abs(curve.value(Double($0), channel: 0) - drawn[$0]) }.max() ?? 0 }
            kept += off(read); eased += off(level); count += 1
            if off(read) <= off(level) { better += 1 }
        } } }
        #expect(better == count && kept < eased / 2)
        // Ends in the corners, and points Photoshop wouldn't write: as before, and put right.
        let corners = try #require(PSDAdjustments.parse(["curv": Self.block([(0, 10), (70, 60), (255, 255)])])?.adjustment).curves
        #expect(corners.channels[0] == [CurvePoint(x: 0, y: 10), CurvePoint(x: 70, y: 60), CurvePoint(x: 255, y: 255)])
        let twice = try #require(PSDAdjustments.parse(["curv": Self.block([(30, 10), (30, 60), (255, 255)])])?.adjustment).curves
        #expect(twice.isValid && twice.channels[0].count == 3)
    }

    @Test func movedEndsGoToPhotoshopAndBack() throws {
        func roundTrip(_ curves: CurvesSettings) throws -> CurvesSettings {
            let block = try #require(PSDAdjustments.block(for: LayerAdjustment(kind: .curves, curves: curves)))
            return try #require(PSDAdjustments.parse([block.key: block.data])?.adjustment).curves
        }
        for points in Self.ends { #expect(try roundTrip(Self.curves(points)) == Self.curves(points)) }
        #expect(PSDAdjustments.looksTheSame(LayerAdjustment(kind: .curves, curves: Self.curves([(60, 0), (200, 255)]))))
        // More points than Photoshop takes: followed between the ends, which stay where they are.
        let waves: [(Double, Double)] = (0..<32).map { step in
            let along = Double(step)
            return (30 + along * 6.3, 127.5 + 120 * sin(along / 8))
        }
        let many = Self.curves(waves)
        let read = try roundTrip(many)
        #expect(read.channels[0].count == 19 && read.channels[0].first?.x == 30 && read.channels[0].last?.x == 225)
        #expect((0...255).allSatisfy { abs(read.value(Double($0), channel: 0) - many.value(Double($0), channel: 0)) < 4 })
        // Closer than whole numbers tell apart, from a project written elsewhere: the white point isn't lost.
        #expect(try roundTrip(Self.curves([(0, 0), (99.6, 40), (100.2, 200)])).channels[0] == [CurvePoint(x: 0, y: 0), CurvePoint(x: 100, y: 200)])
        #expect(try roundTrip(Self.curves([(99.6, 40), (100.2, 200)])).channels[0] == [CurvePoint(x: 100, y: 40), CurvePoint(x: 101, y: 200)])
    }
}
