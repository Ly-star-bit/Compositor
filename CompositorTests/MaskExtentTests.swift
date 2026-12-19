import AppKit
import Testing
@testable import Compositor

/// What's drawn or adjusted behind a mask is worked out only where the mask lets anything through (`MaskExtent`): the
/// picture comes out the same, pixel for pixel, as when all of it was worked out over the whole canvas.
@MainActor
struct MaskExtentTests {
    /// A gray mask `width` × `height`, black but for `lit` (rects in its pixels, the first row at the top) at `value`.
    private func mask(_ width: Int, _ height: Int, lit: [CGRect], value: CGFloat = 1) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: value, alpha: 1)
        lit.forEach { context.fill($0) }
        return try #require(context.makeImage())
    }

    /// Noise over a gradient, so every pixel differs from its neighbors and anything out of place shows.
    private func photo(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 12345
        for y in 0..<height { for x in 0..<width {
            let i = y * context.bytesPerRow + x * 4
            for c in 0..<3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[i + c] = UInt8((x * 255 / width + y * 128 / height + Int(seed >> 26)) % 256)
            }
            bytes[i + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    /// The same at 16 bits, every pixel between the 8-bit steps: what a photo scaled up, or a RAW, holds.
    private func deepPhoto(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height, hdr: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        var seed: UInt32 = 54321
        for y in 0..<height { for x in 0..<width {
            let i = y * context.bytesPerRow / 2 + x * 4
            for c in 0..<3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                pixels[i + c] = UInt16((x * 65535 / width + y * 32768 / height + Int(seed >> 18)) % 65536)
            }
            pixels[i + 3] = 65535
        } }
        return try #require(context.makeImage())
    }

    private func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1e-9 && abs(a.minY - b.minY) < 1e-9 && abs(a.width - b.width) < 1e-9 && abs(a.height - b.height) < 1e-9
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let data = try #require(image.dataProvider?.data)
        return Array(UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: CFDataGetLength(data)))
    }

    @Test func theExtentIsWhatIsntBlack() throws {
        #expect(MaskExtent.extent(of: try mask(40, 30, lit: [])) == .zero)
        #expect(MaskExtent.extent(of: try mask(40, 30, lit: [CGRect(x: 10, y: 5, width: 1, height: 1)], value: 1.0 / 255)) ==
                CGRect(x: 10, y: 5, width: 1, height: 1), "the faintest gray counts")
        #expect(MaskExtent.extent(of: try mask(40, 30, lit: [CGRect(x: 3, y: 20, width: 5, height: 2), CGRect(x: 30, y: 4, width: 2, height: 1)])) ==
                CGRect(x: 3, y: 4, width: 29, height: 18))
        #expect(MaskExtent.extent(of: try mask(40, 30, lit: [CGRect(x: 0, y: 0, width: 40, height: 30)])) == CGRect(x: 0, y: 0, width: 40, height: 30))
        // A color image isn't read: all of it counts.
        #expect(MaskExtent.extent(of: try photo(20, 10)) == CGRect(x: 0, y: 0, width: 20, height: 10))
    }

    /// Placed as Core Graphics draws an image into a rect, its first row at the top of it (`maxY`), and grown by the
    /// margin a resampled edge can reach: four of the mask's pixels and four of those it is drawn into.
    @Test func theAreaIsWhereTheMaskIsDrawn() throws {
        let lit = try mask(40, 30, lit: [CGRect(x: 10, y: 0, width: 4, height: 3)])
        // Ten units to a mask pixel and one to a pixel drawn: 44 units round the lit columns 200–240 and rows 470–500.
        #expect(near(MaskExtent.area(of: lit, drawnIn: CGRect(x: 100, y: 200, width: 400, height: 300)),
                     CGRect(x: 156, y: 426, width: 128, height: 118)))
        // Drawn smaller than its pixels: a tenth of a unit to a mask pixel, half a unit to a pixel drawn, 2.4 units round
        // the lit columns 1–1.4 and rows 2.7–3. Past the rect too: a clip's edge at the mask's own would soften it twice.
        #expect(near(MaskExtent.area(of: lit, drawnIn: CGRect(x: 0, y: 0, width: 4, height: 3), unitsPerPixel: 0.5),
                     CGRect(x: -1.4, y: 0.3, width: 5.2, height: 5.1)))
        #expect(MaskExtent.area(of: try mask(40, 30, lit: []), drawnIn: CGRect(x: 0, y: 0, width: 400, height: 300)) == .zero)
    }

    /// A picture with something behind a mask of every kind the compositor has: color adjustments in Normal and in a
    /// blend mode, faded; one in a folder with a mask, one in a clipping stack; a blur (worked out whole, as before); pixel
    /// layers turned, flipped and scaled behind small masks, and one behind a mask placed apart from it.
    private func session(sixteenBit: Bool) throws -> EditorSession {
        let width = 300, height = 200
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let picture = try photo(width, height)
        if sixteenBit {
            session.insert(try DeepLayer.asset(try deepPhoto(width, height), name: "Photo"))
        } else {
            session.insert(ImportedImage(image: picture, thumbnail: picture, name: "Photo"))
        }
        let canvas = CGSize(width: width, height: height)
        var layers = try #require(session.document?.layers)
        let photo = try #require(layers.first)
        func masked(_ rects: [CGRect], placement: LayerTransform? = nil) throws -> LayerMask {
            LayerMask(asset: try LayerMask.asset(from: try mask(width / 2, height / 2, lit: rects)), placement: placement, isLinked: placement == nil)
        }
        func adjustment(_ kind: AdjustmentKind, _ name: String, mask rects: [CGRect], blend: LayerBlendMode = .normal,
                        opacity: Double = 1, parent: UUID? = nil, change: (inout LayerAdjustment) -> Void = { _ in }) throws -> ImageLayer {
            var layer = ImageLayer(name: name, blankSize: canvas)
            var settings = LayerAdjustment(kind: kind)
            change(&settings)
            layer.adjustment = settings
            layer.mask = try masked(rects)
            layer.blendMode = blend
            layer.opacity = opacity
            layer.parentID = parent
            return layer
        }
        let curves = try adjustment(.curves, "Curves", mask: [CGRect(x: 100, y: 60, width: 20, height: 12)]) {
            $0.curves.channels[0] = [CurvePoint(x: 0, y: 40), CurvePoint(x: 128, y: 180), CurvePoint(x: 255, y: 230)]
        }
        let luminosity = try adjustment(.curves, "Luminosity", mask: [CGRect(x: 10, y: 70, width: 30, height: 25)],
                                        blend: .luminosity, opacity: 0.35) {
            $0.curves.channels[0] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 100, y: 170), CurvePoint(x: 255, y: 255)]
        }
        let hue = try adjustment(.hsv, "Hue", mask: [CGRect(x: 60, y: 5, width: 40, height: 6)], opacity: 0.6) {
            $0.hue = 40; $0.saturation = 30
        }
        let blur = try adjustment(.gaussianBlur, "Blur", mask: [CGRect(x: 120, y: 80, width: 25, height: 15)]) { $0.blurRadius = 3 }
        // A folder with a mask of its own, holding an adjustment.
        var folder = ImageLayer(name: "Folder", blankSize: canvas)
        folder.isGroup = true
        folder.mask = LayerMask(asset: try LayerMask.asset(from: try mask(64, 40, lit: [CGRect(x: 0, y: 0, width: 50, height: 40)], value: 0.7)))
        let inFolder = try adjustment(.invert, "Inverted", mask: [CGRect(x: 30, y: 30, width: 12, height: 40)], opacity: 0.5, parent: folder.id)
        // Pixel layers: a color stretched over the canvas in Color blend, and the photo's piece turned and flipped.
        let solid = try MakeupPixels.solid(MakeupColor(0.9, 0.2, 0.4))
        var tint = ImageLayer(asset: ImportedImage(image: solid, thumbnail: solid, name: "Tint"), origin: .zero)
        tint.transform = LayerTransform(origin: .zero, size: canvas)
        tint.blendMode = .color
        tint.opacity = 0.55
        tint.mask = try masked([CGRect(x: 70, y: 40, width: 15, height: 10)], placement: LayerTransform(origin: .zero, size: canvas))
        let piece = try #require(picture.cropping(to: CGRect(x: 40, y: 30, width: 90, height: 60)))
        var turned = ImageLayer(asset: ImportedImage(image: piece, thumbnail: piece, name: "Turned"), origin: CGPoint(x: 150, y: 50))
        turned.transform.size = CGSize(width: 120, height: 80)
        turned.transform.rotation = 23
        turned.transform.flipX = true
        turned.mask = LayerMask(asset: try LayerMask.asset(from: try mask(90, 60, lit: [CGRect(x: 5, y: 40, width: 30, height: 12)])))
        // An adjustment clipped to the turned layer.
        var clipped = try adjustment(.curves, "Clipped", mask: [CGRect(x: 80, y: 30, width: 20, height: 30)]) {
            $0.curves.channels[0] = [CurvePoint(x: 0, y: 255), CurvePoint(x: 255, y: 0)]
        }
        clipped.maskSourceID = turned.id
        let look = try adjustment(.colorLookup, "Look", mask: [CGRect(x: 0, y: 0, width: 150, height: 100)], opacity: 0.8) {
            $0.colorLookSettings = ColorLookSettings()
        }
        layers = [photo, curves, luminosity, hue, blur, folder, inFolder, tint, turned, clipped, look]
        session.document?.layers = layers
        #expect((try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil)
        return session
    }

    /// `scale`: drawn at that many pixels to a document pixel, as the canvas is zoomed.
    private func composite(_ session: EditorSession, sixteenBit: Bool, scale: CGFloat = 1) throws -> CGImage {
        let document = try #require(session.document)
        let width = Int((CGFloat(document.width) * scale).rounded()), height = Int((CGFloat(document.height) * scale).rounded())
        let context = sixteenBit ? try DeepLayer.context(width: width, height: height, hdr: false)
                                 : try BrushRaster.context(width: width, height: height, mask: false)
        context.scaleBy(x: scale, y: scale)
        session.drawLiveComposite(document, in: context, sixteenBit: sixteenBit)
        return try #require(context.makeImage())
    }

    /// One case at a time: `MaskExtent.isEnabled` is the whole app's.
    @Test(.serialized, arguments: [false, true])
    func thePictureIsTheSameWithinMasks(sixteenBit: Bool) async throws {
        let session = try session(sixteenBit: sixteenBit)
        defer { MaskExtent.isEnabled = true }
        MaskExtent.isEnabled = false
        let whole = try composite(session, sixteenBit: sixteenBit)
        let exportedWhole = try await ImageExporter.shared.render(try #require(session.projectSnapshot()), sixteenBit: sixteenBit).image
        let zoomed = try [0.1, 0.35, 2].map { try composite(session, sixteenBit: sixteenBit, scale: $0) }
        MaskExtent.isEnabled = true
        let within = try composite(session, sixteenBit: sixteenBit)
        let exportedWithin = try await ImageExporter.shared.render(try #require(session.projectSnapshot()), sixteenBit: sixteenBit).image
        #expect(try bytes(within) == bytes(whole), "the composite, as Stamp Visible and Merge draw it")
        #expect(try bytes(exportedWithin) == bytes(exportedWhole), "the export")
        for (scale, before) in zip([0.1, 0.35, 2], zoomed) {
            #expect(try bytes(try composite(session, sixteenBit: sixteenBit, scale: scale)) == bytes(before), "drawn at \(scale)")
        }
        // And the retouch did something, so the comparison means something.
        let photo = try #require(session.document?.layers.first?.asset?.image)
        #expect(try bytes(exportedWithin) != bytes(photo))
    }

    /// Part of a 16-bit picture run through an 8-bit operation comes out as that part of the whole does: its rounding's
    /// dither is the whole picture's there.
    @Test func sixteenBitPartsRoundAsTheWholeDoes() throws {
        let width = 64, height = 40
        let deep = try DeepLayer.context(width: width, height: height, hdr: false)
        BrushRaster.draw(try deepPhoto(width, height), in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: deep)
        let source = try #require(deep.makeImage())
        var curves = CurvesSettings()
        curves.channels[0] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 60, y: 150), CurvePoint(x: 255, y: 255)]
        let whole = try DeepLayer.run(source) { try curves.apply($0) }
        let rect = CGRect(x: 13, y: 7, width: 30, height: 20)
        // The part copied out as an image of its own, as the compositor does.
        let copy = try DeepLayer.context(width: Int(rect.width), height: Int(rect.height), hdr: false)
        let from = try #require(deep.data), into = try #require(copy.data)
        for row in 0..<Int(rect.height) {
            memcpy(into + row * copy.bytesPerRow, from + (Int(rect.minY) + row) * deep.bytesPerRow + Int(rect.minX) * 8, Int(rect.width) * 8)
        }
        let part = try DeepLayer.run(try #require(copy.makeImage()), origin: (Int(rect.minX), Int(rect.minY))) { try curves.apply($0) }
        let expected = try #require(whole.cropping(to: rect))
        let a = try DeepLayer.context(width: part.width, height: part.height, hdr: false)
        let b = try DeepLayer.context(width: part.width, height: part.height, hdr: false)
        BrushRaster.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height), mask: false, context: a)
        BrushRaster.draw(expected, in: CGRect(x: 0, y: 0, width: part.width, height: part.height), mask: false, context: b)
        #expect(memcmp(try #require(a.data), try #require(b.data), a.bytesPerRow * part.height) == 0)
        // Without its origin, the dither falls elsewhere.
        let misplaced = try DeepLayer.run(try #require(copy.makeImage())) { try curves.apply($0) }
        let c = try DeepLayer.context(width: part.width, height: part.height, hdr: false)
        BrushRaster.draw(misplaced, in: CGRect(x: 0, y: 0, width: part.width, height: part.height), mask: false, context: c)
        #expect(memcmp(try #require(c.data), try #require(b.data), c.bytesPerRow * part.height) != 0)
    }
}
