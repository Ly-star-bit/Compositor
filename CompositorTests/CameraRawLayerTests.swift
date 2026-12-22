import AppKit
import Testing
@testable import Compositor

/// Camera Raw as an adjustment layer: its settings in a project, and the format version they take.
@MainActor struct CameraRawLayerTests {
    nonisolated static func everything() -> CameraRawSettings {
        var raw = CameraRawSettings()
        raw.exposure = 0.75; raw.temperature = -20; raw.glow = 30; raw.glowStyle = .halation; raw.vignetteAmount = -40; raw.vignetteStyle = .paintOverlay
        raw.curve.rgb = CameraRawCurveSettings.mediumContrast; raw.curve.shadowSplit = 30
        raw.mixer.hue[2] = 15; raw.mixer.points = [CameraRawPointColor(hue: 30, saturation: 0.5, luminance: 0.4, hueShift: 12)]
        raw.grading.midtones = CameraRawGradeWheel(hue: 40, saturation: 20, luminance: 5); raw.grading.balance = -10
        raw.detail.sharpenAmount = 40; raw.optics.purpleAmount = 25; raw.calibration.redHue = 8; raw.calibration.process = .version4
        return raw
    }

    private static func snapshot(_ change: (inout LayerAdjustment) -> Void, kind: AdjustmentKind) throws -> ProjectSnapshot {
        let session = EditorSession()
        session.createDocument(width: 32, height: 24)
        session.addAdjustment(kind, opensEditor: false)
        let index = try #require(session.document?.layers.indices.last)
        var adjustment = try #require(session.document?.layers[index].adjustment)
        change(&adjustment)
        session.document?.layers[index].adjustment = adjustment
        return try #require(session.projectSnapshot())
    }

    @Test func everySettingSurvivesBeingWrittenAndRead() throws {
        var raw = Self.everything()
        raw.geometry.vertical = 12; raw.geometry.guides = [CameraRawGeometryGuide(startX: 0.1, startY: 0.1, endX: 0.2, endY: 0.9)]
        #expect(try JSONDecoder().decode(CameraRawSettings.self, from: JSONEncoder().encode(raw)) == raw)
        // One written with fewer sliders than there are now.
        let few = try JSONDecoder().decode(CameraRawSettings.self, from: Data(#"{"exposure": 1, "curve": {"lights": 20}, "detail": {"noiseColor": 5}}"#.utf8))
        var expected = CameraRawSettings()
        expected.exposure = 1; expected.curve.lights = 20; expected.detail.noiseColor = 5
        #expect(few == expected)
    }

    @Test func aProjectKeepsTheLayerAndOnlyThenTakesTheNewVersion() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func saved(_ snapshot: ProjectSnapshot, _ name: String) async throws -> ProjectManifest {
            let url = folder.appendingPathComponent("\(name).comp")
            _ = try await ProjectStore.shared.save(snapshot, to: url)
            return try await ProjectStore.shared.load(from: url).manifest
        }
        let raw = Self.everything()
        let layer = try await saved(Self.snapshot({ $0.cameraRaw = raw }, kind: .cameraRaw), "raw")
        #expect(layer.version == 28 && layer.layers.last?.adjustment?.cameraRaw == raw)
        let moved = try await saved(Self.snapshot({ $0.curves.channels[0][0].x = 20 }, kind: .curves), "ends")
        #expect(moved.version == 28 && moved.layers.last?.adjustment?.curves.channels[0][0].x == 20)
        #expect(try await saved(Self.snapshot({ $0.curves.channels[0][0].y = 20 }, kind: .curves), "plain").version == 24)
        #expect(try await saved(Self.snapshot({ $0.colorLook.amount = 40 }, kind: .colorLookup), "look").version == 25)
    }

    @Test func aLayerTakesNoGeometryAndOtherLayersNoCameraRaw() {
        var raw = Self.everything()
        raw.geometry.rotate = 10
        var adjustment = LayerAdjustment(kind: .cameraRaw)
        adjustment.cameraRaw = raw
        #expect(adjustment.isValid && !adjustment.cameraRaw.geometry.adjusts && adjustment.cameraRaw.exposure == raw.exposure)
        adjustment.cameraRawSettings = raw
        #expect(adjustment.invalidField == "cameraRawSettings")
        var levels = LayerAdjustment(kind: .levels)
        levels.cameraRawSettings = CameraRawSettings()
        #expect(levels.invalidField == "cameraRawSettings")
    }
}
