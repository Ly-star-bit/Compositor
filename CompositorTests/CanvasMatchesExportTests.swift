import AppKit
import CoreImage
import ImageIO
import Testing
@testable import Compositor

/// What the canvas shows against what an export of the document holds, a pixel of one for a pixel of the other.
@Suite(.serialized) @MainActor struct CanvasMatchesExportTests {
    private static let width = 480, height = 360

    /// A picture with an edge, a bright round light and a fine pattern, lit at its border too.
    private func photo(_ width: Int = Self.width, _ height: Int = Self.height) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * context.bytesPerRow + x * 4, fine = (x / 3 + y / 5) % 4 * 6
            let lit = hypot(Double(x) - 330, Double(y) - 120) < 32 || x < 14 || y > height - 10
            pixels[at] = lit ? 250 : UInt8(70 + x * 90 / width + fine)
            pixels[at + 1] = lit ? 244 : UInt8(60 + y * 110 / height + fine)
            pixels[at + 2] = lit ? 230 : x > width / 2 ? 150 : 70
            pixels[at + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    private func session(_ width: Int = Self.width, _ height: Int = Self.height, hdr: Bool = false) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        session.insert(hdr ? try bright(photo(width, height)) : ImportedImage(image: try photo(width, height), thumbnail: try photo(48, 36), name: "Photo"))
        return session
    }

