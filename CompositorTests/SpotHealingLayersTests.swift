import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Spot Healing with Sample set to All Layers: the picture comes out healed whatever lies above and below the layer that
/// holds the healing, with nothing in it twice.
@MainActor
struct SpotHealingLayersTests {
    private static let width = 240, height = 180
    private static let spot = CGPoint(x: 120, y: 90)

    /// A soft texture with a darker blemish in the middle, `strength` levels deep.
    private func photo(blemish strength: Double = 60, deep: Bool = false, gradient: Bool = false) throws -> CGImage {
        let context = try DeepLayer.context(width: Self.width, height: Self.height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let at = (y * Self.width + x) * 4, inside = hypot(Double(x) - Self.spot.x, Double(y) - Self.spot.y) < 8
            let base = gradient ? 110 + 12 * Double(x) / Double(Self.width) : 140 + 10 * sin(Double(x) / 5) * cos(Double(y) / 6) + Double(x) / 12
            for (c, tone) in [1.0, 0.85, 0.7].enumerated() { pixels[at + c] = UInt16((base * tone - (inside ? strength : 0)) * 257) }
            pixels[at + 3] = 65535
        } }
        let image = try #require(context.makeImage())
        return deep ? image : try DeepLayer.dithered(image)
    }

    private func asset(_ image: CGImage, _ name: String = "Photo") throws -> ImportedImage {
        image.bitsPerComponent == 16 ? try DeepLayer.wideAsset(image, name: name) : ImportedImage(image: image, thumbnail: image, name: name)
    }

    private func session(_ photo: CGImage) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        session.insert(try asset(photo))
        return session
    }

    /// Proximity Match copies the one patch it finds, so it does the same every time.
    private func heal(_ session: EditorSession, all: Bool, mode: SpotHealingMode = .proximityMatch, hardness: CGFloat = 1, opacity: CGFloat = 1) async {
        session.selectTool(.spotHealing)
        session.spotHealingMode = mode
        session.spotHealingSamplesAllLayers = all
        session.brushSettings = BrushSettings(diameter: 30, hardness: hardness, opacity: opacity)
        session.beginBrush(at: Self.spot)
        session.continueBrush(at: CGPoint(x: Self.spot.x + 1, y: Self.spot.y))
        await session.finishBrush()
        #expect(session.brushError == nil)
    }

    private func shown(_ session: EditorSession) throws -> [Int] {
        try levels(try SnapshotCompositor.composite(try #require(session.projectSnapshot())))
    }

    private func levels(_ image: CGImage) throws -> [Int] {
        let context = try BrushRaster.copy(image), data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.width * image.height * 4).map { Int(data[$0]) }
    }

    /// The worst difference, within `radius` of the spot or, when `outside`, past it.
    private func worst(_ a: [Int], _ b: [Int], within radius: Double = 1000, outside: Bool = false) -> Int {
        var worst = 0
        for y in 0..<Self.height { for x in 0..<Self.width where (hypot(Double(x) - Self.spot.x, Double(y) - Self.spot.y) <= radius) != outside {
            for c in 0..<4 { worst = max(worst, abs(a[(y * Self.width + x) * 4 + c] - b[(y * Self.width + x) * 4 + c])) }
        } }
        return worst
    }

    private func solid(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat) throws -> CGImage {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        return try #require(context.makeImage())
    }

    private func levelsLayer() -> LayerAdjustment {
        var adjustment = LayerAdjustment(kind: .levels)
        adjustment.levels.ranges[0].gamma = 1.4
        adjustment.levels.ranges[0].black = 20
        return adjustment
    }

    /// Layers that go over the photo and the layer to heal on, by name.
    private func addAbove(_ session: EditorSession, _ name: String) throws {
        switch name {
        case "tint": session.insert(try asset(try solid(0.9, 0.6, 0.2, 0.4), "Tint"))
        case "multiplied":
            session.insert(try asset(try solid(0.8, 0.9, 0.7, 1), "Shade"))
            let top = try #require(session.document?.layers.indices.last)
            session.document?.layers[top].blendMode = .multiply
        case "adjustment", "blur":
            session.addAdjustment(name == "blur" ? .gaussianBlur : .levels, opensEditor: false)
            var adjustment = levelsLayer()
            if name == "blur" { adjustment = LayerAdjustment(kind: .gaussianBlur); adjustment.gaussianRadius = 2 }
            session.updateAdjustment(try #require(session.activeLayerID), value: adjustment)
        default: break
        }
    }

    @Test func thisLayerIsWhatItHealsFromUntilSaidOtherwise() async throws {
        #expect(!EditorSession().spotHealingSamplesAllLayers)
        let session = try session(try photo()), before = try shown(session)
        session.addBlankLayer()
        await heal(session, all: false)
        #expect(try worst(shown(session), before) == 0)
    }

    /// Healed on an empty layer over the photo, the picture is the one healing the photo itself gives, whatever is over them.
    @Test(arguments: ["nothing", "tint", "multiplied", "adjustment", "blur"], [CGFloat(1), 0.5])
    func anEmptyLayerHoldsTheHealing(_ above: String, _ opacity: CGFloat) async throws {
        let direct = try session(try photo())
        try addAbove(direct, above)
        direct.selectLayer(direct.document!.layers[0].id)
        await heal(direct, all: false, hardness: 0.4, opacity: opacity)

        let session = try session(try photo()), photo = try #require(session.document?.layers.first)
        session.addBlankLayer()
        let empty = try #require(session.activeLayerID)
        try addAbove(session, above)
        session.selectLayer(empty)
        let before = try shown(session), count = session.history.undoCount
        await heal(session, all: true, hardness: 0.4, opacity: opacity)
        #expect(session.history.undoCount == count + 1 && session.history.undoName == "Spot Healing")
        #expect(session.document?.layers.first == photo)
        let after = try shown(session), expected = try shown(direct)
        #expect(worst(before, after, within: 6) > 15)
        #expect(worst(after, before, within: above == "blur" ? 30 : 17, outside: true) == 0)
        let off = worst(after, expected)
        #expect(off <= 2, "\(above): \(off)")
        session.undo()
        #expect(try worst(shown(session), before) == 0)
    }

    /// What lies between the photo and the healing is healed with it.
    @Test(arguments: ["adjustment", "blur", "tint"]) func layersUnderneathCount(_ between: String) async throws {
        let session = try session(try photo())
        try addAbove(session, between)
        session.addBlankLayer()
        let before = try shown(session)
        await heal(session, all: true)
        let after = try shown(session)
        let clean = try self.session(try photo(blemish: 0))
        try addAbove(clean, between)
        // A copied patch meets its surroundings, near enough the texture the blemish hid.
        let wanted = try shown(clean)
        #expect(worst(before, after, within: 6) > 15 && worst(after, wanted, within: 8) < 26)
        #expect(worst(after, before, within: 18, outside: true) == 0)
    }

    /// A layer that shows only in part, through its own opacity, its mask or its folder's, gets what comes out right through it.
    @Test(arguments: ["opacity", "mask", "folder", "holds pixels"]) func throughAPartlyShowingLayer(_ how: String) async throws {
        let direct = try session(try photo(blemish: 25))
        await heal(direct, all: false)
        let session = try session(try photo(blemish: 25)), before = try shown(session)
        session.addBlankLayer()
        let id = try #require(session.activeLayerID)
        if how == "holds pixels" {
            session.deleteActiveLayer()
            session.insert(try asset(try photo(blemish: 25), "Copy"))
        }
        let index = try #require(session.document?.layers.indices.last)
        switch how {
        case "mask":
            let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: true)
            context.setFillColor(gray: 0.6, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
        case "folder":
            session.selectLayer(id)
            session.groupSelectedLayers()
            let folder = try #require(session.document?.layers.firstIndex { $0.isGroup })
            session.document?.layers[folder].opacity = 0.7
            session.selectLayer(id)
        default: session.document?.layers[index].opacity = 0.6
        }
        await heal(session, all: true)
        let after = try shown(session), off = worst(after, try shown(direct))
        #expect(worst(before, after, within: 6) > 12)
        #expect(off <= 3, "\(how): \(off)")
    }

    /// A picture clear in part keeps its clearness: the healing takes the place of what a cutout holds, and covers no more
    /// under an empty layer than it has to.
    @Test func aClearPicture() async throws {
        func cutout() throws -> CGImage {
            let context = try BrushRaster.copy(try photo()), data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            for y in 0..<Self.height { for x in 0..<Self.width {
                // Clear past an edge through the blemish, half clear at it.
                let share = min(1, max(0, (Double(x) - 116) / 8 + 0.5))
                for c in 0..<4 { let at = y * context.bytesPerRow + x * 4 + c; data[at] = UInt8(Double(data[at]) * share) }
            } }
            return try #require(context.makeImage())
        }
        for opacity in [CGFloat(1), 0.5] {
            let direct = try session(try cutout()), itself = try session(try cutout())
            await heal(direct, all: false, hardness: 0.5, opacity: opacity)
            await heal(itself, all: true, hardness: 0.5, opacity: opacity)
            let expected = try shown(direct)
            #expect(try worst(shown(itself), expected) <= 2)
            // Over it, from an empty layer: the colors as wanted, and nothing clearer than it should be.
            let over = try session(try cutout())
            over.addBlankLayer()
            await heal(over, all: true, hardness: 0.5, opacity: opacity)
            let after = try shown(over)
            for at in stride(from: 0, to: after.count, by: 4) {
                for c in 0..<3 { #expect(abs(after[at + c] - expected[at + c]) <= 2) }
                #expect(after[at + 3] >= expected[at + 3] - 2)
            }
        }
    }

    @Test func sixteenBitsStay() async throws {
        // An empty layer over a 16-bit photo.
        let session = try session(try photo(deep: true, gradient: true))
        session.addBlankLayer()
        await heal(session, all: true, mode: .contentAware)
        let healed = try #require(session.activeLayer?.asset)
        #expect(healed.deep?.bitsPerComponent == 16)
        #expect(try levels(healed.image).contains { $0 != 0 })
        // The photo itself: 16 bits, its other pixels the very ones it had.
        let photo = try self.photo(deep: true, gradient: true), itself = try self.session(photo)
        await heal(itself, all: true, mode: .contentAware)
        let deep = try #require(itself.activeLayer?.asset?.deep)
        #expect(deep.bitsPerComponent == 16 && deep.width == Self.width)
        let a = try DeepLayer.canonical(photo), b = try DeepLayer.canonical(deep)
        let old = try #require(a.data).assumingMemoryBound(to: UInt16.self), new = try #require(b.data).assumingMemoryBound(to: UInt16.self)
        var changed = 0, moved = 0
        for y in 0..<Self.height { for x in 0..<Self.width {
            let at = (y * Self.width + x) * 4, inside = hypot(Double(x) - Self.spot.x, Double(y) - Self.spot.y) <= 18
            if old[at] != new[at] { if inside { changed += 1 } else { moved += 1 } }
        } }
        #expect(changed > 100 && moved == 0)
        // An 8-bit layer over it stays 8-bit.
        let eight = try self.session(photo)
        eight.insert(try asset(try solid(0.5, 0.5, 0.5, 0.3), "Eight"))
        await heal(eight, all: true)
        #expect(eight.activeLayer?.asset?.deep == nil)
    }

    /// On a layer turned and scaled, and within a selection.
    @Test func turnedLayersAndSelections() async throws {
        let direct = try session(try photo())
        await heal(direct, all: false)
        let expected = try shown(direct)
        let session = try session(try photo()), before = try shown(session)
        let dot = try BrushRaster.context(width: 40, height: 40, mask: false)
        session.insert(try asset(try #require(dot.makeImage()), "Clear"))
        let index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].transform = LayerTransform(origin: CGPoint(x: 90, y: 70), size: CGSize(width: 60, height: 50), rotation: 30)
        await heal(session, all: true)
        let after = try shown(session)
        #expect(worst(after, expected, within: 11) <= 6)
        #expect(worst(after, before, within: 19, outside: true) == 0)

        let limited = try self.session(try photo())
        limited.addBlankLayer()
        limited.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 120, height: 180), transform: nil), antialiased: false)
        await heal(limited, all: true)
        let half = try shown(limited)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let at = (y * Self.width + x) * 4, wanted = x < 120 ? expected : before
            #expect(abs(half[at] - wanted[at]) <= 2)
        } }
    }
}
