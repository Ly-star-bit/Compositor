import AppKit
import Testing
@testable import Compositor

/// Skin Tone for several people in one layer: who is where is kept with it, goes with the picture however the canvas or the layers
/// are moved, and each is drawn toward their own color.
@MainActor struct CameraRawSkinToneGroupTests {
    nonisolated private static let size = CGSize(width: 240, height: 160)
    /// Four people, a quarter of the picture each, from the top left to the bottom right.
    nonisolated private static let colors: [SIMD3<UInt8>] = [SIMD3(200, 70, 60), SIMD3(70, 170, 80), SIMD3(60, 80, 190), SIMD3(210, 190, 70)]
    nonisolated private static func quarter(_ x: Double, _ y: Double) -> Int { (x < size.width / 2 ? 0 : 1) + (y < size.height / 2 ? 0 : 2) }

    private static func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: 240, height: 160, mask: false), data = try #require(context.data)
        for y in 0..<160 { for x in 0..<240 {
            data.storeBytes(of: SIMD4<UInt8>(colors[quarter(Double(x), Double(y))], 255), toByteOffset: y * context.bytesPerRow + x * 4, as: SIMD4<UInt8>.self)
        } }
        return try #require(context.makeImage())
    }
    /// Everyone toward a color of theirs, on a map of 48 × 32 or of `cells`.
    nonisolated private static func group(cells: (Int, Int) = (48, 32), at place: CGPoint = .zero) throws -> SkinToneGroup {
        let (width, height) = cells, toDocument = CGAffineTransform(scaleX: size.width / Double(width), y: size.height / Double(height))
        let map = try PeopleMap(width: width, height: height, owners: (0..<width * height).map {
            let at = CGPoint(x: Double($0 % width) + 0.5, y: Double($0 / width) + 0.5).applying(toDocument)
            return UInt8(quarter(at.x, at.y))
        })
        let people = [(60.0, 40.0), (180, 40), (60, 120), (180, 120)].enumerated().map { index, at in
            SkinToneGroup.Person(point: CGPoint(x: at.0, y: at.1).applying(toDocument.inverted()),
                                 color: AdjustmentColor(red: 0.8 - 0.1 * Double(index), green: 0.55, blue: 0.35 + 0.1 * Double(index)),
                                 isAutomatic: index != 3, uniformity: index == 1 ? 80 : nil, isLeftOut: index == 2)
        }
        return try #require(SkinToneGroup(people: people, map: map, place: toDocument.concatenating(CGAffineTransform(translationX: place.x, y: place.y))))
    }
    private static func tone(at place: CGPoint = .zero) throws -> CameraRawSkinTone {
        CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.55, blue: 0.35), uniformity: 100, group: try group(at: place))
    }
    /// The photo at `place` on a canvas of `canvas`, and a layer over it that evens all four.
    private static func session(canvas: CGSize = size, at place: CGPoint = .zero) throws -> EditorSession {
        let session = EditorSession(), image = try photo()
        session.createDocument(width: Int(canvas.width), height: Int(canvas.height))
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.document?.layers[0].transform.origin = place
        session.addAdjustment(.cameraRaw, opensEditor: false)
        var adjustment = try #require(session.activeLayer?.adjustment)
        adjustment.cameraRaw.skinTone = try tone(at: place)
        session.updateAdjustment(try #require(session.activeLayerID), value: adjustment)
        #expect(session.activeLayer?.adjustment?.isValid == true)
        return session
    }
    private func group(_ session: EditorSession) throws -> SkinToneGroup {
        try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw }?.adjustment?.cameraRaw.skinTone?.group)
    }

    /// Everywhere on the canvas but close to where two people meet, whoever the layer takes a place for is who the photo shows there,
    /// and each is known by a place on themselves.
    private func check(_ session: EditorSession, _ what: String, near: Int = 8) throws {
        let group = try group(session)
        for index in try #require(session.document?.layers.indices) where session.document?.layers[index].adjustment != nil { session.document?.layers[index].isVisible = false }
        let shown = try BrushRaster.copy(SnapshotCompositor.composite(try #require(session.projectSnapshot()))), data = try #require(shown.data)
        func person(_ x: Int, _ y: Int) -> Int? {
            guard x >= 0, y >= 0, x < shown.width, y < shown.height else { return nil }
            let c = data.load(fromByteOffset: y * shown.bytesPerRow + x * 4, as: SIMD4<UInt8>.self)
            guard c.w == 255 else { return nil }
            func far(_ i: Int) -> Int { (0..<3).reduce(0) { sum, k in let d = Int(c[k]) - Int(Self.colors[i][k]); return sum + d * d } }
            return Self.colors.indices.min { far($0) < far($1) }.flatMap { far($0) < 100 ? $0 : nil }
        }
        var seen = 0, wrong = 0
        for y in stride(from: 1, to: shown.height, by: 3) { for x in stride(from: 1, to: shown.width, by: 3) {
            guard let there = person(x, y), [(-near, 0), (near, 0), (0, -near), (0, near)].allSatisfy({ let other = person(x + $0.0, y + $0.1); return other == nil || other == there }) else { continue }
            seen += 1
            if group.person(at: CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) != there { wrong += 1 }
        } }
        #expect(seen > 200 && wrong == 0, "\(what): \(wrong) of \(seen)")
        for index in 0..<4 {
            let at = group.point(of: index)
            #expect(person(Int(at.x), Int(at.y)) == index || person(Int(at.x), Int(at.y)) == nil && !CGRect(x: 0, y: 0, width: shown.width, height: shown.height).contains(at),
                    "\(what): \(index) is known by \(at)")
        }
    }

    // MARK: Drawn

    /// Each as if the layer were theirs alone, and halfway between where two of them meet.
    @Test(arguments: [false, true]) func eachIsDrawnTowardTheirOwn(sixteenBit: Bool) throws {
        let photo = try Self.photo(), image = sixteenBit ? try DeepLayer.image(photo) : photo, tone = try Self.tone(), group = try #require(tone.group)
        func drawn(_ tone: CameraRawSkinTone) throws -> [Float] {
            var raw = CameraRawSettings()
            raw.skinTone = tone
            raw.temperature = 15
            raw.shadows = 20
            return try CameraRawChainTests.levels(raw.applyAsLayer(image, scale: 1, seed: 1, sixteenBit: sixteenBit, place: .identity))
        }
        let made = try drawn(tone), apart = try group.people.map { try drawn(CameraRawSkinTone(color: #require($0.color), uniformity: tone.uniformity(of: $0))) }
        var most: Float = 0
        for y in 0..<160 { for x in 0..<240 where abs(x - 120) > 5 && abs(y - 80) > 5 {
            let i = (y * 240 + x) * 4
            for c in 0..<3 { most = max(most, abs(made[i + c] - apart[Self.quarter(Double(x), Double(y))][i + c])) }
        } }
        #expect(most <= (sixteenBit ? 0.02 : 0))
        #expect(try made != CameraRawChainTests.levels(image) && tone.adjusts)
    }

    /// From one person to the next in the width of a cell, evenly: on skin of one color, the share of the second's in what comes of it.
    @Test func whereTwoMeetOneGoesOverIntoTheOther() throws {
        let context = try DeepLayer.context(width: 240, height: 160), data = try #require(context.data)
        for i in 0..<240 * 160 { data.storeBytes(of: SIMD4<UInt16>(50000, 36000, 30000, 65535), toByteOffset: i / 240 * context.bytesPerRow + i % 240 * 8, as: SIMD4<UInt16>.self) }
        let image = try #require(context.makeImage()), size = Self.size
        var group = try Self.group()
        for index in group.people.indices { group.people[index].uniformity = 100; group.people[index].isLeftOut = false }
        func drawn(_ tone: CameraRawSkinTone) throws -> [Float] {
            var raw = CameraRawSettings()
            raw.skinTone = tone
            let made = try CameraRawChainTests.levels(raw.applyAsLayer(image, scale: 1, seed: 1, sixteenBit: true, place: .identity)), row = 40 * Int(size.width)
            return (0..<240).map { made[(row + $0) * 4 + 2] }
        }
        let all = try drawn(CameraRawSkinTone(color: #require(group.people[0].color), uniformity: 100, group: group))
        let first = try drawn(CameraRawSkinTone(color: #require(group.people[0].color), uniformity: 100)), second = try drawn(CameraRawSkinTone(color: #require(group.people[1].color), uniformity: 100))
        #expect(abs(second[0] - first[0]) > 5)
        for (x, share) in zip(116...123, [0, 0, 0.2, 0.4, 0.6, 0.8, 1, 1] as [Float]) {
            #expect(abs((all[x] - first[x]) / (second[x] - first[x]) - share) < 0.02, "\(x)")
        }
    }

    /// Only part of the picture, or a smaller one, comes out as that part of the whole does.
    @Test func partsAreOfTheSamePeople() throws {
        let photo = try Self.photo()
        var adjustment = LayerAdjustment(kind: .cameraRaw)
        adjustment.cameraRaw.skinTone = try Self.tone()
        let whole = try CameraRawChainTests.levels(adjustment.apply(photo))
        let part = CGRect(x: 97, y: 51, width: 90, height: 70)
        let cut = try CameraRawChainTests.levels(adjustment.apply(try #require(photo.cropping(to: part)), region: part))
        for y in 0..<70 { for x in 0..<90 { for c in 0..<4 where cut[(y * 90 + x) * 4 + c] != whole[((y + 51) * 240 + x + 97) * 4 + c] {
            Issue.record("\(x), \(y) of the part")
            return
        } } }
        let small = try BrushRaster.context(width: 60, height: 40, mask: false), pixels = try #require(small.data)
        for y in 0..<40 { for x in 0..<60 {
            let color = SIMD4<UInt8>(Self.colors[Self.quarter(Double(x * 4), Double(y * 4))], 255)
            pixels.storeBytes(of: color, toByteOffset: y * small.bytesPerRow + x * 4, as: SIMD4<UInt8>.self)
        } }
        let quarter = try CameraRawChainTests.levels(adjustment.apply(try #require(small.makeImage()), region: CGRect(origin: .zero, size: Self.size), scale: 0.25))
        for (x, y) in [(10, 10), (50, 10), (10, 30), (50, 30)] {
            let there = (y * 60 + x) * 4, same = (y * 4 * 240 + x * 4) * 4
            #expect(quarter[there..<there + 3] == whole[same..<same + 3], "\(x), \(y)")
        }
    }

    // MARK: Moved

    private static func crop(_ session: EditorSession, _ corners: [(CGFloat, CGFloat)]) async throws {
        session.selectTool(.crop)
        session.cropRatioChoice = "Perspective"
        session.changeCropRatio()
        session.setCropCorners(corners.map { CGPoint(x: $0.0, y: $0.1) })
        await session.commitCrop()
        #expect(session.cropError == nil)
    }
    @Test func theyGoWithTheCanvas() async throws {
        let changes: [(String, (EditorSession) async throws -> Void)] = [
            ("nothing", { _ in }), ("clockwise", { $0.rotateCanvas(clockwise: true) }), ("counterclockwise", { $0.rotateCanvas(clockwise: false) }),
            ("horizontal", { $0.flipCanvas(horizontally: true) }), ("vertical", { $0.flipCanvas(horizontally: false) }),
            ("crop", { $0.selectTool(.crop); $0.cropRect = CGRect(x: 70, y: 30, width: 150, height: 100); await $0.commitCrop() }),
            ("straighten", { $0.selectTool(.crop); $0.turnCrop(to: 14); await $0.commitCrop() }),
            ("canvas", { session in
                let options = CanvasSizeOptions(width: 300, height: 130, anchor: 4)
                session.applyDocumentSize(try await CanvasResizer.shared.resize(try #require(session.projectSnapshot()), to: options), actionName: "Canvas Size")
            }),
            ("larger", { session in
                let options = ImageSizeOptions(width: 480, height: 320, resolution: 72)
                session.applyDocumentSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()), to: options), actionName: "Image Size")
            }),
            ("narrower", { session in
                let options = ImageSizeOptions(width: 120, height: 130, resolution: 72)
                session.applyDocumentSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()), to: options), actionName: "Image Size")
            }),
            ("perspective", { session in try await Self.crop(session, [(50, 20), (200, 8), (225, 150), (15, 140)]) }),
            // Without any perspective: a frame that was only moved, and one leaning over.
            ("perspective, upright", { session in try await Self.crop(session, [(70, 30), (220, 30), (220, 130), (70, 130)]) }),
            ("perspective, leaning", { session in try await Self.crop(session, [(40, 20), (200, 20), (220, 140), (60, 140)]) }),
        ]
        for (name, change) in changes {
            let session = try Self.session(), before = session.document
            try await change(session)
            if name != "nothing" { #expect(session.document != before, "\(name)") }
            #expect(session.document?.layers.allSatisfy { $0.adjustment?.isValid != false } == true)
            // One step takes it back.
            let after = session.document
            if name != "nothing" { session.undo(); #expect(session.document?.layers == before?.layers, "\(name)"); session.redo(); #expect(session.document?.layers == after?.layers, "\(name)") }
            try check(session, name)
        }
    }

    enum Move: CaseIterable { case nudge, drag, folder, flipAcross, flipDown, align, scale, uneven, turn, quarter, mirrored, perspective }

    private static let page = CGSize(width: 400, height: 300), corner = CGPoint(x: 60, y: 40)
    /// `move`, up to where it would be applied for those that show first.
    private static func begin(_ move: Move, _ session: EditorSession) throws {
        session.beginTransform()
        var draft = try #require(session.transformEdit?.draft)
        switch move {
        case .drag, .folder: draft.origin.x += 70; draft.origin.y -= 25
        case .scale: draft.size.width *= 1.2; draft.size.height *= 1.2
        case .uneven: draft.size.width *= 1.15; draft.size.height *= 0.7
        case .turn: draft.rotation = 17
        case .quarter: draft.rotation = 90
        case .mirrored: draft.flipX = true; draft.rotation = -12; draft.size.width *= 0.9
        case .perspective:
            session.beginDistort()
            session.previewCorners([(80, 60), (330, 30), (360, 260), (40, 230)].map { CGPoint(x: $0.0, y: $0.1) })
            return
        default: break
        }
        session.previewTransform(draft)
    }
    private static func selected(_ move: Move) throws -> EditorSession {
        let session = try session(canvas: page, at: corner), ids = try #require(session.document?.layers.map(\.id))
        if move == .folder {
            var folder = ImageLayer(name: "Folder", blankSize: page)
            folder.isGroup = true
            for index in ids.indices { session.document?.layers[index].parentID = folder.id }
            session.document?.layers.insert(folder, at: 0)
            session.selectLayers([folder.id], primary: folder.id)
        } else { session.selectLayers(Set(ids), primary: ids[0]) }
        return session
    }

    /// With the photo in a selection or a folder, in every way layers move together. What shows meanwhile is what is left after.
    @Test(arguments: Move.allCases) func theyGoWithThePhoto(_ move: Move) throws {
        let session = try Self.selected(move), before = session.document
        switch move {
        case .nudge: session.nudgeLayer(dx: 70, dy: 30)
        case .flipAcross: session.flipLayers(horizontally: true)
        case .flipDown: session.flipLayers(horizontally: false)
        case .align: session.alignLayers(.right)
        default:
            try Self.begin(move, session)
            // A distortion in progress shows on the canvas alone.
            let shows = session.transformEdit?.corners == nil, during = shows ? try pictures(session) : []
            session.commitTransform()
            for (during, after) in zip(during, shows ? try pictures(session) : []) { #expect(zip(during, after).allSatisfy { abs($0 - $1) <= 1 }) }
        }
        #expect(session.brushError == nil && session.document != before)
        let after = session.document
        session.undo()
        if move != .folder { #expect(session.document?.layers == before?.layers) }
        session.redo()
        #expect(session.document?.layers == after?.layers)
        try check(session, "\(move)")
    }

    /// The document as it shows, put together for a preview and for the panels that measure it.
    private func pictures(_ session: EditorSession) throws -> [[Float]] {
        let document = try #require(session.document), live = try BrushRaster.context(width: document.width, height: document.height, mask: false)
        session.drawLiveComposite(document, in: live)
        return try [SnapshotCompositor.composite(try #require(session.shownSnapshot())), #require(live.makeImage())].map { try CameraRawChainTests.levels($0) }
    }

    /// Turned first and then squeezed, a photo stays upright in its own box: they go with it, not with the canvas.
    @Test(arguments: [false, true]) func theyGoWithATurnedPhotoThatIsSqueezed(masked: Bool) throws {
        let session = try Self.selected(.scale)
        if masked {
            let context = try BrushRaster.context(width: 400, height: 300, mask: true)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 70, y: 60, width: 200, height: 100))
            session.document?.layers[1].mask = LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
        }
        for change in [{ $0.rotation = 20 }, { $0.size.width *= 1.3; $0.size.height *= 0.7 }, { $0.rotation += 15; $0.origin.x += 20 }] as [(inout LayerTransform) -> Void] {
            session.beginTransform()
            var draft = try #require(session.transformEdit?.draft)
            change(&draft)
            session.previewTransform(draft)
            session.commitTransform()
            #expect(session.brushError == nil)
        }
        try check(session, "squeezed")
    }

    /// The canvas without the graphics processor, as for a very long document: the layer goes along with a mark above it, with nothing
    /// under it moving.
    @Test func theCanvasShowsThemMoving() async throws {
        let session = try Self.session(canvas: Self.page, at: Self.corner), image = try #require(Self.photo().cropping(to: CGRect(x: 0, y: 0, width: 20, height: 20)))
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Mark"))
        session.document?.layers[2].transform.origin = CGPoint(x: 5, y: 270)
        let ids = try #require(session.document?.layers.map(\.id)), canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: Self.page)
        let window = CanvasWindow(canvas, scale: 1)
        defer { withExtendedLifetime(window) {} }
        session.viewport.resize(to: Self.page, backingScale: 1, documentSize: Self.page)
        session.zoom(to: 1)
        canvas.allowsGPU = false
        canvas.synchronizeDisplay()
        func shown() async throws -> [Float] {
            var shot: CGImage?
            for _ in 0..<20 {
                let context = try BrushRaster.context(width: 400, height: 300, mask: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                canvas.draw(canvas.bounds)
                NSGraphicsContext.restoreGraphicsState()
                shot = context.makeImage()
                try await Task.sleep(for: .milliseconds(20))
            }
            // The photo's middle, where the two of them meet, well away from the mark and its box.
            return try CameraRawChainTests.levels(#require(shot?.cropping(to: CGRect(x: 100, y: 50, width: 190, height: 130))))
        }
        session.selectLayers([ids[1], ids[2]], primary: ids[2])
        let still = try await shown()
        session.beginTransform()
        var draft = try #require(session.transformEdit?.draft)
        draft.origin.x += 100
        session.previewTransform(draft)
        let during = try await shown()
        session.commitTransform()
        let after = try await shown()
        #expect(zip(still, after).contains { abs($0 - $1) > 3 })
        #expect(zip(during, after).allSatisfy { abs($0 - $1) <= 1 })
    }

    /// The photo moved by itself leaves the layer where it is, as it does a mask or a gradient.
    @Test func theyStayWhenOnlyThePhotoMoves() throws {
        let session = try Self.session(canvas: Self.page, at: Self.corner), was = try group(session), photo = try #require(session.document?.layers[0].id)
        session.selectLayers([photo], primary: photo)
        session.nudgeLayer(dx: 30, dy: 0)
        #expect(try group(session) == was)
    }

    @Test func theyGoToAnotherProject() async throws {
        let workspace = ProjectWorkspace(), first = try #require(workspace.tabs.first)
        let source = try Self.session()
        first.session.installProject(try #require(source.projectSnapshot()), from: nil)
        let second = workspace.addTab(reuseEmpty: false)
        second.session.createDocument(width: 500, height: 420)
        await workspace.copyLayers(try #require(first.session.document?.layers.map(\.id)), into: second.id)
        #expect(second.session.document?.layers.count == 2 && second.session.importError == nil)
        #expect(second.session.document?.layers.first?.transform.origin == CGPoint(x: 130, y: 130))
        try check(second.session, "copied")
    }

    // MARK: Kept

    private func saved(_ session: EditorSession, to url: URL) async throws -> [String: Any] {
        _ = try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent("manifest.json"))) as? [String: Any])
    }

    @Test func onlySeveralPeopleTakeTheVersion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SkinToneGroup-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try Self.session(), group = try group(session), index = try #require(session.document?.layers.firstIndex { $0.adjustment != nil })
        var manifest = try await saved(session, to: url)
        #expect(manifest["version"] as? Int == 34)
        let read = try await ProjectStore.shared.load(from: url).manifest.layers[index].adjustment
        #expect(read == session.document?.layers[index].adjustment && read?.cameraRaw.skinTone?.group == group)
        func write(_ version: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws {
            var layers = try #require(manifest["layers"] as? [[String: Any]]), adjustment = try #require(layers[index]["adjustment"] as? [String: Any])
            var raw = try #require(adjustment["cameraRawSettings"] as? [String: Any]), tone = try #require(raw["skinTone"] as? [String: Any])
            var people = try #require(tone["group"] as? [String: Any])
            change(&people)
            tone["group"] = people; raw["skinTone"] = tone; adjustment["cameraRawSettings"] = raw; layers[index]["adjustment"] = adjustment
            var made = manifest
            made["layers"] = layers; made["version"] = version
            try JSONSerialization.data(withJSONObject: made).write(to: url.appendingPathComponent("manifest.json"))
        }
        func opens() async -> Bool { (try? await ProjectStore.shared.load(from: url)) != nil }
        try write(34)
        #expect(await opens())
        // An older Compositor would even everyone toward one color: it isn't to open it.
        try write(33)
        #expect(await !opens())
        // Whatever doesn't fit together is refused with the project, not drawn wrong or taken room for.
        let map = try #require(((try JSONSerialization.jsonObject(with: JSONEncoder().encode(group))) as? [String: Any])?["map"] as? [String: Any])
        let text = try #require(map["owners"] as? String), packed = try #require(Data(base64Encoded: text))
        let bomb = try (Data(count: 200_000_000) as NSData).compressed(using: .zlib) as Data
        let damages: [(String, (inout [String: Any]) -> Void)] = [
            ("cut short", { $0["map"] = map.merging(["owners": packed.prefix(packed.count / 2).base64EncodedString()]) { $1 } }),
            ("nothing", { $0["map"] = map.merging(["owners": ""]) { $1 } }),
            ("not compressed", { $0["map"] = map.merging(["owners": Data(repeating: 200, count: 90).base64EncodedString()]) { $1 } }),
            ("too much", { $0["map"] = map.merging(["owners": bomb.base64EncodedString()]) { $1 } }),
            ("another size", { $0["map"] = map.merging(["width": 47]) { $1 } }), ("no size", { $0["map"] = map.merging(["width": 0, "height": 0]) { $1 } }),
            ("huge", { $0["map"] = map.merging(["width": 1 << 40, "height": 1 << 40]) { $1 } }),
            ("one missing", { var people = $0["people"] as! [Any]; people.removeLast(); $0["people"] = people }),
            ("too many", { let people = $0["people"] as! [Any]; $0["people"] = [Any](repeating: people[0], count: 49) }),
            ("no place", { $0["place"] = [0, 0, 0, 0, 0, 0] }), ("far off", { $0["place"] = [5, 0, 0, 5, 1e300, 0] }), ("without a map", { $0["map"] = nil }),
            ("a color out of range", { var people = $0["people"] as! [[String: Any]]; people[0]["color"] = ["red": 2.0, "green": 0.5, "blue": 0.5]; $0["people"] = people }),
            ("an amount out of range", { var people = $0["people"] as! [[String: Any]]; people[0]["uniformity"] = 140; $0["people"] = people }),
        ]
        for (name, damage) in damages {
            try write(34, damage)
            #expect(await !opens(), "\(name)")
        }
        // What isn't named about a person keeps its default.
        try write(34) { people in people["people"] = (people["people"] as! [[String: Any]]).map { ["point": $0["point"]!] } }
        let plain = try await ProjectStore.shared.load(from: url).manifest.layers[index].adjustment?.cameraRaw.skinTone
        #expect(plain?.group?.people.allSatisfy { $0.color == nil && $0.isAutomatic && !$0.isLeftOut && $0.uniformity == nil } == true && plain?.adjusts == false)
        // With one color for all, it's a file as before.
        session.document?.layers[index].adjustment?.cameraRaw.skinTone?.group = nil
        manifest = try await saved(session, to: url)
        #expect(manifest["version"] as? Int == 33 && !"\(manifest)".contains("group ="))
    }

    /// A map of a real picture's size stays small, is the same after a round trip, and is made smaller when a picture has more.
    @Test func theMapIsSmall() throws {
        let width = 1600, height = 1200
        let owners = (0..<width * height).map { UInt8(min(6, max(0, ($0 % width) / 230 + Int(3 * sin(Double($0 / width) / 40)) / 3))) | ($0 % 5 == 0 ? PeopleInPicture.unclaimed : 0) }
        let people = PeopleInPicture(people: (0..<7).map { .init(head: CGRect(x: $0 * 500, y: 100, width: 300, height: 300), point: CGPoint(x: $0 * 600 + 200, y: 1200)) },
                                     owners: owners, width: width, height: height, size: CGSize(width: 4800, height: 3600))
        let color = AdjustmentColor(red: 0.8, green: 0.6, blue: 0.5), group = try SkinToneGroup(people, colors: Array(repeating: color, count: 7), leftOut: [2])
        #expect(group.map.width == 1280 && group.map.height == 960 && group.people.map(\.isLeftOut) == (0..<7).map { $0 == 2 })
        let data = try JSONEncoder().encode(group), read = try JSONDecoder().decode(SkinToneGroup.self, from: data)
        #expect(data.count < 60_000 && read == group && read.map.owners == group.map.owners, "\(data.count) bytes")
        for (index, person) in people.people.enumerated() {
            let at = group.point(of: index)
            #expect(hypot(at.x - person.point.x, at.y - person.point.y) < 0.01)
        }
        for (x, y) in [(300, 300), (1500, 2000), (4700, 3500), (2222, 1111)] {
            #expect(group.person(at: CGPoint(x: x, y: y)) == Int(owners[y / 3 * width + x / 3] & ~PeopleInPicture.unclaimed), "\(x), \(y)")
        }
        // Past the edges it is whoever is nearest.
        #expect(group.person(at: CGPoint(x: -500, y: 100)) == group.person(at: CGPoint(x: 1, y: 100)))
    }

    /// From outside, what is set for each of them can be changed, but not who or where they are.
    @Test func automationChangesWhatIsSetForEach() throws {
        var old = LayerAdjustment(kind: .cameraRaw)
        old.cameraRaw.skinTone = try Self.tone()
        old.cameraRaw.exposure = 0.3
        let group = try #require(old.cameraRaw.skinTone?.group)
        let sent = try #require(EditorAutomation.sent(old) as? [String: Any]), raw = try #require(sent["cameraRawSettings"] as? [String: Any])
        var tone = try #require(raw["skinTone"] as? [String: Any]), people = try #require(tone["group"] as? [String: Any])
        #expect(people["map"] == nil && people["place"] != nil && (people["people"] as? [Any])?.count == 4 && raw["exposure"] as? Double == 0.3)
        func changed(_ group: [String: Any]) throws -> LayerAdjustment {
            tone["group"] = group
            return try EditorAutomation.mergedAdjustment(old, with: ["cameraRawSettings": ["skinTone": tone]])
        }
        // Sent back as it came, nothing changes.
        #expect(try changed(people).cameraRaw == old.cameraRaw)
        #expect(try EditorAutomation.mergedAdjustment(old, with: ["cameraRawSettings": ["exposure": 0.5]]).cameraRaw.skinTone == old.cameraRaw.skinTone)
        var list = try #require(people["people"] as? [[String: Any]])
        list[0]["uniformity"] = 20
        list[1]["color"] = ["red": 0.7, "green": 0.5, "blue": 0.4]
        list[2]["isLeftOut"] = false
        let made = try #require(try changed(["people": list]).cameraRaw.skinTone?.group)
        #expect(made.people[0].uniformity == 20 && made.people[0].isAutomatic && !made.people[2].isLeftOut && made.map == group.map && made.place == group.place)
        #expect(made.people[1].color == AdjustmentColor(red: 0.7, green: 0.5, blue: 0.4) && !made.people[1].isAutomatic)
        // What isn't sent of someone stays: their color, and that it was picked.
        let short = try #require(try changed(["people": list.map { ["point": $0["point"]!] }]).cameraRaw.skinTone?.group)
        #expect(short.people.map(\.color) == group.people.map(\.color) && short.people.map(\.isAutomatic) == group.people.map(\.isAutomatic))
        // Nor can they be put in, taken out or moved.
        var moved = list, fewer = list
        moved[0]["point"] = [1, 1]
        fewer.removeLast()
        people["place"] = [1, 0, 0, 1, 0, 0]
        for wrong in [["people": moved], ["people": fewer], people, ["people": list + [list[0]]]] { #expect(throws: (any Error).self) { try changed(wrong) } }
        var plain = LayerAdjustment(kind: .cameraRaw)
        plain.cameraRaw.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.6, blue: 0.5))
        let whole = try #require(EditorAutomation.encoded(old.cameraRaw.skinTone))
        #expect(throws: (any Error).self) { try EditorAutomation.mergedAdjustment(plain, with: ["cameraRawSettings": ["skinTone": whole]]) }
        // One person's color changed is one picked.
        let picked = try EditorAutomation.mergedAdjustment(plain, with: ["cameraRawSettings": ["skinTone": ["color": ["red": 0.5, "green": 0.4, "blue": 0.3]]]])
        #expect(picked.cameraRaw.skinTone?.isAutomatic == false && picked.cameraRaw.skinTone?.color.red == 0.5)
        #expect(try EditorAutomation.mergedAdjustment(plain, with: ["cameraRawSettings": ["skinTone": ["uniformity": 20]]]).cameraRaw.skinTone?.isAutomatic == true)
        // All of it can be taken off.
        #expect(try EditorAutomation.mergedAdjustment(old, with: ["cameraRawSettings": ["skinTone": NSNull()]]).cameraRaw.skinTone == nil)
    }
}
