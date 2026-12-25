import AppKit
import Testing
@testable import Compositor

/// Camera Raw layers in files and over the automation: what a hand-written or hostile project may hold, what Photoshop gets
/// instead, and setting one from outside.
@MainActor struct CameraRawLayerFileTests {
    typealias Made = CameraRawLayerRenderingTests

    /// Numbers no slider gives, and lists of any length.
    private struct Wild {
        var generator = SystemRandomNumberGenerator()
        mutating func number() -> Double {
            switch Int.random(in: 0..<10, using: &generator) {
            case 0: .nan
            case 1: .infinity
            case 2: -.infinity
            case 3: .greatestFiniteMagnitude
            case 4: -1e9
            case 5: 1e-320
            case 6: Double.random(in: 0...1, using: &generator)
            default: Double.random(in: -400...400, using: &generator)
            }
        }
        mutating func numbers() -> [Double] { (0..<[0, 1, 7, 8, 9, 3000].randomElement(using: &generator)!).map { _ in number() } }
        mutating func points() -> [CurvePoint] {
            (0..<[0, 1, 2, 3, 17, 4000].randomElement(using: &generator)!).map { _ in
                Bool.random(using: &generator) ? CurvePoint(x: number(), y: number()) : CurvePoint(x: .random(in: 0...1, using: &generator), y: .random(in: 0...1, using: &generator))
            }
        }
        mutating func settings() -> CameraRawSettings {
            var raw = CameraRawSettings()
            for key in [\.temperature, \.tint, \.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks, \.vibrance, \.saturation, \.texture, \.clarity,
                        \.dehaze, \.glow, \.glowRange, \.glowSpread, \.glowWarmth, \.vignetteAmount, \.vignetteMidpoint, \.vignetteRoundness, \.vignetteFeather,
                        \.vignetteHighlights, \.grainAmount, \.grainSize, \.grainRoughness, \.curve.shadows, \.curve.darks, \.curve.lights, \.curve.highlights,
                        \.curve.shadowSplit, \.curve.darkSplit, \.curve.lightSplit, \.curve.refineSaturation, \.grading.blending, \.grading.balance,
                        \.grading.shadows.hue, \.grading.midtones.saturation, \.grading.global.luminance, \.detail.sharpenAmount, \.detail.sharpenRadius,
                        \.detail.sharpenDetail, \.detail.sharpenMasking, \.detail.noiseLuminance, \.detail.noiseLuminanceDetail, \.detail.noiseColor,
                        \.detail.noiseColorSmoothness, \.optics.distortion, \.optics.purpleAmount, \.optics.purpleHueLow, \.optics.purpleHueHigh,
                        \.optics.greenHueLow, \.optics.vignetteAmount, \.optics.vignetteMidpoint, \.optics.profileDistortion, \.geometry.rotate,
                        \.geometry.vertical, \.calibration.redHue, \.calibration.shadowTint] as [WritableKeyPath<CameraRawSettings, Double>]
            where Bool.random(using: &generator) { raw[keyPath: key] = number() }
            raw.curve.rgb = points(); raw.curve.red = points(); raw.curve.blue = points()
            raw.mixer.hue = numbers(); raw.mixer.saturation = numbers(); raw.mixer.luminance = numbers()
            raw.mixer.points = (0..<[0, 1, 8, 9, 500].randomElement(using: &generator)!).map { _ in
                CameraRawPointColor(hue: number(), saturation: number(), luminance: number(), hueShift: number(), uniformity: number(), hueRange: number(), reachesPick: Bool.random(using: &generator), visualize: true)
            }
            raw.optics.enableLensProfile = Bool.random(using: &generator)
            return raw
        }
    }

    /// Whatever a file holds, bringing it in range never fails, twice is the same as once, and the result can be drawn.
    /// Unmended it isn't taken as a layer's.
    @Test func anySettingsComeOutInRange() throws {
        var wild = Wild()
        let picture = try Made.picture(48, 36, soft: true)
        for _ in 0..<300 {
            let raw = wild.settings(), kept = raw.asLayer
            #expect(kept == kept.asLayer && kept.isValid)
            #expect(kept.mixer.hue.count == 8 && kept.mixer.points.count <= 8 && !kept.mixer.points.contains(where: \.visualize) && !kept.adjustsGeometry)
            #expect(kept.curve.rgb.count >= 2 && kept.curve.rgb.count <= 101 && zip(kept.curve.rgb, kept.curve.rgb.dropFirst()).allSatisfy { $0.x < $1.x })
            var adjustment = LayerAdjustment(kind: .cameraRaw)
            adjustment.cameraRawSettings = raw
            #expect(adjustment.isValid == (raw == kept))
            adjustment.cameraRaw = kept
            #expect(adjustment.isValid)
            _ = kept.sized(by: 3).asLayer
        }
        for sixteenBit in [false, true] {
            for _ in 0..<12 { _ = try wild.settings().applyAsLayer(picture, scale: 1, seed: 1, sixteenBit: sixteenBit, place: .identity) }
            _ = try wild.settings().perPixelCube(brightness: CameraRawTables.Brightness())
        }
    }

