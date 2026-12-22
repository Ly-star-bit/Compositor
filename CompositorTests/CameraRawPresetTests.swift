import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Camera Raw's named presets: what one changes and what it leaves, how Amount turns it up and down, and the files they
/// are kept in.
@MainActor struct CameraRawPresetTests {
    private func session() throws -> EditorSession {
        let context = try BrushRaster.context(width: 24, height: 16, mask: false)
        for x in 0..<24 {
            context.setFillColor(CGColor(srgbRed: CGFloat(x) / 24, green: 0.5, blue: 1 - CGFloat(x) / 24, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: 16))
        }
        let image = try #require(context.makeImage()), session = EditorSession()
        session.createDocument(width: 24, height: 16)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }
    private func inFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("presets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
    /// Something set in every section.
    private static func everything() -> CameraRawSettings {
        var raw = CameraRawLayerTests.everything()
        raw.contrast = 20; raw.vibrance = 15; raw.texture = 12; raw.geometry.rotate = 4
        return raw
    }
    private static func files(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    @Test func aPresetChangesOnlyItsSections() async throws {
        let session = try session(), all = Self.everything()
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        var start = edit.settings
        start.cameraRaw.exposure = -0.5; start.cameraRaw.dehaze = 30; start.cameraRaw.geometry.vertical = 7
        session.updateFilter(start, preview: false)
        edit.setShows(.color, false)
        let steps = edit.settingsPast.count
        let preset = CameraRawPreset(name: "Two", sections: [.effects, .color], settings: all)
        #expect(preset.sections == [.color, .effects] && preset.settings.isDefault(.light) && preset.settings.isDefault(.curve))
        session.applyCameraRawPreset(preset)
        let on = edit.settings.cameraRaw
        for group in CameraRawGroup.allCases {
            #expect(on.keeping(group) == ([.color, .effects].contains(group) ? all : start.cameraRaw).keeping(group), "\(group)")
        }
        #expect(on.dehaze == 0, "what the preset leaves at its default in its own section goes back to it")
        #expect(edit.shows(.color), "none of it is put on unseen")
        #expect(edit.settingsPast.count == steps + 1 && session.cameraRawPresetInUse?.preset == preset)
        session.undoFilterChange()
        #expect(edit.settings.cameraRaw == start.cameraRaw && session.cameraRawPresetInUse == nil)
        session.redoFilterChange()
        #expect(edit.settings.cameraRaw == on && session.cameraRawPresetInUse?.preset == preset)
        // A slider of another section leaves it in use, one of its own doesn't.
        var moved = edit.settings
        moved.cameraRaw.exposure = 2
        session.updateFilter(moved, preview: false)
        #expect(session.cameraRawPresetInUse != nil)
        moved.cameraRaw.clarity = 9
        session.updateFilter(moved, preview: false)
        #expect(session.cameraRawPresetInUse == nil)
        session.cancelFilter()
    }

    @Test func onALayerItLeavesGeometryOut() async throws {
        let session = try session()
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let id = try #require(session.document?.layers.first { $0.adjustment?.kind == .cameraRaw }?.id)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        let turned = CameraRawPreset(name: "Turned", sections: [.light, .geometry], settings: Self.everything())
        #expect(session.canApply(turned) && !session.canApply(CameraRawPreset(name: "Only", sections: [.geometry], settings: Self.everything())))
        session.applyCameraRawPreset(turned)
        #expect(edit.settings.cameraRaw.exposure == 0.75 && !edit.settings.cameraRaw.geometry.adjusts)
        #expect(session.cameraRawPresetInUse?.preset == turned)
        // Updated from a layer, the saved preset keeps the geometry the layer can't show.
        try inFolder { folder in
            let store = CameraRawPresetStore(folder: folder)
            try store.save(turned)
            var settings = edit.settings
            settings.cameraRaw.exposure = -1
            session.updateFilter(settings, preview: false)
            try session.updateCameraRawPreset(turned, in: store)
            #expect(store.saved.map(\.settings.exposure) == [-1] && store.saved.map(\.settings.geometry.rotate) == [4])
        }
        await session.commitFilter()
        #expect(session.document?.layers.first { $0.id == id }?.adjustment?.cameraRaw.contrast == 20)
    }

    /// Every number Camera Raw keeps is one Amount turns down to nothing or is named here as one that only says how or
    /// where another works. A slider added later has to go in `CameraRawSettings.scaled` or in this list, or a preset turned
    /// down would come out as another look, not a weaker one.
    @Test func amountKnowsEveryNumber() throws {
        let kept: Set<String> = ["glowRange", "glowSpread", "glowWarmth", "vignetteMidpoint", "vignetteRoundness", "vignetteFeather", "vignetteHighlights",
                                 "grainSize", "grainRoughness", "curve.shadowSplit", "curve.darkSplit", "curve.lightSplit",
                                 "grading.shadows.hue", "grading.midtones.hue", "grading.highlights.hue", "grading.global.hue",
                                 "grading.blending", "grading.balance", "detail.sharpenRadius", "detail.sharpenDetail", "detail.sharpenMasking",
                                 "detail.noiseLuminanceDetail", "detail.noiseLuminanceContrast", "detail.noiseColorDetail", "detail.noiseColorSmoothness"]
        let new = CameraRawSettings()
        let whole = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(new)) as? [String: Any])
        /// `tree` with the number at `path` moved.
        func moved(_ tree: [String: Any], _ path: ArraySlice<String>) -> [String: Any] {
            var tree = tree
            let key = path.first!
            if let inside = tree[key] as? [String: Any] { tree[key] = moved(inside, path.dropFirst()) }
            else if let number = tree[key] as? Double { tree[key] = number + (number >= 50 ? -7 : 7) }
            return tree
        }
        func numbers(_ tree: [String: Any], _ path: [String]) -> [[String]] {
            tree.flatMap { key, value -> [[String]] in
                if path.isEmpty, key == "optics" || key == "geometry" { return [] }
                if let inside = value as? [String: Any] { return numbers(inside, path + [key]) }
                return value is Double && CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() ? [path + [key]] : []
            }
        }
        var left: Set<String> = []
        for path in numbers(whole, []) {
            let raw = try JSONDecoder().decode(CameraRawSettings.self, from: JSONSerialization.data(withJSONObject: moved(whole, path[...]))).normalized
            #expect(raw != new, "\(path) didn't move")
            if raw.scaled(by: 0) != new { left.insert(path.joined(separator: ".")) }
        }
        #expect(left == kept)
    }

