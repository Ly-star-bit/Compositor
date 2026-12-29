import AppKit
import Metal
import Testing
@testable import Compositor

/// Camera Raw's quick pictures through a selection and under the clipping warnings, against the filter's own: `PixelAdjust.blend` and
/// `CameraRawScope.overlay` are the reference.
@Suite(.serialized) nonisolated struct CameraRawQuickSelectionTests {
    typealias Chain = MetalCameraRawChain
    typealias Chains = CameraRawChainTests
    static let hasGPU = MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) == true

    enum Edge: CaseIterable, Sendable { case hard, antialiased, feathered }
    /// An ellipse off the middle of a picture this size, so nothing upside down or mirrored passes for it.
    static func clip(_ edge: Edge, _ width: Int, _ height: Int) throws -> SelectionClip {
        let frame = CGRect(x: Double(width) * 0.12, y: Double(height) * 0.2, width: Double(width) * 0.5, height: Double(height) * 0.72)
        return try DocumentSelection(path: CGPath(ellipseIn: frame, transform: nil), antialiased: edge != .hard, feather: edge == .feathered ? 12 : 0)
            .clip(canvas: CGSize(width: width, height: height))
    }

    // MARK: How much is selected

    /// On the photo's own pixels it is what the filter blends by; for a small copy the average of those, whole to the photo's edges.
    @Test(arguments: Edge.allCases) func theCoverageIsTheFilters(edge: Edge) throws {
        let (width, height) = (603, 401), clip = try Self.clip(edge, width, height)
        let made = try CameraRawCoverage(clip, width: width, height: height, mapping: .identity)
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        func filled(_ light: CGFloat) throws -> CGImage {
            context.setFillColor(CGColor(srgbRed: light, green: light, blue: light, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return try #require(context.makeImage())
        }
        // White through it over black: its own values.
        let black = try filled(0), white = try filled(1)
        let blended = try PixelAdjust.blend(white, over: black, through: clip, pixelToDocument: .identity, isMask: false)
        let levels = try Chains.levels(blended)
        #expect(made.values.count == width * height)
        #expect(made.values.indices.allSatisfy { abs(Float(made.values[$0]) - levels[$0 * 4]) <= 1 })
        #expect(Set(made.values).count > (edge == .hard ? 1 : 8) && made.values.contains(0) && made.values.contains(255))
        for (across, down) in [(301, 200), (151, 101), (402, 267)] {
            let small = try made.reduced(to: across, down), all = try CameraRawCoverage(filling: width, height).reduced(to: across, down)
            #expect(all.values.allSatisfy { $0 == 255 })
            var worst = 0.0
            // As far as making it small reads around a pixel. Where all of that is alike, so is the pixel.
            let reach = 3 * width / across + 3
            for y in stride(from: 0, to: down, by: 5) { for x in stride(from: 0, to: across, by: 3) {
                let columns = max(0, x * width / across - reach)..<min(width, (x + 1) * width / across + reach + 1)
                let rows = max(0, y * height / down - reach)..<min(height, (y + 1) * height / down + reach + 1)
                let one = made.values[rows.lowerBound * width + columns.lowerBound]
                guard one == 0 || one == 255, rows.allSatisfy({ row in columns.allSatisfy { made.values[row * width + $0] == one } }) else { continue }
                worst = max(worst, abs(Double(small.values[y * across + x]) - Double(one)))
            } }
            let mean = small.values.reduce(0.0) { $0 + Double($1) } / Double(across * down), before = made.values.reduce(0.0) { $0 + Double($1) } / Double(width * height)
            #expect(worst == 0 && abs(mean - before) < 0.5, "\(across) x \(down): \(worst), \(mean) for \(before)")
        }
    }
    /// Nothing selected on the canvas: none of it.
    @Test func anEmptySelectionCoversNothing() throws {
        let made = try CameraRawCoverage(SelectionClip(rect: .zero, coverage: nil), width: 90, height: 70, mapping: .identity)
        #expect(made.values.allSatisfy { $0 == 0 })
    }

    // MARK: The chain against the filter

    private static func job(_ image: CGImage, _ settings: CameraRawSettings, _ clip: SelectionClip?) -> FilterJob {
        var all = FilterSettings()
        all.cameraRaw = settings
        var job = FilterJob(kind: .cameraRaw, image: image, settings: all, scale: 1, selection: clip, mapping: .identity, seed: 7)
        job.cameraRawBrightness = CameraRawTables.brightness(of: image)
        return job
    }
    static let grades: [(String, @Sendable (inout CameraRawSettings) -> Void)] = [
        ("a portrait's grade", { $0.exposure = 0.3; $0.temperature = 14; $0.shadows = 30; $0.clarity = 20; $0.detail.sharpenAmount = 40 }),
        ("Distortion", { $0.exposure = 0.6; $0.optics.distortion = -40 }), ("Geometry", { $0.exposure = 0.6; $0.geometry.rotate = 9 }),
    ]

    /// Inside the selection the grade, across its edge as much of it as the filter's own blend leaves, and outside the photo to the
    /// byte: as it was before a lens or Geometry moved it. A part is a piece of the whole.
    @Test(.enabled(if: hasGPU), arguments: Edge.allCases) func aSelectionIsKeptTo(edge: Edge) async throws {
        let chain = try #require(Chain.shared)
        for opaque in [false, true] {
            let image = try Chains.ramps(603, 401, deep: false, opaque: opaque), clip = try Self.clip(edge, image.width, image.height)
            let coverage = try CameraRawCoverage(clip, width: image.width, height: image.height, mapping: .identity)
            let chosen = try chain.selection(coverage, of: image), before = try Chains.levels(image)
            for (name, set) in Self.grades {
                var settings = CameraRawSettings()
                set(&settings)
                let job = Self.job(image, settings, clip), wanted = try Chains.levels(PixelFilter.run(job))
                let source = try chain.source(image, deep: false, for: settings), known = try #require(job.cameraRawBrightness)
                func made(_ part: Chain.Region? = nil) throws -> CGImage {
                    let picture = try chain.picture(settings, of: source, brightness: known, scale: 1, seed: 7, part: part, selection: chosen)
                    #expect(picture.unpainted == nil && picture.region == part ?? Chain.Region(x: 0, y: 0, width: image.width, height: image.height))
                    return picture.image
                }
                let whole = try Chains.levels(made()), apart = Chains.difference(whole, wanted, width: image.width)
                #expect(apart.share <= 0.2 && apart.mean < 0.02, "\(name), \(edge): \(apart)")
                #expect(Chains.difference(whole, before, width: image.width).mean > 1, "\(name) shows")
                var outside = 0, wrong = 0
                for (index, value) in coverage.values.enumerated() where value == 0 {
                    outside += 1
                    if (0..<4).contains(where: { whole[index * 4 + $0] != before[index * 4 + $0] }) { wrong += 1 }
                }
                #expect(outside > 100_000 && wrong == 0, "\(name), \(edge): \(wrong) of \(outside) outside are changed")
                // Across the edge on every side but one.
                let part = Chain.Region(x: 61, y: 47, width: 251, height: 203), piece = try Chains.levels(made(part))
                let cut = Chains.difference(piece, try Chains.levels(made(), part), width: part.width)
                #expect(cut.share <= 0.05 && cut.largest <= 3, "\(name), \(edge), a part: \(cut)")
            }
        }
    }

    /// The warnings are painted as `CameraRawScope.overlay` paints them, over the grade kept to the selection, so also outside it; the
    /// picture without them comes along only where it's asked for.
    @Test(.enabled(if: hasGPU), arguments: [(true, false), (false, true), (true, true)]) func theWarningsArePaintedOver(shadows: Bool, highlights: Bool) async throws {
        let chain = try #require(Chain.shared), paint = CameraRawClipPaint(shadows: shadows, highlights: highlights)
        var settings = CameraRawSettings()
        (settings.exposure, settings.contrast) = (1.2, 60)
        for selected in [false, true] {
            let image = try Chains.ramps(603, 401, deep: false), clip = selected ? try Self.clip(.feathered, image.width, image.height) : nil
            let source = try chain.source(image, deep: false, for: settings), known = CameraRawTables.brightness(of: image)
            let chosen = try clip.map { try chain.selection(CameraRawCoverage($0, width: image.width, height: image.height, mapping: .identity), of: image) }
            func made(_ paint: CameraRawClipPaint, _ part: Chain.Region? = nil, keeps: Bool = false) throws -> Chain.Picture {
                try chain.picture(settings, of: source, brightness: known, scale: 1, seed: 7, part: part, selection: chosen, paint: paint, keepsUnpainted: keeps)
            }
            let plain = try made(CameraRawClipPaint()).image, painted = try made(paint, keeps: true), levels = try Chains.levels(painted.image)
            #expect(try Chains.levels(#require(painted.unpainted)) == Chains.levels(plain))
            let wanted = try Chains.levels(CameraRawScope.overlay(plain, shadows: shadows, highlights: highlights))
            #expect(Chains.difference(levels, wanted, width: image.width).largest <= 1)
            #expect(try Chains.difference(levels, Chains.levels(plain), width: image.width).mean > 1, "some of it is clipped")
            #expect(try made(paint).unpainted == nil && Chains.levels(made(paint).image) == levels)
            let part = Chain.Region(x: 61, y: 47, width: 251, height: 203)
            #expect(Chains.difference(try Chains.levels(made(paint, part).image), try Chains.levels(CameraRawScope.overlay(made(CameraRawClipPaint(), part).image, shadows: shadows, highlights: highlights)),
                                      width: part.width).largest <= 1)
        }
    }

    /// A small copy of the photo, for a view of all of it, is kept to the same selection: the filter's own picture seen that small, and
    /// around the selection the small copy itself.
    @Test(.enabled(if: hasGPU), arguments: [CameraRawQuickPreviews.Size.halved(1), .reduced(0.6)])
    func aSmallCopyIsKeptToItToo(size: CameraRawQuickPreviews.Size) async throws {
        let renderer = try #require(await GPUCanvasRenderer.shared), (width, height) = (1400, 1000)
        let context = try BrushRaster.context(width: width, height: height, mask: false), pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let p = pixels + y * context.bytesPerRow + x * 4
            (p[0], p[1], p[2], p[3]) = (UInt8(40 + x * 120 / width), UInt8(50 + y * 100 / height), 90, 255)
        } }
        let photo = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.exposure = 0.8
        let job = Self.job(photo, settings, try Self.clip(.feathered, width, height)), quick = CameraRawQuickPreviews()
        quick.prepare(job, size, smoothing: renderer)
        let made = try #require(quick.make(job, size, shown: 1, isHeld: true, canvas: renderer)).image
        let level = if case .halved(let level) = size { level } else { Int?.none }
        func small(_ image: CGImage) throws -> [Float] { try Chains.levels(#require(renderer.smaller(image, width: made.width, height: made.height, level: level))) }
        let levels = try Chains.levels(made), apart = try Chains.difference(levels, small(PixelFilter.run(job)), width: made.width), before = try small(photo)
        #expect(made.width < width && apart.mean < 0.4 && apart.largest <= 4, "\(apart)")
        #expect(levels.prefix(made.width * 4 * 20) == before.prefix(made.width * 4 * 20), "above it")
        #expect(Chains.difference(levels, before, width: made.width).mean > 3)
    }

    /// A selection of another photo isn't drawn through.
    @Test(.enabled(if: hasGPU)) func anotherPhotosSelectionIsRefused() async throws {
        let photo = try Chains.Photo(), other = try Chains.ramps(300, 200, deep: false)
        let chosen = try photo.chain.selection(CameraRawCoverage(filling: 300, 200), of: other)
        #expect(throws: Chain.Failure.unsupported) { try photo.chain.selection(CameraRawCoverage(filling: 30, 20), of: other) }
        #expect(throws: Chain.Failure.unsupported) {
            try photo.chain.picture(CameraRawSettings(), of: photo.source, brightness: photo.known, scale: 1, seed: 7, selection: chosen)
        }
    }
}

