import AppKit
import Testing
@testable import Compositor

/// Smudge and Liquify on the GPU against the same strokes on the CPU.
@MainActor struct MetalWarpTests {
    private func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: 300, height: 200, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<200 { for x in 0..<300 {
            let i = y * context.bytesPerRow + x * 4
            let a: Int = x < 250 ? 255 : 128
            data[i] = UInt8((x * 255 / 300) * a / 255); data[i + 1] = UInt8((y * 255 / 200) * a / 255)
            data[i + 2] = UInt8(((x / 12 + y / 12) % 2 == 0 ? 220 : 40) * a / 255); data[i + 3] = UInt8(a)
        } }
        return try #require(context.makeImage())
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: context.bytesPerRow * context.height))
    }

    @Test(arguments: [BlurToolMode.smudge])
    func matchesTheCPU(mode: BlurToolMode) throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let image = try photo()
        let layer = ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "Photo"), origin: CGPoint(x: 20, y: 10))
        var settings = BrushSettings()
        settings.diameter = 50
        settings.hardness = 0.3
        settings.opacity = 0.7
        func run(gpu: Bool) throws -> CGImage {
            let stroke = try WarpStroke(layer: layer, image: image, transform: layer.transform, canvas: CGSize(width: 340, height: 240),
                                        mode: mode, settings: settings, useGPU: gpu)
            #expect((stroke.gpu != nil) == gpu)
            for step in 0...40 { stroke.append(CGPoint(x: 30 + Double(step) * 6, y: 60 + 40 * sin(Double(step) / 6))) }
            return try #require(stroke.image)
        }
        let cpu = try bytes(try run(gpu: false)), gpu = try bytes(try run(gpu: true))
        #expect(cpu.count == gpu.count)
        var largest = 0, over = 0
        for (a, b) in zip(cpu, gpu) {
            let difference = abs(Int(a) - Int(b))
            largest = max(largest, difference)
            if difference > 2 { over += 1 }
        }
        // A level here and there: the GPU's square roots round a hair differently.
        #expect(Double(over) / Double(cpu.count) < 0.001 && largest <= 8, "\(mode.rawValue): largest \(largest), \(over) values over 2")
    }

    /// Liquify keeps pixels sharp: a stroke pushed across and back again leaves the layer much as it was. It moves where
    /// each pixel is drawn from and samples the untouched layer once; resampled at every dab instead, as the CPU's are,
    /// the pixels soften with each one.
    @Test func liquifyStaysSharp() throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let image = try photo()
        let layer = ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "Photo"), origin: .zero)
        var settings = BrushSettings()
        settings.diameter = 60
        settings.hardness = 0.3
        settings.opacity = 0.7
        func stroke(gpu: Bool) throws -> [UInt8] {
            let stroke = try WarpStroke(layer: layer, image: image, transform: layer.transform, canvas: CGSize(width: 300, height: 200),
                                        mode: .liquify, settings: settings, useGPU: gpu)
            for x in stride(from: 60.0, through: 200, by: 4) { stroke.append(CGPoint(x: x, y: 100)) }
            for x in stride(from: 200.0, through: 60, by: -4) { stroke.append(CGPoint(x: x, y: 100)) }
            return try bytes(try #require(stroke.image))
        }
        let untouched = try bytes(image)
        func change(_ result: [UInt8]) -> Double {
            Double(zip(result, untouched).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(untouched.count)
        }
        let gpu = change(try stroke(gpu: true)), cpu = change(try stroke(gpu: false))
        #expect(gpu < cpu / 2, "the GPU's stroke leaves the layer nearer how it was: \(gpu) against \(cpu)")
    }

    /// Smudge drags what's under the brush along and softens it, as Photoshop's does: a bright dot smudged sideways
    /// leaves one trail that fades, not a row of ghost copies of itself.
    @Test(arguments: [false, true])
    func smudgeLeavesOneFadingTrail(gpu: Bool) throws {
        if gpu, GPUCanvasRenderer.shared == nil { return }
        let context = try BrushRaster.context(width: 300, height: 100, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(in: CGRect(x: 52, y: 42, width: 16, height: 16))
        let image = try #require(context.makeImage())
        let layer = ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "Dot"), origin: .zero)
        var settings = BrushSettings()
        settings.diameter = 40
        settings.hardness = 0.5
        settings.opacity = 0.6
        let stroke = try WarpStroke(layer: layer, image: image, transform: layer.transform, canvas: CGSize(width: 300, height: 100),
                                    mode: .smudge, settings: settings, useGPU: gpu)
        for x in stride(from: 60.0, through: 240, by: 3) { stroke.append(CGPoint(x: x, y: 50)) }
        let result = try bytes(try #require(stroke.image))
        // Brightness along the stroke's line, past the dot.
        let row = (70..<240).map { Int(result[(50 * 300 + $0) * 4]) }
        // A ghost is a bump: brighter than a little way either side of it, however faint.
        var peaks = 0
        for i in 2..<(row.count - 2) where row[i] > row[i - 2] + 2 && row[i] > row[i + 2] + 2 { peaks += 1 }
        #expect(peaks == 0, "the trail fades without repeating: \(peaks) ghost peaks along \(row)")
        #expect(row.first! > row.last! + 20, "and there is a trail: \(row.first!) to \(row.last!)")
    }
}