    /// The same in a project's manifest: refused as a whole, as any other setting out of range is, or read when only left out.
    @Test func aProjectWithSettingsOutOfRangeIsRefused() async throws {
        let session = try Made.session()
        try Made.addRaw(CameraRawLayerTests.everything(), to: session)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("raw.comp"), file = url.appendingPathComponent("manifest.json")
        _ = try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        /// Whether it opens with `value` at `path` in the layer's adjustment, and `version` instead of its own.
        func opens(_ path: [String], _ value: Any?, version: Int? = nil) async throws -> Bool {
            func put(_ object: [String: Any], _ path: ArraySlice<String>) -> [String: Any] {
                var object = object
                guard let key = path.first else { return object }
                object[key] = path.count == 1 ? value : put(object[key] as? [String: Any] ?? [:], path.dropFirst())
                return object
            }
            var manifest = saved, layers = try #require(saved["layers"] as? [[String: Any]])
            layers[1]["adjustment"] = put(try #require(layers[1]["adjustment"] as? [String: Any]), path[...])
            manifest["layers"] = layers
            if let version { manifest["version"] = version }
            try JSONSerialization.data(withJSONObject: manifest).write(to: file)
            do { _ = try await ProjectStore.shared.load(from: url); return true } catch { return false }
        }
        #expect(saved["version"] as? Int == 28)
        #expect(try await opens([], nil))
        #expect(try await opens(["cameraRawSettings"], ["exposure": 1]), "the rest left out")
        #expect(try await opens(["cameraRawSettings"], [String: Any]()))
        #expect(try await opens(["cameraRawSettings"], nil))
        #expect(try await opens(["cameraRawSettings", "somethingNew"], 5), "a field from a later build")
        for version in [7, 24, 25, 26, 27] { #expect(try await !opens([], nil, version: version), "version \(version)") }
        let point = ["hue": 1.0], ends = [["x": 0.0, "y": 0.0], ["x": 1.0, "y": 1.0]]
        for (path, value) in [
            (["exposure"], 5.5), (["exposure"], "bright"), (["glowStyle"], "Sparkle"), (["mixer", "hue"], Array(repeating: 1.0, count: 7)),
            (["mixer", "luminance"], Array(repeating: 1.0, count: 9)), (["mixer", "saturation"], [Double]()), (["mixer", "points"], Array(repeating: point, count: 9)),
            (["curve", "rgb"], [ends[0]]), (["curve", "rgb"], [ends[1], ends[0]]), (["curve", "rgb"], (0...5000).map { ["x": Double($0) / 5000, "y": 0.5] }),
            (["curve", "red"], [ends[0], ["x": 0.5, "y": 1.5], ends[1]]), (["geometry", "rotate"], 5), (["detail", "sharpenAmount"], -1),
            (["optics", "purpleHueLow"], 350),
        ] as [([String], Any)] {
            #expect(try await !opens(["cameraRawSettings"] + path, value), "\(path): \(value)")
        }
        // On a layer of another kind.
        #expect(try await !opens(["kind"], "Curves"))
    }

    /// Photoshop has no such layer: it is left out, the export says so, and the flattened picture in the file has it.
    @Test func aPSDLeavesItOutAndSaysSo() throws {
        let session = try Made.session()
        try Made.addRaw(Made.grades[4].raw, to: session)
        let snapshot = try #require(session.projectSnapshot()), name = try #require(session.activeLayer?.name)
        let notes = PSDWriter.notes(for: snapshot)
        #expect(notes == [PSDWriter.Note(layerName: name, change: .adjustmentLeftOut)])
        #expect(PSDWriter.summary(notes)?.contains(name) == true)
        let composite = try Made.composite(session, .eight)
        let file = try PSDWriter.write(snapshot, composite: composite, sixteenBit: false)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".psd")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let flattened = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(try Made.apart(flattened, composite).worst <= 1)
    }

    /// Made, read and changed by its settings, each wrong one named.
    @Test func theAutomationSetsItsSettings() throws {
        let read = try #require(EditorAutomation.encoded(EditorAutomation.populated(LayerAdjustment(kind: .cameraRaw))) as? [String: Any])
        let settings = try #require(read["cameraRawSettings"] as? [String: Any])
        #expect(settings["exposure"] as? Double == 0 && (settings["mixer"] as? [String: Any])?["hue"] as? [Double] == Array(repeating: 0, count: 8))
        var old = LayerAdjustment(kind: .cameraRaw)
        old.cameraRaw.contrast = 12
        let changed = try EditorAutomation.mergedAdjustment(old, with: ["cameraRawSettings": ["exposure": 0.5, "curve": ["lights": 20], "mixer": ["hue": [0, 5, 0, 0, 0, 0, 0, 0]]]])
        #expect(changed.cameraRaw.exposure == 0.5 && changed.cameraRaw.contrast == 12 && changed.cameraRaw.curve.lights == 20 && changed.cameraRaw.mixer.hue[1] == 5)
        #expect(changed.isValid)
        for (fields, named) in [
            (["exposure": 9], "cameraRawSettings.exposure"), (["mixer": ["hue": [1, 2, 3]]], "cameraRawSettings.mixer.hue"),
            (["detail": ["sharpenAmount": 400]], "cameraRawSettings.detail.sharpenAmount"), (["glowStyle": "Sparkle"], "cameraRawSettings.glowStyle"),
            (["geometry": ["rotate": 5]], "cameraRawSettings.geometry"), (["curve": ["rgb": [["x": 0, "y": 0]]]], "cameraRawSettings.curve.rgb"),
        ] as [([String: Any], String)] {
            do {
                _ = try EditorAutomation.mergedAdjustment(old, with: ["cameraRawSettings": fields])
                Issue.record("\(named) was taken")
            } catch { #expect(error.localizedDescription.contains("\"\(named)\""), "\(error.localizedDescription)") }
        }
    }

    /// What the automation's `add_adjustment`, `get_project` and `set_adjustment` do, one after the other.
    @Test func theAutomationMakesReadsAndChangesTheLayer() throws {
        let session = try Made.session(), kind = try #require(AdjustmentKind(rawValue: "Camera Raw")), before = try Made.composite(session, .eight)
        session.addAdjustment(kind, opensEditor: false)
        let layer = try #require(session.activeLayer), old = try #require(layer.adjustment)
        #expect(session.filterEdit == nil && session.adjustmentEditingID == nil)
        #expect(try Made.apart(Made.composite(session, .eight), before).worst == 0, "new, it changes nothing")
        let value = try EditorAutomation.mergedAdjustment(old, with: ["cameraRawSettings": ["exposure": 1, "grainAmount": 30]])
        session.beginEdit("Edit Camera Raw Adjustment")
        session.updateAdjustment(layer.id, value: value)
        session.endEdit()
        let kept = try #require(session.activeLayer?.adjustment)
        let read = try #require(EditorAutomation.encoded(EditorAutomation.populated(kept)) as? [String: Any])
        #expect((read["cameraRawSettings"] as? [String: Any])?["exposure"] as? Double == 1 && read["noiseSeed"] != nil)
        #expect(try Made.apart(Made.composite(session, .eight), before).worst > 20)
        session.undo()
        #expect(session.activeLayer?.adjustment?.cameraRaw.isIdentity == true)
        #expect(try Made.apart(Made.composite(session, .eight), before).worst == 0)
    }

    /// The example in docs/writing-comp-files.md, as it stands there.
    @Test func theExampleInTheDocsIsALayer() throws {
        let folder = ProcessInfo.processInfo.environment["COMPOSITOR_DOCS"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs")
        // Not there when the tests run away from the repository.
        guard let text = try? String(contentsOf: folder.appendingPathComponent("writing-comp-files.md"), encoding: .utf8) else { return }
        let start = try #require(text.range(of: "\"adjustment\": {\n  \"kind\": \"Camera Raw\"")), end = try #require(text.range(of: "\n```", range: start.upperBound..<text.endIndex))
        struct Example: Decodable { let adjustment: LayerAdjustment }
        let example = try JSONDecoder().decode(Example.self, from: Data("{\(text[start.lowerBound..<end.lowerBound])}".utf8)).adjustment
        #expect(example.kind == .cameraRaw && example.isValid && example.cameraRaw.exposure == 0.3 && example.cameraRaw.mixer.luminance[1] == 12)
        print("the docs' example decodes")
    }
}