/// The same in the panel: which way each picture is made, what the canvas shows while a slider is held, and that whatever is read or kept
/// is the filter's own.
@MainActor struct CameraRawQuickSelectionPanelTests {
    typealias Made = CameraRawLayerRenderingTests
    static let size = (width: 1400, height: 1000)
    private var hasGPU: Bool { MetalCameraRawChain.shared != nil && GPUCanvasRenderer.shared != nil }

    private func shot(_ canvas: CanvasView) throws -> CGImage {
        let renderer = try #require(GPUCanvasRenderer.shared), frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
        return try #require(renderer.context.createCGImage(frame, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space))
    }
    private struct Open { let session: EditorSession, edit: FilterEdit, canvas: CanvasView, window: NSWindow }
    /// The photo, with a feathered ellipse in its middle selected or a Camera Raw layer over it, and the panel open.
    private func opened(selected: Bool, layer: Bool = false, zoom: CGFloat = 1) async throws -> Open {
        let session = try Made.session(.eight, Made.picture(Self.size.width, Self.size.height))
        if layer { try Made.addRaw(Made.grades[0].raw, to: session) }
        if selected {
            let ellipse = CGPath(ellipseIn: CGRect(x: 500, y: 380, width: 330, height: 260), transform: nil)
            session.document?.selection = DocumentSelection(path: ellipse, antialiased: true, feather: 8)
        }
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 420)
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.zoom(to: zoom)
        canvas.synchronizeDisplay()
        _ = try shot(canvas)
        if layer {
            let id = try #require(session.activeLayerID)
            session.adjustmentEditingID = id
            await session.beginAdjustmentEditing(id)
        } else {
            session.beginFilter(.cameraRaw)
        }
        let edit = try #require(session.filterEdit)
        edit.quick.worksInPartsAbove = 1_000_000
        edit.restsAfter = .seconds(600)
        for _ in 0..<2000 where !edit.quick.handles(Made.grades[0].raw, width: 100, height: 100) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(edit.quick.handles(Made.grades[0].raw, width: 100, height: 100))
        try await wait(edit)
        _ = try shot(canvas)
        return Open(session: session, edit: edit, canvas: canvas, window: window)
    }
    private func wait(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(2)) }
    }
    private func rest(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil || edit.showsQuick { try await Task.sleep(for: .milliseconds(2)) }
    }
    private func press(_ edit: FilterEdit) { edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true) }
    private func letGo(_ edit: FilterEdit) { edit.curveEditor.isTyping(false) }
    private func change(_ session: EditorSession, _ body: (inout CameraRawSettings) -> Void) throws {
        var settings = try #require(session.filterEdit).settings
        body(&settings.cameraRaw)
        session.updateFilter(settings, preview: true)
    }
    /// What the filter makes of the settings, kept to the selection.
    private func exact(_ edit: FilterEdit) throws -> CGImage {
        try PixelFilter.run(FilterJob(kind: .cameraRaw, image: edit.original.image, settings: edit.renderSettings(), scale: 1,
                                      selection: edit.selection, mapping: edit.mapping, seed: edit.seed))
    }
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let copy = try BrushRaster.copy(image), at = try #require(copy.data).assumingMemoryBound(to: UInt8.self) + y * copy.bytesPerRow + x * 4
        return (0..<3).map { at[$0] }
    }

    struct Way: CustomTestStringConvertible, Sendable {
        let name: String
        var selected = false, layer = false, warns = false, zoom: CGFloat = 1
        var testDescription: String { name }
    }
    nonisolated static let ways = [
        Way(name: "a selection, zoomed in", selected: true), Way(name: "a selection, all in view", selected: true, zoom: 0.4),
        Way(name: "warnings, zoomed in", warns: true), Way(name: "warnings, all in view", warns: true, zoom: 0.4),
        Way(name: "both, zoomed in", selected: true, warns: true), Way(name: "both, all in view", selected: true, warns: true, zoom: 0.4),
        Way(name: "a layer with warnings, zoomed in", layer: true, warns: true), Way(name: "a layer with warnings, all in view", layer: true, warns: true, zoom: 0.4),
    ]

    /// Held, each step is a quick picture, close to what shows once the slider is let go; the same step said again makes none. Then the
    /// filter's own is there, to the byte, with nothing painted in what is counted and read. And OK keeps that.
    @Test(arguments: ways) func aHeldSliderIsQuick(way: Way) async throws {
        guard hasGPU else { return }
        let open = try await opened(selected: way.selected, layer: way.layer, zoom: way.zoom), session = open.session, edit = open.edit
        let isPart = way.zoom == 1, paint = CameraRawClipPaint(shadows: way.warns, highlights: way.warns)
        (edit.showsShadowClipping, edit.showsHighlightClipping) = (way.warns, way.warns)
        try change(session) { _ in }
        try await rest(edit)
        let start = try shot(open.canvas), last = try #require(edit.lastWholePreview).image
        press(edit)
        for exposure in [0.6, 1.0, 1.4] {
            try change(session) { $0.exposure = exposure; $0.contrast = 50; $0.clarity = 20 }
            #expect(edit.isQuickUnderWay)
            // As every point the pointer moves inside the same value says it again.
            try change(session) { _ in }
            #expect(edit.pending == nil)
            try await wait(edit)
            #expect(edit.showsQuick && (edit.livePart != nil) == isPart && edit.wholePreview == nil && edit.isPainted == way.warns)
            try change(session) { _ in }
            #expect(edit.previewTask == nil && edit.pending == nil)
        }
        #expect(edit.lastWholePreview?.image === last, "what is read is still the filter's")
        if isPart { #expect(edit.livePart?.paint == paint) } else { #expect((edit.unpaintedPreview != nil) == way.warns && edit.preparedPaint == paint) }
        let held = try shot(open.canvas), counted = try #require(edit.cameraRawScope)
        // Drawing it asks for nothing more.
        try await Task.sleep(for: .milliseconds(30))
        #expect(!edit.isQuickUnderWay && edit.pending == nil)
        #expect(try Made.apart(start, held).mean > 0.3, "it shows")

        letGo(edit)
        try await rest(edit)
        let shown = try shot(open.canvas), apart = try Made.apart(held, shown), whole = try #require(edit.preparedPreview), wanted = try exact(edit)
        print("\(way.name): held against let go, \(apart)")
        #expect(apart.mean < 1.5)
        #expect(try Made.bytes(edit.unpaintedPreview ?? whole) == Made.bytes(wanted) && (edit.unpaintedPreview != nil) == way.warns)
        #expect(try Made.bytes(whole) == Made.bytes(CameraRawScope.overlay(wanted, shadows: way.warns, highlights: way.warns)))
        let exactly = try #require(edit.cameraRawScope)
        #expect(abs(counted.highlightClipping - exactly.highlightClipping) < 0.06 && abs(counted.shadowClipping - exactly.shadowClipping) < 0.06)
        if way.warns { #expect(try Made.apart(shown, start).worst > 60) }
        if way.layer { session.cancelFilter(); return }
        // OK in the middle of the next drag.
        press(edit)
        try change(session) { $0.exposure = 0.9 }
        try await wait(edit)
        #expect(edit.showsQuick)
        let result = try Made.bytes(exact(edit))
        await session.commitFilter()
        #expect(try Made.bytes(#require(session.activeLayer?.asset?.image)) == result)
    }

    /// Around a selection the canvas stays as it was while a slider is held, and as the filter's own picture then has it.
    @Test(arguments: [1, 0.4]) func aroundASelectionNothingMoves(zoom: CGFloat) async throws {
        guard hasGPU else { return }
        let open = try await opened(selected: true, zoom: zoom), edit = open.edit, before = try shot(open.canvas)
        press(edit)
        try change(open.session) { $0.exposure = 2; $0.optics.distortion = 30 }
        try await wait(edit)
        let held = try shot(open.canvas)
        #expect(edit.showsQuick)
        for (x, y) in [(20, 20), (580, 20), (20, 400), (580, 400)] {
            let (now, then) = (try pixel(held, x, y), try pixel(before, x, y))
            #expect(zip(now, then).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "\(x), \(y): \(now) for \(then)")
        }
        // The ellipse's middle, off the canvas's own by as much as it is off the photo's.
        let middle = (300 + Int(-35 * zoom), 210 + Int(10 * zoom)), (now, then) = (try pixel(held, middle.0, middle.1), try pixel(before, middle.0, middle.1))
        #expect(zip(now, then).contains { abs(Int($0) - Int($1)) > 15 }, "\(now) for \(then)")
        letGo(edit)
        open.session.cancelFilter()
    }

    /// A warning switched on, or off again, over settings that stay: another picture, soon and then the filter's own, and no more once
    /// it's there. A layer's OK in the middle of a drag leaves no paint standing in for the layer.
    @Test(arguments: [false, true]) func aWarningSwitchedIsAnotherPicture(layer: Bool) async throws {
        guard hasGPU else { return }
        let open = try await opened(selected: false, layer: layer), session = open.session, edit = open.edit
        // Bright enough for something to be clipped.
        try change(session) { $0.exposure = 1.5; $0.highlights = 0 }
        try await rest(edit)
        let plain = try Made.bytes(#require(edit.wholePreview))
        for isOn in [true, false] {
            edit.showsHighlightClipping = isOn
            try change(session) { _ in }
            #expect(edit.isQuickUnderWay)
            try await rest(edit)
            #expect(edit.isPainted == isOn && edit.preparedPaint == CameraRawClipPaint(highlights: isOn))
            #expect(try (Made.bytes(#require(edit.wholePreview)) == plain) == !isOn)
        }
        edit.showsHighlightClipping = true
        press(edit)
        try change(session) { $0.exposure = 2 }
        try await wait(edit)
        #expect(edit.livePart?.paint.highlights == true && !edit.preparedIsQuick)
        let id = session.adjustmentEditingID
        await session.commitFilter()
        guard layer, let id else { return }
        for _ in 0..<600 where !session.cameraRawPictures.isSettled { _ = try shot(open.canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(try Made.bytes(#require(session.cameraRawPictures.standing(id)).image) == Made.bytes(Made.composite(session, .eight)))
    }
}
