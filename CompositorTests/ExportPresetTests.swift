import AppKit
import ImageIO
import Testing
@testable import Compositor

/// Export As's presets: sizes kept as rules, the names several files get, what is remembered, and writing them.
@MainActor
struct ExportPresetTests {
    /// Preferences and a folder of the test's own, gone with it.
    private final class Place {
        let defaults = HeldDefaults()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ExportPresetTests-\(UUID())", isDirectory: true)
        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        deinit {
            try? FileManager.default.removeItem(at: folder)
        }
        func size(_ name: String) throws -> CGSize {
            let source = try #require(CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil), "\(name) is there")
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            return CGSize(width: image.width, height: image.height)
        }
        var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    }

    private func controller(width: Int, height: Int, source: String, choices: ExportChoices) throws -> ProjectController {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.3, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.sourceImageURL = URL(fileURLWithPath: "/nowhere/\(source)")
        let controller = ProjectController(session: session)
        controller.exportChoices = choices
        return controller
    }

    @Test func sizesFollowTheirRuleAndNeverEnlargeUnlessAllowed() {
        func size(_ rule: ExportSize.Rule, _ value: Double, enlarges: Bool = false, of picture: (Int, Int) = (6000, 4000)) -> [Int] {
            let size = ExportSize(rule: rule, value: value, enlarges: enlarges).pixels(width: picture.0, height: picture.1)
            return [size.width, size.height]
        }
        #expect(size(.full, 5) == [6000, 4000])
        #expect(size(.percent, 25) == [1500, 1000])
        #expect(size(.longEdge, 2048) == [2048, 1365])
        #expect(size(.longEdge, 2048, of: (4000, 6000)) == [1365, 2048], "a portrait's long edge is its height")
        #expect(size(.shortEdge, 1000) == [1500, 1000])
        #expect(size(.width, 3000) == [3000, 2000])
        #expect(size(.height, 3000) == [4500, 3000])
        // Smaller than asked for: as it is, until enlarging is allowed.
        #expect(size(.longEdge, 2048, of: (900, 600)) == [900, 600])
        #expect(size(.percent, 200) == [6000, 4000])
        #expect(size(.longEdge, 1800, enlarges: true, of: (900, 600)) == [1800, 1200])
        // Never past what an export can be, and never nothing.
        #expect(size(.percent, 10_000, enlarges: true)[0] <= DocumentLimits.maxSide)
        #expect(size(.width, 1, of: (4000, 10)) == [1, 1])
        #expect(size(.longEdge, .nan) == [6000, 4000])
    }

    @Test func filesThatWouldShareANameAreNumbered() {
        let web = ExportSettings(format: .jpeg, suffix: "-web"), full = ExportSettings(format: .jpeg), png = ExportSettings(format: .png)
        #expect(ExportName.files([full, web, png], stem: "Portrait") == ["Portrait.jpeg", "Portrait-web.jpeg", "Portrait.png"])
        #expect(ExportName.files([full, full, full], stem: "Portrait") == ["Portrait.jpeg", "Portrait 2.jpeg", "Portrait 3.jpeg"])
        // As a Mac's disk compares them: capitals are the same letters.
        let taken = ["portrait.jpeg", "portrait 2.jpeg"]
        #expect(ExportName.files([full, web], stem: "Portrait") { taken.contains($0.lowercased()) } == ["Portrait 3.jpeg", "Portrait-web.jpeg"])
        #expect(ExportName.files([ExportSettings(format: .png, suffix: "/2:1")], stem: "照片") == ["照片-2-1.png"])
    }

    @Test func presetsAndTheLastChoicesAreKeptApartFromProjects() throws {
        let place = try Place()
        let choices = ExportChoices(defaults: place.defaults)
        #expect(choices.presets.map(\.name) == ["Full-Quality JPEG", "For the Web", "PNG"])
        #expect(choices.presets[1].settings.size == ExportSize(rule: .longEdge, value: 2048))
        #expect(choices.last == nil)
        var print = ExportSettings(format: .tiff, size: ExportSize(rule: .width, value: 3000, enlarges: true), suffix: "-print")
        print.cmyk = true
        let added = choices.add(print, name: "Print")
        #expect(choices.add(print, name: "Print").name == "Print 2", "two of one name couldn't be told apart")
        choices.delete(choices.presets[0].id)
        choices.rename(choices.presets[0].id, to: "  Blog ")
        choices.rename(choices.presets[1].id, to: "   ")
        choices.update(choices.presets[1].id, to: ExportSettings(format: .png, suffix: "-lossless"))
        choices.last = LastExport(settings: print, includesSettings: false, presets: [added.id], folder: ExportFolder(place.folder))

        let again = ExportChoices(defaults: place.defaults)
        #expect(again.presets == choices.presets)
        #expect(again.presets.map(\.name) == ["Blog", "PNG", "Print", "Print 2"], "a deleted built-in stays deleted, and no name is empty")
        #expect(again.presets[1].settings.suffix == "-lossless")
        #expect(again.last == choices.last)
        #expect(again.last?.folder?.url?.standardizedFileURL == place.folder.standardizedFileURL)
        #expect(again.outputs(of: try #require(again.last)) == [print])
    }