    /// `image` as an HDR layer, a patch of it up to about four times as bright as white.
    private func bright(_ image: CGImage, opaque: Bool = true) throws -> ImportedImage {
        let context = try DeepLayer.context(width: image.width, height: image.height, hdr: true)
        if opaque { BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context) }
        context.setBlendMode(.plusLighter)
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [2, 1.5, 1, 1])))
        context.fill(CGRect(x: 60, y: 90, width: 120, height: 90))
        let asset = try DeepLayer.wideAsset(try #require(context.makeImage()), name: "Bright")
        #expect(asset.isHDR)
        return asset
    }

    private func adjust(_ session: EditorSession, _ kind: AdjustmentKind, clipped: Bool = false, _ change: (inout LayerAdjustment) -> Void = { _ in }) throws {
        session.addAdjustment(kind, opensEditor: false)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment)
        change(&adjustment)
        session.updateAdjustment(id, value: adjustment)
        if clipped { session.toggleClippingMask(id); #expect(session.activeLayer?.maskSourceID != nil) }
    }

    /// The GPU's canvas at a screen's `scale`, one of its pixels to one of the document's, or as many as `zoom` makes of
    /// them, averaged back to the document's size; nil when it left it to the CPU. There is room around the page, whose corner,
    /// zoomed, lies between pixels, as it does in most windows.
    private func canvas(_ session: EditorSession, scale: CGFloat, zoom: CGFloat = 1) async throws -> [UInt8]? {
        let canvas = CanvasView(session: session), document = CGSize(width: Self.width, height: Self.height)
        let room: CGFloat = zoom == 1 ? 80 : 81
        let page = CGRect(x: room / 2, y: room / 2, width: document.width * zoom, height: document.height * zoom)
        let size = CGSize(width: page.width + room, height: page.height + room)
        canvas.frame = CGRect(x: 0, y: 0, width: size.width / scale, height: size.height / scale)
        let window = CanvasWindow(canvas, scale: scale)
        defer { _ = window }
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: document)
        session.zoom(to: zoom)
        for _ in 0..<600 {
            canvas.synchronizeDisplay()
            _ = canvas.gpuFrame(size: size)
            if canvas.adjustmentsSettled { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let corner = session.viewport.viewPoint(from: .zero, documentSize: document)
        #expect(hypot(corner.x * scale - page.minX, corner.y * scale - page.minY) < 0.001, "the page is where it's looked for")
        guard let frame = canvas.gpuFrame(size: size) else { return nil }
        let renderer = try #require(GPUCanvasRenderer.shared)
        let upright = frame.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
        let shown = try #require(renderer.context.createCGImage(upright, from: zoom == 1 ? page : CGRect(origin: .zero, size: size),
                                                                format: .RGBA8, colorSpace: renderer.space))
        guard zoom != 1 else { return try bytes(shown) }
        let sized = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        sized.interpolationQuality = .high
        BrushRaster.draw(shown, in: CGRect(x: -page.minX / zoom, y: -page.minY / zoom, width: size.width / zoom, height: size.height / zoom),
                        mask: false, context: sized)
        return try bytes(try #require(sized.makeImage()))
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        #expect(image.width == Self.width && image.height == Self.height)
        let context = try BrushRaster.copy(image), data = try #require(context.data), row = image.width * 4
        return (0..<image.height).flatMap { [UInt8](UnsafeRawBufferPointer(start: data + $0 * context.bytesPerRow, count: row)) }
    }

    /// The share of 6 × 6 blocks, in percent, whose mean color is more than 6 levels apart, and how far the worst is. The
    /// canvas's outermost pixels, which its edge line is drawn over, are left out.
    private func apart(_ a: [UInt8], _ b: [UInt8]) -> (share: Double, worst: Int) {
        var blocks = 0, far = 0, worst = 0
        for top in stride(from: 1, to: Self.height - 7, by: 6) { for left in stride(from: 1, to: Self.width - 7, by: 6) {
            var most = 0
            for channel in 0..<3 {
                var difference = 0
                for y in top..<top + 6 { for x in left..<left + 6 {
                    let at = (y * Self.width + x) * 4 + channel
                    difference += Int(a[at]) - Int(b[at])
                } }
                most = max(most, abs(difference) / 36)
            }
            blocks += 1; far += most > 6 ? 1 : 0; worst = max(worst, most)
        } }
        return (Double(far) / Double(blocks) * 100, worst)
    }

    private func expectSame(_ session: EditorSession, _ name: String, scales: [CGFloat] = [1, 2], share: Double = 0.5, worst: Int = 12) async throws {
        let export = try bytes(try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
        for scale in scales {
            guard let shown = try await canvas(session, scale: scale) else { Issue.record("\(name): drawn by the CPU"); continue }
            let off = apart(shown, export)
            #expect(off.share <= share && off.worst <= worst, "\(name) at \(scale)x: \(off.share)% of it, \(off.worst) levels at worst")
        }
    }

    /// An adjustment clipped to a photo works on it as one over it does: these drew nothing, or left the canvas to the CPU.
    @Test(arguments: [AdjustmentKind.vignette, .tonalContrast, .grain, .addNoise, .reduceNoise, .bloomGlow, .rgbSplit]) func clippedToAPhoto(_ kind: AdjustmentKind) async throws {
        for (hdr, clipped) in [(false, true), (false, false), (true, true), (true, false)] {
            let session = try session(hdr: hdr)
            try adjust(session, kind, clipped: clipped) { $0.filterLayer.vignette = VignetteLayerSettings(FilterSettings()); $0.grain.amount = 60 }
            try await expectSame(session, "\(kind) \(hdr) \(clipped)")
        }
    }

    /// Light comes only from what's on the canvas, whatever a larger photo has past its edges.
    @Test(arguments: [0.0, 60]) func bloomOfAPhotoLargerThanTheCanvas(_ threshold: Double) async throws {
        let session = try session(720, 540)
        try adjust(session, .bloomGlow) { $0.filterLayer.bloomAmount = 80; $0.filterLayer.bloomThreshold = threshold }
        try await expectSame(session, "bloom \(threshold)")
    }

    @Test func lightSourcesOnTheCanvas() async throws {
        for (width, height, hdr) in [(Self.width, Self.height, false), (720, 540, false), (Self.width, Self.height, true)] {
            for clipped in [false, true] {
                let session = try session(width, height, hdr: hdr)
                try adjust(session, .bloomGlow, clipped: clipped) {
                    $0.filterLayer.bloomStyle = .lights; $0.filterLayer.bloomThreshold = 60; $0.filterLayer.bloomAmount = 80
                }
                try await expectSame(session, "lights \(width) \(hdr) \(clipped)")
            }
        }
    }

    /// The photo's edge at the canvas's is carried on past it, with no color fanned out of the clear.
    @Test(arguments: [false, true]) func splitAtTheCanvassEdge(_ radial: Bool) async throws {
        for (width, height) in [(Self.width, Self.height), (720, 540)] {
            for blur in [0.0, 14] {
                let session = try session(width, height)
                try adjust(session, .rgbSplit) { $0.filterLayer.rgbSplitRadial = radial; $0.filterLayer.rgbSplitDistance = 16; $0.filterLayer.rgbSplitBlur = blur
                    $0.filterLayer.rgbSplitReach = 300 }
                try await expectSame(session, "split \(radial) \(width) \(blur)")
            }
        }
    }

    /// Zoomed out and in, over a photo that reaches past the canvas, whose corner lies between pixels.
    @Test(arguments: [AdjustmentKind.vignette, .tonalContrast, .bloomGlow, .rgbSplit], [0.5, 1.5]) func atOtherZooms(_ kind: AdjustmentKind, _ zoom: CGFloat) async throws {
        for clipped in [false, true] {
            let session = try session(720, 540)
            try adjust(session, kind, clipped: clipped) { $0.filterLayer.rgbSplitDistance = 24 }
            let export = try bytes(try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
            let shown = try #require(try await canvas(session, scale: 1, zoom: zoom), "\(kind): drawn by the CPU")
            let off = apart(shown, export)
            #expect(off.share <= 0.5 && off.worst <= 12, "\(kind) at \(zoom), clipped \(clipped): \(off)")
        }
    }

    /// Adjustments over a photo brighter than white work on all of its light in an export, as they do on the canvas.
    @Test(arguments: [AdjustmentKind.exposure, .curves, .levels, .hsv, .bloomGlow, .lensEffects, .gaussianBlur, .invert, .rgbSplit])
    func adjustmentsOverBrightLight(_ kind: AdjustmentKind) async throws {
        let session = try session(hdr: true)
        try adjust(session, kind) {
            $0.exposure.exposure = -2
            $0.curves.channels[0] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 90), CurvePoint(x: 255, y: 170)]
            $0.levels.ranges[0].outputWhite = 170
            $0.gaussianRadius = 9
        }
        try await expectSame(session, "hdr \(kind)")
    }

    /// A layer over the adjustments, or with none over it, shows and exports as before, cut off at white from the start:
    /// what is half as strong over a dark one is half white, however bright the light was.
    @Test func brightLightNothingRecolors() async throws {
        let session = try session(hdr: true)
        try adjust(session, .exposure) { $0.exposure.exposure = -2 }
        session.insert(try bright(photo(), opaque: false))
        session.setLayerOpacity(0.5)
        session.finishOpacityEdit()
        #expect(SnapshotCompositor.brightLayers(try #require(session.projectSnapshot())).others.count == 1)
        try await expectSame(session, "nothing over it")
        // With no adjustment at all, an export is what it always was.
        session.selectLayer(session.document?.layers[1].id)
        session.deleteActiveLayer()
        let snapshot = try #require(session.projectSnapshot())
        #expect(session.document?.layers.count == 2 && SnapshotCompositor.brightLayers(snapshot).recolored.isEmpty)
        for deep in [false, true] {
            let made = try await ImageExporter.shared.render(snapshot, sixteenBit: deep).image
            #expect(try Self.stored(made) == Self.stored(try SnapshotCompositor.composite(snapshot, sixteenBit: deep)))
        }
    }

    private static func stored(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data as Data?) }

    /// Every way out has the picture on the canvas: 16 bits a channel, a Photoshop file's whole picture, Quick Look, Copy
    /// Merged and a batch's or a preset's files.
    @Test func everyWayOutHasTheCanvassPicture() async throws {
        let session = try session(hdr: true)
        try adjust(session, .exposure) { $0.exposure.exposure = -2 }
        let shown = try #require(try await canvas(session, scale: 1)), at = (130 * Self.width + 120) * 4
        #expect(shown[at] > 200 && shown[at + 1] < 253, "under the exposure, the light is within white again: \(shown[at..<at + 3])")
        func expect(_ image: CGImage, _ name: String) throws {
            let off = apart(shown, try bytes(image))
            #expect(off.share == 0 && off.worst <= 2, "\(name): \(off)")
        }
        let snapshot = try #require(session.projectSnapshot())
        let formats: [ExportSettings] = [ExportFormat.png, .jpeg, .webp].map { ExportSettings(format: $0) } + [{ var deep = ExportSettings(format: .png); deep.sixteenBit = true; return deep }()]
        let rasters = try await ImageExporter.shared.rasters(snapshot, for: formats)
        #expect(rasters.deepRaster?.image.bitsPerComponent == 16)
        for settings in formats {
            let data = try await ImageExporter.shared.file(settings, from: rasters).data
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.bitsPerComponent == (settings.sixteenBit ? 16 : 8))
            let off = apart(shown, try bytes(image))
            #expect(off.share < 1, "\(settings.format) \(settings.sixteenBit): \(off)")
        }
        try expect(try await ImageExporter.shared.psdData(snapshot).preview, "Photoshop")
        try expect(try #require(try session.renderMergedPixels()).image, "Copy Merged")
        let look = try #require(await ImageExporter.shared.quickLookImages(snapshot)), source = try #require(CGImageSourceCreateWithData(look.preview as CFData, nil))
        #expect(apart(shown, try bytes(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))).share < 1)
    }
}