/// Letting go of a big Liquify or Smudge stroke puts exactly what it did into the layer, without the wait of reading
/// back the whole layer and replaying the stroke a dab at a time.
@MainActor struct WarpReleaseTests {
    @Test(arguments: [BlurToolMode.liquify, .smudge])
    func releasingKeepsEveryPixelTheStrokeMoved(mode: BlurToolMode) throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = EditorSession()
        session.createDocument(width: 2400, height: 1600)
        let context = try BrushRaster.context(width: 2400, height: 1600, mask: false)
        for band in 0..<12 {
            context.setFillColor(CGColor(srgbRed: CGFloat(band) / 11, green: 0.5, blue: 1 - CGFloat(band) / 11, alpha: 1))
            context.fill(CGRect(x: band * 200, y: 0, width: 200, height: 1600))
        }
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Bands"))
        session.selectTool(.blur)
        session.blurMode = mode
        session.brushSettings.diameter = 900
        session.beginBrush(at: CGPoint(x: 700, y: 800))
        for step in 1...60 { session.continueBrush(at: CGPoint(x: 700 + Double(step) * 15, y: 800 + sin(Double(step) / 8) * 150)) }
        // The whole working copy, read back in full, is what the layer must hold afterwards.
        let warp = try #require(session.warpStroke)
        let full = try BrushRaster.context(width: 2400, height: 1600, mask: false)
        LayerRenderer.draw(image, transform: try #require(session.activeLayer?.transform),
                           center: try #require(session.activeLayer?.transform.center), in: full)
        try #require(warp.gpu).read(into: full)
        let expected = try #require(full.makeImage())
        session.finishBrushImmediately()
        let result = try #require(session.activeLayer?.asset?.image)
        try #require(result.width == 2400 && result.height == 1600)
        let a = try BrushRaster.copy(result), b = try BrushRaster.copy(expected)
        let pa = try #require(a.data).assumingMemoryBound(to: UInt8.self), pb = try #require(b.data).assumingMemoryBound(to: UInt8.self)
        var worst = 0
        for i in 0..<(2400 * 1600 * 4) { worst = max(worst, abs(Int(pa[i]) - Int(pb[i]))) }
        #expect(worst <= 1, "\(mode.rawValue): the layer differs from the stroke by \(worst)")
    }
}

/// Liquify under a selection holds everything outside it still, as Photoshop's does, on the GPU and the CPU alike: a
/// stroke across the selection's edge moves what's inside and leaves the outside exactly as it was, so nothing jumps
/// back with a seam when the stroke is let go.
@MainActor struct LiquifyFreezeTests {
    /// Where the selection sits, and how soft its edge is.
    enum Placement: CaseIterable, Sendable {
        case corner, inset, feathered
        /// The triangle's top-left corner: at the canvas's, or in from it, so the selection's own box starts elsewhere.
        var origin: CGPoint { self == .corner ? .zero : CGPoint(x: 120, y: 70) }
        var feather: CGFloat { self == .feathered ? 8 : 0 }
        /// How far out a pixel must be to count as wholly frozen: past where a feathered edge fades out, a little over
        /// three of its standard deviations (half the feather).
        var margin: Double { self == .feathered ? 16 : 0 }
    }

    /// Checks down and across, so a move either way shows.
    private func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: 300, height: 200, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<200 { for x in 0..<300 {
            let i = y * context.bytesPerRow + x * 4
            data[i] = UInt8(x * 255 / 300); data[i + 1] = UInt8(y * 255 / 200)
            data[i + 2] = (x / 8 + y / 8) % 2 == 0 ? 230 : 30; data[i + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: context.bytesPerRow * context.height))
    }

    /// The selection: a triangle, its long edge running from 150 right of its corner to 100 below it. Unlike a
    /// rectangle, it isn't the same turned upside down within the box around it.
    private func selection(_ placement: Placement) -> DocumentSelection {
        let o = placement.origin
        let path = CGMutablePath()
        path.addLines(between: [o, CGPoint(x: o.x + 150, y: o.y), CGPoint(x: o.x, y: o.y + 100)])
        path.closeSubpath()
        return DocumentSelection(path: path, feather: placement.feather)
    }

