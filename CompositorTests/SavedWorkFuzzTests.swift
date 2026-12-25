import AppKit
import Testing
@testable import Compositor

/// Projects and presets with their fields changed, dropped and retyped at random, from a fixed seed: each is refused with a
/// message, or opens as something that can be drawn, saved and opened again as it was. None may crash or hang.
@MainActor struct SavedWorkFuzzTests {
    typealias Made = CameraRawLayerRenderingTests

    /// SplitMix64: the same cases every time.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func chance(_ share: Double) -> Bool { Double.random(in: 0..<1, using: &self) < share }
        mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &self)] }
    }

    /// Written as a number no JSON encoder gives.
    private static let huge = "§1e999§"

    /// One value as a careless or hostile hand would leave it.
    private static func changed(_ value: Any, _ random: inout Seeded) -> Any {
        if random.chance(0.12) {
            return random.pick([NSNull(), "", "x", true, -1, 0, 1, 28, [Any](), [String: Any](), [1, 2, 3], ["x": 1], huge] as [Any])
        }
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return random.chance(0.7) ? !number.boolValue : 1 as Any
        case let number as NSNumber:
            let old = number.doubleValue
            return random.pick([0, -old, old + 1, old - 1, old * 2, old / 2, old * 1000, 1e9, -1e9, 1e300, -1e300, 1e-300, 4096, 4097, 2_147_483_648,
                                -9_223_372_036_854_775_808, Double.random(in: -400...400, using: &random), Double.random(in: 0...1, using: &random),
                                Double.random(in: 0...100, using: &random), huge] as [Any])
        case let text as String:
            return random.pick(["", text + "x", text.uppercased(), "../" + text, String(text.reversed()), String(repeating: "a", count: 5000), "\u{0}", "🧑🏽‍🚀", 3] as [Any])
        case let list as [Any]:
            if list.isEmpty { return [0] }
            var list = list
            switch Int.random(in: 0..<6, using: &random) {
            case 0: list = []
            case 1: list.removeLast()
            case 2: list.append(list[0])
            case 3: list.reverse()
            case 4: list = Array(repeating: list[0], count: random.pick([2, 8, 9, 101, 102, 1001, 6000]))
            default: list.shuffle(using: &random)
            }
            return list
        case let object as [String: Any]:
            var object = object
            if let key = object.keys.sorted().randomElement(using: &random) {
                if random.chance(0.6) { object[key] = nil } else { object["later"] = object[key] }
            }
            return object
        default: return 7
        }
    }

    /// `json` with one field somewhere in it changed: any depth is as likely as another, a list's items count as one field.
    static func mutated(_ json: Any, _ random: inout Seeded, stop: Double = 0.18) -> Any {
        if random.chance(stop) { return changed(json, &random) }
        if var object = json as? [String: Any], let key = object.keys.sorted().randomElement(using: &random) {
            if random.chance(0.08) { object[key] = nil } else { object[key] = mutated(object[key]!, &random, stop: stop) }
            return object
        }
        if var list = json as? [Any], let index = list.indices.randomElement(using: &random) {
            list[index] = mutated(list[index], &random, stop: stop)
            return list
        }
        return changed(json, &random)
    }

    static func written(_ json: Any) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed, .sortedKeys])
        return Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"\(huge)\"", with: "1e999").utf8)
    }

    private static func inFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fuzz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    /// A picture with every new thing over it: Curves with moved ends, Camera Raw behind a mask it made, Liquify with a face, a
    /// body and the brush's moves.
    static func everything() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 96, height: 72)
        let image = try Made.picture(96, 72, soft: true)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.addAdjustment(.curves, opensEditor: false)
        let curves = try #require(session.activeLayerID)
        var ends = try #require(session.activeLayer?.adjustment)
        ends.curves.channels[0] = [CurvePoint(x: 20, y: 0), CurvePoint(x: 100, y: 140), CurvePoint(x: 230, y: 250)]
        session.updateAdjustment(curves, value: ends)
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let layer = try #require(session.activeLayerID), index = try #require(session.document?.layers.firstIndex { $0.id == layer })
        var raw = CameraRawLayerTests.everything()
        raw.optics.enableLensProfile = true
        raw.optics.lens = CameraRawLensProfile(maker: "Maker", model: "50mm", name: "50mm", focal: 50, aperture: 2, distance: 3, crop: 1.5, distortion: [1, 0, -0.05, 0.01],
                                               red: [1, 0, 0.001], blue: [1, 0, -0.001], vignetting: [-0.5, 0.2, 0])
        session.document?.layers[index].adjustment?.cameraRaw = raw
        var source = CameraRawMaskSource(kind: .radial)
        source.center = CGPoint(x: 48, y: 36); source.radiusX = 30; source.radiusY = 20
        session.document?.layers[index].adjustment?.cameraRawMask = source
        let mask = try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(shape: source), size: CGSize(width: 96, height: 72),
                                                              place: LayerTransform(origin: .zero, size: CGSize(width: 96, height: 72)), picture: nil))
        session.document?.layers[index].mask = LayerMask(asset: ImportedImage(image: mask, thumbnail: mask, name: "Mask"))
        session.addAdjustment(.liquify)
        let warp = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment), settings = try #require(adjustment.liquifySettings)
        let face = FaceLiquifyTests.face().mapped { CGPoint(x: $0.x * 96 / 600, y: $0.y * 72 / 720) }
        settings.setFace(FaceWarp(faces: [face], adjustments: [LiquifyLayerTests.faceSettings]))
        var body = BodyAdjustments()
        body.waist = -40
        settings.setBody(BodyWarp(bodies: [BodyPose(joints: [.neck: CGPoint(x: 48, y: 10), .leftShoulder: CGPoint(x: 38, y: 14), .rightShoulder: CGPoint(x: 58, y: 14),
                                                             .leftHip: CGPoint(x: 42, y: 44), .rightHip: CGPoint(x: 54, y: 44)], share: 0.6)], adjustments: body))
        var moves = [Float](repeating: 0, count: settings.columns * settings.rows * 2)
        for cell in 2000..<2400 { moves[cell * 2] = 3 }
        settings.setBrush(LiquifyField(columns: settings.columns, rows: settings.rows, values: moves))
        adjustment.liquifySettings = settings
        session.updateAdjustment(warp, value: adjustment)
        return session
    }

    /// The project at `url` opened, saved again and opened from there: what it was refused with, what came out otherwise the
    /// second time, and how long that took, away from the main thread, which other tests keep busy.
    @concurrent private static func reopened(_ url: URL, by store: ProjectStore, savingTo again: URL, draws: Bool) async -> (refused: String?, wrong: String?, took: Double) {
        let started = ContinuousClock.now
        func took() -> Double { (ContinuousClock.now - started) / .seconds(1) }
        let read: ProjectSnapshot
        do { read = try await store.load(from: url) } catch { return (error.localizedDescription, nil, took()) }
        do {
            // Saved again, it's the same project.
            try await store.save(read, to: again)
            let twice = try await store.load(from: again).manifest.layers.map(\.adjustment), once = read.manifest.layers.map(\.adjustment)
            guard twice.map(\.?.cameraRaw) == once.map(\.?.cameraRaw) else { return (nil, "Camera Raw", took()) }
            guard twice.map(\.?.liquifySettings?.face) == once.map(\.?.liquifySettings?.face) else { return (nil, "a face", took()) }
            guard twice.map(\.?.curves) == once.map(\.?.curves) else { return (nil, "Curves", took()) }
            if draws { _ = try await ImageExporter.shared.render(read) }
            return (nil, nil, took())
        } catch { return (nil, "opens but can't be saved: \(error)", took()) }
    }

    @Test func projectsWithFieldsChangedAtRandom() async throws {
        let session = try Self.everything()
        try await Self.inFolder { folder in
            let url = folder.appendingPathComponent("one.comp"), again = folder.appendingPathComponent("two.comp")
            let file = url.appendingPathComponent("manifest.json")
            try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
            let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            #expect(saved["version"] as? Int == 28)
            // A store of its own: the app's one is what other tests save with, and would be waited for.
            let store = ProjectStore()
            var random = Seeded(state: 28), opened = 0, refused: [String: Int] = [:], slowest = (0.0, "")
            for step in 0..<3000 {
                var manifest = saved, changes = random.pick([1, 1, 1, 2, 4])
                while changes > 0 {
                    changes -= 1
                    // Mostly inside the new layers' settings, where what's new is read.
                    if random.chance(0.85), var layers = manifest["layers"] as? [[String: Any]], layers.count > 1 {
                        let index = Int.random(in: 1..<layers.count, using: &random)
                        if let adjustment = layers[index]["adjustment"] { layers[index]["adjustment"] = Self.mutated(adjustment, &random) }
                        manifest["layers"] = layers
                    } else if let other = Self.mutated(manifest, &random) as? [String: Any] { manifest = other }
                }
                let data = try Self.written(manifest)
                try data.write(to: file)
                let draws = opened % 8 == 7
                var result = await Self.reopened(url, by: store, savingTo: again, draws: draws)
                // With other tests at work in the same process it may have waited for a processor: only one that is slow each time is.
                for _ in 0..<2 where result.took > 20 { result = await Self.reopened(url, by: store, savingTo: again, draws: draws) }
                if let said = result.refused { refused[said, default: 0] += 1 } else { opened += 1 }
                #expect(result.wrong == nil, "case \(step)")
                if result.took > slowest.0 { slowest = (result.took, "case \(step)") }
            }
            print("FUZZ projects: \(opened) opened, refused \(refused), slowest \(slowest)")
            #expect(opened > 200 && refused.values.reduce(0, +) > 200)
            #expect(slowest.0 < 20, "\(slowest.1)")
        }
    }

    /// The brush's moves, a file of their own: cut short, with bytes changed, with another size written in it.
    @Test func fieldFilesWithBytesChangedAtRandom() throws {
        var values = [Float](repeating: 0, count: 96 * 72 * 2)
        for cell in 2000..<2400 { values[cell * 2] = 3 }
        let whole = try LiquifyField(columns: 96, rows: 72, values: values).fileData()
        var random = Seeded(state: 26), read = 0
        for _ in 0..<4000 {
            var data = whole
            for _ in 0..<random.pick([1, 1, 3, 20]) {
                data[Int.random(in: 0..<data.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            if random.chance(0.2) { data = data.prefix(Int.random(in: 0...data.count, using: &random)) }
            if let field = try? LiquifyField.read(data) {
                read += 1
                #expect(field.values.count == field.columns * field.rows * 2 && field.reach.isFinite)
            }
        }
        print("FUZZ fields: \(read) read of 4000")
    }

    @Test func presetsWithFieldsChangedAtRandom() async throws {
        try await Self.inFolder { folder in
            let file = folder.appendingPathComponent("One.json")
            var raw = CameraRawLayerTests.everything()
            raw.geometry.rotate = 4; raw.geometry.guides = [CameraRawGeometryGuide(startX: 0.1, startY: 0.1, endX: 0.2, endY: 0.9)]
            let store = CameraRawPresetStore(folder: folder)
            try store.export(CameraRawPreset(name: "One", sections: Set(CameraRawGroup.allCases), settings: raw), to: file)
            let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
            let picture = try Made.picture(48, 36, soft: true)
            var random = Seeded(state: 1), kept = 0, drawn = 0
            for step in 0..<3000 {
                var json = saved
                for _ in 0..<random.pick([1, 1, 2, 5]) { json = Self.mutated(json, &random, stop: 0.12) }
                try Self.written(json).write(to: file)
                store.reload()
                guard let preset = store.saved.first else { continue }
                kept += 1
                #expect(preset.settings == preset.settings.normalized, "case \(step)")
                #expect(!preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "case \(step)")
                let layer = preset.settings.asLayer
                #expect(layer.isValid && layer == layer.asLayer, "case \(step)")
                if kept % 25 == 0 { _ = try layer.applyAsLayer(picture, scale: 1, seed: 1, sixteenBit: drawn % 2 == 1, place: .identity); drawn += 1 }
                // Read here, it can be written and read again.
                let round = try JSONDecoder().decode(CameraRawPreset.self, from: JSONEncoder().encode(preset))
                #expect(round == preset, "case \(step)")
            }
            print("FUZZ presets: \(kept) read of 3000, \(drawn) drawn")
            #expect(kept > 200)
        }
    }

    /// What the automation is sent: taken or refused, and what it takes loads.
    @Test func settingsSentAtRandom() async throws {
        let session = try Self.everything()
        let snapshot = try #require(session.projectSnapshot())
        try await Self.inFolder { folder in
            let url = folder.appendingPathComponent("sent.comp")
            var random = Seeded(state: 5), taken = 0, refused: [String: Int] = [:]
            for step in 0..<3000 {
                let index = random.pick([1, 2, 2, 3])
                let old = try #require(snapshot.manifest.layers[index].adjustment)
                let all = try #require(EditorAutomation.encoded(EditorAutomation.populated(old)) as? [String: Any])
                guard let sent = Self.mutated(all, &random) as? [String: Any],
                      let fields = try? JSONSerialization.jsonObject(with: Self.written(sent)) as? [String: Any] else { continue }
                do {
                    let value = try EditorAutomation.mergedAdjustment(old, with: fields)
                    taken += 1
                    #expect(value.isValid, "case \(step)")
                    if taken % 6 == 0 {
                        var manifest = snapshot.manifest
                        manifest.layers[index].adjustment = value
                        do {
                            try await ProjectStore.shared.save(ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: snapshot.masks), to: url)
                            let read = try await ProjectStore.shared.load(from: url)
                            #expect(read.manifest.layers[index].adjustment?.cameraRaw == value.cameraRaw, "case \(step)")
                        } catch { Issue.record("case \(step) is taken but doesn't load: \(error)") }
                    }
                } catch {
                    let said = error.localizedDescription
                    refused[String(said.prefix(28)), default: 0] += 1
                    #expect(!said.isEmpty && said.count < 400, "case \(step): \(said.prefix(80))")
                }
            }
            print("FUZZ sent: \(taken) taken, refused \(refused)")
            #expect(taken > 200)
        }
    }
}
