import AppKit
import ObjectiveC
import Testing
@testable import Compositor

/// A Camera Raw layer's mask and a liquify layer's warp stay on what they were made for: through changes to the canvas,
/// with a photo moved along with them, and in the panel that made them.
@MainActor struct MaskAndLiquifyPlacementTests {
    private func grays(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: true)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: true, context: context)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: image.width * image.height))
    }
    private func cut(_ image: CGImage, _ rect: CGRect) throws -> CGImage {
        let context = try BrushRaster.context(width: Int(rect.width), height: Int(rect.height), mask: false)
        BrushRaster.draw(image, in: CGRect(x: -rect.minX, y: -rect.minY, width: CGFloat(image.width), height: CGFloat(image.height)), mask: false, context: context)
        return try #require(context.makeImage())
    }
    private func grow(_ session: EditorSession, _ width: Int, _ height: Int, anchor: Int = 4) async throws {
        session.applyDocumentSize(try await CanvasResizer.shared.resize(try #require(session.projectSnapshot()),
            to: CanvasSizeOptions(width: width, height: height, anchor: anchor)), actionName: "Canvas Size")
    }
    private func liquifyLayer(_ session: EditorSession) throws -> ImageLayer { try #require(session.document?.layers.first { $0.isLiquifyLayer }) }
    private func select(_ session: EditorSession, _ rect: CGRect) {
        session.selectTool(.marquee)
        session.beginLasso(at: rect.origin, mode: .replace)
        session.dragMarquee(to: CGPoint(x: rect.maxX, y: rect.maxY), square: false, fromCenter: false)
        session.finishLasso()
    }
    private func brush(_ session: EditorSession, diameter: CGFloat, from: CGPoint, to: CGPoint) throws {
        session.selectLayer(try liquifyLayer(session).id)
        session.isMaskSelected = false
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.diameter = diameter; session.brushSettings.hardness = 0.3; session.brushSettings.opacity = 1
        session.brushSettings.liquify = .push
        session.beginBrush(at: from); session.continueBrush(at: to); session.finishBrushImmediately()
        #expect(session.brushError == nil)
    }

    // MARK: Camera Raw's masks

    /// The canvas made larger, a gradient's mask goes on over the new part as the gradient does: otherwise it is hidden
    /// there until the panel is opened and anything in it touched, which changes that part of the picture.
    @Test func aGradientGoesOnOverALargerCanvas() async throws {
        var linear = CameraRawMaskSource(kind: .linear), radial = CameraRawMaskSource(kind: .radial)
        linear.start = CGPoint(x: 60, y: 20); linear.end = CGPoint(x: 60, y: 60)
        radial.center = CGPoint(x: 60, y: 45); radial.radiusX = 36; radial.radiusY = 20; radial.isInverted = true
        for source in [linear, radial] {
            for anchor in [0, 4, 8] {
                let session = try await CameraRawMaskPanelTests.panel()
                await session.makeCameraRawMask(source.kind)
                session.changeCameraRawMask { $0 = source }
                await session.commitFilter()
                let before = session.document?.layers
                try await grow(session, 200, 150, anchor: anchor)
                let layer = try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw })
                let kept = try #require(layer.adjustment?.cameraRawMask, "\(source.kind), anchor \(anchor): dropped")
                let size = CGSize(width: 200, height: 150)
                let drawn = try grays(try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(shape: kept), size: size, place: layer.transform, picture: nil)))
                let there = try grays(try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(base: layer.mask), size: size, place: layer.transform, picture: nil)))
                let worst = zip(drawn, there).map { abs(Int($0) - Int($1)) }.max() ?? 0
                #expect(worst <= 1, "\(source.kind), anchor \(anchor): the mask and what it was made from are \(worst) apart")
                // Made smaller again it has more than enough, and is left as it is.
                try await grow(session, 160, 100, anchor: anchor)
                #expect(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw }?.mask?.asset.image === layer.mask?.asset.image)
                session.undo(); session.undo()
                #expect(session.document?.layers == before)
            }
        }
    }

    /// Painted on, a mask is no gradient any more: its pixels stay as they are, and hide past them.
    @Test func aPaintedMaskIsLeftAlone() async throws {
        let session = try await CameraRawMaskPanelTests.panel()
        await session.makeCameraRawMask(.linear)
        await session.paintCameraRawMask()
        session.brushSettings.diameter = 20
        session.beginBrush(at: CGPoint(x: 20, y: 70)); session.continueBrush(at: CGPoint(x: 90, y: 70)); session.finishBrushImmediately()
        let painted = try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw })
        #expect(painted.adjustment?.cameraRawMask == nil)
        try await grow(session, 200, 150)
        let after = try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw })
        #expect(after.mask?.asset.image === painted.mask?.asset.image && after.maskTransform.origin == CGPoint(x: 40, y: 30))
    }

    /// The color picker's square dragged in over several colors with the mouse button held, as one press.
    private func dragInPicker(_ session: EditorSession) throws {
        let method = try #require(class_getClassMethod(NSEvent.self, #selector(getter: NSEvent.pressedMouseButtons)))
        let held: @convention(block) (AnyObject) -> Int = { _ in 1 }
        let real = method_setImplementation(method, imp_implementationWithBlock(held))
        defer { method_setImplementation(method, real) }
        for step in 1...4 {
            session.colorPicker?.pick(PaletteColor(red: 0.1, green: 0.2 * CGFloat(step), blue: 0.3))
            session.previewDialogColor()
        }
    }
    /// Dragged over many colors in one press, the color picker makes one step, and its Cancel none: the color is back.
    @Test(arguments: [false, true]) func theColorPickerIsOneStepOrNone(commits: Bool) async throws {
        let session = try await CameraRawMaskPanelTests.panel()
        session.pickCameraRawMaskColor(AdjustmentColor(red: 0.8, green: 0.1, blue: 0.1))
        while session.cameraRawMaskEdit?.recipe.shape == nil { try await Task.sleep(for: .milliseconds(5)) }
        await session.settleCameraRawMask()
        let edit = try #require(session.filterEdit), masks = try #require(session.cameraRawMaskEdit), before = masks.recipe.shape?.color
        let steps = edit.settingsPast.count
        session.openCameraRawMaskColorPicker()
        try dragInPicker(session)
        session.closeColorPicker(commit: commits)
        await session.settleCameraRawMask()
        #expect((masks.recipe.shape?.color == before) == !commits, "\(String(describing: masks.recipe.shape?.color))")
        #expect(edit.settingsPast.count == steps + (commits ? 1 : 0) && masks.past.count == edit.settingsPast.count, "\(edit.settingsPast.count - steps) steps")
        session.cancelFilter()
    }

    /// Unlinked from its layer or turned off, a mask stays so when the panel changes its shape; a new one is on; and the
    /// Brush tile leaves one that can be painted on.
    @Test func thePanelLeavesAMasksLinkAndPaintsOnOneTurnedOff() async throws {
        let session = try await CameraRawMaskPanelTests.panel()
        await session.makeCameraRawMask(.radial)
        await session.commitFilter()
        let id = try #require(session.document?.layers.last?.id)
        session.selectLayer(id)
        session.toggleMaskLink(id)
        session.toggleLayerMask()
        try await CameraRawMaskPanelTests.open(session)
        session.changeCameraRawMask { $0.feather = 20 }
        await session.settleCameraRawMask()
        var mask: LayerMask? { session.document?.layers.last?.mask }
        #expect(mask?.isLinked == false && mask?.isEnabled == false)
        await session.makeCameraRawMask(.linear); await session.settleCameraRawMask()
        #expect(mask?.isLinked == false && mask?.isEnabled == true)
        session.undoFilterChange(); await session.settleCameraRawMask()
        #expect(session.document?.layers.last?.adjustment?.cameraRawMask?.feather == 20 && mask?.isEnabled == false)
        await session.commitFilter()
        session.selectLayer(id)
        try await CameraRawMaskPanelTests.open(session)
        await session.paintCameraRawMask()
        #expect(session.canPaint, "\(session.paintRefusal ?? "")")
        #expect(mask?.isLinked == false && mask?.isEnabled == true)
    }

    /// The photo moved since its mask was made: Invert turns that mask round, and doesn't make another from the picture as it
    /// is now, which is what Update is for. Undone and done again it's the same.
    @Test func invertTurnsRoundAMaskOfAnEarlierPicture() async throws {
        for color in [false, true] {
            let session = try await CameraRawMaskPanelTests.panel()
            if color { session.pickCameraRawMaskColor(AdjustmentColor(red: 0.8, green: 0.1, blue: 0.1)) } else { await session.makeCameraRawMask(.luminance) }
            while session.cameraRawMaskEdit?.recipe.shape == nil { try await Task.sleep(for: .milliseconds(5)) }
            await session.settleCameraRawMask()
            await session.commitFilter()
            func current() throws -> [UInt8] { try grays(try #require(session.document?.layers.last?.mask?.asset.image)) }
            func apart(_ a: [UInt8], _ b: [UInt8], turned: Bool) -> Int { zip(a, b).map { abs((turned ? 255 - Int($0) : Int($0)) - Int($1)) }.max() ?? 0 }
            let made = try current()
            session.document?.layers[0].transform.origin = CGPoint(x: 40, y: 10)
            try await CameraRawMaskPanelTests.open(session)
            let masks = try #require(session.cameraRawMaskEdit)
            while masks.sample == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(masks.isOutdated)
            session.invertCameraRawMask(); await session.settleCameraRawMask()
            #expect(try apart(made, current(), turned: true) <= 1 && masks.isOutdated)
            // Others drawn since, so what was drawn for it is no longer at hand.
            for step in 1...4 { session.changeCameraRawMask { if color { $0.tolerance = Double(step * 9) } else { $0.low = Double(step * 9) } }; await session.settleCameraRawMask() }
            #expect(!masks.isOutdated)
            for _ in 1...4 { session.undoFilterChange(); await session.settleCameraRawMask() }
            #expect(try apart(made, current(), turned: true) <= 1 && masks.isOutdated)
            session.undoFilterChange(); await session.settleCameraRawMask()
            #expect(try apart(made, current(), turned: false) == 0)
            // Update makes it again.
            session.redoFilterChange(); await session.settleCameraRawMask()
            await session.updateCameraRawMask(); await session.settleCameraRawMask()
            #expect(try apart(made, current(), turned: true) > 20 && !masks.isOutdated)
            session.cancelFilter()
        }
    }

    /// The subject is looked for in the picture given, never handed over from another one that was at the same address
    /// before it was let go: a fresh picture comes with each opening of the panel.
    @Test func theSubjectIsThatOfThePictureUnderneath() throws {
        func plain(_ gray: CGFloat, dot: Bool) throws -> CGImage {
            let context = try BrushRaster.context(width: 384, height: 384, mask: false)
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 384, height: 384))
            if dot {
                context.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.1, alpha: 1))
                context.fillEllipse(in: CGRect(x: 120, y: 120, width: 140, height: 140))
            }
            return try #require(context.makeImage())
        }
        // Both kept, so neither has the other's address: the dot is found, and nothing in the flat gray.
        let dot = try plain(0.8, dot: true), flat = try plain(0.5, dot: false)
        #expect((try? SubjectRemoval.subjectMask(dot)) != nil)
        #expect(throws: SubjectRemoval.Failure.self) { try SubjectRemoval.subjectMask(flat) }
        var reused = 0, wrong = 0
        for _ in 0..<10 {
            let address = try autoreleasepool { () -> ObjectIdentifier in
                let gone = try plain(0.8, dot: true)
                _ = try SubjectRemoval.subjectMask(gone)
                return ObjectIdentifier(gone)
            }
            // Flat ones until one of them lies where the dot's picture was.
            var others: [CGImage] = []
            while others.count < 64, others.last.map({ ObjectIdentifier($0) }) != address { others.append(try plain(0.5, dot: false)) }
            guard let last = others.last, ObjectIdentifier(last) == address else { continue }
            reused += 1
            if (try? SubjectRemoval.subjectMask(last)) != nil { wrong += 1 }
        }
        #expect(wrong == 0, "a flat gray was given the subject of the picture before it \(wrong) times of the \(reused) it had its address")
    }

    // MARK: Liquify layers

    /// A photo and the liquify layer over it moved together, in a folder or both selected: the warp goes with the face,
    /// through a mask that reaches the canvas's edge or without one.
    @Test(arguments: [false, true], [false, true])
    func theWarpGoesWithItsPhoto(masked: Bool, inFolder: Bool) async throws {
        let session = EditorSession(), image = try FaceLiquifyTests.photo()
        session.createDocument(width: 900, height: 900)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.document?.layers[0].transform.origin = .zero
        let photo = try #require(session.document?.layers.first?.id), id = try LiquifyLayerTests.addFaceLayer(session)
        if masked {
            select(session, CGRect(x: 0, y: 0, width: 600, height: 720))
            session.selectLayer(id)
            session.addMask()
        }
        let before = try await LiquifyLayerTests.export(session)
        if inFolder {
            var folder = ImageLayer(name: "Folder", blankSize: try #require(session.document?.size))
            folder.isGroup = true
            session.document?.layers.insert(folder, at: 0)
            for index in try #require(session.document?.layers.indices) where session.document?.layers[index].isGroup == false { session.document?.layers[index].parentID = folder.id }
            session.selectLayers([folder.id], primary: folder.id)
        } else { session.selectLayers([id, photo], primary: photo) }
        session.nudgeLayer(dx: 150, dy: 100)
        #expect(session.document?.layers.first { $0.id == photo }?.transform.origin == CGPoint(x: 150, y: 100))
        // Clear of the photo's own edge, which the canvas's cut off before.
        let inside = CGRect(x: 60, y: 60, width: 480, height: 600)
        let apart = try LiquifyLayerTests.difference(cut(before, inside), cut(try await LiquifyLayerTests.export(session), inside.offsetBy(dx: 150, dy: 100)))
        #expect(apart.mean < 0.2 && apart.most <= 3, "most \(apart.most), mean \(apart.mean)")
    }

    /// On a canvas made larger a stroke lays the layer over all of it; its mask stays where it was.
    @Test func aStrokeLeavesTheLayersMaskWhereItWas() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try LiquifyLayerTests.photoSession(), id = try LiquifyLayerTests.addFaceLayer(session)
        select(session, CGRect(x: 0, y: 0, width: 200, height: 720))
        session.selectLayer(id)
        session.addMask()
        session.deselect()
        try await grow(session, 1000, 1000)
        let place = try liquifyLayer(session).maskTransform, before = try await LiquifyLayerTests.export(session)
        try brush(session, diameter: 60, from: CGPoint(x: 970, y: 970), to: CGPoint(x: 980, y: 970))
        let now = try liquifyLayer(session).maskTransform
        #expect(now.samePlacement(as: place), "\(place.size) became \(now.size)")
        let rest = CGRect(x: 0, y: 0, width: 880, height: 880)
        let apart = try LiquifyLayerTests.difference(cut(before, rest), cut(try await LiquifyLayerTests.export(session), rest))
        #expect(apart.most <= 2, "most \(apart.most), mean \(apart.mean)")
    }

    /// One eye's own sliders stay on that eye when the canvas was mirrored and the layer is brushed anywhere at all.
    @Test func oneEyesSlidersStayOnThatEye() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try LiquifyLayerTests.photoSession(), id = try LiquifyLayerTests.addFaceLayer(session)
        var adjustment = try #require(session.activeLayer?.adjustment), face = FaceAdjustments()
        face.leftEye.size = 100
        let faces = try #require(adjustment.liquifySettings?.face?.faces)
        adjustment.liquifySettings?.setFace(FaceWarp(faces: faces, adjustments: [face]))
        session.updateAdjustment(id, value: adjustment)
        session.flipCanvas(horizontally: true)
        let before = try await LiquifyLayerTests.export(session)
        try brush(session, diameter: 20, from: CGPoint(x: 8, y: 712), to: CGPoint(x: 10, y: 712))
        let rest = CGRect(x: 40, y: 40, width: 520, height: 640)
        let apart = try LiquifyLayerTests.difference(cut(before, rest), cut(try await LiquifyLayerTests.export(session), rest))
        #expect(apart.most <= 2, "most \(apart.most), mean \(apart.mean)")
    }

    /// A photo reaching past a cropped canvas, warped up to its edge: the canvas made larger again shows no tear there.
    @Test func aLargerCanvasShowsNoTear() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try LiquifyLayerTests.photoSession()
        session.selectTool(.crop)
        session.cropRect = CGRect(x: 0, y: 0, width: 300, height: 720)
        await session.commitCrop()
        session.addAdjustment(.liquify)
        try brush(session, diameter: 200, from: CGPoint(x: 230, y: 300), to: CGPoint(x: 290, y: 300))
        try await grow(session, 600, 720, anchor: 3)
        let bytes = try FaceLiquifyTests.bytes(try await LiquifyLayerTests.export(session))
        func step(_ x: Int) -> Int {
            (150..<600).map { row in (0..<3).map { abs(Int(bytes[(row * 600 + x) * 4 + $0]) - Int(bytes[(row * 600 + x - 1) * 4 + $0])) }.max() ?? 0 }.max() ?? 0
        }
        let usual = (310..<400).map(step).max() ?? 0
        #expect(step(300) <= usual * 3, "\(step(300)) between neighbors at the old edge, \(usual) at most past it")
    }

    enum Growth: CaseIterable { case out, around, twice, mirrored, turned, large, masked, cut }
    /// The same all round, for moves inward, outward and along each edge and a face's sliders by one, on a canvas with a cell
    /// to a pixel and on a larger one: what was on it stays as it was, no line shows where its edges were, and undoing takes
    /// all of it back.
    @Test(arguments: Growth.allCases, [false, true]) func theOldCanvasStaysAsItWasWhenItGrows(_ growth: Growth, _ face: Bool) async throws {
        // Smooth, so that a line in it can only be the warp's.
        let big = growth == .large ? 6 : 1, side = 900 * big, page = CGRect(x: 0, y: 0, width: 400 * big, height: 300 * big)
        let context = try BrushRaster.context(width: side, height: side, mask: false)
        let colors = [CGColor(srgbRed: 1, green: 0.1, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.1, green: 0.9, blue: 1, alpha: 1)] as CFArray
        context.drawLinearGradient(try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: nil)),
                                   start: .zero, end: CGPoint(x: side, y: side), options: [])
        let image = try #require(context.makeImage()), session = EditorSession()
        session.createDocument(width: Int(page.width), height: Int(page.height))
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.document?.layers[0].transform = LayerTransform(origin: CGPoint(x: -250 * big, y: -300 * big), size: CGSize(width: side, height: side))
        session.addAdjustment(.liquify)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment), settings = try #require(adjustment.liquifySettings)
        let columns = settings.columns, rows = settings.rows, unit = Double(columns) / 400
        if face {
            var sliders = FaceAdjustments(); sliders.faceWidth = 100; sliders.eyeSize = 80
            let landmarks = FaceLiquifyTests.face().mapped { CGPoint(x: ($0.x * 0.6 + 170) * unit, y: ($0.y * 0.6 - 60) * unit) }
            settings.setFace(FaceWarp(faces: [landmarks], adjustments: [sliders]))
        } else {
            var values = [Float](repeating: 0, count: columns * rows * 2)
            for (x, y, dx, dy) in [(0.0, 90.0, 20.0, 4.0), (400, 100, 18, -9), (150, 0, 12, 14), (260, 300, -10, 16), (400, 300, -14, 9)] {
                let reach = 70 * unit
                for row in max(0, Int(y * unit - reach))..<min(rows, Int(y * unit + reach) + 1) { for column in max(0, Int(x * unit - reach))..<min(columns, Int(x * unit + reach) + 1) {
                    let far = hypot(Double(column) + 0.5 - x * unit, Double(row) + 0.5 - y * unit) / reach, share = far < 1 ? (1 - far * far) * (1 - far * far) : 0
                    values[(row * columns + column) * 2] += Float(dx * unit * share); values[(row * columns + column) * 2 + 1] += Float(dy * unit * share)
                } }
            }
            settings.setBrush(LiquifyField(columns: columns, rows: rows, values: values))
        }
        adjustment.liquifySettings = settings
        session.updateAdjustment(id, value: adjustment)
        if growth == .masked {
            select(session, CGRect(x: 0, y: 0, width: 400, height: 150)); session.selectLayer(id); session.addMask(); session.deselect()
        }
        if growth == .mirrored { session.flipCanvas(horizontally: true) }
        if growth == .turned { session.rotateCanvas(clockwise: true) }
        // Only photo of the canvas's size, with nothing past it.
        if growth == .cut { session.document?.layers[0].transform = LayerTransform(origin: .zero, size: page.size) }
        let first = try #require(session.document), before = try await LiquifyLayerTests.export(session)
        let old = first.size, by = CGFloat(90 * big)
        if growth == .twice { try await grow(session, Int(old.width) + 5, Int(old.height) + 4) }
        let sides = growth == .out ? 0 : by
        try await grow(session, Int(old.width + sides + by), Int(old.height + sides + by), anchor: growth == .out ? 0 : 4)
        let after = try await LiquifyLayerTests.export(session)
        // Where the old canvas is on the new one, from where the photo went.
        let was = first.layers[0].transform.origin, now = try #require(session.document?.layers[0].transform.origin)
        let there = CGRect(origin: CGPoint(x: now.x - was.x, y: now.y - was.y), size: old)
        let inside = try FaceLiquifyTests.bytes(cut(after, there)), was8 = try FaceLiquifyTests.bytes(before), width = Int(old.width)
        // A face's sliders are worked out anew: what it draws from past the canvas's edge is what lies there now.
        let warp = try #require(first.layers.first { $0.isLiquifyLayer }), moves = try #require(warp.adjustment?.liquifySettings?.drawn)
        let cells = try #require(warp.adjustment?.liquifySettings?.placement(warp.transform)), toCells = cells.inverted(), values = moves.values
        func drawsFromPast(_ x: Int, _ y: Int) -> Bool {
            let cell = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(toCells)
            return (-1...1).contains { dy in (-1...1).contains { dx in
                let column = min(max(Int(cell.x) + dx, 0), moves.columns - 1), row = min(max(Int(cell.y) + dy, 0), moves.rows - 1), index = (row * moves.columns + column) * 2
                let from = CGPoint(x: Double(column) + 0.5 + Double(values[index]), y: Double(row) + 0.5 + Double(values[index + 1])).applying(cells)
                return !CGRect(origin: .zero, size: old).insetBy(dx: 0.499, dy: 0.499).contains(from)
            } }
        }
        var worst = 0, past = 0
        for y in 0..<Int(old.height) where !LiquifyLayerTests.same(was8, inside, y * width * 4..<(y + 1) * width * 4) {
            for x in 0..<width {
                let index = (y * width + x) * 4, apart = (0..<4).map { abs(Int(was8[index + $0]) - Int(inside[index + $0])) }.max() ?? 0
                if face, apart > 1, drawsFromPast(x, y) { past += 1 } else { worst = max(worst, apart) }
            }
        }
        #expect(worst <= 1 && past * 100 < was8.count / 4, "\(worst); \(past) drawn from past the edge")
        if growth != .cut, growth != .masked {
            let bytes = try FaceLiquifyTests.bytes(after), width = after.width
            var most = 0
            for row in 1..<after.height { for column in stride(from: 1, to: width, by: row % 5 == 0 ? 1 : 5) { for c in 0..<3 {
                let here = Int(bytes[(row * width + column) * 4 + c])
                most = max(most, abs(here - Int(bytes[(row * width + column - 1) * 4 + c])), abs(here - Int(bytes[((row - 1) * width + column) * 4 + c])))
            } } }
            #expect(most <= 3, "\(most) between neighbors")
        }
        session.undo()
        if growth == .twice { session.undo() }
        #expect(session.document?.layers == first.layers)
        #expect(try LiquifyLayerTests.difference(before, try await LiquifyLayerTests.export(session)).most == 0)
    }
}