    /// How far outside the triangle's three edges a pixel's center lies, the farthest of them: below 0 inside it.
    private func outside(_ x: Int, _ y: Int, _ placement: Placement) -> Double {
        let u = Double(x) + 0.5 - placement.origin.x, v = Double(y) + 0.5 - placement.origin.y
        let long = (u / 150 + v / 100 - 1) / (1.0 / 22_500 + 1.0 / 10_000).squareRoot()
        return max(-u, -v, long)
    }

    /// How much the pixels wholly inside and wholly outside the selection changed, all channels summed; those its edge
    /// crosses, partly frozen, count in neither.
    private func change(_ result: [UInt8], from untouched: [UInt8], _ placement: Placement) -> (inside: Int, outside: Int) {
        var inside = 0, outside = 0
        for y in 0..<200 { for x in 0..<300 {
            let i = (y * 300 + x) * 4
            let difference = (0..<4).reduce(0) { $0 + abs(Int(result[i + $1]) - Int(untouched[i + $1])) }
            let distance = self.outside(x, y, placement)
            // Half a pixel's diagonal: a center that far from an edge has the whole pixel on its side.
            if distance <= -0.75 { inside += difference } else if distance >= 0.75 + placement.margin { outside += difference }
        } }
        return (inside, outside)
    }

    /// Out across the long edge, then on down the canvas.
    private func push(_ placement: Placement) -> [CGPoint] {
        let o = placement.origin
        return stride(from: 20.0, through: 140, by: 4).map { CGPoint(x: o.x + $0, y: o.y + 30) }
            + stride(from: 34.0, through: 120, by: 4).map { CGPoint(x: o.x + 140, y: o.y + $0) }
    }

