import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// The projects and photos opened before (`RecentFiles`), and the pictures they and recovery copies are known by.
@MainActor
struct RecentFilesTests {
    private func inFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RecentFilesTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.resolvingSymlinksInPath())
    }
    /// A list that takes the tests' files, though they're in the folder for passing ones.
    private func list(_ defaults: UserDefaults? = nil, earlier: () -> [URL] = { [] }) -> RecentFiles {
        let list = RecentFiles(defaults: defaults, earlier: earlier)
        list.passingFolder = URL(fileURLWithPath: "/nowhere")
        return list
    }
    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(name.utf8).write(to: url)
        return url
    }
    /// One color, painted over at the right half when there is a second.
    private func picture(_ width: Int, _ height: Int, _ color: (CGFloat, CGFloat, CGFloat), right: (CGFloat, CGFloat, CGFloat)? = nil) throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let right {
            context.setFillColor(CGColor(srgbRed: right.0, green: right.1, blue: right.2, alpha: 1))
            context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        }
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Photo")
    }
    /// The color at a place given as a part of the picture, from its top left.
    private func color(of image: CGImage, x: Double, y: Double) throws -> [Int] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let at = (Int(Double(image.height) * y) * image.width + Int(Double(image.width) * x)) * 4
        return (0..<3).map { Int(bytes[at + $0]) }
    }
    private func isClose(_ a: [Int], _ b: [Int], _ by: Int = 6) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= by } }

    @Test func theNewestComesFirstAndOnceAndTheListIsKept() async throws {
        try await inFolder { folder in
            let defaults = HeldDefaults(), recent = list(defaults)
            let one = try file("One.jpg", in: folder), two = try file("Two.comp", in: folder)
            recent.note(one); recent.note(two); recent.note(one)
            #expect(recent.entries.map(\.url) == [one, two])
            for _ in 0..<200 where recent.entries.contains(where: { $0.bookmark == nil }) { try await Task.sleep(for: .milliseconds(10)) }
            #expect(recent.entries.allSatisfy { $0.bookmark != nil })
            // The next launch, for which macOS's own list no longer counts.
            let next = list(defaults, earlier: { [folder] })
            #expect(next.entries == recent.entries)
            #expect(await next.found().map(\.isProject) == [false, true])
            next.clear()
            #expect(list(defaults, earlier: { [one] }).entries.isEmpty, "cleared, it stays empty")
        }
    }

    @Test func aListNeverKeptStartsFromMacOSs() async throws {
        try await inFolder { folder in
            let one = try file("One.comp", in: folder), two = try file("Two.comp", in: folder)
            #expect(list(HeldDefaults(), earlier: { [one, two] }).entries.map(\.url) == [one, two])
        }
    }

    @Test func aMovedFileIsFoundAndADeletedOneLeftOut() async throws {
        try await inFolder { folder in
            let recent = list()
            let one = try file("One.jpg", in: folder), two = try file("Two.jpg", in: folder), three = try file("Three.jpg", in: folder)
            for url in [one, two, three] { recent.note(url) }
            for _ in 0..<200 where recent.entries.contains(where: { $0.bookmark == nil }) { try await Task.sleep(for: .milliseconds(10)) }
            let moved = folder.appendingPathComponent("Renamed.jpg")
            try FileManager.default.moveItem(at: one, to: moved)
            try FileManager.default.removeItem(at: two)
            var found = await recent.found()
            #expect(found.map(\.url.lastPathComponent) == ["Three.jpg", "Renamed.jpg"])
            // Opened from where it is now, it isn't shown twice; taken off, it doesn't come back under its old name.
            recent.note(moved)
            found = await recent.found()
            #expect(found.map(\.url.lastPathComponent) == ["Renamed.jpg", "Three.jpg"])
            recent.remove(try #require(found.first))
            found = await recent.found()
            #expect(found.map(\.url.lastPathComponent) == ["Three.jpg"] && FileManager.default.fileExists(atPath: moved.path))
        }
    }

    @Test func passingFilesAndTheOldestAreLeftOut() async throws {
        try await inFolder { folder in
            let recent = list()
            for index in 0..<RecentFiles.limit + 5 { recent.note(folder.appendingPathComponent("\(index).jpg")) }
            #expect(recent.entries.count == RecentFiles.limit && recent.entries.first?.url.lastPathComponent == "\(RecentFiles.limit + 4).jpg")
            recent.passingFolder = folder
            recent.note(folder.appendingPathComponent("Dropped.png"))
            #expect(recent.entries.first?.url.lastPathComponent != "Dropped.png")
        }
    }

    /// Opened, imported into an empty tab or saved: each is noted, and what is added to a document isn't.
    @Test func openingAPhotoNotesIt() async throws {
        try await inFolder { folder in
            let shared = RecentFiles.shared, before = shared.passingFolder
            shared.passingFolder = URL(fileURLWithPath: "/nowhere")
            defer { shared.passingFolder = before; shared.clear() }
            @MainActor func photo(_ name: String) throws -> URL {
                let url = folder.appendingPathComponent(name)
                try FileManager.default.moveItem(at: ImageImportTests().fixture(.png), to: url)
                return url
            }
            let first = try photo("First.png"), added = try photo("Added.png"), second = try photo("Second.png")
            let workspace = ProjectWorkspace()
            await workspace.receive([first])
            await workspace.current.session.importImages([added])
            #expect(workspace.current.session.document?.layers.count == 2)
            workspace.newCanvas()
            await workspace.current.session.importImages([second])
            let mine = shared.entries.map(\.url).filter { $0.path.hasPrefix(folder.path) }
            #expect(mine.map(\.lastPathComponent) == ["Second.png", "First.png"])
        }
    }

    @Test func whatIsInATrashIsLeftOut() {
        #expect(RecoveryStore.isInTrash(URL(fileURLWithPath: "/Users/me/.Trash/One.comp")) && RecoveryStore.isInTrash(URL(fileURLWithPath: "/Volumes/Disk/.Trashes/501/One.comp")))
        #expect(!RecoveryStore.isInTrash(URL(fileURLWithPath: "/Users/me/Trash/One.comp")))
    }

    // MARK: At launch

    @Test func theWindowComesUpAsTheAppOpensUnlessToldNotTo() async throws {
        let defaults = HeldDefaults()
        #expect(RecentFiles.showsAtLaunch(defaults))
        defaults.set(false, forKey: RecentFiles.launchKey)
        #expect(!RecentFiles.showsAtLaunch(defaults))
        // As a launch argument has it.
        defaults.set("NO", forKey: RecentFiles.launchKey)
        #expect(!RecentFiles.showsAtLaunch(defaults))

        try await inFolder { folder in
            let shared = RecentFiles.shared, passing = shared.passingFolder
            shared.passingFolder = URL(fileURLWithPath: "/nowhere")
            defer { shared.clear(); shared.passingFolder = passing }
            let window = ShownWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let workspace = ProjectWorkspace()
            workspace.window = window
            let autosave = workspace.startAutosave(in: RecoveryStore(folder: folder.appendingPathComponent("Recovery")), defaults: HeldDefaults())
            @MainActor func shown() -> NSView? { NSApp.windows.first(where: RecoveredProjectsPanel.contains)?.contentView }
            let before = shown()
            // Nothing to show, not wanted, or the app was started for a file.
            await RecoveredProjectsPanel.offer(autosave, over: workspace, showsRecent: true) { false }
            shared.note(try file("One.jpg", in: folder))
            await RecoveredProjectsPanel.offer(autosave, over: workspace, showsRecent: false) { false }
            await RecoveredProjectsPanel.offer(autosave, over: workspace, showsRecent: true) { true }
            #expect(shown() === before)
            await RecoveredProjectsPanel.offer(autosave, over: workspace, showsRecent: true) { false }
            let panel = try #require(NSApp.windows.first(where: RecoveredProjectsPanel.contains))
            #expect(panel.contentView !== before)
            // A document begun without it: it steps aside, and isn't put up over one.
            try await Task.sleep(for: .milliseconds(100))
            workspace.current.session.createDocument(width: 100, height: 100)
            for _ in 0..<100 where panel.isVisible { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!panel.isVisible)
            let after = shown()
            await RecoveredProjectsPanel.offer(autosave, over: workspace, showsRecent: true) { false }
            #expect(shown() === after)
        }
    }

    @Test func whatIsBegunCountsAndABatchsTabsDont() {
        let workspace = ProjectWorkspace(), first = workspace.begun
        #expect(workspace.isAtStart)
        workspace.current.session.createDocument(width: 100, height: 100)
        let second = workspace.begun
        #expect(second > first && !workspace.isAtStart)
        let tab = workspace.addTab(reuseEmpty: false)
        #expect(workspace.begun > second)
        tab.session.beganFromFile = nil
        tab.session.createDocument(width: 100, height: 100)
        #expect(workspace.begun == second)
    }

    // MARK: Pictures

    @Test func aProjectShowsThePreviewSavedWithIt() async throws {
        try await inFolder { folder in
            let session = EditorSession()
            session.createDocument(width: 300, height: 200)
            session.insert(try picture(300, 200, (1, 0, 0)))
            session.insert(try picture(300, 200, (0, 0, 1)))
            let snapshot = try #require(session.projectSnapshot())
            let saved = folder.appendingPathComponent("Saved.comp"), bare = folder.appendingPathComponent("Bare.comp")
            try await ProjectStore.shared.save(snapshot, to: saved, quickLook: await ImageExporter.shared.quickLookImages(snapshot))
            try await ProjectStore.shared.save(snapshot, to: bare)
            let shown = try #require(await FilePreview.read(saved)), base = try #require(await FilePreview.read(bare))
            #expect(shown.width == 300 && shown.height == 200 && base.width == 300)
            #expect(isClose(try color(of: shown.image, x: 0.5, y: 0.5), [0, 0, 255]), "as it looks")
            #expect(isClose(try color(of: base.image, x: 0.5, y: 0.5), [255, 0, 0]), "without one, the photo it's built on")
            #expect(await FilePreview.read(folder.appendingPathComponent("Gone.comp")) == nil)
            // The same project, its address ending in a slash as a bookmark has it.
            let previews = FilePreviews()
            await previews.read(URL(fileURLWithPath: saved.path, isDirectory: false), changed: nil)
            #expect(previews[URL(fileURLWithPath: saved.path, isDirectory: true)] != nil)
        }
    }

    @Test func aPhotoIsShownUprightAndSmall() async throws {
        try await inFolder { folder in
            let url = folder.appendingPathComponent("Turned.jpg")
            let image = try picture(1200, 800, (1, 0, 0), right: (0, 1, 0)).image
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
            let preview = try #require(await FilePreview.read(url))
            #expect(preview.width == 800 && preview.height == 1200 && preview.image.height == FilePreview.side)
            let top = try color(of: preview.image, x: 0.5, y: 0.2), bottom = try color(of: preview.image, x: 0.5, y: 0.8)
            #expect(isClose(top, [255, 0, 0], 30) && isClose(bottom, [0, 255, 0], 30))
        }
    }

    /// The small preview is what the document looks like: masks, folders, clipping, a painted layer and adjustments; and
    /// making it leaves nothing behind in the layers.
    @Test func theSmallPreviewLooksAsTheDocumentDoes() async throws {
        let session = EditorSession()
        session.createDocument(width: 2400, height: 1600)
        session.insert(try picture(2400, 1600, (0.8, 0.5, 0.4), right: (0.2, 0.4, 0.7)))
        session.selectTool(.brush)
        session.brushSettings.diameter = 300
        session.brushSettings.hardness = 1
        session.foregroundColor = PaletteColor(red: 0, green: 0.6, blue: 0)
        session.addBlankLayer()
        session.beginBrush(at: CGPoint(x: 1200, y: 800))
        session.continueBrush(at: CGPoint(x: 1300, y: 900))
        await session.finishBrush()
        let raster = try #require(session.activeLayer?.asset?.raster)
        session.addAdjustment(.curves, opensEditor: false)
        session.beginEdit("Curves")
        var curves = CurvesSettings()
        curves.channels[0] = [CurvePoint(x: 0, y: 40), CurvePoint(x: 255, y: 220)]
        session.document?.layers[2].adjustment?.curves = curves
        session.endEdit()
        session.insert(try picture(600, 600, (1, 1, 0)))
        session.document?.layers[3].isVisible = false
        let snapshot = try #require(session.projectSnapshot())
        let look = try #require(await ImageExporter.previews.smallQuickLookImages(snapshot))
        #expect(!raster.hasMaterializedPixels)
        let small = try #require(CGImageSourceCreateWithData(look.preview as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(small.width == 1024 && small.height == 683)
        let whole = try await ImageExporter.shared.render(snapshot).image
        for (x, y) in [(0.1, 0.1), (0.9, 0.9), (0.5, 0.5), (0.54, 0.56), (0.25, 0.8), (0.75, 0.2)] {
            let a = try color(of: small, x: x, y: y), b = try color(of: whole, x: x, y: y)
            #expect(isClose(a, b), "at \(x), \(y): \(a), not \(b)")
        }
        // Effects are sized in a layer's own pixels, and are scaled, turned and flipped with it.
        for width in [2400, 900] {
            let styled = EditorSession(), side = CGFloat(width)
            styled.createDocument(width: width, height: width * 2 / 3)
            styled.insert(try picture(width, width * 2 / 3, (1, 1, 1)))
            var effects = LayerEffects()
            effects.stroke = StrokeEffect(size: 80, red: 1, green: 0, blue: 0, opacity: 1, inside: false)
            effects.shadow = ShadowEffect(angle: 90, distance: 240, blur: 0, red: 0, green: 0, blue: 1, opacity: 1)
            for (x, turned) in [(0.15, CGFloat(0)), (0.6, 90)] {
                styled.insert(try picture(1600, 1600, (0, 1, 0)))
                let index = try #require(styled.document?.layers.indices.last)
                styled.document?.layers[index].transform = LayerTransform(origin: CGPoint(x: side * x, y: side * 0.2), size: CGSize(width: side * 0.2, height: side * 0.2), rotation: turned)
                styled.setEffects(effects, on: styled.document!.layers[index].id)
            }
            let snapshot = try #require(styled.projectSnapshot()), whole = try await ImageExporter.shared.render(snapshot).image
            let look = try #require(await ImageExporter.previews.smallQuickLookImages(snapshot))
            let small = try #require(CGImageSourceCreateWithData(look.preview as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            var differing = 0, colors: Set<[Int]> = []
            // Places that aren't on the layers' edges, which are at round numbers.
            for x in stride(from: 0.0137, to: 1, by: 0.02) {
                for y in stride(from: 0.0137, to: 1, by: 0.02) {
                    let a = try color(of: small, x: x, y: y), b = try color(of: whole, x: x, y: y)
                    colors.insert(b)
                    if !isClose(a, b, 60) { differing += 1 }
                }
            }
            #expect(colors.count >= 4 && differing < 60, "\(differing) of 2,500 places differ at \(width)")
        }
        // A canvas too large to flatten on every save has its preview from the same.
        let large = EditorSession()
        large.createDocument(width: 8_000, height: 6_300)
        large.insert(try picture(200, 200, (1, 0, 0)))
        #expect(await ImageExporter.shared.quickLookImages(try #require(large.projectSnapshot())) != nil)
        // Too thin to be seen, it isn't tried.
        let sliver = EditorSession()
        sliver.createDocument(width: 4000, height: 20)
        #expect(await ImageExporter.previews.smallQuickLookImages(try #require(sliver.projectSnapshot())) == nil)
    }

    @Test func aRecoveryCopyHasItsPicture() async throws {
        try await inFolder { folder in
            @MainActor func run() -> ProjectWorkspace {
                let workspace = ProjectWorkspace()
                workspace.startAutosave(in: RecoveryStore(folder: folder.appendingPathComponent("Recovery"), availableSpace: { _ in .max }), defaults: HeldDefaults())
                workspace.autosave?.pointerIsDown = { false }
                return workspace
            }
            try await { @MainActor () async throws in
                let workspace = run(), session = workspace.current.session
                session.createDocument(width: 400, height: 300)
                session.insert(try picture(400, 300, (0, 0, 1)))
                await workspace.autosave!.copyChanged()
            }()
            let next = run(), autosave = try #require(next.autosave)
            await autosave.findLeftBehind()
            let copy = try #require(autosave.recovered.first)
            #expect(FileManager.default.fileExists(atPath: copy.package.appendingPathComponent(QuickLookImages.path).path))
            let preview = try #require(await FilePreview.read(copy.package))
            let shown = try color(of: preview.image, x: 0.5, y: 0.5)
            #expect(preview.width == 400 && isClose(shown, [0, 0, 255]))
            #expect(await autosave.recover(copy) == nil && next.current.session.document?.layers.count == 1)
        }
    }
}

/// A window that is on the screen, for all anyone can tell.
private final class ShownWindow: NSWindow {
    override var isVisible: Bool { true }
}
