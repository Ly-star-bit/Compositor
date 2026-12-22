import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// Adjustment layers written to a Photoshop file and read from one.
@MainActor
struct PSDAdjustmentLayerTests {
    private func bytes(_ hex: String) -> Data {
        let digits = Array(hex.utf8).filter { $0 != 0x20 && $0 != 0x0A }
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(decoding: digits[$0...($0 + 1)], as: UTF8.self), radix: 16)! })
    }

    private func image(_ width: Int, _ height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * context.bytesPerRow + x * 4
            (pixels[at], pixels[at + 1], pixels[at + 2]) = color(x, y)
            pixels[at + 3] = 255
        } }
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Picture")
    }

    private func mask(_ width: Int, _ height: Int, white: CGRect) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1); context.fill(white)
        return try #require(context.makeImage())
    }

    /// One of each kind Photoshop has, none at its starting point.
    private var everyKind: [LayerAdjustment] {
        var levels = LevelsSettings()
        levels.ranges[0] = LevelRange(black: 12, gamma: 1.35, white: 240, outputBlack: 5, outputWhite: 250)
        levels.ranges[3] = LevelRange(black: 0, gamma: 0.8, white: 200, outputBlack: 0, outputWhite: 255)
        var curves = CurvesSettings()
        curves.channels[0] = [CurvePoint(x: 0, y: 10), CurvePoint(x: 70, y: 60), CurvePoint(x: 190, y: 210), CurvePoint(x: 255, y: 255)]
        curves.channels[2] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 100), CurvePoint(x: 255, y: 240)]
        var hue = HueSaturationSettings(hue: -20, saturation: 15, lightness: 4)
        hue.adjustments[.blues] = RangeAdjustment(hue: 30, saturation: -40, lightness: 10)
        hue.bands[.blues] = HueBand(falloffStart: 190, rangeStart: 220, rangeEnd: 260, falloffEnd: 290)
        let colorBalance = ColorBalanceSettings(shadowCyanRed: -4, shadowMagentaGreen: 20, shadowYellowBlue: 31, midCyanRed: 10, midMagentaGreen: -9,
                                                midYellowBlue: 1, highlightCyanRed: -100, highlightMagentaGreen: 100, highlightYellowBlue: 7,
                                                preserveLuminosity: false)
        var gradient = GradientMapSettings(shadows: AdjustmentColor(red: 0.2, green: 0, blue: 0.4), highlights: AdjustmentColor(red: 1, green: 0.8, blue: 0.6))
        gradient.reversed = true
        return [LayerAdjustment(kind: .levels, levels: levels), LayerAdjustment(kind: .curves, curves: curves),
                LayerAdjustment(kind: .hsv, hsvSettings: hue),
                LayerAdjustment(kind: .hsv, hsvSettings: HueSaturationSettings(hue: 210, saturation: 45, lightness: -14, colorize: true)),
                LayerAdjustment(kind: .exposure, exposureSettings: ExposureSettings(exposure: -1.5, offset: 0.0625, gamma: 1.25)),
                LayerAdjustment(kind: .blackWhite, blackWhiteSettings: BlackWhiteSettings(reds: -30, yellows: 120, greens: 40, cyans: 60, blues: 20,
                                                                                          magentas: 80, tint: true, tintHue: 42, tintSaturation: 18)),
                LayerAdjustment(kind: .colorBalance, colorBalanceSettings: colorBalance), LayerAdjustment(kind: .invert),
                LayerAdjustment(kind: .gradientMap, gradientMapSettings: gradient)]
    }

    /// `document` as Export As writes it, opened again as File › Open does.
    private func roundTrip(_ session: EditorSession) async throws -> (opened: EditorSession, conversions: [PSDConversion], file: Data) {
        let written = try await ImageExporter.shared.psdData(try #require(session.projectSnapshot()))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).psd")
        try written.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let opened = EditorSession()
        var conversions: [PSDConversion] = []
        opened.confirmConversions = { conversions = $0; return true }
        await opened.importImages([url])
        #expect(opened.importError == nil)
        return (opened, conversions, written.data)
    }

    /// The largest difference between two pictures, in 8-bit levels.
    private func difference(_ a: CGImage, _ b: CGImage, sixteenBit: Bool = false) throws -> Double {
        let first = try PSDWriter.planes(of: a, sixteenBit: sixteenBit), second = try PSDWriter.planes(of: b, sixteenBit: sixteenBit)
        func value(_ plane: Data, _ at: Int) -> Double {
            sixteenBit ? Double(Int(plane[at * 2]) << 8 | Int(plane[at * 2 + 1])) / 257 : Double(plane[at])
        }
        return (0..<4).reduce(0) { largest, channel in
            (0..<(a.width * a.height)).reduce(largest) { max($0, abs(value(first[channel], $1) - value(second[channel], $1))) }
        }
    }

    /// Settings blocks from files Photoshop saved (the test files of psd-tools, MIT): read, and written again byte for byte.
    @Test func photoshopsOwnBytesComeBackOut() throws {
        let curves = bytes("""
            00 0001 00000007 0003 0000 0000 0060 0060 00ff 00ff 0003 0000 0000 0056 0080 00c0 00ff 0004 0000 0000 007a 0041 009f 00b4 00ff 00ff
            43727620 0004 00000003 0000 0003 0000 0000 0060 0060 00ff 00ff 0001 0003 0000 0000 0056 0080 00c0 00ff
            0002 0004 0000 0000 007a 0041 009f 00b4 00ff 00ff 00
            """)
        let hue = bytes("""
            0002 00 00 0000 0019 0000 ffef 0013 0004 013b 0159 000f 002d 0000 0000 0000 000f 002d 004b 0069 0000 0000 0000
            004b 0069 0087 00a5 0000 0000 0000 0087 00a5 00c3 00e1 0000 0000 0000 00c3 00e1 00ff 011d 0000 0000 0000
            00ff 011d 013b 0159 0000 0000 0000
            """)
        let samples = [("curv", curves), ("hue2", hue), ("expA", bytes("0001 4001eb85 3d9eb852 3fc28f5c 0000")),
                       ("blnc", bytes("fffc 0002 fffb 000a 0004 fff7 0001 fff7 fffd 01 00")), ("nvrt", Data())]
        for (key, data) in samples {
            let adjustment = try #require(PSDAdjustments.parse([key: data])?.adjustment, "\(key)")
            let written = try #require(PSDAdjustments.block(for: adjustment))
            #expect(written.key == key && written.data == data, "\(key)")
        }
        // What the numbers in them say.
        let read = try #require(PSDAdjustments.parse(["curv": curves])?.adjustment).curves
        #expect(read.channels[1] == [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 86), CurvePoint(x: 255, y: 192)])
        #expect(read.channels[3].count == 2 && read.channels[2].count == 4)
        let exposure = try #require(PSDAdjustments.parse(["expA": samples[2].1])?.adjustment).exposure
        #expect(abs(exposure.exposure - 2.03) < 0.001 && abs(exposure.offset - 0.0775) < 0.0001 && abs(exposure.gamma - 1.52) < 0.001)
        let balance = try #require(PSDAdjustments.parse(["blnc": samples[3].1])?.adjustment).colorBalance
        #expect(balance.shadowCyanRed == -4 && balance.midCyanRed == 10 && balance.highlightYellowBlue == -3 && balance.preserveLuminosity)
    }

    @Test func levelsAreLaidOutAsPhotoshopLaysThemOut() throws {
        let data = try #require(PSDAdjustments.block(for: everyKind[0])).data
        #expect(data.count == 632)
        #expect(data.prefix(12) == bytes("0002 000c 00f0 0005 00fa 0087"))
        // Blue is the fourth record; the rest are untouched, on to Photoshop's 62.
        #expect(data[32..<42] == bytes("0000 00c8 0000 00ff 0050"))
        #expect(data[42..<52] == bytes("0000 00ff 0000 00ff 0064"))
        #expect(data[292..<300] == bytes("4c766c73 0003 003e"))
    }

    @Test func everyKindComesBackWithItsSettings() throws {
        for adjustment in everyKind {
            let block = try #require(PSDAdjustments.block(for: adjustment))
            #expect(block.data.count % 4 == 0)
            let read = try #require(PSDAdjustments.parse([block.key: block.data])?.adjustment)
            #expect(read.kind == adjustment.kind && read.isValid)
            switch adjustment.kind {
            case .levels: #expect(read.levels.ranges == adjustment.levels.ranges)
            case .curves: #expect(read.curves.channels == adjustment.curves.channels)
            case .hsv:
                #expect(read.resolvedHSV.colorize == adjustment.resolvedHSV.colorize)
                #expect(read.resolvedHSV.adjustments[.master] == adjustment.resolvedHSV.adjustments[.master])
                if !read.resolvedHSV.colorize {
                    #expect(read.resolvedHSV.adjustments[.blues] == adjustment.resolvedHSV.adjustments[.blues])
                    #expect(read.resolvedHSV.bands[.blues] == adjustment.resolvedHSV.bands[.blues])
                }
            case .exposure: #expect(read.exposure == adjustment.exposure)
            case .blackWhite:
                let (a, b) = (read.blackWhite, adjustment.blackWhite)
                #expect([a.reds, a.yellows, a.greens, a.cyans, a.blues, a.magentas] == [b.reds, b.yellows, b.greens, b.cyans, b.blues, b.magentas])
                #expect(a.tint && abs(a.tintHue - b.tintHue) < 0.001 && abs(a.tintSaturation - b.tintSaturation) < 0.001)
            case .colorBalance: #expect(read.colorBalance == adjustment.colorBalance)
            case .gradientMap:
                let (a, b) = (read.gradientMap, adjustment.gradientMap)
                #expect(a.reversed && abs(a.shadows.blue - b.shadows.blue) < 0.0001 && abs(a.highlights.green - b.highlights.green) < 0.0001)
            default: break
            }
        }
    }

    /// A gradient map as Photoshop writes one, but for its name, and its smoothness, which only bends the colors between
    /// the ends (and the seed for a gradient of noise, which this isn't).
    @Test func aGradientMapIsLaidOutAsPhotoshopLaysItOut() throws {
        let data = photoshopGradient
        let adjustment = try #require(PSDAdjustments.parse(["grdm": data])?.adjustment)
        var written = try #require(PSDAdjustments.block(for: adjustment)).data
        #expect(written.prefix(4) == data.prefix(4) && written.count % 4 == 0)
        // Past the names: theirs is empty, "Compositor" is ten letters and an end.
        written = Data(written.dropFirst(8 + 22))
        var theirs = Data(data.dropFirst(8 + 2))
        #expect(theirs[66..<68] == bytes("1000") && written[66..<68] == bytes("0000"))
        theirs.replaceSubrange(66..<68, with: bytes("0000"))
        theirs.replaceSubrange(72..<76, with: written[72..<76])
        #expect(written == theirs)
    }

    /// Red to white, as Photoshop saved it, with the name taken out.
    private var photoshopGradient: Data {
        bytes("0001 00 00 00000001 0000 0002 00000000 00000032 0000 ffff 0000 0000 0000 0000 00001000 00000032 0000 ffff ffff ffff 0000 0000"
            + "0002 00000000 00000032 00ff 00001000 00000032 00ff 0002 1000 0020 0000 293a5138 0000 0001 00000800 0003"
            + "0000 0000 0000 0000 8000 8000 8000 8000 0000 0000")
    }

    /// Every kind in one file, with a mask, a clipping mask, a blend mode, an opacity, hidden, and in a folder: the same
    /// layers and the same picture come back, at 8 bits and at 16.
    @Test(arguments: [false, true]) func adjustmentLayersSurviveTheTrip(sixteenBit: Bool) async throws {
        let session = EditorSession()
        session.createDocument(width: 96, height: 64)
        session.insert(try image(96, 64) { (UInt8($0 * 2), UInt8($1 * 4), UInt8(255 - $0 * 2)) })
        if sixteenBit { session.convertLayers(toSixteenBit: true) }
        session.insert(try image(40, 40) { (UInt8($1 * 6), UInt8($0 * 6), 90) })
        var layers = try #require(session.document?.layers)
        layers[1].name = "Base"
        let base = layers[1]
        for (index, adjustment) in everyKind.enumerated() {
            var layer = ImageLayer(name: "Adjustment \(index)", blankSize: CGSize(width: 96, height: 64))
            layer.adjustment = adjustment
            layers.append(layer)
        }
        let first = layers.count - everyKind.count
        layers[first].maskSourceID = base.id
        layers[first + 1].mask = LayerMask(asset: try LayerMask.asset(from: mask(96, 64, white: CGRect(x: 10, y: 5, width: 50, height: 30))))
        layers[first + 2].opacity = 0.4
        layers[first + 3].blendMode = .multiply
        layers[first + 3].mask = LayerMask(asset: try LayerMask.asset(from: mask(96, 64, white: CGRect(x: 60, y: 0, width: 36, height: 64))), isEnabled: false)
        layers[first + 7].isVisible = false
        layers[first + 8].opacity = 0.2
        session.document?.layers = layers
        session.selectLayers([layers[first + 4].id, layers[first + 5].id], primary: layers[first + 5].id)
        session.groupSelectedLayers()
        let original = try #require(session.document?.layers)

        let (opened, conversions, file) = try await roundTrip(session)
        #expect(file[23] == (sixteenBit ? 16 : 8))
        let back = try #require(opened.document?.layers)
        #expect(Set(back.map(\.name)) == Set(original.map(\.name)) && back.count == original.count)
        for now in back {
            let before = try #require(original.first { $0.name == now.name })
            #expect(now.adjustment?.kind == before.adjustment?.kind && now.isVisible == before.isVisible && now.blendMode == before.blendMode)
            #expect(abs(now.opacity - before.opacity) < 0.003 && now.mask?.isEnabled == before.mask?.isEnabled)
            #expect((now.maskSourceID == nil) == (before.maskSourceID == nil) && (now.parentID == nil) == (before.parentID == nil))
        }
        #expect(back.first { $0.name == "Adjustment 0" }?.maskSourceID == back.first { $0.name == "Base" }?.id)
        #expect(!conversions.contains { $0.message.contains("skipped") })
        // The same picture, but for the opacity's 255 steps and the tint's rounding.
        let before = try await ImageExporter.shared.render(try #require(session.projectSnapshot()), sixteenBit: sixteenBit).image
        let after = try await ImageExporter.shared.render(try #require(opened.projectSnapshot()), sixteenBit: sixteenBit).image
        let largest = try difference(before, after, sixteenBit: sixteenBit)
        #expect(largest <= 2, "largest difference \(largest)")
        // And the flattened picture in the file, which other apps show, is that one too.
        let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
        let flattened = try difference(before, #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), sixteenBit: sixteenBit)
        #expect(flattened <= 2, "largest difference \(flattened)")
    }

    /// A range turned inside out is the range of all the other hues in Photoshop's file, and looks as it did.
    @Test func anInvertedRangeIsWrittenAsTheHuesOutsideIt() async throws {
        let session = EditorSession()
        session.createDocument(width: 360, height: 4)
        session.insert(try image(360, 4) { x, _ in bright(Double(x)) })
        var settings = HueSaturationSettings(hue: 0, saturation: -80, lightness: 0, range: .greens)
        settings.invertRange = true
        var layer = ImageLayer(name: "Hue", blankSize: CGSize(width: 360, height: 4))
        layer.adjustment = LayerAdjustment(kind: .hsv, hsvSettings: settings)
        session.document?.layers.append(layer)
        let opened = try await roundTrip(session).opened
        let back = try #require(opened.document?.layers.last?.adjustment?.resolvedHSV)
        #expect(back.bands[.greens] == HueBand(falloffStart: 135, rangeStart: 165, rangeEnd: 75, falloffEnd: 105) && !back.invertRange)
        let largest = try difference(await ImageExporter.shared.render(try #require(session.projectSnapshot())).image,
                                     await ImageExporter.shared.render(try #require(opened.projectSnapshot())).image)
        #expect(largest <= 1, "largest difference \(largest)")
    }

    @Test func aCurveWithMorePointsThanPhotoshopTakesIsFollowedClosely() throws {
        var curves = CurvesSettings()
        curves.channels[0] = (0..<32).map { CurvePoint(x: Double($0) * 255 / 31, y: 127.5 + 120 * sin(Double($0) / 8)) }
        #expect(curves.isValid)
        let block = try #require(PSDAdjustments.block(for: LayerAdjustment(kind: .curves, curves: curves)))
        let read = try #require(PSDAdjustments.parse([block.key: block.data])?.adjustment).curves
        #expect(read.channels[0].count == 19)
        #expect((0...255).allSatisfy { abs(read.value(Double($0), channel: 0) - curves.value(Double($0), channel: 0)) < 4 })
    }

    /// What can't be held is said and left out, never bent into something near it.
    @Test func whatCompositorCannotHoldIsReported() throws {
        // Photoshop's own gradient map of two colors, then with its first stop moved, and with a see-through end.
        var gradient = photoshopGradient
        let settings = try #require(PSDAdjustments.parse(["grdm": gradient])?.adjustment).gradientMap
        #expect(settings.shadows == AdjustmentColor(red: 1, green: 0, blue: 0) && settings.highlights == AdjustmentColor(red: 1, green: 1, blue: 1))
        let two = "Only a gradient map of two solid colors, one at each end, is supported, so this layer was skipped."
        gradient[14] = 2
        let moved = try #require(PSDAdjustments.parse(["grdm": gradient]))
        #expect(moved.adjustment == nil && moved.note == String(localized: String.LocalizationValue(two)))
        gradient[14] = 0
        gradient[63] = 128
        #expect(PSDAdjustments.parse(["grdm": gradient])?.adjustment == nil)
        let drawn = try #require(PSDAdjustments.parse(["curv": bytes("01 0001 00000001") + Data(0...255)]))
        #expect(drawn.adjustment == nil && drawn.note != nil)
        // Cut short, or numbers that aren't: skipped, never half read.
        for adjustment in everyKind where adjustment.kind != .invert {
            let block = try #require(PSDAdjustments.block(for: adjustment))
            #expect(PSDAdjustments.parse([block.key: block.data.prefix(9)])?.adjustment == nil, "\(block.key)")
        }
        #expect(PSDAdjustments.parse(["expA": bytes("0001 7fc00000 00000000 3f800000 0000")])?.adjustment?.isValid != false)
    }

    /// The reader says which layer it skipped, and opens the rest.
    @Test func aSkippedLayerIsNamedInTheReport() throws {
        var record = PSDRecord(id: UUID(), name: "Rainbow")
        record.kind = .adjustment
        record.adjustmentNote = "Why"
        let built = try PSDDocumentBuilder.makeImport(PSDDocument(width: 10, height: 10, resolution: 72, layers: [record]))
        #expect(built.layers.isEmpty && built.conversions.count == 1)
        #expect(built.conversions.first?.layerName == "Rainbow" && built.conversions.first?.message == "Why")
    }

    @Test func theReportSaysWhichMayLookDifferent() throws {
        var straight = CurvesSettings()
        straight.channels[0] = [CurvePoint(x: 0, y: 20), CurvePoint(x: 255, y: 230)]
        var steep = CurvesSettings()
        steep.channels[0] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 60, y: 200), CurvePoint(x: 200, y: 210), CurvePoint(x: 255, y: 255)]
        #expect(PSDAdjustments.looksTheSame(LayerAdjustment(kind: .curves, curves: straight)))
        #expect(!PSDAdjustments.looksTheSame(LayerAdjustment(kind: .curves, curves: steep)))

        // As the pictures Photoshop flattened have it: an offset looks the same, a gamma over 1 doesn't.
        #expect(PSDAdjustments.looksTheSame(LayerAdjustment(kind: .exposure, exposureSettings: ExposureSettings(exposure: -1.82, offset: 0.12, gamma: 1))))
        #expect(!PSDAdjustments.looksTheSame(LayerAdjustment(kind: .exposure, exposureSettings: ExposureSettings(exposure: 1.25, offset: 0, gamma: 1.52))))

        let session = EditorSession()
        session.createDocument(width: 20, height: 20)
        session.insert(try image(20, 20) { _, _ in (10, 20, 30) })
        for (name, adjustment) in [("Plain", LayerAdjustment(kind: .levels)), ("Steep", LayerAdjustment(kind: .curves, curves: steep)),
                                   ("Soft", LayerAdjustment(kind: .gaussianBlur))] {
            var layer = ImageLayer(name: name, blankSize: CGSize(width: 20, height: 20))
            layer.adjustment = adjustment
            session.document?.layers.append(layer)
        }
        let snapshot = try #require(session.projectSnapshot())
        #expect(PSDWriter.notes(for: snapshot) == [PSDWriter.Note(layerName: "Soft", change: .adjustmentLeftOut),
                                                   PSDWriter.Note(layerName: "Steep", change: .adjustmentMayDiffer)])
        #expect(PSDWriter.notes(for: snapshot, keepsAdjustments: false).map(\.change) == Array(repeating: .adjustmentLeftOut, count: 3))
    }

    /// With the box in Export As off, no adjustment layer is written, and the flattened picture still shows them.
    @Test func leavingThemOutLeavesThePictureAlone() async throws {
        let session = EditorSession()
        session.createDocument(width: 30, height: 20)
        session.insert(try image(30, 20) { _, _ in (10, 200, 30) })
        session.addAdjustment(.invert, opensEditor: false)
        let snapshot = try #require(session.projectSnapshot())
        let kept = try await ImageExporter.shared.psdData(snapshot), left = try await ImageExporter.shared.psdData(snapshot, keepsAdjustments: false)
        #expect(try PSDReader.read(kept.data).layers.count == 2 && PSDReader.read(left.data).layers.count == 1)
        for written in [kept, left] {
            let planes = try PSDWriter.planes(of: written.preview, sixteenBit: false)
            #expect(planes[0][0] == 245 && planes[1][0] == 55 && planes[2][0] == 225)
        }
    }

    /// A mask painted all black in Photoshop holds no pixels, only the black round them: what it is on stays hidden,
    /// an adjustment, a picture or a folder.
    @Test func aMaskThatHidesEverythingStillDoes() async throws {
        let session = EditorSession()
        session.createDocument(width: 30, height: 20)
        for name in ["Below", "Picture", "Inside"] {
            session.insert(try image(30, 20) { _, _ in (10, 200, 30) })
            let index = try #require(session.document?.layers.indices.last)
            session.document?.layers[index].name = name
        }
        session.groupSelectedLayers()
        session.addAdjustment(.invert, opensEditor: false)
        var layers = try #require(session.document?.layers)
        let hides = LayerMask(asset: try LayerMask.asset(from: mask(30, 20, white: .zero)))
        for index in layers.indices where layers[index].name == "Picture" || layers[index].isGroup || layers[index].adjustment != nil {
            layers[index].mask = hides
        }
        session.document?.layers = layers
        var data = try await ImageExporter.shared.psdData(try #require(session.projectSnapshot())).data
        // The masks as this app writes them, over the whole layer, made the empty ones Photoshop writes.
        var emptied = 0
        for outside in ["00", "ff"] {
            while let written = data.range(of: bytes("00000014 00000000 00000000 00000014 0000001e \(outside) 00")) {
                data.replaceSubrange(written, with: bytes("00000014 00000000 00000000 00000000 00000000 00 00"))
                emptied += 1
            }
        }
        #expect(emptied == 3)
        let built = try PSDDocumentBuilder.makeImport(PSDReader.read(data))
        let hidden = built.layers.filter { $0.mask != nil }
        #expect(hidden.count == 3 && built.layers.first { $0.name == "Below" }?.mask == nil)
        for layer in hidden {
            let mask = try #require(layer.mask?.asset.image)
            #expect(mask.width == 30 && mask.height == 20 && MaskExtent.extent(of: mask).isEmpty, "\(layer.name)")
        }
    }

    /// An adjustment behind a vector mask keeps to it, through the pixels Photoshop made of it (flag 8 on the mask).
    @Test func anAdjustmentBehindAVectorMaskKeepsToIt() async throws {
        let session = EditorSession()
        session.createDocument(width: 30, height: 20)
        session.insert(try image(30, 20) { _, _ in (10, 200, 30) })
        session.addAdjustment(.invert, opensEditor: false)
        let index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: mask(30, 20, white: CGRect(x: 0, y: 0, width: 12, height: 20))))
        var data = try await ImageExporter.shared.psdData(try #require(session.projectSnapshot())).data
        let written = try #require(data.range(of: bytes("00000014 00000000 00000000 00000014 0000001e 00 00")))
        data[written.upperBound - 1] = 8
        let built = try PSDDocumentBuilder.makeImport(PSDReader.read(data))
        let mask = try #require(built.layers.last?.mask?.asset.image)
        #expect(MaskExtent.extent(of: mask) == CGRect(x: 0, y: 0, width: 12, height: 20))
    }

    /// A mask that was unlinked and moved, or made for a photo smaller than the canvas, goes out where it lies.
    @Test func aMaskWithAPlaceOfItsOwnKeepsIt() async throws {
        let session = EditorSession()
        session.createDocument(width: 60, height: 40)
        session.insert(try image(60, 40) { x, y in (UInt8(40 + x), UInt8(60 + y), 90) })
        session.addAdjustment(.invert)
        let index = try #require(session.document?.layers.indices.last)
        let half = try mask(20, 20, white: CGRect(x: 0, y: 0, width: 10, height: 20))
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: half),
            placement: LayerTransform(origin: CGPoint(x: 30, y: 10), size: CGSize(width: 20, height: 20)), isLinked: false)
        let before = try SnapshotCompositor.composite(try #require(session.projectSnapshot()))
        let opened = try await roundTrip(session).opened
        let after = try SnapshotCompositor.composite(try #require(opened.projectSnapshot()))
        #expect(try difference(before, after) < 1)
    }

    /// The full, bright color of a hue.
    private func bright(_ degrees: Double) -> (UInt8, UInt8, UInt8) {
        let sector = degrees / 60, second = 1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1)
        let parts: (Double, Double, Double) = switch Int(sector) {
        case 0: (1, second, 0)
        case 1: (second, 1, 0)
        case 2: (0, 1, second)
        case 3: (0, second, 1)
        case 4: (second, 0, 1)
        default: (1, 0, second)
        }
        return (UInt8(parts.0 * 255), UInt8(parts.1 * 255), UInt8(parts.2 * 255))
    }
}
