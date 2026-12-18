import AppKit
import Testing
@testable import Compositor

/// Face-Aware Liquify on a face made from landmarks laid out by hand, as Vision would find them: what each slider
/// moves, and that it moves nothing else.
@MainActor struct FaceLiquifyTests {
    static let width = 600, height = 720

    /// A face with its eyes 200 pixels apart (the unit everything here is sized by), centered on `center` and turned
    /// by `angle` (radians, clockwise on screen).
    static func face(turned angle: Double = 0, center: CGPoint = CGPoint(x: 300, y: 300)) -> FaceLandmarks {
        func place(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: center.x + x * cos(angle) - y * sin(angle), y: center.y + x * sin(angle) + y * cos(angle))
        }
        func ring(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ count: Int) -> [CGPoint] {
            (0..<count).map { let a = Double($0) / Double(count) * 2 * .pi; return place(cx + rx * cos(a), cy + ry * sin(a)) }
        }
        let contour = (0...16).map { step -> CGPoint in
            let a = Double(step) / 16 * .pi
            return place(-190 * cos(a), 20 + 340 * sin(a))
        }
        let nose = [(0.0, 20.0), (0, 60), (0, 100), (-30, 120), (30, 120), (-15, 132), (15, 132), (0, 136)].map { place($0.0, $0.1) }
        let all = contour + ring(-100, 0, 40, 14, 8) + ring(100, 0, 40, 14, 8)
        let xs = all.map(\.x), ys = all.map(\.y)
        return FaceLandmarks(bounds: CGRect(x: xs.min()!, y: ys.min()! - 120, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()! + 120),
                             leftEye: ring(-100, 0, 40, 14, 8), rightEye: ring(100, 0, 40, 14, 8),
                             leftBrow: (0..<5).map { place(-140 + Double($0) * 20, -45 - 6 * sin(Double($0) / 4 * .pi)) },
                             rightBrow: (0..<5).map { place(60 + Double($0) * 20, -45 - 6 * sin(Double($0) / 4 * .pi)) },
                             nose: nose, outerLips: ring(0, 210, 80, 28, 12), contour: contour)
    }

    /// Soft waves and a fine check, so any move shows, and a downscaled copy still looks much the same.
    static func photo(width: Int = width, height: Int = height) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let unit = Double(width) / 600
        for y in 0..<height { for x in 0..<width {
            let i = y * context.bytesPerRow + x * 4
            let fx = Double(x) / unit, fy = Double(y) / unit
            data[i] = UInt8(128 + 100 * sin(fx / 17)); data[i + 1] = UInt8(128 + 100 * sin(fy / 13))
            data[i + 2] = UInt8(128 + 90 * sin((fx + fy) / 23)); data[i + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    static func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: context.bytesPerRow * context.height))
    }

    static let sliders: [(String, WritableKeyPath<FaceAdjustments, Double>)] = [
        ("Eye Size", \.eyeSize), ("Eye Height", \.eyeHeight), ("Eye Width", \.eyeWidth), ("Eye Tilt", \.eyeTilt),
        ("Eye Distance", \.eyeDistance), ("Nose Height", \.noseHeight), ("Nose Width", \.noseWidth), ("Smile", \.smile),
        ("Upper Lip", \.upperLip), ("Lower Lip", \.lowerLip), ("Mouth Width", \.mouthWidth), ("Mouth Height", \.mouthHeight),
        ("Forehead", \.forehead), ("Chin Height", \.chinHeight), ("Jawline", \.jawline), ("Face Width", \.faceWidth)]

    static func settings(_ key: WritableKeyPath<FaceAdjustments, Double>, _ value: Double) -> FaceLiquifySettings {
        var settings = FaceLiquifySettings(faces: 1)
        settings.faces[0][keyPath: key] = value
        return settings
    }

    @Test func slidersAtZeroLeaveEveryPixel() throws {
        let image = try Self.photo()
        let result = try FaceLiquify.apply(FaceLiquifySettings(faces: 1), faces: [Self.face()], to: image)
        #expect(try Self.bytes(result) == Self.bytes(image))
    }

    /// Each slider, either way, moves something, and nothing outside the reach of its pushes.
    @Test func eachSliderMovesOnlyWithinItsReach() throws {
        let image = try Self.photo()
        let untouched = try Self.bytes(image)
        let face = Self.face()
        for (name, key) in Self.sliders {
            for value in [-100.0, 100.0] {
                let settings = Self.settings(key, value)
                let reach = FaceLiquify.reach(of: FaceLiquify.primitives(settings, faces: [face]))
                let result = try Self.bytes(try FaceLiquify.apply(settings, faces: [face], to: image))
                var inside = 0, outside = 0
                for y in 0..<Self.height { for x in 0..<Self.width {
                    let i = (y * Self.width + x) * 4
                    guard (0..<4).contains(where: { result[i + $0] != untouched[i + $0] }) else { continue }
                    if reach.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) { inside += 1 } else { outside += 1 }
                } }
                #expect(outside == 0, "\(name) \(value): \(outside) pixels changed outside its reach")
                #expect(inside > 300, "\(name) \(value): only \(inside) pixels changed")
            }
        }
    }

    /// However the sliders are set, the picture never folds over itself: each pixel is drawn from a point that moves on
    /// smoothly as the pixel does, in the same turn (the map's Jacobian stays well above 0).
    @Test func noSettingFoldsThePicture() throws {
        let face = Self.face()
        var everything = FaceAdjustments(), nothing = FaceAdjustments(), mixed = FaceAdjustments()
        for (index, (_, key)) in Self.sliders.enumerated() {
            everything[keyPath: key] = 100
            nothing[keyPath: key] = -100
            mixed[keyPath: key] = index % 2 == 0 ? 100 : -100
        }
        var cases = [("all +100", everything), ("all −100", nothing), ("alternating", mixed)]
        for (name, key) in Self.sliders {
            for value in [-100.0, 100.0] {
                var one = FaceAdjustments()
                one[keyPath: key] = value
                cases.append(("\(name) \(value)", one))
            }
        }
        for (name, adjustments) in cases {
            let pushes = FaceLiquify.primitives(for: face, adjustments)
            let reach = FaceLiquify.reach(of: pushes)
            var smallest = Double.infinity
            func source(_ x: Double, _ y: Double) -> SIMD2<Double> {
                var dx: Float = 0, dy: Float = 0
                warp_field_displacement(pushes, Int32(pushes.count), Float(x), Float(y), &dx, &dy)
                return SIMD2(x - Double(dx), y - Double(dy))
            }
            for y in stride(from: reach.minY, through: reach.maxY, by: 3) {
                for x in stride(from: reach.minX, through: reach.maxX, by: 3) {
                    let h = 0.5
                    let ex = (source(x + h, y) - source(x - h, y)) / (2 * h), ey = (source(x, y + h) - source(x, y - h)) / (2 * h)
                    smallest = min(smallest, ex.x * ey.y - ex.y * ey.x)
                }
            }
            #expect(smallest > 0.15, "\(name): the map's Jacobian falls to \(smallest)")
        }
    }

    /// The preview reshapes a smaller copy with the landmarks scaled down; it should look as OK's full-size result does.
    @Test func thePreviewMatchesTheFullSize() throws {
        let full = try Self.photo(width: 1200, height: 1440)
        let face = Self.face().scaled(by: 2)
        var settings = FaceLiquifySettings(faces: 1)
        settings.faces[0].eyeSize = 80; settings.faces[0].smile = 60; settings.faces[0].jawline = -70; settings.faces[0].noseWidth = -60
        func half(_ image: CGImage) throws -> CGImage {
            let context = try BrushRaster.context(width: image.width / 2, height: image.height / 2, mask: false)
            context.interpolationQuality = .high
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2), mask: false, context: context)
            return try #require(context.makeImage())
        }
        let small = try half(full)
        let preview = try Self.bytes(try FaceLiquify.apply(settings, faces: [face.scaled(by: 0.5)], to: small))
        let shrunk = try Self.bytes(try half(try FaceLiquify.apply(settings, faces: [face], to: full)))
        let before = try Self.bytes(small)
        func mean(_ a: [UInt8], _ b: [UInt8]) -> Double { Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count) }
        let change = mean(preview, before), mismatch = mean(preview, shrunk)
        #expect(change > 1, "the sliders changed the picture: \(change)")
        #expect(mismatch < change / 5, "the preview differs from OK's result by \(mismatch), against a change of \(change)")
    }

    /// The filter, as the editor runs it: the faces it found on the layer, scaled into a preview's pixels.
    @Test func theFilterScalesTheFacesIntoItsImage() throws {
        let full = try Self.photo(width: 1200, height: 1440)
        let context = try BrushRaster.context(width: 600, height: 720, mask: false)
        BrushRaster.draw(full, in: CGRect(x: 0, y: 0, width: 600, height: 720), mask: false, context: context)
        let small = try #require(context.makeImage())
        var settings = FilterSettings()
        settings.faceLiquify = Self.settings(\.eyeSize, 100)
        var job = FilterJob(kind: .faceLiquify, image: small, settings: settings, scale: 0.5, selection: nil, mapping: .identity)
        job.faces = [Self.face().scaled(by: 2)]
        let run = try Self.bytes(try PixelFilter.run(job))
        let direct = try Self.bytes(try FaceLiquify.apply(settings.faceLiquify, faces: [Self.face()], to: small))
        #expect(run == direct)
        #expect(run != (try Self.bytes(small)))
    }

    /// A 16-bit layer's pixels are warped at 16 bits: what moved keeps its fine steps.
    @Test func sixteenBitPixelsStaySixteenBit() throws {
        let context = try DeepLayer.context(width: Self.width, height: Self.height)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let row = context.bytesPerRow / 2
        for y in 0..<Self.height { for x in 0..<Self.width {
            let i = y * row + x * 4
            data[i] = UInt16(x * 65535 / Self.width); data[i + 1] = UInt16(y * 65535 / Self.height)
            data[i + 2] = UInt16((x + y) * 65535 / (Self.width + Self.height)); data[i + 3] = 65535
        } }
        let image = try #require(context.makeImage())
        let result = try FaceLiquify.apply(Self.settings(\.eyeSize, 100), faces: [Self.face()], to: image)
        #expect(result.bitsPerComponent == 16)
        let before = try #require(image.dataProvider?.data as Data?), after = try #require(result.dataProvider?.data as Data?)
        let a = before.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }, b = after.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
        let changed = zip(a, b).filter { $0 != $1 }.map(\.1)
        #expect(changed.count > 1000)
        #expect(Double(changed.filter { $0 % 257 != 0 }.count) / Double(changed.count) > 0.9, "finer than 8-bit steps")
    }

    /// An HDR layer's half floats are warped as they are: what moves keeps its highlights past white and its fine
    /// values, rather than going through 8 bits.
    @Test func hdrPixelsKeepTheirHighlights() throws {
        let context = try DeepLayer.context(width: Self.width, height: Self.height, hdr: true)
        let data = try #require(context.data).assumingMemoryBound(to: Float16.self)
        let row = context.bytesPerRow / 2
        for y in 0..<Self.height { for x in 0..<Self.width {
            let i = y * row + x * 4
            data[i] = Float16(4 * Double(x) / Double(Self.width)); data[i + 1] = Float16(0.5 + 0.4 * sin(Double(y) / 13))
            data[i + 2] = Float16(0.5 + 0.4 * sin(Double(x + y) / 23)); data[i + 3] = 1
        } }
        let image = try #require(context.makeImage())
        let result = try FaceLiquify.apply(Self.settings(\.eyeSize, 100), faces: [Self.face()], to: image)
        #expect(result.bitsPerComponent == 16 && result.bitmapInfo.contains(.floatComponents))
        let before = try #require(image.dataProvider?.data as Data?), after = try #require(result.dataProvider?.data as Data?)
        let a = before.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }, b = after.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
        let changed = zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }.map { (index: $0.offset, value: Float($0.element.1)) }
        #expect(changed.count > 1000)
        #expect(changed.contains { $0.index % 4 == 0 && $0.value > 1.2 }, "highlights past white moved and stayed past white")
        let offGrid = changed.filter { abs($0.value * 255 - ($0.value * 255).rounded()) > 0.05 }.count
        #expect(Double(offGrid) / Double(changed.count) > 0.5, "finer than 8-bit steps")
    }

    /// Each face has its own sliders: the right face's eyes grow, the left face stays as it was. Last Filter on a
    /// picture with more faces gives each the sliders of the face in its place, past the last, the last one's.
    @Test func eachFaceHasItsOwnSettings() throws {
        let image = try Self.photo(width: 1200, height: Self.height)
        let faces = [Self.face(center: CGPoint(x: 300, y: 300)), Self.face(center: CGPoint(x: 900, y: 300))]
        var settings = FaceLiquifySettings(faces: 2)
        settings.faces[1].eyeSize = 100
        let result = try Self.bytes(try FaceLiquify.apply(settings, faces: faces, to: image))
        let untouched = try Self.bytes(image)
        var left = 0, right = 0
        for y in 0..<Self.height { for x in 0..<1200 where (0..<4).contains(where: { result[(y * 1200 + x) * 4 + $0] != untouched[(y * 1200 + x) * 4 + $0] }) {
            if x < 600 { left += 1 } else { right += 1 }
        } }
        #expect(left == 0, "\(left) pixels of the left face changed")
        #expect(right > 1000)
        settings.selected = 1
        #expect(settings.current.eyeSize == 100)
        settings.selected = 0
        #expect(settings.current.isNeutral)
        let fitted = settings.fitted(to: 3)
        #expect(fitted.faces.count == 3 && fitted.faces[0].isNeutral && fitted.faces[1].eyeSize == 100 && fitted.faces[2].eyeSize == 100)
    }

    /// With a selection, what's outside it holds still, as Liquify's does: only the eye inside it grows.
    @Test func aSelectionHoldsTheRestStill() throws {
        let image = try Self.photo()
        let selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 300, height: Self.height), transform: nil))
        let clip = try selection.clip(canvas: CGSize(width: Self.width, height: Self.height))
        let freedom = try FaceLiquify.freedom(clip, width: Self.width, height: Self.height, pixelToDocument: .identity)
        let result = try Self.bytes(try FaceLiquify.apply(Self.settings(\.eyeSize, 100), faces: [Self.face()], to: image, freedom: freedom))
        let untouched = try Self.bytes(image)
        var left = 0, right = 0
        for y in 0..<Self.height { for x in 0..<Self.width where (0..<4).contains(where: { result[(y * Self.width + x) * 4 + $0] != untouched[(y * Self.width + x) * 4 + $0] }) {
            if x < 300 { left += 1 } else { right += 1 }
        } }
        #expect(right == 0, "\(right) pixels changed outside the selection")
        #expect(left > 1000)
    }

    /// A face turned on its side, or upside down, has its pushes turned with it: raising its eyes moves them toward its
    /// forehead, wherever that is in the picture.
    @Test(arguments: [0.0, .pi / 2, .pi, -.pi / 3])
    func pushesTurnWithTheFace(angle: Double) throws {
        let face = Self.face(turned: angle)
        let pushes = FaceLiquify.primitives(for: face, { var a = FaceAdjustments(); a.eyeHeight = 100; return a }())
        // The right eye's center, and the way to the forehead from it.
        let eye = face.rightEye.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / 8, y: $0.y + $1.y / 8) }
        var dx: Float = 0, dy: Float = 0
        warp_field_displacement(pushes, Int32(pushes.count), Float(eye.x), Float(eye.y), &dx, &dy)
        let up = SIMD2(sin(angle), -cos(angle))
        let along = Double(dx) * up.x + Double(dy) * up.y, across = abs(Double(dx) * up.y - Double(dy) * up.x)
        #expect(along > 10, "turned \(angle): the eye moved \(along) toward the forehead")
        #expect(across < 0.5, "and \(across) sideways")
    }

    /// Eye Tilt raises each eye's outer corner and lowers its inner one, both eyes alike, however the face is turned.
    @Test(arguments: [0.0, .pi / 2, .pi, -.pi / 3])
    func eyeTiltRaisesTheOuterCorners(angle: Double) throws {
        let face = Self.face(turned: angle)
        let pushes = FaceLiquify.primitives(for: face, { var a = FaceAdjustments(); a.eyeTilt = 100; return a }())
        func place(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: 300 + x * cos(angle) - y * sin(angle), y: 300 + x * sin(angle) + y * cos(angle))
        }
        let up = SIMD2(sin(angle), -cos(angle))
        func rise(_ point: CGPoint) -> Double {
            var dx: Float = 0, dy: Float = 0
            warp_field_displacement(pushes, Int32(pushes.count), Float(point.x), Float(point.y), &dx, &dy)
            return Double(dx) * up.x + Double(dy) * up.y
        }
        // Each eye's corners, in the face's own layout: outer at ±140, inner at ±60.
        for (outer, inner) in [(-140.0, -60.0), (140.0, 60.0)] {
            #expect(rise(place(outer, 0)) > 3, "turned \(angle): the outer corner at \(outer) rose \(rise(place(outer, 0)))")
            #expect(rise(place(inner, 0)) < -3, "and the inner one at \(inner) fell \(rise(place(inner, 0)))")
        }
    }

    /// A layer with no face: the filter says so, and doesn't open.
    @Test func noFaceNoFilter() throws {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let image = try Self.photo()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Waves"))
        session.beginFilter(.faceLiquify)
        #expect(session.filterEdit == nil)
        #expect(session.brushError?.isEmpty == false)
    }

    /// One eye's own share moves that eye alone: the pushes all sit on its side of the face.
    @Test func oneEyesOwnShareMovesOnlyThatEye() throws {
        let face = Self.face()
        var left = FaceAdjustments(), right = FaceAdjustments()
        left.leftEye.size = 60
        right.rightEye.size = 60
        let leftPushes = FaceLiquify.primitives(for: face, left), rightPushes = FaceLiquify.primitives(for: face, right)
        // The eye on the picture's left is at x 200, the other at 400.
        #expect(!leftPushes.isEmpty && leftPushes.allSatisfy { abs(Double($0.cx) - 200) < 1 })
        #expect(!rightPushes.isEmpty && rightPushes.allSatisfy { abs(Double($0.cx) - 400) < 1 })
        // With the landmarks' eyes named the other way round, left is still the picture's left.
        var swapped = face
        swapped.leftEye = face.rightEye
        swapped.rightEye = face.leftEye
        #expect(FaceLiquify.primitives(for: swapped, left).allSatisfy { abs(Double($0.cx) - 200) < 1 })
    }

    /// An eye's own share adds to what both eyes are given, and the two together stay within a slider's range.
    @Test func anEyesShareAddsToBothEyesAndStaysInRange() throws {
        let face = Self.face()
        var both = FaceAdjustments()
        both.eyeSize = 40
        var more = both
        more.leftEye.size = 20
        var sixty = FaceAdjustments()
        sixty.eyeSize = 60
        func scale(_ adjustments: FaceAdjustments, at x: Double) -> Float {
            FaceLiquify.primitives(for: face, adjustments).first { abs(Double($0.cx) - x) < 1 }?.m00 ?? 0
        }
        #expect(abs(scale(more, at: 200) - scale(sixty, at: 200)) < 1e-6 && abs(scale(more, at: 400) - scale(both, at: 400)) < 1e-6)
        var over = FaceAdjustments()
        over.eyeSize = 80
        over.rightEye.size = 80
        var full = FaceAdjustments()
        full.eyeSize = 100
        #expect(abs(scale(over, at: 400) - scale(full, at: 400)) < 1e-6)
        // Out of range, a share is brought back in like any slider; untouched, the face is neutral.
        var wild = FaceAdjustments()
        wild.leftEye.tilt = 500
        wild.rightEye.width = .nan
        #expect(wild.normalized.leftEye.tilt == 100 && wild.normalized.rightEye.width == 0 && !wild.isNeutral)
        #expect(FaceAdjustments().isNeutral)
    }

    /// Every preset is in range, changes something, has a name of its own, and folds nothing.
    @Test func presetsAreUsableStartingPoints() throws {
        let face = Self.face()
        #expect(Set(FacePreset.all.map(\.name)).count == FacePreset.all.count && FacePreset.all.count >= 6)
        for preset in FacePreset.all {
            #expect(!preset.adjustments.isNeutral && preset.adjustments == preset.adjustments.normalized, "\(preset.name)")
            #expect(!FaceLiquify.primitives(for: face, preset.adjustments).isEmpty, "\(preset.name)")
        }
    }
}
