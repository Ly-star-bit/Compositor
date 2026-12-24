import AppKit
import Testing
@testable import Compositor

/// Each face retouched at its own size: whose a point is, how the sizes go over into each other, faces turned aside, and
/// people told from pictures of people.
@MainActor struct FaceSizesTests {
    nonisolated static func place(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> FacePlace {
        FacePlace(box: CGRect(x: x - width / 2, y: y - width / 2, width: width, height: width))
    }

    @Test func aPointIsThePersonsItLiesOn() {
        // A large face, a small one beside it at the same height, and a child's before the large one's chest.
        let faces = [Self.place(500, 400, 300), Self.place(900, 400, 60), Self.place(560, 900, 150)]
        func owner(_ x: Float, _ y: Float) -> Int { FacePlace.owner(x, y, of: faces) }
        #expect(owner(500, 400) == 0 && owner(610, 480) == 0)
        #expect(owner(900, 400) == 1)
        #expect(owner(900, 520) == 1, "under the small face, though the large one is nearer in its own widths")
        #expect(owner(400, 700) == 0, "the large one's shoulder")
        #expect(owner(560, 900) == 2 && owner(560, 1050) == 2, "the child in front, and what is under it")
        #expect(owner(100, 100) == 0)
        #expect(FacePlace.owner(5, 5, of: [faces[1]]) == 0)
    }

    @Test func onlyMuchSmallerFacesHaveSizesOfTheirOwn() throws {
        #expect(FaceSizes([Self.place(200, 200, 100), Self.place(500, 200, 90)], width: 800, height: 400).own.isEmpty)
        #expect(FaceSizes([Self.place(200, 200, 100)], width: 800, height: 400).own.isEmpty)
        let sizes = FaceSizes([Self.place(200, 200, 160), Self.place(600, 200, 80)], width: 800, height: 400)
        let own = try #require(sizes.own.first)
        #expect(sizes.largest == 160 && sizes.own.count == 1 && own.index == 1 && own.width == 80)
        func weight(_ x: Int, _ y: Int) -> Int {
            let column = Int(CGFloat(x) / sizes.cell) - own.x0, row = Int(CGFloat(y) / sizes.cell) - own.y0
            guard column >= 0, row >= 0, column < own.weight.width, row < own.weight.height else { return 0 }
            return Int(own.weight.data[row * own.weight.width + column])
        }
        #expect(weight(600, 200) == 255 && weight(600, 320) == 255 && weight(200, 200) == 0 && weight(200, 390) == 0)
        // By degrees between the two, with no step.
        let across = (200...600).map { weight($0, 200) }
        #expect(zip(across, across.dropFirst()).allSatisfy { $1 - $0 >= -1 && $1 - $0 < 80 } && across.contains { (40..<215).contains($0) })
        // Where nothing of it shows it needs no size.
        var shown = MaskPlane(width: 400, height: 200)
        for y in 50..<150 { for x in 50..<150 { shown.data[y * 400 + x] = 255 } }
        #expect(FaceSizes([Self.place(200, 200, 160), Self.place(600, 200, 80)], width: 800, height: 400, shown: shown).own.isEmpty)
    }

    /// The larger face's radius over the photo and the smaller one's own round it, at 8 bits and at 16.
    @Test(arguments: [false, true]) func theSmallerFaceIsSmoothedAtItsOwnSize(deep: Bool) throws {
        let eight = try Self.grained(width: 640, height: 320)
        let photo = deep ? try DeepLayer.image(eight) : eight
        let faces = [Self.place(160, 160, 240), Self.place(500, 160, 90)]
        let sizes = FaceSizes(faces, width: 640, height: 320)
        // Nothing here counts as an edge, so that the radius alone says what goes.
        var settings = SkinSmoothingSettings()
        settings.threshold = 100
        func smoothed(_ radius: Double) throws -> CGImage { try PortraitPixels.smoothed(eight, deep: deep ? photo : nil, radius: radius, settings: settings) }
        let both = try PortraitPixels.smoothed(eight, deep: deep ? photo : nil, largest: 240, sizes: { sizes }, radius: { Double($0) / 20 }, settings: [settings])[0]
        #expect(both.bitsPerComponent == (deep ? 16 : 8))
        let large = try smoothed(12), small = try smoothed(4.5)
        #expect(try Self.difference(both, large, in: CGRect(x: 60, y: 60, width: 200, height: 200)) == 0)
        #expect(try Self.difference(both, small, in: CGRect(x: 470, y: 130, width: 60, height: 60)) <= 1)
        #expect(try Self.difference(both, large, in: CGRect(x: 470, y: 130, width: 60, height: 60)) > 8)
    }

    /// Low and high still add up to the photo where the two blurs meet.
    @Test(arguments: [false, true]) func thePairStillRebuildsThePhoto(deep: Bool) throws {
        let eight = try Self.grained(width: 640, height: 320), wide = deep ? try DeepLayer.image(eight) : nil
        let sizes = FaceSizes([Self.place(160, 160, 1200), Self.place(500, 160, 240)], width: 640, height: 320)
        #expect(!sizes.own.isEmpty)
        let (low, high) = try PortraitPixels.frequencySeparation(eight, deep: wide, radius: 6, sizes: sizes)
        let l = try BrushRaster.copy(deep ? DeepLayer.dithered(low) : low), h = try BrushRaster.copy(deep ? DeepLayer.dithered(high) : high), p = try BrushRaster.copy(eight)
        let a = try #require(l.data).assumingMemoryBound(to: UInt8.self), b = try #require(h.data).assumingMemoryBound(to: UInt8.self)
        let c = try #require(p.data).assumingMemoryBound(to: UInt8.self)
        var most = 0
        withExtendedLifetime((l, h, p)) {
            for y in 0..<320 { for x in 0..<640 { let i = y * p.bytesPerRow + x * 4; most = max(most, abs(Int(a[i]) + 2 * Int(b[i]) - 255 - Int(c[i]))) } }
        }
        #expect(most <= 4)
        #expect(try Self.difference(low, PortraitPixels.blurred(wide ?? eight, sigma: 1.2, sixteenBit: deep), in: CGRect(x: 480, y: 140, width: 40, height: 40)) <= 1)
        #expect(PortraitRetouchNames.low(radius: 6, least: 1.2).contains("1.2–6") && PortraitRetouchNames.low(radius: 6).contains("σ 6 px"))
    }

    /// A face's masks are worked out in its part of the picture, and come out as they did from the whole of it.
    @Test func masksOfAPartAreTheOnesOfTheWhole() throws {
        let width = 720, height = 540, face = AutoPortraitTests.face().scaled(by: 0.35).mapped { CGPoint(x: $0.x + 250, y: $0.y + 120) }
        let pixels = try Self.canvas(width, height, [(try AutoPortraitTests.image(), CGPoint(x: 250, y: 120), 0.35)])
        let part = try #require(try FaceMasks.masks(for: [face], over: pixels, width: width, height: height, includeShine: true, includeWrinkles: true))
        let whole = try #require(try FaceMasks.masks(for: face, pixels: pixels, width: width, height: height, includeShine: true, includeWrinkles: true))
        for (a, b) in [(part.skin, whole.skin), (part.face, whole.face), (part.rim, whole.rim), (part.lips, whole.lips), (part.eyeWhites, whole.eyeWhites),
                       (part.cheeks, whole.cheeks), (part.highlights, whole.highlights), (part.shine, whole.shine), (part.wrinkles, whole.wrinkles),
                       (part.lids, whole.lids), (try #require(part.blemishes), try #require(whole.blemishes))] {
            #expect(zip(a.data, b.data).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        }
        #expect(part.boxes == [face.bounds] && part.width == width && part.height == height)
    }

    /// A small face beside a large one gets the color and the smoothing it gets by itself, not the large one's. (Under
    /// 180 pixels wide it gets less smoothing than by itself, where the least radius is the one a whole photo has.)
    @Test func aSmallFaceComesOutAsItDoesAlone() throws {
        let width = 780, height = 480, drawn = try AutoPortraitTests.image()
        func place(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) -> FaceLandmarks {
            AutoPortraitTests.face().scaled(by: scale).mapped { CGPoint(x: $0.x + x, y: $0.y + y) }
        }
        let large = place(10, 6, 0.65), small = place(450, 60, 0.5)
        let pixels = try Self.canvas(width, height, [(drawn, CGPoint(x: 10, y: 6), 0.65), (drawn, CGPoint(x: 450, y: 60), 0.5)])
        let alone = try Self.canvas(width, height, [(drawn, CGPoint(x: 450, y: 60), 0.5)])
        var options = AutoPortraitOptions()
        options.bodySmoothing = false; options.bodyTone = false
        let both = try #require(try AutoPortraitBuild.make(image: Self.image(pixels, width, height), deep: nil, options: options, known: [large, small]))
        let one = try #require(try AutoPortraitBuild.make(image: Self.image(alone, width, height), deep: nil, options: options, known: [small]))
        #expect(both.masks.boxes.count == 2 && both.masks.boxes[0].minX < both.masks.boxes[1].minX)
        let cheek = CGRect(x: 520, y: 246, width: 60, height: 44)
        #expect(try Self.difference(try #require(both.tone), try #require(one.tone), in: cheek) <= 3)
        #expect(try Self.difference(try #require(both.smooth), try #require(one.smooth), in: cheek) <= 3)
        // And the large face as it does without the small one there.
        let first = try #require(try AutoPortraitBuild.make(image: Self.image(pixels, width, height), deep: nil, options: options, known: [large]))
        let face = CGRect(x: 105, y: 100, width: 190, height: 240)
        #expect(try Self.difference(try #require(both.smooth), try #require(first.smooth), in: face) == 0)
        #expect(try Self.difference(try #require(both.spot), try #require(first.spot), in: face) == 0)
        #expect(both.faceWidth == first.faceWidth)
    }

    /// The small face's own size goes as high as its bare forehead does, over the arc its outline is closed with.
    @Test func aSmallFacesHighForeheadGoesByItsOwnSize() throws {
        let width = 1200, height = 900, context = try BrushRaster.context(width: width, height: height, mask: false)
        func fill(_ r: Double, _ g: Double, _ b: Double, _ rect: CGRect, ellipse: Bool = true) {
            context.setFillColor(CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1))
            ellipse ? context.fillEllipse(in: rect) : context.fill(rect)
        }
        fill(70, 90, 110, CGRect(x: 0, y: 0, width: width, height: height), ellipse: false)
        // The eyes on 450 and 200 apart, the hair begins at 90; blotches all over.
        func place(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) -> FaceLandmarks {
            context.saveGState()
            context.translateBy(x: x, y: y); context.scaleBy(x: scale, y: scale); context.translateBy(x: -300, y: -450)
            fill(224, 172, 150, CGRect(x: 90, y: 20, width: 420, height: 820))
            fill(30, 22, 20, CGRect(x: 60, y: -20, width: 480, height: 110), ellipse: false)
            for row in 0..<20 { for column in 0..<14 {
                fill(236, 158, 136, CGRect(x: 100 + Double(column) * 30 + Double(row % 2) * 15, y: 60 + Double(row) * 30, width: 14, height: 14))
            } }
            for eye in [200.0, 400.0] {
                fill(235, 235, 235, CGRect(x: eye - 40, y: 436, width: 80, height: 28))
                fill(60, 40, 30, CGRect(x: eye - 14, y: 436, width: 28, height: 28))
            }
            fill(170, 70, 75, CGRect(x: 220, y: 632, width: 160, height: 56))
            context.restoreGState()
            return AutoPortraitTests.face(center: CGPoint(x: 300, y: 450)).mapped { CGPoint(x: x + ($0.x - 300) * scale, y: y + ($0.y - 450) * scale) }
        }
        let large = place(375, 425, 1), small = place(975, 500, 0.3)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 9
        for y in 0..<height { for x in 0..<width {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            for c in 0..<3 { let i = y * context.bytesPerRow + x * 4 + c; data[i] = UInt8(min(255, max(0, Int(data[i]) + Int(seed >> 24) % 7 - 3))) }
        } }
        let photo = try #require(context.makeImage())
        var options = AutoPortraitOptions()
        options.style = .glam; options.blemishes = false; options.bodySmoothing = false; options.bodyTone = false
        /// How uneven the small forehead is left, 1.5 eye distances over the eyes.
        func uneven(_ faces: [FaceLandmarks]) throws -> Double {
            let made = try #require(try AutoPortraitBuild.make(image: photo, deep: nil, options: options, known: faces))
            let x = 975 * made.masks.width / width, y = 410 * made.masks.height / height
            #expect(made.masks.skin.data[y * made.masks.width + x] > 180, "skin up there")
            let copy = try BrushRaster.copy(try #require(made.smooth)), pixels = try #require(copy.data).assumingMemoryBound(to: UInt8.self)
            return withExtendedLifetime(copy) {
                var values: [Double] = []
                for y in 406..<414 { for x in 945..<1005 { values.append(Double(pixels[y * copy.bytesPerRow + x * 4 + 1])) } }
                let mean = values.reduce(0, +) / Double(values.count)
                return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
            }
        }
        let beside = try uneven([large, small]), alone = try uneven([small])
        #expect(beside < alone * 1.25, "\(beside) beside the large face, \(alone) alone")
    }

    @Test func aFaceStraightAheadOrALittleAsideIsMeasuredAsItWas() throws {
        var face = AutoPortraitTests.face()
        let front = try #require(FaceFrame(face))
        for degrees in [0, 12, -26, 28] as [CGFloat] {
            face.yaw = degrees * .pi / 180
            let frame = try #require(FaceFrame(face))
            #expect(frame.eyeDistance == front.eyeDistance && frame.breadth == 1 && frame.breadth(on: 1) == 1 && frame.sight(of: 1) == 1)
        }
    }

    /// Turned well aside, a face is sized by what it is and not by how close together its eyes are seen.
    @Test func aTurnedFaceIsSizedByItsTurn() throws {
        // Fifty degrees round toward the picture's left: everything narrower, the nose past the eyes' middle.
        let front = AutoPortraitTests.face(), yaw = 50 * CGFloat.pi / 180
        var face = front.mapped { CGPoint(x: 300 + ($0.x - 300) * cos(yaw), y: $0.y) }
        face.nose = face.nose.map { CGPoint(x: $0.x - 60, y: $0.y) }
        face.yaw = yaw
        let seen = try #require(FaceFrame(front)), frame = try #require(FaceFrame(face))
        #expect(abs(frame.eyeDistance - seen.eyeDistance) < seen.eyeDistance * 0.12)
        #expect(frame.farSide == -1 && frame.breadth < 0.75)
        #expect(frame.breadth(on: -1) < 0.6 && frame.breadth(on: 1) > 0.9)
        #expect(frame.sight(of: -1) < 0.6 && frame.sight(of: 1) == 1)
        // What lies past the outline is behind it: nothing of the face's is drawn there.
        let pixels = try AutoPortraitTests.image()
        face.leftBrow = face.leftBrow.map { CGPoint(x: $0.x - 150, y: $0.y) }
        let masks = try #require(try FaceMasks.masks(for: face, pixels: pixels, width: 600, height: 720))
        var outside = 0
        for i in masks.face.data.indices where masks.face.data[i] == 0 {
            outside = max(outside, Int(masks.brows.data[i]), Int(masks.underEyes.data[i]), Int(masks.irises.data[i]), Int(masks.lids.data[i]))
        }
        #expect(outside == 0 && !masks.brows.isEmpty && !masks.underEyes.isEmpty)
        // The angle travels with the face.
        #expect(face.scaled(by: 0.5).yaw == yaw && face.mapped { $0 }.yaw == yaw)
    }

    @Test func aPictureOnTheWallIsToldByItsFrame() {
        let corners = [CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.7, y: 0.22), CGPoint(x: 0.68, y: 0.7), CGPoint(x: 0.28, y: 0.68)]
        #expect(FaceDetection.holds(corners, CGPoint(x: 0.5, y: 0.4)) && FaceDetection.holds(corners.reversed(), CGPoint(x: 0.5, y: 0.4)))
        #expect(!FaceDetection.holds(corners, CGPoint(x: 0.1, y: 0.4)))
        // Someone who ends where the frame does is in it; someone who goes on below it stands before it.
        #expect(!FaceDetection.crosses(corners) { x, y in x > 0.38 && x < 0.62 && y > 0.3 && y < 0.7 })
        #expect(FaceDetection.crosses(corners) { x, y in x > 0.38 && x < 0.62 && y > 0.3 })
    }

    // MARK: Pictures

    /// Gray with grain, spots and slow waves, for blurs of different sizes to leave different things of.
    nonisolated static func grained(width: Int, height: Int) throws -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4), seed: UInt32 = 5
        for y in 0..<height { for x in 0..<width {
            seed = seed &* 1664525 &+ 1013904223
            let wave = 26 * sin(Double(x) / 9) * cos(Double(y) / 7) + 14 * sin(Double(x) / 31), grain = Double(seed >> 28) - 8
            for c in 0..<3 { pixels[(y * width + x) * 4 + c] = UInt8(min(255, max(0, 150 + wave + grain + Double(c) * 6))) }
        } }
        return try image(pixels, width, height)
    }