    @Test func amountTurnsAPresetUpAndDown() {
        for group in CameraRawGroup.allCases where group != .optics && group != .geometry {
            let preset = CameraRawPreset(name: "All", sections: [group], settings: Self.everything())
            #expect(preset.scales)
            #expect(preset.applied(to: CameraRawSettings(), amount: 100) == preset.settings)
        }
        for group in [CameraRawGroup.optics, .geometry] {
            #expect(!CameraRawPreset(name: "All", sections: [.light, group], settings: Self.everything()).scales)
        }
        var raw = CameraRawSettings()
        raw.exposure = 1.5; raw.blacks = -60; raw.vignetteAmount = -20; raw.vignetteMidpoint = 30
        raw.mixer.hue[1] = 10; raw.grading.shadows = CameraRawGradeWheel(hue: 200, saturation: 30, luminance: -10)
        raw.curve.rgb = [CurvePoint(x: 0, y: 0.1), CurvePoint(x: 0.5, y: 0.6), CurvePoint(x: 1, y: 0.9)]
        let half = raw.scaled(by: 0.5), none = raw.scaled(by: 0), twice = raw.scaled(by: 2)
        #expect(half.exposure == 0.75 && half.blacks == -30 && half.vignetteAmount == -10 && half.mixer.hue[1] == 5)
        #expect(half.grading.shadows == CameraRawGradeWheel(hue: 200, saturation: 15, luminance: -5) && half.vignetteMidpoint == 30)
        #expect(zip(half.curve.rgb, [0.05, 0.55, 0.95]).allSatisfy { abs($0.y - $1) < 1e-9 })
        #expect(none.exposure == 0 && none.grading.shadows.saturation == 0 && none.curve.rgb.allSatisfy { abs($0.x - $0.y) < 1e-9 })
        #expect(twice.exposure == 3 && twice.blacks == -100 && twice.grading.shadows.saturation == 60)
        #expect(zip(twice.curve.rgb, twice.curve.rgb.dropFirst()).allSatisfy { $0.x < $1.x && $0.y <= $1.y })
    }

