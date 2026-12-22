import AppKit
import Testing
@testable import Compositor

/// A Camera Raw layer in what is composited away from the canvas (exports, merges, Stamp Visible, thumbnails): worked out
/// over the whole picture, so it comes out the same however many strips the rest is drawn in, and as the filter does it.
@MainActor struct CameraRawLayerRenderingTests {
    enum Depth: String, CaseIterable { case eight, sixteen, hdr }
    nonisolated static let width = 420, height = 300

    /// One grade for each thing Camera Raw reads from the whole picture or from around a pixel, and one of all of them.
    nonisolated static let grades: [(name: String, raw: CameraRawSettings)] = {
        func make(_ name: String, _ change: (inout CameraRawSettings) -> Void) -> (String, CameraRawSettings) {
            var raw = CameraRawSettings()
            change(&raw)
            return (name, raw)
        }
        return [
            make("contrast and highlights") { $0.contrast = 60; $0.highlights = -70 },
            make("shadows") { $0.shadows = 80 },
            make("texture and clarity") { $0.texture = 50; $0.clarity = 60 },
            make("dehaze and glow") { $0.dehaze = 45; $0.glow = 60; $0.glowSpread = 40 },
            make("vignette") { $0.vignetteAmount = -70; $0.exposure = 0.4 },
            make("grain") { $0.grainAmount = 60 },
            make("noise and sharpening") { $0.detail.noiseLuminance = 50; $0.detail.noiseColor = 40; $0.detail.sharpenAmount = 80 },
            make("optics") { $0.optics.distortion = 40; $0.optics.vignetteAmount = 50; $0.optics.removeChromaticAberration = true },
            make("point color") { $0.mixer.points = [CameraRawPointColor(hue: 200, saturation: 0.6, luminance: 0.5, hueShift: 60)]; $0.curve.refineSaturation = 30 },
            make("everything") {
                $0 = CameraRawLayerTests.everything()
                $0.contrast = 30; $0.highlights = -40; $0.shadows = 50; $0.clarity = 30; $0.texture = 20; $0.dehaze = 20; $0.grainAmount = 30
                $0.optics.distortion = -20
            },
        ]
    }()