    @Test(arguments: [false, true], Placement.allCases)
    func outsideTheSelectionStaysPut(gpu: Bool, placement: Placement) throws {
        if gpu, GPUCanvasRenderer.shared == nil { return }
        let image = try photo()
        let untouched = try bytes(image)
        let layer = ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "Photo"), origin: .zero)
        for mode in [LiquifyMode.push, .bloat] {
            var settings = BrushSettings()
            settings.diameter = 120
            settings.hardness = 0.3
            settings.opacity = 0.8
            settings.liquify = mode
            let canvas = CGSize(width: 300, height: 200)
            let stroke = try WarpStroke(layer: layer, image: image, transform: layer.transform, canvas: canvas, mode: .liquify,
                                        settings: settings, freeze: try selection(placement).clip(canvas: canvas), useGPU: gpu)
            #expect((stroke.gpu != nil) == gpu)
            if mode == .push {
                for point in push(placement) { stroke.append(point) }
            } else {
                // Swelling out from the middle of the long edge, where half the brush is frozen.
                stroke.append(CGPoint(x: placement.origin.x + 75, y: placement.origin.y + 50))
                for _ in 0..<40 { stroke.hold() }
            }
            let moved = change(try bytes(try #require(stroke.image)), from: untouched, placement)
            #expect(moved.outside == 0, "\(mode.rawValue), \(placement), GPU \(gpu): outside changed by \(moved.outside)")
            #expect(moved.inside > 50_000, "\(mode.rawValue), \(placement), GPU \(gpu): inside moved too little, \(moved.inside)")
        }
    }

    /// The same through the editor: with a selection, letting go of a Liquify stroke leaves the layer outside it as it
    /// was, and everything else as the stroke showed it, a soft edge included.
    @Test(arguments: Placement.allCases)
    func releasingKeepsTheOutsideAsItWas(placement: Placement) throws {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        let image = try photo()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.setSelection(selection(placement), name: "Select")
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.liquify = .push
        session.brushSettings.diameter = 120
        let points = push(placement)
        session.beginBrush(at: points[0])
        for point in points.dropFirst() { session.continueBrush(at: point) }
        let shown = try bytes(try #require(session.warpStroke?.image))
        session.finishBrushImmediately()
        let result = try bytes(try #require(session.activeLayer?.asset?.image))
        let moved = change(result, from: try bytes(image), placement)
        #expect(moved.outside == 0, "\(placement): outside the selection changed by \(moved.outside)")
        #expect(moved.inside > 50_000, "\(placement): inside it moved too little, \(moved.inside)")
        let worst = zip(result, shown).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        #expect(worst <= 1, "\(placement): the layer holds what the stroke showed, to within \(worst)")
    }
}

/// Liquify's other tools, on the GPU and the CPU: Twirl turns what's under the brush the way it says, Push Left moves it
/// to the left of the brush's way, and a pen pressing lightly moves it less.
@MainActor struct LiquifyToolTests {
    /// A dark picture with a bright dot at `dot`, or bright below `edge` if given.
    private func picture(dot: CGPoint? = nil, edge: CGFloat? = nil) throws -> CGImage {
        let context = try BrushRaster.context(width: 300, height: 200, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        if let dot { context.fillEllipse(in: CGRect(x: dot.x - 6, y: dot.y - 6, width: 12, height: 12)) }
        if let edge { context.fill(CGRect(x: 0, y: edge, width: 300, height: 200 - edge)) }
        return try #require(context.makeImage())
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: context.bytesPerRow * context.height))
    }

    private func stroke(_ image: CGImage, _ mode: LiquifyMode, gpu: Bool, pressureStrength: Bool = false) throws -> WarpStroke {
        let layer = ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "Picture"), origin: .zero)
        var settings = BrushSettings()
        settings.diameter = 120
        settings.hardness = 0.3
        settings.opacity = 0.8
        settings.liquify = mode
        settings.pressureOpacity = pressureStrength
        let stroke = try WarpStroke(layer: layer, image: image, transform: layer.transform, canvas: CGSize(width: 300, height: 200),
                                    mode: .liquify, settings: settings, useGPU: gpu)
        #expect((stroke.gpu != nil) == gpu)
        return stroke
    }

    /// Where the bright pixels are, on average.
    private func brightCenter(_ pixels: [UInt8]) -> CGPoint {
        var x = 0.0, y = 0.0, count = 0.0
        for row in 0..<200 { for column in 0..<300 where pixels[(row * 300 + column) * 4] > 128 {
            x += Double(column); y += Double(row); count += 1
        } }
        return CGPoint(x: x / max(1, count), y: y / max(1, count))
    }

    /// Held over a dot to the right of the brush's center, Twirl Clockwise carries it down (clockwise on screen, rows
    /// running down) and Counterclockwise up.
    @Test(arguments: [false, true], [LiquifyMode.twirlClockwise, .twirlCounterclockwise])
    func twirlTurnsTheWayItSays(gpu: Bool, mode: LiquifyMode) throws {
        if gpu, GPUCanvasRenderer.shared == nil { return }
        let image = try picture(dot: CGPoint(x: 180, y: 100))
        let stroke = try stroke(image, mode, gpu: gpu)
        stroke.append(CGPoint(x: 150, y: 100))
        for _ in 0..<30 { stroke.hold() }
        let moved = brightCenter(try bytes(try #require(stroke.image)))
        if mode == .twirlClockwise { #expect(moved.y > 108, "GPU \(gpu): the dot went to \(moved)") }
        else { #expect(moved.y < 92, "GPU \(gpu): the dot went to \(moved)") }
        #expect(moved.x < 180, "and round toward the center's side: \(moved)")
    }

    /// Dragged rightward along the edge of a bright lower half, Push Left pushes the bright part up, over the dark.
    @Test(arguments: [false, true])
    func pushLeftMovesToTheLeftOfTheWay(gpu: Bool) throws {
        if gpu, GPUCanvasRenderer.shared == nil { return }
        let image = try picture(edge: 100)
        let stroke = try stroke(image, .pushLeft, gpu: gpu)
        for x in stride(from: 60.0, through: 240, by: 3) { stroke.append(CGPoint(x: x, y: 100)) }
        let result = try bytes(try #require(stroke.image)), before = try bytes(image)
        // Just above the edge, along the middle of the stroke: dark before, bright now.
        let band = (110..<190).flatMap { x in (88..<98).map { y in (y * 300 + x) * 4 } }
        let now = band.map { Double(result[$0]) }.reduce(0, +) / Double(band.count)
        let was = band.map { Double(before[$0]) }.reduce(0, +) / Double(band.count)
        #expect(now > was + 60, "GPU \(gpu): above the edge went from \(was) to \(now)")
    }

    /// With pressure for Strength on, a light touch moves pixels much less than a full one.
    @Test(arguments: [false, true])
    func aLightTouchMovesLess(gpu: Bool) throws {
        if gpu, GPUCanvasRenderer.shared == nil { return }
        let image = try picture(edge: 100)
        let before = try bytes(image)
        func change(pressure: CGFloat) throws -> Int {
            let stroke = try stroke(image, .push, gpu: gpu, pressureStrength: true)
            for y in stride(from: 140.0, through: 60, by: -3) { stroke.append(CGPoint(x: 150, y: y), pressure: pressure) }
            return zip(try bytes(try #require(stroke.image)), before).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        }
        let light = try change(pressure: 0.25), full = try change(pressure: 1)
        #expect(Double(light) < Double(full) * 0.6, "GPU \(gpu): light \(light), full \(full)")
    }
}
