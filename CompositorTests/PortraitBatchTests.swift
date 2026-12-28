import AppKit
import Combine
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// A batch's files: what they are written as, their names, and that several photos at once come out as one at a time does.
@MainActor struct PortraitBatchTests {
    /// A folder of photos to begin with and an empty one to write to.
    @MainActor private struct Folders {
        let all: URL, from: URL, to: URL
        init() throws {
            all = FileManager.default.temporaryDirectory.appendingPathComponent("PortraitBatch-\(UUID().uuidString)")
            from = all.appendingPathComponent("from"); to = all.appendingPathComponent("to")
            for folder in [from, to] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        }
        func remove() { try? FileManager.default.removeItem(at: all) }
        func written() throws -> [String: Data] {
            Dictionary(uniqueKeysWithValues: try FileManager.default.contentsOfDirectory(at: to, includingPropertiesForKeys: nil).map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        }
        /// A JPEG of `photo` at `width` × `height`, taken somewhere, in a folder of its own when `inside` names one.
        func photo(_ name: String, _ width: Int = 480, _ height: Int = 320, inside: String? = nil) throws -> URL {
            let folder = inside.map { from.appendingPathComponent($0) } ?? from
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            context.interpolationQuality = .high
            context.draw(try RetouchPlacementTests.photo(), in: CGRect(x: 0, y: 0, width: width, height: height))
            let url = folder.appendingPathComponent(name)
            let target = try #require(CGImageDestinationCreateWithURL(url as CFURL, (name.hasSuffix("png") ? UTType.png : .jpeg).identifier as CFString, 1, nil))
            CGImageDestinationAddImage(target, try #require(context.makeImage()), [
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera"],
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.23, kCGImagePropertyGPSLatitudeRef: "N",
                                                kCGImagePropertyGPSLongitude: 121.47, kCGImagePropertyGPSLongitudeRef: "E"]] as CFDictionary)
            #expect(CGImageDestinationFinalize(target))
            return url
        }
    }

    /// Works on a photo of anything, a face or not, with a grain that would show two runs apart.
    static var recipe: PortraitRecipe {
        var raw = PortraitGradeTests.raw
        raw.grainAmount = 30; raw.clarity = 20
        return PortraitRecipe(name: "Grade", cameraRaw: GradeRecipe(settings: raw))
    }

    /// What a photo's retouched copy was before presets: the project flattened and written straight.
    private func direct(_ file: URL, png: Bool) async throws -> Data {
        let session = EditorSession()
        await session.importImages([file])
        #expect(await session.applyPortraitRecipe(Self.recipe))
        let raster = try await ImageExporter.shared.render(try #require(session.projectSnapshot()))
        return png ? try await ImageExporter.shared.pngData(raster) : try await ImageExporter.shared.jpeg(raster, options: JPEGOptions(quality: 0.92)).data
    }

    // MARK: What the files are

    @Test func theBatchsOwnTwoAreAsTheyWere() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let file = try folders.photo("IMG.jpg"), batch = PortraitBatch(), workspace = ProjectWorkspace()
        let passing = RecentFiles.shared.passingFolder
        RecentFiles.shared.passingFolder = folders.to
        defer { RecentFiles.shared.passingFolder = passing }
        for format in [PortraitBatch.Format.jpeg, .png] {
            await batch.run(files: [file], recipe: Self.recipe, into: folders.to, format: format, workspace: workspace)
            #expect(batch.failures.isEmpty && batch.done == 1, "\(batch.failures)")
        }
        // Its photos aren't among the ones the person opened.
        #expect(!RecentFiles.shared.entries.contains { $0.url.lastPathComponent == file.lastPathComponent })
        let written = try folders.written()
        #expect(Set(written.keys) == ["IMG-retouched.jpg", "IMG-retouched.png"])
        #expect(try await direct(file, png: false) == written["IMG-retouched.jpg"])
        #expect(try await direct(file, png: true) == written["IMG-retouched.png"])
    }

    @Test func aPresetMakesTheFilesItMakesInExportAs() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let file = try folders.photo("IMG.jpg"), batch = PortraitBatch(), workspace = ProjectWorkspace()
        var web = ExportSettings(format: .jpeg, quality: 0.6, size: ExportSize(rule: .longEdge, value: 240), suffix: "-web")
        var located = ExportSettings(format: .png, size: ExportSize(rule: .percent, value: 50))
        located.includesLocation = true; web.red = 0.5
        let session = EditorSession()
        await session.importImages([file])
        #expect(await session.applyPortraitRecipe(Self.recipe))
        let snapshot = try #require(session.projectSnapshot())
        for (settings, name) in [(web, "IMG-web.jpeg"), (located, "IMG-retouched.png"), (ExportSettings(format: .tiff, suffix: " a/b"), "IMG a-b.tiff")] {
            let format = PortraitBatch.Format(ExportPreset(name: "Mine", settings: settings))
            await batch.run(files: [file], recipe: Self.recipe, into: folders.to, format: format, workspace: workspace)
            #expect(batch.failures.isEmpty, "\(batch.failures)")
            let written = try #require(try folders.written()[name], "\(name)")
            #expect(try await ImageExporter.shared.file(settings, from: ImageExporter.shared.rasters(snapshot, for: [settings])).data == written, "\(name)")
            let source = try #require(CGImageSourceCreateWithData(written as CFData, nil)), found = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(found[kCGImagePropertyPixelWidth] as? Int == (settings.size.rule == .full ? 480 : 240) && (found[kCGImagePropertyGPSDictionary] != nil) == settings.includesLocation, "\(name)")
            #expect((found[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "Camera", "\(name)")
        }
        // A Photoshop file keeps the layers.
        await batch.run(files: [file], recipe: Self.recipe, into: folders.to, format: .init(ExportPreset(name: "PSD", settings: ExportSettings(format: .psd, suffix: "-layers"))), workspace: workspace)
        let layered = try folders.written()["IMG-layers.psd"]
        #expect(batch.failures.isEmpty && layered?.prefix(4) == Data("8BPS".utf8), "\(batch.failures)")
    }

    /// A preset's watermark is on the files, and one that can't be made as small as its limit is written all the same and named.
    @Test func aPresetsWatermarkAndLimitHoldInABatch() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let file = try folders.photo("IMG.jpg"), batch = PortraitBatch(), workspace = ProjectWorkspace()
        let session = EditorSession()
        await session.importImages([file])
        #expect(await session.applyPortraitRecipe(Self.recipe))
        let snapshot = try #require(session.projectSnapshot())
        func write(_ settings: ExportSettings) async throws -> Data {
            await batch.run(files: [file], recipe: Self.recipe, into: folders.to, format: .init(ExportPreset(name: "Mine", settings: settings)), workspace: workspace)
            #expect(batch.failures.isEmpty, "\(batch.failures)")
            let data = try #require(try folders.written()["IMG\(settings.suffix).jpeg"])
            #expect(try await ImageExporter.shared.file(settings, from: ImageExporter.shared.rasters(snapshot, for: [settings])).data == data)
            return data
        }
        let plain = try await write(ExportSettings(format: .jpeg, quality: 0.6, suffix: "-plain")), said = batch.notes
        var marked = ExportSettings(format: .jpeg, quality: 0.6, suffix: "-marked")
        marked.watermark = ExportWatermark(kind: .text, text: "Studio")
        #expect(try await write(marked) != plain && batch.notes == said)
        var small = ExportSettings(format: .jpeg, suffix: "-small")
        small.limit.isOn = true; small.limit.value = 1
        #expect(try await write(small).count > small.limit.bytes)
        let note = try #require(batch.notes.first)
        #expect(batch.notes.count == 1 && note.hasPrefix("IMG.jpg: ") && note.hasSuffix(String(localized: "It is over its size limit even at the lowest quality.")), "\(note)")
    }

    // MARK: Names

    /// The undo memory the open documents share is theirs alone: a batch's tabs, soon closed, take no part in it.
    @Test func theOpenDocumentsUndoStepsMakeNoRoomForABatchs() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let workspace = ProjectWorkspace(), own = workspace.current, batch = PortraitBatch()
        let files = try (1...2).map { try folders.photo("\($0).png") }
        var seen = 0, sharing = 0, behind = 0
        let run = Task { await batch.run(files: files, recipe: Self.recipe, into: folders.to, format: .png, workspace: workspace) }
        repeat {
            for tab in workspace.tabs where tab.id != own.id && tab.session.document != nil {
                seen += 1
                if tab.session.history.budget != nil { sharing += 1 }
                if workspace.undoBudget.inUse() !== own.session.history { behind += 1 }
            }
            try await Task.sleep(for: .milliseconds(1))
        } while batch.isRunning || batch.total == 0
        await run.value
        #expect(seen > 0 && sharing == 0 && behind == 0 && batch.done == 2)
        #expect(own.session.history.budget === workspace.undoBudget)
    }

    @Test func everyFileHasANameOfItsOwnBeforeAnyIsMade() {
        let to = URL(fileURLWithPath: "/out", isDirectory: true)
        let files = ["/a/IMG.jpg", "/a/IMG.png", "/b/img.jpg", "/a/IMG.jpg", "/a/IMG-retouched.jpg", "/a/caf\u{E9}.jpg", "/a/cafe\u{301}.png", "/a/10:30.jpg"].map { URL(fileURLWithPath: $0) }
        let names = PortraitBatch.destinations(for: files, in: to, format: .jpeg) { PortraitBatch.key($0) == "img-retouched-3.jpg" }.map(\.lastPathComponent)
        #expect(names.prefix(5) == ["IMG-retouched.jpg", "IMG-retouched-2.jpg", "img-retouched-4.jpg", "IMG-retouched-5.jpg", "IMG-retouched-retouched.jpg"])
        #expect(names.last == "10:30-retouched.jpg")
        #expect(Set(names.map { PortraitBatch.key(URL(fileURLWithPath: "/out/" + $0)) }).count == files.count)
    }

    /// A file that turns up under a name meanwhile isn't written over.
    @Test func aFileThatTurnsUpMeanwhileStays() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let files = [try folders.photo("A.jpg"), try folders.photo("A.png")], batch = PortraitBatch(), theirs = Data("theirs".utf8)
        let watching = batch.$current.sink { if $0.contains("A.jpg") { try? theirs.write(to: folders.to.appendingPathComponent("A-retouched.jpg")) } }
        await batch.run(files: files, recipe: Self.recipe, into: folders.to, format: .jpeg, workspace: ProjectWorkspace())
        watching.cancel()
        let written = try folders.written()
        #expect(batch.failures.isEmpty && Set(written.keys) == ["A-retouched.jpg", "A-retouched-2.jpg", "A-retouched-3.jpg"] && written["A-retouched.jpg"] == theirs)
    }

    // MARK: Several at once

    @Test func severalAtOnceMakeTheSameFilesAsOneAtATime() async throws {
        let folders = try Folders(); defer { folders.remove() }
        var files = [try folders.photo("A.jpg", 900, 600), try folders.photo("a.png", 300, 200, inside: "b"), try folders.photo("B.jpg", 640, 480), try folders.photo("C.jpg", 200, 300)]
        let broken = folders.from.appendingPathComponent("Broken.jpg")
        try Data("not a picture".utf8).write(to: broken)
        files.insert(broken, at: 1)
        files += [try folders.photo("D.jpg", 1000, 300), files[0]]
        var made: [[String: Data]] = [], failures: [[String]] = []
        for most in [1, 3] {
            let batch = PortraitBatch(), workspace = ProjectWorkspace(), tab = workspace.selectedID
            var together = 0
            let watching = batch.$current.sink { together = max(together, $0.components(separatedBy: ", ").count) }
            await batch.run(files: files, recipe: Self.recipe, into: folders.to, format: .jpeg, atMost: most, workspace: workspace)
            watching.cancel()
            // The one that can't be read has no size to go by, and has the Mac to itself. Short of memory for real, they all do.
            #expect((together == most || batch.isPressed) && batch.done == files.count && batch.total == files.count && !batch.isRunning && batch.current.isEmpty)
            #expect(workspace.tabs.count == 1 && workspace.selectedID == tab)
            made.append(try folders.written()); failures.append(batch.failures)
            for name in made.last!.keys { try FileManager.default.removeItem(at: folders.to.appendingPathComponent(name)) }
        }
        #expect(made[0] == made[1] && made[0].count == files.count - 1)
        #expect(failures[0] == failures[1] && failures[0].count == 1 && failures[0].first?.hasPrefix("Broken.jpg: ") == true)
    }

    /// The person goes back to their own document and is in the middle of something there: the photos still to come go on
    /// behind it.
    @Test func aDocumentInTheMiddleOfSomethingStaysInFront() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let files = try (1...4).map { try folders.photo("\($0).jpg", 300, 200) }
        let batch = PortraitBatch(), workspace = ProjectWorkspace(), own = workspace.current
        own.session.createDocument(width: 60, height: 40)
        var isBack = false, taken = 0
        let run = Task { await batch.run(files: files, recipe: Self.recipe, into: folders.to, format: .png, atMost: 1, workspace: workspace) }
        repeat {
            if isBack, workspace.selectedID != own.id { taken += 1 }
            if !isBack, batch.done >= 1 {
                workspace.select(own.id)
                isBack = workspace.selectedID == own.id && batch.done < 3
                if isBack { own.session.showsNewDocument = true }
            }
            try await Task.sleep(for: .milliseconds(1))
        } while batch.isRunning || batch.total == 0
        await run.value
        #expect(isBack && taken == 0 && workspace.selectedID == own.id && own.session.notice == nil)
        #expect(batch.done == 4 && batch.failures.isEmpty && workspace.tabs.count == 1)
        #expect(try folders.written().count == 4)
    }

    @Test func whatWentWrongIsListedInThePhotosOrder() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let files = [try folders.photo("1.jpg", 1200, 800), try folders.photo("2.jpg", 120, 80), try folders.photo("3.jpg", 400, 300), try folders.photo("4.jpg", 100, 100)]
        let batch = PortraitBatch()
        // No face in any of them.
        await batch.run(files: files, recipe: PortraitRecipe(name: "x", faceShape: ["eyeSize": 30]), into: folders.to, format: .png, workspace: ProjectWorkspace())
        #expect(batch.failures.map { String($0.prefix(6)) } == ["1.jpg:", "2.jpg:", "3.jpg:", "4.jpg:"] && batch.done == 4)
        #expect(try folders.written().isEmpty)
    }

    /// Stop finishes the photos in progress and begins no more; short of memory, they go on one by one.
    @Test func stoppingAndRunningShortOfMemory() async throws {
        let folders = try Folders(); defer { folders.remove() }
        let files = try (1...6).map { try folders.photo("\($0).jpg") }
        let batch = PortraitBatch()
        var watching = batch.$done.sink { if $0 == 1 { batch.cancel() } }
        await batch.run(files: files, recipe: Self.recipe, into: folders.to, format: .jpeg, atMost: 2, workspace: ProjectWorkspace())
        // Two were begun together, and none after the first of them was done.
        let written = try Set(folders.written().keys)
        #expect(batch.total == 6 && !batch.isRunning && (batch.done == 2 && written == ["1-retouched.jpg", "2-retouched.jpg"] || batch.isPressed))
        var after = 0
        watching = batch.$done.sink { if $0 == 1 { batch.memoryIsShort() } }
        let counting = batch.$current.sink { if batch.done >= 3 { after = max(after, $0.components(separatedBy: ", ").count) } }
        await batch.run(files: files, recipe: Self.recipe, into: folders.to, format: .png, workspace: ProjectWorkspace())
        #expect(batch.done == 6 && batch.failures.isEmpty && after == 1)
        watching.cancel(); counting.cancel()
    }

    @Test func howManyAtOnceGoesByTheMemory() {
        let gigabyte = UInt64(1) << 30, photo = 24_000_000
        func most(_ memory: UInt64, _ pixels: Int) -> Int {
            var busy: [Int] = []
            while PortraitBatch.canBegin(pixels, beside: busy, memory: memory * gigabyte) { busy.append(pixels) }
            return busy.count
        }
        #expect([8, 16, 32, 128].map { most($0, photo) } == [1, 2, 3, 3])
        #expect([8, 16, 32, 128].map { most($0, 100_000_000) } == [1, 1, 1, 3] && most(8, 6_000_000) == 3)
        // One is always worked on; one that can't be measured, by itself.
        #expect(PortraitBatch.canBegin(.max / 1024, beside: [], isShort: true, memory: gigabyte) && !PortraitBatch.canBegin(.max / 1024, beside: [1], memory: 512 * gigabyte))
        #expect(!PortraitBatch.canBegin(1, beside: [1], isShort: true, memory: 512 * gigabyte) && !PortraitBatch.canBegin(1, beside: [1], atMost: 1, memory: 512 * gigabyte))
    }

    @Test func theFormatSaysWhatTheFilesAreCalled() {
        #expect(PortraitBatch.Format.jpeg.summary.hasSuffix("…-retouched.jpg") && PortraitBatch.Format.png.suffix == "-retouched")
        let web = PortraitBatch.Format(ExportPreset(name: "Web", settings: ExportSettings(format: .webp, quality: 0.8, suffix: "-web")))
        #expect(web.summary.hasSuffix("…-web.webp") && web.ending == "webp")
    }
}
