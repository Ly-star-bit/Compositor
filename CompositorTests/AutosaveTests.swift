import AppKit
import Testing
@testable import Compositor

/// Recovery copies of unsaved work (`ProjectAutosave`, `RecoveryStore`), each test in a folder of its own.
@MainActor
struct AutosaveTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorAutosaveTests-\(UUID())", isDirectory: true)
    private var recovery: URL { folder.appendingPathComponent("Recovery", isDirectory: true) }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    private func cleanUp() {
        chmod(recovery.path, 0o700)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A run of the app: a workspace keeping its copies in `recovery`. Letting go of it without `finish` is a crash.
    private func run(limit: Int = RecoveryStore.defaultLimit, space: Int = .max) throws -> ProjectWorkspace {
        let workspace = ProjectWorkspace()
        let defaults = try #require(UserDefaults(suiteName: "CompositorAutosaveTests"))
        workspace.startAutosave(in: RecoveryStore(folder: recovery, limit: limit, availableSpace: { _ in space }), defaults: defaults)
        workspace.autosave?.pointerIsDown = { false }
        return workspace
    }

    private func image(_ width: Int = 40, _ height: Int = 30, seed: Int = 1) throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for i in 0..<width * height {
            pixels[i * 4] = UInt8((i * 7 * seed) % 256); pixels[i * 4 + 1] = UInt8((i * 13 + seed) % 256)
            pixels[i * 4 + 2] = UInt8((i / width * 5) % 256); pixels[i * 4 + 3] = 255
        }
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Layer \(seed)")
    }

    private func mask(_ width: Int = 20, _ height: Int = 10) throws -> LayerMask {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for i in 0..<width * height { pixels[i] = UInt8((i * 3) % 256) }
        let image = try #require(context.makeImage())
        return LayerMask(asset: ImportedImage(image: image, thumbnail: image, name: "Layer Mask"))
    }

    /// The bytes of an image, straight from its rows, in a layout of its own depth.
    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = image.colorSpace?.model == .monochrome ? try BrushRaster.context(width: image.width, height: image.height, mask: true)
            : image.bitmapInfo.contains(.floatComponents) ? try DeepLayer.hdr(image)
            : image.bitsPerComponent == 16 ? try DeepLayer.canonical(image) : try BrushRaster.copy(image)
        if image.colorSpace?.model == .monochrome {
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: true, context: context)
        }
        return Array(UnsafeRawBufferPointer(start: try #require(context.data), count: context.bytesPerRow * image.height))
    }

    /// Every file in `folder` by its path there, with its inode and what it holds.
    private func files(in folder: URL) throws -> [String: (inode: UInt64, data: Data)] {
        var result: [String: (UInt64, Data)] = [:]
        for case let path as String in try #require(FileManager.default.enumerator(atPath: folder.path)) {
            let url = folder.appendingPathComponent(path)
            var status = stat()
            guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { continue }
            result[path] = (status.st_ino, try Data(contentsOf: url))
        }
        return result
    }

    /// The names of the whole copies in the recovery folder.
    private func copies() -> [URL] {
        guard let paths = FileManager.default.enumerator(atPath: recovery.path) else { return [] }
        return paths.compactMap { $0 as? String }.filter { $0.hasSuffix("/copy.comp") && !$0.contains(".writing") }
            .map { recovery.appendingPathComponent($0) }
    }

    private func edit(_ session: EditorSession, _ name: String = "Edit", _ change: (inout ImageLayer) -> Void) {
        session.beginEdit(name)
        if let index = session.document?.layers.indices.last { change(&session.document!.layers[index]) }
        session.endEdit()
    }

    /// A project with some of everything a layer can hold.
    private func fill(_ session: EditorSession) async throws {
        session.createDocument(width: 120, height: 90, resolution: 144)
        session.insert(try image())
        // Painted: its pixels are the pieces of a raster.
        session.selectTool(.brush)
        session.brushSettings.diameter = 9
        session.beginBrush(at: CGPoint(x: 50, y: 40))
        session.continueBrush(at: CGPoint(x: 70, y: 50))
        await session.finishBrush()
        #expect(session.activeLayer?.asset?.raster != nil)
        // 16-bit and HDR layers, with values between and beyond what 8 bits hold.
        let deep = try DeepLayer.context(width: 32, height: 8)
        let wide = try #require(deep.data).assumingMemoryBound(to: UInt16.self)
        for i in 0..<32 * 8 { for c in 0..<3 { wide[i * 4 + c] = UInt16(20_000 + i * 11 + c) }; wide[i * 4 + 3] = 65535 }
        session.insert(try DeepLayer.asset(try #require(deep.makeImage()), name: "Deep"))
        let hdr = try DeepLayer.context(width: 16, height: 8, hdr: true)
        let halves = try #require(hdr.data).assumingMemoryBound(to: Float16.self)
        for i in 0..<16 * 8 { for c in 0..<3 { halves[i * 4 + c] = Float16(i) / 32 }; halves[i * 4 + 3] = 1 }
        session.insert(try DeepLayer.wideAsset(try #require(hdr.makeImage()), name: "HDR"))
        #expect(session.activeLayer?.asset?.isHDR == true)
        session.beginEdit("Mask")
        var masked = try mask()
        masked.isEnabled = false
        masked.isLinked = false
        masked.placement = LayerTransform(origin: CGPoint(x: 12, y: 7), size: CGSize(width: 40, height: 20))
        session.document?.layers[1].mask = masked
        session.document?.layers[0].mask = try mask(40, 30)
        session.document?.layers[1].opacity = 0.35
        session.document?.layers[1].blendMode = .multiply
        session.endEdit()
        var effects = LayerEffects()
        effects.stroke = StrokeEffect(size: 8, red: 0.1, green: 0.8, blue: 0.2, opacity: 0.9, inside: false)
        effects.shadow = ShadowEffect(angle: 45, distance: 15, blur: 10, red: 0.2, green: 0.2, blue: 0.3, opacity: 0.75)
        session.setEffects(effects, on: session.document!.layers[0].id)
        var style = LayerTextStyle()
        style.content = "Recovered"
        #expect(session.applyText(TextDraft(documentID: session.document!.id, layerID: nil, origin: CGPoint(x: 5, y: 5), style: style)))
        let gif = try GIFLayerTests().fixture()
        await session.importImages([gif])
        try FileManager.default.removeItem(at: gif)
        #expect(session.activeLayer?.gifAnimation != nil)
        await session.duplicateGIFFrame(at: 0, for: session.activeLayerID!)
        // Adjustment layers, one with a table of its own, in a folder; one clipped to the photo.
        var curves = CurvesSettings()
        curves.channels[0] = [CurvePoint(x: 0, y: 10), CurvePoint(x: 120, y: 160), CurvePoint(x: 255, y: 240)]
        var look = ColorLookSettings()
        look.look = ColorLook.importedID
        look.importedName = "Mine"
        look.table = try ColorLook.readCube(Data("LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n0.5 0.5 0.5\n".utf8)).table
        session.beginEdit("Adjustments")
        let group = ImageLayer(id: UUID(), asset: nil, name: "Folder", isVisible: false,
                               transform: LayerTransform(origin: .zero, size: CGSize(width: 120, height: 90)), isGroup: true, opacity: 0.6)
        var one = ImageLayer(name: "Curves", blankSize: CGSize(width: 120, height: 90))
        one.adjustment = LayerAdjustment(kind: .curves, curves: curves)
        one.parentID = group.id
        one.mask = try mask(120, 90)
        var two = ImageLayer(name: "Look", blankSize: CGSize(width: 120, height: 90))
        two.adjustment = LayerAdjustment(kind: .colorLookup, colorLookSettings: look)
        two.parentID = group.id
        var clipped = ImageLayer(name: "Clipped", blankSize: CGSize(width: 120, height: 90))
        clipped.adjustment = LayerAdjustment(kind: .invert)
        clipped.maskSourceID = session.document!.layers[0].id
        session.document!.layers.insert(clipped, at: 1)
        session.document!.layers += [one, two, group]
        session.document!.guides = [CanvasGuide(id: UUID(), axis: .vertical, position: 33)]
        session.endEdit()
    }

    /// `b` is `a`: every record of every layer, and every pixel at its layer's own depth.
    private func expectSame(_ a: ProjectSnapshot, _ b: ProjectSnapshot) throws {
        #expect(a.manifest.layers.map(\.name) == b.manifest.layers.map(\.name))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        func records(_ snapshot: ProjectSnapshot) throws -> String {
            var manifest = snapshot.manifest
            manifest.version = 1
            for index in manifest.layers.indices { manifest.layers[index].adjustment?.colorLookSettings?.tableFile = nil }
            return String(decoding: try encoder.encode(manifest), as: UTF8.self)
        }
        #expect(try records(a) == records(b))
        for (kind, one, two) in [("image", a.images, b.images), ("mask", a.masks, b.masks)] {
            #expect(Set(one.keys) == Set(two.keys))
            for (id, asset) in one {
                let other = try #require(two[id]), name = a.manifest.layers.first { $0.id == id }?.name ?? "?"
                #expect((asset.deep != nil) == (other.deep != nil) && asset.isHDR == other.isHDR)
                let before = try DeepLayer.flattened(asset) ?? asset.image, after = other.deep ?? other.image
                #expect(before.width == after.width && before.height == after.height && before.bitsPerComponent == after.bitsPerComponent)
                #expect(try bytes(before) == bytes(after), "\(name)’s \(kind)")
            }
        }
        #expect(Set(a.animations.keys) == Set(b.animations.keys))
        for (id, animation) in a.animations {
            let other = try #require(b.animations[id])
            #expect(animation.source.data == other.source.data && animation.frameOrder == other.frameOrder)
        }
        for (one, two) in zip(a.manifest.layers, b.manifest.layers) {
            // A .cube file keeps six decimals.
            let table = one.adjustment?.colorLookSettings?.table?.values ?? [], other = two.adjustment?.colorLookSettings?.table?.values ?? []
            #expect(table.count == other.count && zip(table, other).allSatisfy { abs($0 - $1) < 0.00001 })
        }
    }

    // MARK: Recovery

    /// The point of it all: work with some of everything in it, the app gone without a word, and all of it back.
    @Test func everythingComesBackAfterACrash() async throws {
        defer { cleanUp() }
        let before: ProjectSnapshot
        do {
            let workspace = try run()
            let session = workspace.current.session
            try await fill(session)
            workspace.current.defaultName = "Poster"
            before = try #require(session.projectSnapshot())
            #expect(await workspace.autosave!.copyChanged())
            #expect(copies().count == 1)
        }
        let workspace = try run()
        let autosave = try #require(workspace.autosave)
        await autosave.findLeftBehind()
        let copy = try #require(autosave.recovered.first)
        #expect(autosave.recovered.count == 1 && copy.record.name == "Poster" && abs(copy.record.date.timeIntervalSinceNow) < 60)
        #expect(copy.record.width == 120 && copy.record.layerCount == before.manifest.layers.count)
        #expect(await autosave.recover(copy) == nil)
        #expect(workspace.tabs.count == 1 && workspace.current.title == "Poster", "in place of the empty tab")
        let session = workspace.current.session
        #expect(session.isModified && session.projectURL == nil && !session.canUndo, "unsaved work, as it was")
        try expectSame(before, try #require(session.projectSnapshot()))
        #expect(autosave.recovered.isEmpty)
    }

    /// Opened again and lost again before the next copy is due, it's still there.
    @Test func aRecoveredCopyOutlivesAnotherCrash() async throws {
        defer { cleanUp() }
        for round in 0..<3 {
            let workspace = try run()
            let autosave = try #require(workspace.autosave)
            await autosave.findLeftBehind()
            if round == 0 {
                workspace.current.session.createDocument(width: 40, height: 30)
                workspace.current.session.insert(try image())
                await autosave.copyChanged()
            } else {
                #expect(autosave.recovered.count == 1)
                #expect(await autosave.recover(try #require(autosave.recovered.first)) == nil)
                #expect(workspace.current.session.document?.layers.count == 1)
            }
        }
        #expect(copies().count == 1)
    }

    /// Crashes on separate runs of the same unsaved photo leave one recovered entry, not a list of look-alikes.
    @Test func repeatedCrashesOfTheSamePhotoAreOfferedOnce() async throws {
        defer { cleanUp() }
        let source = folder.appendingPathComponent("Photo.jpg")
        try Data("photo".utf8).write(to: source)
        for round in 0..<3 {
            do {
                let workspace = try run()
                let session = workspace.current.session
                session.createDocument(width: 40, height: 30)
                session.insert(try image(seed: round + 1))
                session.sourceImageURL = source
                workspace.current.defaultName = "Photo"
                await workspace.autosave!.copyChanged()
            }
        }
        #expect(copies().count == 3)
        do {
            let workspace = try run()
            await workspace.autosave!.findLeftBehind()
            #expect(workspace.autosave!.recovered.count == 1 && workspace.autosave!.recovered.first?.record.name == "Photo")
            #expect(workspace.autosave!.recovered.first?.earlier.count == 2 && copies().count == 3, "and nothing is deleted unasked")
        }
        // A different unsaved document is still offered beside it.
        do {
            let other = try run()
            let session = other.current.session
            session.createDocument(width: 40, height: 30)
            session.insert(try image(seed: 9))
            other.current.defaultName = "Other"
            await other.autosave!.copyChanged()
        }
        do {
            let next = try run()
            await next.autosave!.findLeftBehind()
            #expect(Set(next.autosave!.recovered.map(\.record.name)) == ["Photo", "Other"])
            // The newest deleted, the one before it is offered, until there is none.
            for left in [1, 0] {
                let photo = try #require(next.autosave!.recovered.first { $0.record.name == "Photo" })
                #expect(await next.autosave!.delete(photo) == nil)
                #expect(next.autosave!.recovered.first { $0.record.name == "Photo" }?.earlier.count == left)
            }
            let last = try #require(next.autosave!.recovered.first { $0.record.name == "Photo" })
            #expect(await next.autosave!.recover(last) == nil)
            #expect(next.autosave!.recovered.map(\.record.name) == ["Other"])
        }
    }

    /// The newest can't be opened: those behind it are offered beside it, and it is still there.
    @Test func aCopyThatCannotBeOpenedShowsThoseBeforeIt() async throws {
        defer { cleanUp() }
        let source = folder.appendingPathComponent("Photo.jpg")
        try Data("photo".utf8).write(to: source)
        for round in 0..<2 {
            let workspace = try run()
            let session = workspace.current.session
            session.createDocument(width: 40, height: 30)
            session.insert(try image(seed: round + 1))
            session.sourceImageURL = source
            workspace.current.defaultName = "Photo"
            await workspace.autosave!.copyChanged()
        }
        let next = try run(), autosave = try #require(next.autosave)
        await autosave.findLeftBehind()
        let newest = try #require(autosave.recovered.first)
        #expect(autosave.recovered.count == 1 && newest.earlier.count == 1)
        try Data("{".utf8).write(to: newest.package.appendingPathComponent("manifest.json"))
        #expect(await autosave.recover(newest) != nil)
        #expect(autosave.recovered.count == 2 && autosave.recovered.first?.id == newest.id && copies().count == 2)
        #expect(await autosave.recover(try #require(autosave.recovered.last)) == nil)
        #expect(autosave.recovered.map(\.id) == [newest.id] && next.current.session.document?.layers.count == 1)
    }

    /// A project is copied while the Liquify window is open over it.
    @Test func aProjectUnderTheLiquifyWindowIsCopied() async throws {
        defer { cleanUp() }
        let workspace = try run(), session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        session.insert(try image())
        session.isLiquifyWorkspaceOpen = true
        await workspace.autosave!.copyChanged()
        #expect(copies().count == 1)
    }

    /// The same photo in two tabs is two pieces of work: after a crash both are offered.
    @Test func aPhotoOpenInTwoTabsIsOfferedTwice() async throws {
        defer { cleanUp() }
        let source = folder.appendingPathComponent("Photo.jpg")
        try Data("photo".utf8).write(to: source)
        do {
            let workspace = try run()
            for tab in 0..<2 {
                if tab > 0 { workspace.newCanvas() }
                let session = workspace.current.session
                session.createDocument(width: 40, height: 30)
                session.insert(try image(seed: tab + 1))
                session.sourceImageURL = source
                workspace.current.defaultName = "Photo"
            }
            await workspace.autosave!.copyChanged()
        }
        let next = try run()
        await next.autosave!.findLeftBehind()
        #expect(next.autosave!.recovered.count == 2 && next.autosave!.recovered.allSatisfy(\.earlier.isEmpty) && copies().count == 2)
    }

    /// Several tabs, one of them clean, and a document that was never saved.
    @Test func everyTabWithUnsavedWorkIsCopied() async throws {
        defer { cleanUp() }
        do {
            let workspace = try run()
            for (index, name) in ["One", "Two", "Clean"].enumerated() {
                let tab = index == 0 ? workspace.current : workspace.addTab(reuseEmpty: false)
                tab.session.createDocument(width: 40, height: 30)
                tab.session.insert(try image(seed: index + 1))
                tab.defaultName = name
                if name == "Clean" { tab.session.history.markSaved() }
            }
            await workspace.autosave!.copyChanged()
        }
        let workspace = try run()
        await workspace.autosave!.findLeftBehind()
        #expect(Set(workspace.autosave!.recovered.map(\.record.name)) == ["One", "Two"])
        for copy in workspace.autosave!.recovered { #expect(await workspace.autosave!.recover(copy) == nil) }
        #expect(workspace.tabs.count == 2 && Set(workspace.tabs.map(\.title)) == ["One", "Two"])
    }

    /// Two copies of the app at once: neither offers or clears away what the other is keeping.
    @Test func aRunningCopyOfTheAppKeepsItsOwn() async throws {
        defer { cleanUp() }
        var first: ProjectWorkspace? = try run()
        first!.current.session.createDocument(width: 40, height: 30)
        first!.current.session.insert(try image())
        await first!.autosave!.copyChanged()
        let second = try run()
        await second.autosave!.findLeftBehind()
        #expect(second.autosave!.recovered.isEmpty && copies().count == 1)
        second.autosave!.finish()
        #expect(copies().count == 1)
        // The first one is gone. Whoever looks first has it to offer, and no one else.
        first = nil
        let third = try run(), fourth = try run()
        await third.autosave!.findLeftBehind()
        await fourth.autosave!.findLeftBehind()
        #expect(third.autosave!.recovered.count == 1 && fourth.autosave!.recovered.isEmpty)
    }

    // MARK: Writing

    /// Only the layer that changed is written again: the others' files are the very same ones, and what's replaced goes.
    @Test func unchangedLayersAreNotWrittenAgain() async throws {
        defer { cleanUp() }
        let workspace = try run()
        let session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        for seed in 1...4 { session.insert(try image(seed: seed)) }
        await workspace.autosave!.copyChanged()
        let first = try files(in: try #require(copies().first))
        await workspace.autosave!.copyChanged()
        #expect(try files(in: try #require(copies().first)).mapValues(\.inode) == first.mapValues(\.inode), "nothing changed, nothing written")
        let changed = try #require(session.document?.layers.last?.id)
        let picture = try image(seed: 9)
        edit(session) { $0.asset = picture }
        await workspace.autosave!.copyChanged()
        #expect(copies().count == 1)
        let second = try files(in: try #require(copies().first))
        #expect(Set(second.keys) == Set(first.keys))
        let images = first.keys.filter { $0.hasPrefix("images/") }
        #expect(images.count == 4)
        for name in images {
            #expect((first[name]?.inode == second[name]?.inode) == !name.contains(changed.uuidString), "\(name)")
        }
        let loaded = try await ProjectStore().load(from: try #require(copies().first))
        #expect(try bytes(try #require(loaded.images[changed]).image) == bytes(picture.image))
    }

    /// Autosave's record of files it needn't write again is about its own folder: the saved project has every one of them.
    @Test func aSaveAfterACopyIsComplete() async throws {
        defer { cleanUp() }
        let workspace = try run()
        let session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        for seed in 1...3 { session.insert(try image(seed: seed)) }
        await workspace.autosave!.copyChanged()
        let url = folder.appendingPathComponent("Mine.comp")
        session.projectURL = url
        #expect(await workspace.current.controller.save())
        try expectSame(try #require(session.projectSnapshot()), try await ProjectStore().load(from: url))
        // And the other way about: a copy after a save, then a save with one layer changed.
        let picture = try image(seed: 7)
        edit(session) { $0.asset = picture }
        await workspace.autosave!.copyChanged()
        try expectSame(try #require(session.projectSnapshot()), try await ProjectStore().load(from: try #require(copies().first)))
        #expect(await workspace.current.controller.save())
        try expectSame(try #require(session.projectSnapshot()), try await ProjectStore().load(from: url))
    }

    /// Nothing the person has is touched: not the file, the modified mark, the undo steps, nor a painted layer's memory,
    /// which the history would be charged for.
    @Test func aCopyChangesNothingElse() async throws {
        defer { cleanUp() }
        let workspace = try run()
        let session = workspace.current.session
        session.createDocument(width: 600, height: 500)
        session.insert(try image(600, 500))
        let url = folder.appendingPathComponent("Mine.comp")
        session.projectURL = url
        #expect(await workspace.current.controller.save())
        let saved = try files(in: url)
        await workspace.autosave!.copyChanged()
        #expect(copies().isEmpty, "nothing unsaved in it")
        session.selectTool(.brush)
        session.beginBrush(at: CGPoint(x: 200, y: 200))
        await session.finishBrush()
        let raster = try #require(session.activeLayer?.asset?.raster)
        #expect(!raster.hasMaterializedPixels)
        let steps = session.history.undoCount, revision = session.history.currentRevision
        await workspace.autosave!.copyChanged()
        #expect(copies().count == 1)
        #expect(session.isModified && session.history.undoCount == steps && session.history.currentRevision == revision)
        #expect(!raster.hasMaterializedPixels)
        let after = try files(in: url)
        #expect(after.mapValues(\.inode) == saved.mapValues(\.inode) && after.mapValues(\.data) == saved.mapValues(\.data))
        let loaded = try await ProjectStore().load(from: try #require(copies().first))
        #expect(try bytes(try #require(loaded.images.values.first).image) == bytes(try #require(session.activeLayer?.asset?.image)))
    }

    /// Nothing is copied while the person is in the middle of something; once they're done, it is.
    @Test func aCopyWaitsForWhatIsInProgress() async throws {
        defer { cleanUp() }
        let workspace = try run()
        let autosave = try #require(workspace.autosave)
        let session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        session.insert(try image())
        func waits(_ what: String, _ start: () -> Void, _ end: () async -> Void) async {
            start()
            let isDone = await autosave.copyChanged()
            #expect(!isDone && copies().isEmpty, "\(what)")
            await end()
        }
        await waits("transform", { session.beginTransform() }, { session.cancelTransform() })
        await waits("filter", { session.beginFilter(.gaussianBlur) }, { session.cancelFilter() })
        await waits("Levels", { session.beginLevels() }, { session.cancelLevels() })
        await waits("stroke", { session.selectTool(.brush); session.beginBrush(at: CGPoint(x: 9, y: 9)) }, { session.cancelBrush() })
        await waits("edit under way", { session.beginEdit("Opacity") }, { session.endEdit() })
        await waits("long operation", { session.isProjectBusy = true }, { session.isProjectBusy = false })
        var down = true
        autosave.pointerIsDown = { down }
        await waits("drag", {}, { down = false })
        #expect(await autosave.copyChanged())
        #expect(copies().count == 1)
    }

    /// A whole photo grade can be made in one opening of a layer's Camera Raw panel: a copy made meanwhile holds what OK
    /// would leave, mask and all, and the document and its history know nothing of it.
    @Test func anOpenCameraRawPanelIsInTheCopy() async throws {
        defer { cleanUp() }
        let first = try run(), session = first.current.session, autosave = try #require(first.autosave)
        session.createDocument(width: 80, height: 60)
        session.insert(try image(80, 60))
        let id = try CameraRawLayerRenderingTests.addRaw(CameraRawLayerRenderingTests.grades[0].raw, to: session)
        session.history.markSaved()
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        func rested() async throws { for _ in 0..<500 where !session.restsInCameraRawPanel { try await Task.sleep(for: .milliseconds(10)) } }
        try await rested()
        #expect(await autosave.copyChanged() && copies().isEmpty, "nothing changed")
        await session.makeCameraRawMask(.radial)
        var settings = edit.settings
        settings.cameraRaw.exposure = 1.5
        // With the preview's checkbox off, the layer itself doesn't show it.
        session.updateFilter(settings, preview: false)
        try await rested()
        let document = session.document, steps = session.history.undoCount, revision = session.history.currentRevision
        #expect(session.document?.layers.last?.adjustment?.cameraRaw.exposure != 1.5)
        #expect(await autosave.copyChanged())
        let copy = try #require(copies().first), written = try files(in: copy).mapValues(\.inode)
        #expect(session.document == document && session.history.undoCount == steps && session.history.currentRevision == revision)
        #expect(session.filterEdit === edit && session.history.isEditing && !session.isModified)
        #expect(await autosave.copyChanged() && copies() == [copy], "the same work isn't copied again")
        #expect(try files(in: copy).mapValues(\.inode) == written)

        // Another run opens it: the document the panel's OK leaves here.
        let read = try await ProjectStore().load(from: copy)
        await session.commitFilter()
        let left = try #require(session.document?.layers.last), found = try #require(read.documentLayers.last)
        #expect(found.adjustment == left.adjustment && found.adjustment?.cameraRaw.exposure == 1.5 && found.adjustment?.cameraRawMask != nil)
        #expect(try bytes(try #require(found.mask?.asset.image)) == bytes(try #require(left.mask?.asset.image)) && found.mask?.placement == left.mask?.placement)
        #expect(session.history.undoCount == steps + 1)

        // Canceled, nothing is unsaved, and the copy goes.
        session.undo()
        session.history.markSaved()
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        session.updateFilter(settings, preview: true)
        try await rested()
        #expect(await autosave.copyChanged() && copies().count == 1)
        session.cancelFilter()
        #expect(await autosave.copyChanged() && copies().isEmpty)
    }

    /// Begun between two edits, a copy stops between two files while the person does something, and goes on after.
    @Test func aCopyUnderWayPausesForAnEdit() async throws {
        defer { cleanUp() }
        let workspace = try run()
        let session = workspace.current.session
        let held = try HeldImage(try BrushRaster.copy(try image().image)), small = try image()
        session.createDocument(width: 40, height: 30)
        session.insert(ImportedImage(image: held.image, thumbnail: small.thumbnail, name: "Held"))
        session.insert(try image(seed: 2))
        let copying = Task { await workspace.autosave!.copyChanged() }
        while await Self.staged(in: recovery) == nil { try await Task.sleep(for: .milliseconds(5)) }
        session.beginFilter(.gaussianBlur)
        held.letGo()
        try await Task.sleep(for: .milliseconds(700))
        #expect(copies().isEmpty, "waiting for the filter")
        let staged = try #require(await Self.staged(in: recovery))
        let second = try #require(session.document?.layers.last?.id.uuidString)
        #expect(try !files(in: staged).keys.contains { $0.contains(second) }, "the second layer isn't begun")
        session.cancelFilter()
        await copying.value
        #expect(copies().count == 1)
    }

    private static func staged(in recovery: URL) async -> URL? {
        (FileManager.default.enumerator(atPath: recovery.path)?.compactMap { $0 as? String }.first { $0.hasSuffix(".writing") })
            .map { recovery.appendingPathComponent($0) }
    }

    /// Save, closing and quitting don't wait for a copy being written, and it leaves nothing behind.
    @Test(arguments: ["save", "close", "quit"]) func nothingWaitsForACopy(_ what: String) async throws {
        defer { cleanUp() }
        let workspace = try run()
        let tab = workspace.current, session = tab.session
        let small = try image(), held = try HeldImage(try BrushRaster.copy(small.image))
        session.createDocument(width: 40, height: 30)
        session.insert(small)
        await workspace.autosave!.copyChanged()
        #expect(copies().count == 1)
        edit(session) { $0.asset = ImportedImage(image: held.image, thumbnail: small.thumbnail, name: "Held") }
        let copying = Task { await workspace.autosave!.copyChanged() }
        while await Self.staged(in: recovery) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(copies().count == 1, "the last one stays until the new one is whole")
        switch what {
        case "save":
            // The layer being compressed is replaced, as the save would wait for its held pixels too.
            edit(session) { $0.asset = small }
            session.projectURL = folder.appendingPathComponent("Mine.comp")
            #expect(await tab.controller.save(), "saved while the copy is stuck")
        case "close": workspace.removeTab(tab.id)
        default: workspace.autosave!.finish()
        }
        if what == "quit" { #expect(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty) }
        held.letGo()
        await copying.value
        await workspace.autosave!.copyChanged()
        #expect(copies().isEmpty)
        #expect(await Self.staged(in: recovery) == nil)
    }

    /// Cut off in the middle, by a crash or anything else, a copy leaves the one before it as it was.
    @Test func aCopyCutOffLeavesTheLastOne() async throws {
        defer { cleanUp() }
        let before: ProjectSnapshot
        do {
            let store = RecoveryStore(folder: recovery)
            let session = EditorSession(), tab = UUID()
            session.createDocument(width: 40, height: 30)
            for seed in 1...3 { session.insert(try image(seed: seed)) }
            before = try #require(session.projectSnapshot())
            try await store.write(before, RecoveryRecord(name: "Kept"), for: tab)
            let last = try files(in: try #require(copies().first))
            session.beginEdit("Edit")
            for index in 0..<3 { session.document?.layers[index].asset = try image(seed: 20 + index) }
            session.endEdit()
            nonisolated(unsafe) var asked = 0
            await #expect(throws: CancellationError.self) {
                try await store.write(try #require(session.projectSnapshot()), RecoveryRecord(name: "Lost"), for: tab) { asked += 1; return asked < 3 }
            }
            #expect(try files(in: try #require(copies().first)).mapValues(\.data) == last.mapValues(\.data))
            // As a crash would leave it: half a copy lying beside the whole one.
            let half = try #require(copies().first).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("2.writing/copy.comp")
            try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true)
            try Data("{".utf8).write(to: half.appendingPathComponent("manifest.json"))
        }
        let store = RecoveryStore(folder: recovery)
        let found = await store.leftBehind()
        #expect(found.map(\.record.name) == ["Kept"])
        try expectSame(before, try await store.load(try #require(found.first)))
    }

    // MARK: Coming and going

    @Test func savingClosingAndUndoingAllTakeTheCopyAway() async throws {
        defer { cleanUp() }
        let workspace = try run()
        let autosave = try #require(workspace.autosave)
        let session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        session.insert(try image())
        await autosave.copyChanged()
        #expect(copies().count == 1)
        session.projectURL = folder.appendingPathComponent("Mine.comp")
        #expect(await workspace.current.controller.save())
        await autosave.copyChanged()
        #expect(copies().isEmpty, "saved")
        edit(session) { $0.name = "Changed" }
        await autosave.copyChanged()
        #expect(copies().count == 1)
        session.undo()
        await autosave.copyChanged()
        #expect(copies().isEmpty, "back to what the file holds")
        session.redo()
        await autosave.copyChanged()
        #expect(copies().count == 1)
        workspace.removeTab(workspace.current.id)
        await autosave.copyChanged()
        #expect(copies().isEmpty, "closed")
        workspace.current.session.createDocument(width: 40, height: 30)
        workspace.current.session.insert(try image())
        await autosave.copyChanged()
        #expect(copies().count == 1)
        autosave.finish()
        #expect(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty, "quit")
        let next = try run()
        await next.autosave!.findLeftBehind()
        #expect(next.autosave!.recovered.isEmpty)
    }

    /// Turned off, nothing more is copied.
    @Test func theSwitchStopsIt() async throws {
        defer { cleanUp() }
        let workspace = ProjectWorkspace()
        let defaults = HeldDefaults()
        #expect(ProjectAutosave.isEnabled(defaults) && ProjectAutosave.minutes(defaults) == 5, "on by default, every five minutes")
        let autosave = workspace.startAutosave(in: RecoveryStore(folder: recovery), defaults: defaults)
        autosave.pointerIsDown = { false }
        workspace.current.session.createDocument(width: 40, height: 30)
        workspace.current.session.insert(try image())
        defaults.set(false, forKey: ProjectAutosave.enabledKey)
        await autosave.copyChanged()
        #expect(copies().isEmpty)
        defaults.set(true, forKey: ProjectAutosave.enabledKey)
        await autosave.copyChanged()
        #expect(copies().count == 1)
        defaults.set(3, forKey: ProjectAutosave.minutesKey)
        #expect(ProjectAutosave.minutes(defaults) == 5, "not one of the choices")
    }

    /// A process that runs tests has no recovery folder to start with, and a workspace of its own keeps no copies.
    @Test func testsNeverReachTheRealFolder() async throws {
        defer { cleanUp() }
        #expect(ProjectAutosave.defaultFolder == nil)
        #expect(ProjectWorkspace().autosave == nil)
        #expect(CompositorApplicationDelegate().workspace.autosave == nil)
    }

    // MARK: The original

    private func recoveredDocument(of url: URL, change: ((URL) async throws -> Void)? = nil) async throws -> ProjectWorkspace {
        do {
            let workspace = try run()
            #expect(await workspace.open(url))
            edit(workspace.current.session) { $0.name = "Unsaved" }
            await workspace.autosave!.copyChanged()
        }
        try await change?(url)
        let workspace = try run()
        await workspace.autosave!.findLeftBehind()
        #expect(await workspace.autosave!.recover(try #require(workspace.autosave!.recovered.first)) == nil)
        #expect(workspace.current.session.isModified && workspace.current.session.activeLayer?.name == "Unsaved")
        return workspace
    }

    private func savedProject() async throws -> URL {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.insert(try image())
        let url = folder.appendingPathComponent("Original.comp")
        try await ProjectStore().save(try #require(session.projectSnapshot()), to: url)
        return url
    }

    /// The file is as it was: Save writes there and asks nothing.
    @Test func savingRecoveredWorkGoesToItsFile() async throws {
        defer { cleanUp() }
        let url = try await savedProject()
        let workspace = try await recoveredDocument(of: url)
        #expect(workspace.current.title == "Original")
        #expect(workspace.current.session.projectURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
        workspace.current.controller.confirmsReplacing = { _ in Issue.record("nothing to ask"); return .cancel }
        #expect(await workspace.current.controller.save())
        #expect(!workspace.current.session.isModified)
        #expect(try await ProjectStore().load(from: url).manifest.layers.map(\.name) == ["Unsaved"])
        await workspace.autosave!.copyChanged()
        #expect(copies().isEmpty)
    }

    /// The file was changed since: it's replaced only when the person says so.
    @Test func aChangedFileIsNeverReplacedUnasked() async throws {
        defer { cleanUp() }
        let url = try await savedProject()
        let workspace = try await recoveredDocument(of: url) { url in
            let session = EditorSession()
            session.installProject(try await ProjectStore().load(from: url), from: url)
            session.renameLayer(try #require(session.activeLayerID), to: "Someone else’s")
            try await ProjectStore().save(try #require(session.projectSnapshot()), to: url)
        }
        let controller = workspace.current.controller
        var asked = 0
        controller.confirmsReplacing = { _ in asked += 1; return .cancel }
        #expect(await !controller.save())
        #expect(asked == 1 && workspace.current.session.isModified)
        #expect(try await ProjectStore().load(from: url).manifest.layers.map(\.name) == ["Someone else’s"])
        #expect(copies().count == 1, "still kept")
        controller.confirmsReplacing = { _ in asked += 1; return .replace }
        #expect(await controller.save())
        #expect(asked == 2)
        #expect(try await ProjectStore().load(from: url).manifest.layers.map(\.name) == ["Unsaved"])
        // Its own from here on.
        edit(workspace.current.session) { $0.name = "Again" }
        #expect(await controller.save())
        #expect(asked == 2)
    }

    /// With its file open already, or gone, a copy opens without one, so nothing is written over.
    @Test func aFileOpenElsewhereOrGoneIsNotTaken() async throws {
        defer { cleanUp() }
        let url = try await savedProject()
        do {
            let workspace = try run()
            #expect(await workspace.open(url))
            edit(workspace.current.session) { $0.name = "Unsaved" }
            await workspace.autosave!.copyChanged()
        }
        do {
            let workspace = try run()
            #expect(await workspace.open(url))
            await workspace.autosave!.findLeftBehind()
            #expect(await workspace.autosave!.recover(try #require(workspace.autosave!.recovered.first)) == nil)
            #expect(workspace.tabs.count == 2 && workspace.current.session.projectURL == nil)
            #expect(workspace.current.title == "Original (Recovered)")
        }
        try FileManager.default.removeItem(at: url)
        let workspace = try run()
        await workspace.autosave!.findLeftBehind()
        #expect(await workspace.autosave!.recover(try #require(workspace.autosave!.recovered.first)) == nil)
        #expect(workspace.current.session.projectURL == nil && workspace.current.session.isModified)
        #expect(workspace.current.session.sourceImageURL?.lastPathComponent == "Original (Recovered).comp")
    }

    // MARK: Trouble

    /// No room, no permission, or too much kept already: said once, and the work goes on.
    @Test(arguments: ["full disk", "read-only folder", "limit"]) func troubleIsSaidOnce(_ trouble: String) async throws {
        defer { cleanUp() }
        if trouble == "read-only folder" {
            try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false)
            chmod(recovery.path, 0o500)
        }
        let workspace = try run(limit: trouble == "limit" ? 1_000 : 1_000_000, space: trouble == "full disk" ? RecoveryStore.defaultReserve + 100 : .max)
        let session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        session.insert(try image())
        await workspace.autosave!.copyChanged()
        #expect(copies().isEmpty && session.notice != nil && session.importError == nil && session.brushError == nil)
        #expect(session.canEditLayers && session.canStartProjectOperation, "nothing is in the way")
        #expect(await Self.staged(in: recovery) == nil)
        session.notice = nil
        session.renameLayer(try #require(session.activeLayerID), to: "Again")
        await workspace.autosave!.copyChanged()
        #expect(session.notice == nil && workspace.autosave!.problem != nil, "said already")
        #expect(session.isModified && session.document?.layers.count == 1)
    }

    /// A project no save would take is said to be one, by name, and what was copied before stays.
    @Test func aProjectTooLargeIsSaid() async throws {
        defer { cleanUp() }
        let workspace = try run()
        let session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        session.insert(try image())
        await workspace.autosave!.copyChanged()
        // Past the limit without the memory for it: one image many times over.
        let side = 10_000
        let provider = try #require(CGDataProvider(data: Data(count: side * side / 8) as CFData))
        let huge = try #require(CGImage(width: side, height: side, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: side / 8, space: CGColorSpaceCreateDeviceGray(),
                                        bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        session.beginEdit("Layers")
        for _ in 0...DocumentLimits.documentPixelBudget / (side * side) {
            session.document?.layers.append(ImageLayer(asset: ImportedImage(image: huge, thumbnail: huge, name: "Huge"), origin: .zero))
        }
        session.endEdit()
        session.notice = nil
        await workspace.autosave!.copyChanged()
        #expect(session.notice?.text.contains("Untitled") == true)
        #expect(copies().count == 1)
    }

    /// Whatever lies in the recovery folder, nothing outside it is written or deleted.
    @Test func cleaningUpStaysInsideTheFolder() async throws {
        defer { cleanUp() }
        let outside = folder.appendingPathComponent("Outside", isDirectory: true)
        let run = UUID().uuidString, tab = UUID().uuidString
        for path in ["", tab, "\(tab)/1.writing", "\(tab)/1"] {
            try FileManager.default.createDirectory(at: outside.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("mine".utf8).write(to: outside.appendingPathComponent("\(tab)/1/mine.txt"))
        try FileManager.default.createDirectory(at: recovery.appendingPathComponent(run), withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: recovery.appendingPathComponent("notes.txt"))
        // A run, and a tab in a run, that are links to somewhere else.
        try FileManager.default.createSymbolicLink(at: recovery.appendingPathComponent(UUID().uuidString), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: recovery.appendingPathComponent(run).appendingPathComponent(tab),
                                                   withDestinationURL: outside.appendingPathComponent(tab))
        let before = try files(in: outside).mapValues(\.data)
        let workspace = try self.run()
        await workspace.autosave!.findLeftBehind()
        #expect(workspace.autosave!.recovered.isEmpty)
        // A copy made up to point out of the folder.
        let store = RecoveryStore(folder: recovery)
        let link = RecoveredCopy(id: UUID(uuidString: tab)!, run: UUID(uuidString: run)!, package: outside, record: RecoveryRecord(name: ""))
        try? await store.delete(link)
        await store.discard(UUID(uuidString: tab)!)
        store.close()
        #expect(try files(in: outside).mapValues(\.data) == before && !before.isEmpty)
        #expect(FileManager.default.fileExists(atPath: recovery.appendingPathComponent("notes.txt").path))
    }

    /// A copy that can't be read says so and stays, and one without its record is still offered.
    @Test func damageIsNotFatal() async throws {
        defer { cleanUp() }
        do {
            let workspace = try run()
            for seed in 1...2 {
                let tab = seed == 1 ? workspace.current : workspace.addTab(reuseEmpty: false)
                tab.session.createDocument(width: 40, height: 30)
                tab.session.insert(try image(seed: seed))
                tab.defaultName = "Number \(seed)"
            }
            await workspace.autosave!.copyChanged()
        }
        let all = copies()
        #expect(all.count == 2)
        try Data("x".utf8).write(to: all[0].deletingLastPathComponent().appendingPathComponent("info.json"))
        let picture = try #require(FileManager.default.contentsOfDirectory(atPath: all[1].appendingPathComponent("images").path).first)
        try Data("x".utf8).write(to: all[1].appendingPathComponent("images/\(picture)"))
        let workspace = try run()
        let autosave = try #require(workspace.autosave)
        await autosave.findLeftBehind()
        #expect(autosave.recovered.count == 2)
        for copy in autosave.recovered {
            let problem = await autosave.recover(copy)
            #expect((problem == nil) == (copy.record.name == "Untitled"))
        }
        #expect(autosave.recovered.count == 1 && copies().count == 2)
        #expect(await autosave.delete(try #require(autosave.recovered.first)) == nil)
        #expect(autosave.recovered.isEmpty && copies().count == 1)
    }
}
