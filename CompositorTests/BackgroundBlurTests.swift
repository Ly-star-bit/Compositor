import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Compositor

/// Background Blur: the blur that keeps the person's colors out of the background, and the mask that says where it shows.
@MainActor struct BackgroundBlurTests {
    static let side = 200

    /// A red disk (the person) on blue, and the mask of the blue.
    static func scene() throws -> (photo: CGImage, background: CGImage) {
        let photo = try BrushRaster.context(width: side, height: side, mask: false)
        photo.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        photo.fill(CGRect(x: 0, y: 0, width: side, height: side))
        photo.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        photo.fillEllipse(in: CGRect(x: 60, y: 60, width: 80, height: 80))
        let mask = try BrushRaster.context(width: side, height: side, mask: true)
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: side, height: side))
        mask.setFillColor(gray: 0, alpha: 1)
        mask.fillEllipse(in: CGRect(x: 60, y: 60, width: 80, height: 80))
        return (try #require(photo.makeImage()), try #require(mask.makeImage()))
    }

    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> (r: Int, g: Int, b: Int) {
        let context = try BrushRaster.copy(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let i = y * context.bytesPerRow + x * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    /// Right beside the disk the blurred background is still blue: none of the disk's red has spread into it, as a
    /// plain blur's would.
    @Test func thePersonsColorStaysOutOfTheBlurredBackground() throws {
        let scene = try Self.scene()
        let blurred = try BackgroundBlur.blurred(scene.photo, background: scene.background, sigma: 12, sixteenBit: false)
        #expect(blurred.width == Self.side && blurred.height == Self.side)
        for (x, y) in [(145, 100), (100, 55), (52, 100), (100, 146)] {
            let p = try Self.pixel(blurred, x, y)
            #expect(p.r < 16 && p.b > 235, "at \(x), \(y): \(p)")
        }
        // A plain blur there is a third red and more.
        let plain = try PortraitPixels.blurred(scene.photo, sigma: 12, sixteenBit: false)
        #expect(try Self.pixel(plain, 145, 100).r > 60)
        // Far from the disk it is the background as it was; deep inside it, something sensible rather than nothing.
        let corner = try Self.pixel(blurred, 10, 10), middle = try Self.pixel(blurred, 100, 100)
        #expect(corner.r < 4 && corner.b > 250)
        #expect(middle.r + middle.b > 200)
    }

    /// A photo that is all background comes out as its plain blur.
    @Test func withNoPersonItIsAPlainBlur() throws {
        let scene = try Self.scene()
        let white = try BrushRaster.context(width: 8, height: 8, mask: true)
        white.setFillColor(gray: 1, alpha: 1)
        white.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let blurred = try BackgroundBlur.blurred(scene.photo, background: try #require(white.makeImage()), sigma: 6, sixteenBit: false)
        let plain = try PortraitPixels.blurred(scene.photo, sigma: 6, sixteenBit: false)
        for (x, y) in [(62, 100), (100, 100), (150, 150), (20, 30)] {
            let a = try Self.pixel(blurred, x, y), b = try Self.pixel(plain, x, y)
            #expect(abs(a.r - b.r) <= 3 && abs(a.b - b.b) <= 3, "at \(x), \(y): \(a) \(b)")
        }
    }

    @Test func sixteenBitPixelsStaySixteenBit() throws {
        let scene = try Self.scene()
        let deep = try DeepLayer.render(CIImage(cgImage: scene.photo), width: Self.side, height: Self.side)
        let blurred = try BackgroundBlur.blurred(deep, background: scene.background, sigma: 8, sixteenBit: true)
        #expect(blurred.bitsPerComponent == 16)
    }

    /// Without depth the mask is everything but the person.
    @Test func theMaskIsTheBackground() {
        var person = MaskPlane(width: 40, height: 20)
        for y in 0..<20 { for x in 10..<20 { person.data[y * 40 + x] = 255 } }
        person.data[5 * 40 + 20] = 100
        let mask = BackgroundBlur.mask(person: person, depth: nil)
        #expect(mask.data[5 * 40 + 15] == 0 && mask.data[5 * 40 + 30] == 255 && mask.data[5 * 40 + 20] == 155)
    }

    /// With depth, what stands at the person's own distance stays sharp and the blur grows with the distance from them,
    /// behind them and in front alike.
    @Test func depthGradesTheMaskByTheDistanceFromThePerson() {
        // The person stands in the middle of a scene whose depth runs from near (1, left) to far (0, right).
        let width = 100, height = 20
        var person = MaskPlane(width: width, height: height)
        for y in 0..<height { for x in 45..<55 { person.data[y * width + x] = 255 } }
        var values = [Float](repeating: 0, count: 50 * 10)
        for y in 0..<10 { for x in 0..<50 { values[y * 50 + x] = 1 - Float(x) / 49 } }
        let mask = BackgroundBlur.mask(person: person, depth: DepthMap(values: values, width: 50, height: 10))
        func at(_ x: Int) -> Int { Int(mask.data[10 * width + x]) }
        #expect(at(50) == 0)                         // the person
        #expect(at(58) < 45 && at(42) < 45)          // beside them, at their distance
        #expect(at(70) > at(62) && at(62) > at(58))  // farther behind, more
        #expect(at(30) > at(38) && at(38) > at(42))  // nearer than them, more as well
        #expect(at(95) == 255 && at(5) == 255)       // far off, all of it
        // A flat depth says nothing: the whole background, as without one.
        let flat = BackgroundBlur.mask(person: person, depth: DepthMap(values: [Float](repeating: 0.5, count: 500), width: 50, height: 10))
        #expect(flat.data[10 * width + 58] == 255 && flat.data[10 * width + 50] == 0)
    }

    @Test func theAmountSetsTheBlurBySizeOfThePhoto() {
        #expect(abs(BackgroundBlur.sigma(amount: 100, width: 6000, height: 4000) - 120) < 1e-9)
        #expect(abs(BackgroundBlur.sigma(amount: 50, width: 1000, height: 3000) - 30) < 1e-9)
        #expect(BackgroundBlur.sigma(amount: 0, width: 1000, height: 1000) == 0.5 && BackgroundBlur.sigma(amount: 900, width: 1000, height: 1000) == 20)
    }

    /// The blur's layer isn't taken for the photo, and a retouch folder goes under it while the looks go over it.
    @Test func theBlurLayerSitsOverTheRetouchAndIsNotThePhoto() {
        let names = PortraitRetouchNames.self
        let session = EditorSession()
        session.createDocument(width: 100, height: 100)
        let size = CGSize(width: 100, height: 100)
        let photo = ImageLayer(name: "Photo", blankSize: size)
        let blur = ImageLayer(name: names.backgroundBlur, blankSize: size)
        session.document?.layers = [photo, blur]
        #expect(session.backgroundBlurLayer?.id == blur.id && session.hasBackgroundBlur)
        #expect(names.allMarks.contains(names.backgroundBlurMark))
        // An Auto Portrait goes between the photo and the blur; something placed over the blur goes above it.
        #expect(EditorSession.retouchInsertionIndex(in: [photo, blur], photo: photo, above: [names.frequencyMark]) == 1)
        #expect(EditorSession.retouchInsertionIndex(in: [photo, blur], photo: photo, above: [names.backgroundBlurMark]) == 2)
        session.removeBackgroundBlur()
        #expect(!session.hasBackgroundBlur && session.document?.layers.count == 1)
        session.undo()
        #expect(session.hasBackgroundBlur)
    }

    /// Held, the compare view leaves the retouch out of what the canvas draws and nothing else: no layer's eye changes,
    /// there is no undo step, and the project isn't modified. Let go, or an edit begun, and it is over.
    @Test func comparingLeavesOutTheRetouchWithoutChangingTheProject() {
        let names = PortraitRetouchNames.self
        let session = EditorSession()
        session.createDocument(width: 100, height: 100)
        let size = CGSize(width: 100, height: 100)
        let photo = ImageLayer(name: "Photo", blankSize: size)
        var folder = ImageLayer(name: names.autoFolder, blankSize: size)
        folder.isGroup = true
        var glow = ImageLayer(name: names.glow, blankSize: size)
        glow.parentID = folder.id
        let blur = ImageLayer(name: names.backgroundBlur, blankSize: size)
        let logo = ImageLayer(name: "Logo", blankSize: size)
        session.beginEdit("Set up")
        session.document?.layers = [photo, folder, glow, blur, logo]
        session.endEdit()
        let steps = session.history.undoCount, revision = session.history.currentRevision
        #expect(session.canCompare && !session.isComparing)
        #expect(session.document?.renderLayers.map(\.name) == ["Photo", names.glow, names.backgroundBlur, "Logo"])
        session.beginCompare()
        #expect(session.isComparing)
        #expect(session.document?.renderLayers.map(\.name) == ["Photo", "Logo"])
        // Every eye is as it was, and nothing was recorded.
        #expect(session.document?.layers.allSatisfy(\.isVisible) == true)
        #expect(session.history.undoCount == steps && session.history.currentRevision == revision)
        session.endCompare()
        #expect(!session.isComparing && session.document?.renderLayers.count == 4)
        // An edit begun while it is held ends it first, so the step doesn't hold it.
        session.beginCompare()
        session.beginEdit("Rename")
        #expect(!session.isComparing)
        session.document?.layers[4].name = "Mark"
        session.endEdit()
        session.undo()
        #expect(session.document?.compareHidden.isEmpty == true && session.document?.layers[4].name == "Logo")
        // With no retouch there is nothing to compare.
        session.document?.layers = [photo, logo]
        session.beginCompare()
        #expect(!session.canCompare && !session.isComparing)
    }
}