    @Test func atNoAmountThePictureIsAsItWas() throws {
        let session = try session(), image = try #require(session.activeLayer?.asset?.image)
        func bytes(_ image: CGImage) throws -> [UInt8] {
            let context = try BrushRaster.copy(image)
            return Array(UnsafeRawBufferPointer(start: context.data, count: context.bytesPerRow * image.height))
        }
        for preset in CameraRawPreset.builtIn {
            #expect(preset.scales && !preset.settings.isIdentity && !preset.sections.contains(.geometry), "\(preset.name)")
            let none = try preset.applied(to: CameraRawSettings(), amount: 0).apply(image)
            #expect(zip(try bytes(none), try bytes(image)).allSatisfy { abs(Int($0) - Int($1)) <= 1 }, "\(preset.name)")
            #expect(try bytes(preset.applied(to: CameraRawSettings()).apply(image)) != bytes(image))
        }
        #expect(Set(CameraRawPreset.builtIn.map(\.sections)).count == 1, "going from one to another leaves nothing of the first")
        #expect(CameraRawPreset.builtIn.count <= 8)
    }

    @Test func changingAmountStaysOneLook() throws {
        let session = try session()
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit), preset = CameraRawPreset.builtIn[2]
        session.applyCameraRawPreset(preset)
        session.applyCameraRawPreset(preset, amount: 40)
        #expect(session.cameraRawPresetInUse?.amount == 40)
        session.applyCameraRawPreset(preset, amount: 100)
        #expect(edit.settings.cameraRaw == preset.settings, "turning it down and up again loses nothing")
        session.cancelFilter()
    }

    @Test func filesAreReadBackAndUnknownPartsLeftOut() throws {
        let preset = CameraRawPreset(name: "Whole", sections: CameraRawGroup.allCases, settings: Self.everything())
        #expect(try JSONDecoder().decode(CameraRawPreset.self, from: JSONEncoder().encode(preset)) == preset)
        func read(_ text: String) -> CameraRawPreset? { try? JSONDecoder().decode(CameraRawPreset.self, from: Data(text.utf8)) }
        let later = read(#"{"version": 1, "name": " Later ", "sections": ["Light", "Sparkle"], "settings": {"exposure": 1, "sparkle": 3, "clarity": 40}}"#)
        #expect(later?.name == "Later" && later?.sections == [.light] && later?.settings.exposure == 1 && later?.settings.clarity == 0)
        #expect(read(#"{"version": 99, "name": "A", "sections": ["Light"], "settings": {}}"#) == nil)
        #expect(read(#"{"name": "A", "sections": ["Sparkle"], "settings": {}}"#) == nil)
        #expect(read(#"{"name": " ", "sections": ["Light"], "settings": {}}"#) == nil)
        #expect(read(#"{"name": "A", "sections": ["Color Mixer"], "settings": {"mixer": {"hue": [1, 2]}}}"#) == nil)
        #expect(read("[]") == nil)
    }

    /// Whatever is done to the others, a file that can't be read stays, byte for byte.
    @Test func aBrokenFileIsPassedOverAndKept() throws {
        try inFolder { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let broken = folder.appendingPathComponent("Sunny.json"), garbage = Data("{ half a file".utf8)
            try garbage.write(to: broken)
            let store = CameraRawPresetStore(folder: folder)
            #expect(store.saved.isEmpty)
            let sunny = CameraRawPreset(name: "Sunny", sections: [.light], settings: Self.everything())
            try store.save(sunny)
            #expect(try store.saved == [sunny] && Self.files(folder) == ["Sunny 2.json", "Sunny.json"])
            try store.save(CameraRawPreset(name: "Sunny", sections: [.color], settings: Self.everything()))
            #expect(try store.saved.map(\.sections) == [[.color]] && Self.files(folder).count == 2)
            try store.rename(store.saved[0], to: "Cloudy")
            try store.save(sunny)
            for preset in store.saved { try store.delete(preset) }
            #expect(try store.saved.isEmpty && Self.files(folder) == ["Sunny.json"])
            #expect(try Data(contentsOf: broken) == garbage)
        }
    }

    @Test func namesAreOnePresetsEach() throws {
        try inFolder { folder in
            let store = CameraRawPresetStore(folder: folder)
            let all = Self.everything()
            func preset(_ name: String) -> CameraRawPreset { CameraRawPreset(name: name, sections: [.light], settings: all) }
            try store.save(preset("Wedding"))
            try store.save(preset(" wedding "))
            #expect(store.saved.map(\.name) == ["wedding"], "the same name replaces")
            try store.save(preset("a/b: c?"))
            #expect(store.saved.count == 2)
            #expect(throws: CameraRawPresetStore.StoreError.self) { try store.save(preset("  ")) }
            #expect(throws: CameraRawPresetStore.StoreError.self) { try store.save(preset("Soft portrait")) }
            let none = CameraRawPreset(name: "None", sections: [], settings: Self.everything())
            #expect(throws: CameraRawPresetStore.StoreError.self) { try store.save(none) }
            #expect(throws: CameraRawPresetStore.StoreError.self) { try store.rename(preset("wedding"), to: "A/B: C?") }
            try store.rename(preset("wedding"), to: "Wedding")
            #expect(store.saved.map(\.name).contains("Wedding") && store.saved.count == 2)
            // Another launch reads the same.
            #expect(CameraRawPresetStore(folder: folder).saved == store.saved)
        }
    }

    @Test func exportedOnesComeBackOnAnotherMac() throws {
        try inFolder { folder in
            let mine = CameraRawPresetStore(folder: folder.appendingPathComponent("mine")), theirs = CameraRawPresetStore(folder: folder.appendingPathComponent("theirs"))
            let look = CameraRawPreset(name: "Look", sections: [.curve, .mixer], settings: Self.everything())
            try mine.save(look)
            let file = folder.appendingPathComponent("sent.json")
            try mine.export(look, to: file)
            #expect(try theirs.importPreset(from: file) == look && theirs.saved == [look])
            try theirs.importPreset(from: file)
            #expect(theirs.saved == [look], "once is enough")
            // One of the same name that is another look is kept beside it.
            try mine.export(CameraRawPreset(name: "Look", sections: [.light], settings: Self.everything()), to: file)
            #expect(try theirs.importPreset(from: file).name == "Look 2" && theirs.saved.count == 2 && theirs.saved.contains(look))
            try Data("no".utf8).write(to: file)
            #expect(throws: CameraRawPresetStore.StoreError.self) { try theirs.importPreset(from: file) }
        }
    }

    /// Saved from the panel: the sections something is set in to begin with, never Geometry, and what a closed eye hides
    /// left out; then overwritten, renamed and still the one in use.
    @Test func savingFromThePanel() throws {
        try inFolder { folder in
            let store = CameraRawPresetStore(folder: folder), session = try session()
            session.beginFilter(.cameraRaw)
            let edit = try #require(session.filterEdit)
            var settings = edit.settings
            settings.cameraRaw.exposure = 0.4; settings.cameraRaw.clarity = 20; settings.cameraRaw.vibrance = 30; settings.cameraRaw.geometry.rotate = 5
            session.updateFilter(settings, preview: false)
            edit.setShows(.color, false)
            #expect(session.cameraRawSectionsToSave == [.light, .effects])
            try session.saveCameraRawPreset(name: "Mine", sections: [.light, .effects], in: store)
            #expect(store.saved.first?.settings.exposure == 0.4 && store.saved.first?.settings.vibrance == 0)
            #expect(session.cameraRawPresetInUse?.preset == store.saved.first && edit.settings.cameraRaw == settings.cameraRaw)
            settings = edit.settings
            settings.cameraRaw.exposure = 0.9
            session.updateFilter(settings, preview: false)
            #expect(session.cameraRawPresetInUse == nil)
            try session.updateCameraRawPreset(try #require(store.saved.first), in: store)
            #expect(store.saved.map(\.settings.exposure) == [0.9] && session.cameraRawPresetInUse != nil)
            try session.renameCameraRawPreset(store.saved[0], to: "Yours", in: store)
            #expect(session.cameraRawPresetInUse?.preset.name == "Yours" && store.saved.map(\.name) == ["Yours"])
            session.cancelFilter()
        }
    }
}
