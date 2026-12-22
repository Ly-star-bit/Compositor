import AppKit
import Testing
@testable import Compositor

/// Whatever a Photoshop file holds, a document it opens as can be saved, and comes back as it was.
@MainActor
struct PSDSavingTests {
    private func picture(_ width: Int = 4, _ height: Int = 4) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func record(_ name: String, at origin: CGPoint = .zero, parent: UUID? = nil) throws -> PSDRecord {
        var record = PSDRecord(id: UUID(), parentID: parent, name: name)
        record.bounds = CGRect(origin: origin, size: CGSize(width: 4, height: 4))
        record.image = try picture()
        return record
    }

    private func folder(_ name: String, parent: UUID? = nil) -> PSDRecord {
        var record = PSDRecord(id: UUID(), parentID: parent, name: name)
        record.isGroup = true
        record.blendKey = "pass"
        record.kind = .group
        return record
    }

    /// Opens a file with `layers`, saves it, and reads the project back.
    private func saved(_ layers: [PSDRecord], extras: [UUID: [String: Data]] = [:], file: String = "File", into session: EditorSession = EditorSession(),
                       canvas: Int = 16) async throws -> (session: EditorSession, back: ProjectSnapshot, notes: [PSDConversion]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let psd = folder.appendingPathComponent("\(file).psd")
        try PSDFixture.data(PSDDocument(width: canvas, height: canvas, resolution: 72, layers: layers), composite: try picture(canvas, canvas), extras: extras)
            .write(to: psd)
        var notes: [PSDConversion] = []
        session.confirmConversions = { notes = $0; return true }
        await session.importImages([psd])
        #expect(session.importError == nil)
        let project = folder.appendingPathComponent("Saved.comp")
        try await ProjectStore().save(try #require(session.projectSnapshot()), to: project)
        return (session, try await ProjectStore().load(from: project), notes)
    }

    @Test(arguments: [" ", "   ", "\t", "\u{A0}\u{3000}", "\n", ""]) func aBlankNameBecomesOneThatSaves(_ name: String) async throws {
        let group = folder(name)
        let result = try await saved([group, try record(name, parent: group.id), try record("Named ")])
        #expect(result.back.manifest.layers.map(\.name) == ["Layer", "Layer", "Named "], "only a blank one changes")
        #expect(result.session.document?.layers.map(\.name) == ["Layer", "Layer", "Named "])
    }

    /// The file's own name becomes a folder's when it's placed in a document, and a layer's when it has only a background.
    @Test func aFileWithABlankNameSavesToo() async throws {
        let session = EditorSession()
        session.createDocument(width: 16, height: 16)
        let placed = try await saved([try record("Inside")], file: "  ", into: session)
        #expect(placed.back.manifest.layers.contains { $0.isGroup == true && $0.name == "Layer" })
        let flat = try await saved([], file: " ")
        #expect(flat.back.manifest.layers.map(\.name) == ["Layer"])
    }

    @Test func aNameTooLongIsCutBetweenLetters() async throws {
        let long = String(repeating: "修图🎞️", count: 3_000)
        let result = try await saved([try record(long), try record(String(repeating: " ", count: 20_000) + "end")])
        let name = try #require(result.back.manifest.layers.first?.name)
        #expect(long.hasPrefix(name.dropLast()) && (16_370...16_384).contains(name.utf8.count) && !name.contains("\u{FFFD}"))
        #expect(result.back.manifest.layers.last?.name == "Layer")
    }

    /// The numbers a file can hold and a project can't.
    @Test func hueAndSaturationPastTheirRangesAreHeldToThem() async throws {
        func shorts(_ values: [Int]) -> Data {
            values.reduce(into: Data()) { let bits = UInt16(bitPattern: Int16($1)); $0.append(contentsOf: [UInt8(bits >> 8), UInt8(bits & 0xFF)]) }
        }
        var layer = PSDRecord(id: UUID(), parentID: nil, name: "Hue")
        layer.kind = .adjustment
        let block = shorts([2]) + Data([0, 0]) + shorts([0, 0, 0, 5, 30_000, -30_000]) + shorts(Array(repeating: -32_768, count: 7 * 6))
        let result = try await saved([try record("Photo"), layer], extras: [layer.id: ["hue2": block]])
        let settings = try #require(result.back.manifest.layers.last?.adjustment?.resolvedHSV)
        #expect(settings.adjustments[.master] == RangeAdjustment(hue: 5, saturation: 100, lightness: -100))
        #expect(settings.adjustments[.reds] == RangeAdjustment(hue: -360, saturation: -100, lightness: -100))
    }

    @Test func aLayerFarOutsideTheCanvasIsBroughtWithinReach() async throws {
        let result = try await saved([try record("Far", at: CGPoint(x: -1_900_000_000, y: 2_000_000)), try record("Near", at: CGPoint(x: 9, y: -3))])
        #expect(result.back.manifest.layers.map(\.transform.origin) == [CGPoint(x: -1_000_000, y: 1_000_000), CGPoint(x: 9, y: -3)])
        #expect(result.notes.map(\.layerName) == ["Far"])
    }

    @Test func foldersNestedTooDeepComeInSideBySide() async throws {
        var layers: [PSDRecord] = []
        for depth in 0..<90 { layers.append(folder("Folder \(depth)", parent: layers.last?.id)) }
        layers.append(try record("Innermost", parent: layers.last?.id))
        let session = EditorSession()
        session.createDocument(width: 16, height: 16)
        let result = try await saved(layers, into: session)
        #expect(result.back.manifest.layers.filter { $0.name.hasPrefix("Folder ") || $0.name == "Innermost" }.count == 91)
    }

    /// A shape whose color or corner isn't a number opens as its pixels.
    @Test(arguments: ["color", "corner"]) func aShapeWithoutNumbersStillSaves(_ what: String) async throws {
        var data = PSDVectorFixtures.rectangle()
        let nan = withUnsafeBytes(of: Double.nan.bitPattern.bigEndian) { Data($0) }
        if what == "color" {
            var fill = try #require(data["SoCo"])
            let at = try #require(fill.range(of: Data("Grn doub".utf8))).upperBound
            fill.replaceSubrange(at..<at + 8, with: nan)
            data["SoCo"] = fill
        } else {
            func number(_ key: String, _ value: Data) -> Data { Data(key.utf8) + Data("UntF#Pxl".utf8) + value }
            func pixels(_ value: Double) -> Data { withUnsafeBytes(of: value.bitPattern.bigEndian) { Data($0) } }
            var origin = Data("keyOriginTypelong".utf8) + Data([0, 0, 0, 2]) + Data("keyOriginShapeBBox".utf8)
            for (key, value) in [("Left", 2.0), ("Top ", 2), ("Rght", 12), ("Btom", 12)] { origin += number(key, pixels(value)) }
            origin += Data("keyOriginRRectRadii".utf8)
            for key in ["topLeft", "topRight", "bottomRight", "bottomLeft"] { origin += number(key, nan) }
            data["vogk"] = origin
        }
        var layer = try record("Shape")
        layer.image = nil
        let result = try await saved([layer], extras: [layer.id: data])
        let shape = result.back.manifest.layers.first?.shape
        #expect(shape.map { $0.cornerRadius.isFinite && $0.green.isFinite } ?? true)
    }

    /// Opacity, blend modes and masks at the ends of what the format has.
    @Test func everyOpacityAndBlendModeSaves() async throws {
        var layers: [PSDRecord] = []
        for (index, key) in ["diss", "dkCl", "lgCl", "pass", "    ", "zzzz", "mul "].enumerated() {
            var layer = try record("Layer \(index)")
            layer.blendKey = key
            layer.opacity = [0, 1.0 / 255, 1][index % 3]
            layers.append(layer)
        }
        var group = folder("Folder")
        group.blendKey = "mul "
        group.opacity = 0
        let result = try await saved([group] + layers)
        #expect(result.back.manifest.layers.count == 8 && result.back.manifest.layers.last?.blendMode == .multiply)
    }
}