    /// Ramps and hard edges that differ in every channel, dark on one side and light on the other, see-through in parts
    /// when `soft`.
    static func picture(_ width: Int = width, _ height: Int = height, soft: Bool = false) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let alpha = soft ? min(255, max(0, Int(hypot(Double(x - width / 2) / Double(width), Double(y - height / 2) / Double(height)) * -900) + 430)) : 255
            let light = 30 + x * 190 / width, patch = (x / 23 + y / 17) % 3 == 0 ? 35 : 0, i = y * context.bytesPerRow + x * 4
            bytes[i] = UInt8(min(255, light + patch) * alpha / 255)
            bytes[i + 1] = UInt8((y * 255 / height) * alpha / 255)
            bytes[i + 2] = UInt8(min(255, 40 + (x * 7 + y * 5) % 90 + patch) * alpha / 255)
            bytes[i + 3] = UInt8(alpha)
        } }
        return try #require(context.makeImage())
    }

    static func imported(_ picture: CGImage, _ name: String) -> ImportedImage { ImportedImage(image: picture, thumbnail: picture, name: name) }

    static func session(_ depth: Depth = .eight, _ picture: CGImage? = nil) throws -> EditorSession {
        let session = EditorSession(), photo = try picture ?? Self.picture()
        session.createDocument(width: photo.width, height: photo.height)
        if depth == .hdr {
            let context = try DeepLayer.context(width: photo.width, height: photo.height, hdr: true)
            BrushRaster.draw(photo, in: CGRect(x: 0, y: 0, width: photo.width, height: photo.height), mask: false, context: context)
            context.setFillColor(try #require(CGColor(colorSpace: DeepLayer.hdrSpace, components: [2.5, 1.7, 1.2, 1])))
            context.fill(CGRect(x: 40, y: 30, width: 60, height: 70))
            session.insert(try DeepLayer.wideAsset(try #require(context.makeImage()), name: "Photo"))
        } else {
            session.insert(imported(photo, "Photo"))
            if depth == .sixteen { session.convertLayers(toSixteenBit: true) }
        }
        return session
    }

    @discardableResult
    static func addRaw(_ raw: CameraRawSettings, to session: EditorSession, seed: UInt32 = 7) throws -> UUID {
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let id = try #require(session.activeLayerID)
        try change(session) { $0.adjustment?.cameraRaw = raw; $0.adjustment?.noiseSeed = seed }
        return id
    }

    static func change(_ session: EditorSession, _ id: UUID? = nil, _ body: (inout ImageLayer) throws -> Void) throws {
        let index = try #require(session.document?.layers.firstIndex { $0.id == id ?? session.activeLayerID })
        var layer = try #require(session.document?.layers[index])
        try body(&layer)
        session.document?.layers[index] = layer
    }

    /// White at the top to black at the bottom, over four fifths of the width.
    static func mask(_ width: Int, _ height: Int) throws -> LayerMask {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        for row in 0..<height {
            context.setFillColor(gray: CGFloat(row) / CGFloat(height - 1), alpha: 1)
            context.fill(CGRect(x: 0, y: row, width: width * 4 / 5, height: 1))
        }
        return LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
    }

    static func bytes(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data) as Data }

    static func composite(_ session: EditorSession, _ depth: Depth, region: CGRect? = nil, strips: Int? = nil) throws -> CGImage {
        try SnapshotCompositor.composite(try #require(session.projectSnapshot()), region: region, sixteenBit: depth != .eight, hdr: depth == .hdr, strips: strips)
    }

    /// The farthest any channel of the two pictures lies apart, in 8-bit levels.
    static func apart(_ a: CGImage, _ b: CGImage) throws -> (worst: Int, mean: Double) {
        let (a, b) = (try BrushRaster.copy(a), try BrushRaster.copy(b))
        #expect(a.width == b.width && a.height == b.height)
        var worst = 0, sum = 0
        for y in 0..<a.height {
            let p = a.data!.assumingMemoryBound(to: UInt8.self) + y * a.bytesPerRow, q = b.data!.assumingMemoryBound(to: UInt8.self) + y * b.bytesPerRow
            for i in 0..<a.width * 4 { let d = abs(Int(p[i]) - Int(q[i])); worst = max(worst, d); sum += d }
        }
        return (worst, Double(sum) / Double(a.width * a.height * 4))
    }

    /// The layer over one picture is the filter on that picture, to the byte, at each depth.
    @Test(arguments: Depth.allCases) func theLayerIsTheFilter(_ depth: Depth) throws {
        for (name, raw) in Self.grades {
            let session = try Self.session(depth), before = try Self.composite(session, depth)
            try Self.addRaw(raw, to: session)
            let graded = try Self.composite(session, depth)
            let filter = try raw.asLayer.apply(before, seed: 7, sixteenBit: depth != .eight)
            #expect(try Self.bytes(graded) == Self.bytes(filter), "\(depth.rawValue) \(name)")
            #expect(try Self.bytes(graded) != Self.bytes(before), "\(name) changes something")
        }
    }

    /// Any number of strips, and any part of the picture, against the picture drawn whole.
    private func expectStripsMatch(_ session: EditorSession, _ depth: Depth, _ what: String) throws {
        let whole = try Self.composite(session, depth, strips: 1), all = try Self.bytes(whole)
        for strips in [2, 5, 13] {
            #expect(try Self.bytes(Self.composite(session, depth, strips: strips)) == all, "\(depth.rawValue) \(what), \(strips) strips")
        }
        let region = CGRect(x: 61, y: 47, width: 170, height: 120)
        let part = try Self.composite(session, depth, region: region, strips: 4)
        let cut = depth == .eight ? try BrushRaster.context(width: 170, height: 120, mask: false) : try DeepLayer.context(width: 170, height: 120, hdr: depth == .hdr)
        BrushRaster.draw(try #require(whole.cropping(to: region)), in: CGRect(x: 0, y: 0, width: 170, height: 120), mask: false, context: cut)
        #expect(try Self.bytes(part) == Self.bytes(try #require(cut.makeImage())), "\(depth.rawValue) \(what), part of it")
        // The canvas's own drawing, at the document's size.
        if depth == .eight {
            let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
            session.drawLiveComposite(try #require(session.document), in: context)
            #expect(try Self.bytes(try #require(context.makeImage())) == all, "\(what), as the Core Graphics canvas draws it")
        }
    }

    @Test(arguments: Depth.allCases) func stripsComeOutAsTheWholeDoes(_ depth: Depth) throws {
        for (name, raw) in Self.grades {
            let session = try Self.session(depth)
            session.insert(Self.imported(try Self.picture(150, 120, soft: true), "Patch"))
            try Self.change(session) { $0.transform.origin = CGPoint(x: 31.5, y: 20); $0.transform.rotation = 9; $0.blendMode = .multiply }
            try Self.addRaw(raw, to: session)
            try Self.change(session) { $0.opacity = 0.7; $0.mask = try Self.mask(60, 40) }
            session.insert(Self.imported(try Self.picture(130, 90, soft: true), "Above"))
            try Self.change(session) { $0.transform.origin = CGPoint(x: 210, y: 140); $0.opacity = 0.8 }
            session.addAdjustment(.levels, opensEditor: false)
            try Self.change(session) { $0.adjustment?.levels.ranges[0].gamma = 1.3 }
            try expectStripsMatch(session, depth, name)
        }
    }

    /// In a folder with a mask and an opacity, clipped to a layer that reaches past the canvas, in a blend mode, and one
    /// over another.
    @Test(arguments: Depth.allCases) func stripsStackAsTheWholeDoes(_ depth: Depth) throws {
        let raw = Self.grades.last!.raw
        let session = try Self.session(depth)
        session.insert(Self.imported(try Self.picture(260, 200, soft: true), "Base"))
        try Self.change(session) { $0.transform.origin = CGPoint(x: -40, y: 60); $0.mask = try Self.mask(80, 50); $0.opacity = 0.9 }
        let clipped = try Self.addRaw(raw, to: session)
        session.toggleClippingMask(clipped)
        #expect(session.activeLayer?.maskSourceID != nil)
        try expectStripsMatch(session, depth, "clipped")
        session.insert(Self.imported(try Self.picture(100, 80), "Clipped above"))
        session.toggleClippingMask(try #require(session.activeLayerID))
        try expectStripsMatch(session, depth, "clipped, under another")
        for mode in [LayerBlendMode.softLight, .luminosity, .linearDodge] {
            try Self.change(session, clipped) { $0.blendMode = mode; $0.opacity = 0.6 }
            try expectStripsMatch(session, depth, "clipped in \(mode.rawValue)")
        }
        let whole = try Self.addRaw(Self.grades[0].raw, to: session)
        #expect(session.document?.layers.first { $0.id == whole }?.maskSourceID == nil)
        session.groupSelectedLayers()
        let folder = try #require(session.document?.layers.first { $0.isGroup }?.id)
        try Self.change(session, folder) { $0.opacity = 0.6; $0.mask = try Self.mask(50, 30) }
        try expectStripsMatch(session, depth, "one in a folder over another")
        try Self.change(session, whole) { $0.blendMode = .overlay }
        try expectStripsMatch(session, depth, "in Overlay")
    }

    /// Clipped, it grades the layer as the filter would: by that layer's own pixels and size, wherever it lies and however
    /// much of it the canvas, its mask or its opacity hides.
    @Test(arguments: Depth.allCases) func clippedItGradesTheLayerAlone(_ depth: Depth) throws {
        for soft in [false, true] {
            let patch = try Self.picture(260, 200, soft: soft)
            for (name, raw) in Self.grades {
                func made(_ change: (EditorSession) throws -> Void) throws -> CGImage {
                    let session = try Self.session(depth)
                    session.insert(Self.imported(patch, "Patch"))
                    if depth != .eight { session.convertLayers(toSixteenBit: true) }
                    try Self.change(session) { $0.transform.origin = CGPoint(x: -40, y: 60); $0.opacity = 0.7; $0.mask = try Self.mask(260, 200) }
                    try change(session)
                    return try Self.composite(session, depth)
                }
                let layer = try made { session in
                    try Self.addRaw(raw, to: session)
                    session.toggleClippingMask(try #require(session.activeLayerID))
                }
                let filtered = try made { session in
                    try Self.change(session) {
                        let asset = try #require($0.asset)
                        if let deep = asset.deep {
                            $0.asset = try DeepLayer.asset(try raw.asLayer.apply(deep, seed: 7, sixteenBit: true), name: "Patch")
                        } else {
                            $0.asset = Self.imported(try raw.asLayer.apply(asset.image, seed: 7), "Patch")
                        }
                    }
                }
                // Optics bends a layer's edges in with it; a layer over it leaves them where they are.
                if raw.optics.movesPixels { continue }
                let apart = try Self.apart(layer, filtered)
                print("clipped against filtered, \(depth.rawValue)\(soft ? " soft" : "") \(name): \(apart)")
                // Half floats divided by a soft edge's coverage round a little more, and sharpening reads its neighbors.
                #expect(apart.worst <= (depth == .hdr ? 4 : 2) && apart.mean < 0.05, "\(depth.rawValue)\(soft ? " soft" : "") \(name): \(apart)")
            }
        }
    }
}