    /// `parts`, each 600 × 720 as `AutoPortraitTests.image` draws them, on a blue-gray ground at their places and scales.
    nonisolated static func canvas(_ width: Int, _ height: Int, _ parts: [(pixels: [UInt8], at: CGPoint, scale: CGFloat)]) throws -> [UInt8] {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 40 / 255, green: 60 / 255, blue: 90 / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for part in parts {
            context.interpolationQuality = .high
            let rect = CGRect(x: part.at.x, y: part.at.y, width: 600 * part.scale, height: 720 * part.scale)
            context.saveGState()
            context.translateBy(x: 0, y: rect.maxY + rect.minY); context.scaleBy(x: 1, y: -1)
            context.draw(try image(part.pixels, 600, 720), in: rect)
            context.restoreGState()
        }
        guard let drawn = context.makeImage() else { throw ExportError.render }
        return try FaceMasks.workingPixels(drawn, width: width, height: height)
    }

    nonisolated static func image(_ pixels: [UInt8], _ width: Int, _ height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        guard let data = context.data else { throw ExportError.render }
        for y in 0..<height { pixels.withUnsafeBytes { _ = memcpy(data + y * context.bytesPerRow, $0.baseAddress! + y * width * 4, width * 4) } }
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// The most two pictures differ inside `rect`, in 255ths.
    nonisolated static func difference(_ a: CGImage, _ b: CGImage, in rect: CGRect) throws -> Int {
        func wide(_ image: CGImage) throws -> CGContext { try DeepLayer.canonical(image) }
        let x = try wide(a), y = try wide(b)
        guard let p = x.data?.assumingMemoryBound(to: UInt16.self), let q = y.data?.assumingMemoryBound(to: UInt16.self) else { throw ExportError.render }
        var most = 0
        withExtendedLifetime((x, y)) {
            for row in Int(rect.minY)..<Int(rect.maxY) { for column in Int(rect.minX)..<Int(rect.maxX) { for c in 0..<3 {
                let i = row * x.bytesPerRow / 2 + column * 4 + c
                most = max(most, abs(Int(p[i]) - Int(q[i])))
            } } }
        }
        return Int((Double(most) / 257).rounded())
    }
}