    @Test func aPresetThisVersionCantReadIsLeftOutAlone() throws {
        let place = try Place()
        let choices = ExportChoices(defaults: place.defaults)
        choices.add(ExportSettings(format: .webp), name: "Mine")
        let data = try #require(place.defaults.data(forKey: "exportPresets"))
        let json = try #require(String(data: data, encoding: .utf8))
        // PNG's format becomes one from the future; its fields a later version dropped are missing from another.
        place.defaults.set(Data(json.replacingOccurrences(of: #""format":"PNG""#, with: #""format":"JPEG XL""#).utf8), forKey: "exportPresets")
        #expect(ExportChoices(defaults: place.defaults).presets.map(\.name) == ["Full-Quality JPEG", "For the Web", "Mine"])
        let short = try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"format":"JPEG"}"#.utf8))
        #expect(short == ExportSettings())
    }

    @Test func aTestProcessNeitherReadsNorChangesThePersonsChoices() {
        let shared = ExportChoices.shared
        let before = shared.last
        defer { shared.last = before }
        shared.last = LastExport(settings: ExportSettings(format: .webp, suffix: "-test"))
        #expect(UserDefaults.standard.data(forKey: "lastExport") == nil)
    }

    @Test func sixteenBitsCountWhereTheFormatTakesThem() {
        func settings(_ format: ExportFormat, deep: Bool, cmyk: Bool = false) -> ExportSettings {
            var made = ExportSettings(format: format)
            made.sixteenBit = deep; made.cmyk = cmyk
            return made
        }
        for format in [ExportFormat.png, .tiff] {
            #expect(!settings(format, deep: true).makesSameFile(as: settings(format, deep: false)))
            #expect(settings(format, deep: true).summary != settings(format, deep: false).summary, "a preset says so")
        }
        for (format, cmyk) in [(ExportFormat.jpeg, false), (.heic, false), (.tiff, true)] {
            #expect(settings(format, deep: true, cmyk: cmyk).makesSameFile(as: settings(format, deep: false, cmyk: cmyk)))
            #expect(settings(format, deep: true, cmyk: cmyk).summary == settings(format, deep: false, cmyk: cmyk).summary)
        }
    }

    @Test func settingsThatRepeatATickedPresetAreWrittenOnce() throws {
        let choices = ExportChoices(defaults: nil)
        let web = choices.presets[1]
        var last = LastExport(settings: web.settings, presets: [choices.presets[2].id, web.id])
        #expect(choices.outputs(of: last) == [web.settings, choices.presets[2].settings], "in the order they're listed")
        last.settings.quality = 0.5
        #expect(choices.outputs(of: last).count == 3)
        last.settings = choices.presets[2].settings
        last.settings.quality = 0.2
        #expect(choices.outputs(of: last).count == 2, "a PNG has no quality to differ by")
        last.settings.suffix = "-b"
        #expect(choices.outputs(of: last).count == 3)
        last.includesSettings = false
        last.presets = [UUID()]
        #expect(choices.outputs(of: last).isEmpty)
    }

    @Test func exportingAgainWritesEveryTickedFileOfTheNextPhotoAndReplacesNone() async throws {
        let place = try Place()
        let choices = ExportChoices(defaults: place.defaults)
        choices.last = LastExport(settings: ExportSettings(format: .webp, size: ExportSize(rule: .percent, value: 50), suffix: "-half"),
                                  presets: choices.presets.map(\.id), folder: ExportFolder(place.folder))
        let first = try controller(width: 3000, height: 1500, source: "One.jpg", choices: choices)
        await first.exportAgain()
        #expect(place.names == ["One-half.webp", "One-web.jpeg", "One.jpeg", "One.png"])
        #expect(try place.size("One-half.webp") == CGSize(width: 1500, height: 750))
        #expect(try place.size("One-web.jpeg") == CGSize(width: 2048, height: 1024))
        #expect(try place.size("One.jpeg") == CGSize(width: 3000, height: 1500))
        #expect(!first.session.isProjectBusy)
        #expect(first.session.notice?.text.contains("4") == true)
        let before = try Data(contentsOf: place.folder.appendingPathComponent("One.png"))

        // The next photo, in a document of its own: the same choices, its own name and size.
        let second = try controller(width: 600, height: 900, source: "Two.heic", choices: choices)
        await second.exportAgain()
        #expect(try place.size("Two-half.webp") == CGSize(width: 300, height: 450))
        #expect(try place.size("Two-web.jpeg") == CGSize(width: 600, height: 900), "never larger than the picture")

        // Again after a change: numbered beside the first ones.
        first.session.deleteActiveLayer()
        await first.exportAgain()
        #expect(place.names.filter { $0.hasPrefix("One") }.count == 8)
        #expect(try place.size("One-web 2.jpeg") == CGSize(width: 2048, height: 1024))
        #expect(try Data(contentsOf: place.folder.appendingPathComponent("One.png")) == before)
    }

    /// A Photoshop file beside the pictures, with or without its adjustment layers, as the preset says.
    @Test func aPhotoshopPresetKeepsItsChoiceOfAdjustmentLayers() async throws {
        let place = try Place()
        let choices = ExportChoices(defaults: place.defaults)
        var layered = ExportSettings(format: .psd, suffix: "-layers"), flat = ExportSettings(format: .psd, suffix: "-pixels")
        flat.keepsAdjustments = false
        #expect(!flat.makesSameFile(as: layered) && flat.summary != layered.summary)
        layered.size = ExportSize(rule: .percent, value: 50)
        #expect(layered.makesSameFile(as: { var other = layered; other.size = ExportSize(); return other }()), "always the document's size")
        let presets = [choices.add(layered), choices.add(flat)]
        #expect(presets.map(\.title) == ["PSD", "PSD 2"] && ExportFormat.psd.suitsPreset && !ExportFormat.gif.suitsPreset)
        // Kept between launches; one kept before the choice was there has the layers.
        #expect(ExportChoices(defaults: place.defaults).presets.suffix(2).map(\.settings.keepsAdjustments) == [true, false])
        #expect(try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"format":"PSD"}"#.utf8)).keepsAdjustments)
        choices.last = LastExport(settings: layered, includesSettings: false, presets: presets.map(\.id) + [choices.presets[2].id], folder: ExportFolder(place.folder))

        let controller = try controller(width: 40, height: 20, source: "One.jpg", choices: choices)
        controller.session.addAdjustment(.invert, opensEditor: false)
        await controller.exportAgain()
        #expect(place.names == ["One-layers.psd", "One-pixels.psd", "One.png"])
        let invert = Data("8BIMnvrt".utf8)
        #expect(try Data(contentsOf: place.folder.appendingPathComponent("One-layers.psd")).range(of: invert) != nil)
        #expect(try Data(contentsOf: place.folder.appendingPathComponent("One-pixels.psd")).range(of: invert) == nil)
        #expect(try place.size("One-layers.psd") == CGSize(width: 40, height: 20))
    }

    @Test func onlyFilesAgreedOnAreReplaced() async throws {
        let place = try Place()
        let choices = ExportChoices(defaults: nil)
        let controller = try controller(width: 40, height: 20, source: "One.jpg", choices: choices)
        for name in ["One.jpeg", "One.png"] { try Data("mine".utf8).write(to: place.folder.appendingPathComponent(name)) }
        let snapshot = try #require(controller.session.projectSnapshot())
        let settings = [ExportSettings(format: .jpeg), ExportSettings(format: .png)]
        let rasters = try await ImageExporter.shared.rasters(snapshot, for: settings)
        try await controller.write(settings.map { .init(settings: $0) }, named: "One", to: ExportFolder(place.folder),
                                   replacing: ["One.png"], from: rasters, snapshot: snapshot)
        #expect(place.names == ["One 2.jpeg", "One.jpeg", "One.png"])
        #expect(try Data(contentsOf: place.folder.appendingPathComponent("One.jpeg")) == Data("mine".utf8))
        #expect(try place.size("One.png") == CGSize(width: 40, height: 20))
    }

    @Test func exportAgainAsksWhenTheChoicesCantBeRepeated() throws {
        let place = try Place()
        let controller = try controller(width: 40, height: 20, source: "One.jpg", choices: ExportChoices(defaults: nil))
        let snapshot = try #require(controller.session.projectSnapshot())
        #expect(controller.canRepeat(ExportSettings(format: .jpeg), for: snapshot))
        #expect(!controller.canRepeat(ExportSettings(format: .channelPack), for: snapshot), "its channels are chosen for each document")
        #expect(!controller.canRepeat(ExportSettings(format: .exr), for: snapshot), "nothing here is brighter than white")
        // The folder: one that's gone, and one only named by a file saved in it.
        #expect(ExportFolder(place.folder).isWritable)
        let gone = place.folder.appendingPathComponent("gone", isDirectory: true)
        try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
        let kept = ExportFolder(gone)
        try FileManager.default.removeItem(at: gone)
        #expect(kept.url == nil && !kept.isWritable)
    }

    @Test func presetsUseTheAppsLanguageUntilRenamed() throws {
        let choices = ExportChoices(defaults: nil)
        #expect(choices.presets[1].title == "For the Web".localized)
        choices.rename(choices.presets[1].id, to: "Instagram")
        #expect(choices.presets[1].title == "Instagram")
        // One of the person's own with a built-in's name keeps it as typed.
        choices.delete(choices.presets[2].id)
        #expect(choices.add(ExportSettings(format: .png), name: "PNG").title == "PNG")
    }
}
