import AppKit
import ImageIO
import Testing
@testable import Compositor

/// Export As's "Limit file size": the quality it finds, what it does when no quality is low enough, and where it's kept.
@MainActor
struct ExportFileLimitTests {
    /// A picture with as much in it as a photo: soft shapes and grain, the same every time.
    private func photo(_ width: Int, _ height: Int, clear: Bool = false) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var seed: UInt64 = 11
        for y in 0..<height {
            let row = bytes + y * context.bytesPerRow
            for x in 0..<width {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let grain = Int(seed >> 60), alpha = clear && x < width / 4 ? 0 : 255
                for channel in 0..<3 {
                    let wave = 110 + 60 * sin(Double(x) / Double(40 + channel * 9)) + 50 * cos(Double(y) / Double(33 + channel * 5))
                    row[x * 4 + channel] = UInt8(min(255, max(0, Int(wave) + grain)) * alpha / 255)
                }
                row[x * 4 + 3] = UInt8(alpha)
            }
        }
        return try #require(context.makeImage())
    }
    private func settings(_ format: ExportFormat, bytes: Int, shrinks: Bool = false) -> ExportSettings {
        var settings = ExportSettings(format: format)
        settings.limit.isOn = true
        settings.limit.shrinks = shrinks
        settings.limit.value = Double(bytes) / 1000
        return settings
    }
    private func pixels(of data: Data) throws -> (width: Int, height: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (image.width, image.height)
    }

    @Test func theHighestQualityThatFitsIsFoundInFewTries() {
        // Files growing with quality, as they do: slowly, then fast.
        func bytes(_ quality: Int) -> Int { Int(20_000 * pow(1.045, Double(quality))) }
        for limit in [19_999, 20_000, 60_000, 200_000, 1_600_000, 9_000_000] {
            let expected = (0...100).last { bytes($0) <= limit }
            // Told exactly, it's exact, and makes each file once.
            var made: [Int] = []
            #expect(ExportFileLimit.quality(in: 0...100, limit: limit, estimate: { Double(bytes($0)) }) { made.append($0); return bytes($0) } == expected)
            #expect(made.count <= 2, "\(limit): \(made)")
            // Told wrong, by a lot and by an amount that changes, it still never goes over, and stops within 3%.
            made = []
            let found = ExportFileLimit.quality(in: 0...100, limit: limit, estimate: { Double(bytes($0)) * (0.4 + Double($0) / 200) }) { made.append($0); return bytes($0) }
            #expect((found == nil) == (expected == nil))
            if let found, let expected {
                #expect(bytes(found) <= limit && (found == expected || Double(bytes(found)) >= Double(limit) * 0.97), "\(limit): \(found)")
            }
            #expect(made.count <= 7 && Set(made).count == made.count, "\(limit): \(made)")
        }
    }

    @Test func filesStayUnderTheirLimitAtTheBestQuality() async throws {
        let rasters = ExportRasters(raster: ExportRaster(image: try photo(700, 500)))
        for format in [ExportFormat.jpeg, .webp] {
            var plain = ExportSettings(format: format, quality: 0.6)
            let bytes = try await ImageExporter.shared.file(plain, from: rasters).data.count + 50
            let made = try await ImageExporter.shared.file(settings(format, bytes: bytes), from: rasters)
            #expect(made.data.count <= bytes && !made.isOverLimit && made.quality >= 0.6, "\(format): \(made.data.count) of \(bytes) at \(made.quality)")
            #expect((made.width, made.height) == (700, 500) && made.preview.width == 700)
            // One percent more is too much, and the file is the one that quality makes.
            plain.quality = made.quality
            #expect(try await ImageExporter.shared.file(plain, from: rasters).data == made.data)
            plain.quality += 0.01
            #expect(try await ImageExporter.shared.file(plain, from: rasters).data.count > bytes, "\(format)")
        }
    }

    @Test func plentyOfRoomIsTheHighestQualityAndNeverLosslessWebP() async throws {
        let rasters = ExportRasters(raster: ExportRaster(image: try photo(300, 200)))
        #expect(try await ImageExporter.shared.file(settings(.jpeg, bytes: 50_000_000), from: rasters).quality == 1)
        #expect(try await ImageExporter.shared.file(settings(.webp, bytes: 50_000_000), from: rasters).quality == 0.99)
    }

    /// Found from a part of the picture and two or three files, rather than exactly.
    @Test func aLargePictureComesCloseToItsLimit() async throws {
        let rasters = ExportRasters(raster: ExportRaster(image: try photo(2600, 1800)))
        let full = try await ImageExporter.shared.file(ExportSettings(format: .jpeg, quality: 0.8), from: rasters).data.count
        let made = try await ImageExporter.shared.file(settings(.jpeg, bytes: full), from: rasters)
        #expect(made.data.count <= full && !made.isOverLimit && made.quality >= 0.75, "\(made.data.count) of \(full) at \(made.quality)")
        #expect(made.preview.width == 2600)
    }

    @Test func noQualityLowEnoughIsSaidAndThePictureKeepsItsSizeUnlessAsked() async throws {
        let rasters = ExportRasters(raster: ExportRaster(image: try photo(900, 600)))
        for format in [ExportFormat.jpeg, .webp] {
            let lowest = try await ImageExporter.shared.file(ExportSettings(format: format, quality: 0), from: rasters).data
            let limit = lowest.count / 2
            let kept = try await ImageExporter.shared.file(settings(format, bytes: limit), from: rasters)
            #expect(kept.isOverLimit && kept.data == lowest && kept.width == 900 && kept.quality == 0, "\(format)")
            let shrunk = try await ImageExporter.shared.file(settings(format, bytes: limit, shrinks: true), from: rasters)
            #expect(!shrunk.isOverLimit && shrunk.data.count <= limit && shrunk.quality >= 0.5, "\(format): \(shrunk.data.count) of \(limit) at \(shrunk.quality)")
            // Its proportions kept, and no smaller than it has to be.
            let size = try pixels(of: shrunk.data)
            #expect(size == (shrunk.width, shrunk.height) && size.width < 900 && abs(Double(size.width) / Double(size.height) - 1.5) < 0.05)
            #expect(shrunk.data.count > limit / 2, "\(format): \(shrunk.data.count) of \(limit)")
        }
    }

    @Test func aPictureIsntMadeSmallerWhenItsQualityIsEnoughOrNoSizeWouldBe() async throws {
        let rasters = ExportRasters(raster: ExportRaster(image: try photo(600, 400)))
        let bytes = try await ImageExporter.shared.file(ExportSettings(format: .jpeg, quality: 0.55), from: rasters).data.count
        let made = try await ImageExporter.shared.file(settings(.jpeg, bytes: bytes, shrinks: true), from: rasters)
        #expect(made.width == 600 && made.quality >= 0.55 && !made.isOverLimit)
        // A printer's profile alone is hundreds of kilobytes.
        let profile = try #require(CMYK.installed().first { $0.name == "Generic CMYK Profile" }, "macOS ships Generic CMYK")
        let inks = try await ImageExporter.shared.file(settings(.jpeg, bytes: 10_000, shrinks: true), from: rasters, cmyk: profile)
        #expect(inks.isOverLimit && inks.width == 600 && inks.quality == 0)
    }

    @Test func aWatermarkAndCameraDataCountTowardTheLimit() async throws {
        var raster = ExportRaster(image: try photo(500, 400))
        raster.photo = PhotoMetadata(properties: [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCaptionAbstract: String(repeating: "A long caption. ", count: 100)]])
        var settings = settings(.jpeg, bytes: 40_000, shrinks: true)
        settings.watermark = ExportWatermark(kind: .text, text: "© Me")
        settings.watermark.tiles = true
        let made = try await ImageExporter.shared.file(settings, from: ExportRasters(raster: raster))
        #expect(made.data.count <= 40_000 && !made.isOverLimit)
        settings.watermark = ExportWatermark()
        #expect(try await ImageExporter.shared.file(settings, from: ExportRasters(raster: raster)).data != made.data)
    }

    @Test func aNewerSettingEndsTheSearch() async throws {
        let rasters = ExportRasters(raster: ExportRaster(image: try photo(600, 400)))
        let asked = settings(.jpeg, bytes: 30_000)
        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ImageExporter.shared.file(asked, from: rasters)
        }
        await #expect(throws: CancellationError.self) { try await search.value }
    }

    @Test func presetsKeepItAndOlderOnesOpenWithoutOne() throws {
        #expect(try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"format":"JPEG","quality":0.5}"#.utf8)).limit == ExportFileLimit())
        var settings = ExportSettings(format: .jpeg)
        (settings.limit.isOn, settings.limit.value, settings.limit.unit, settings.limit.shrinks) = (true, 1.5, .megabytes, true)
        #expect(settings.limit.bytes == 1_500_000)
        #expect(settings.summary.hasPrefix("JPEG ≤ 1.5 MB"))
        let place = HeldDefaults(), choices = ExportChoices(defaults: place)
        choices.add(settings, name: "Small")
        #expect(ExportChoices(defaults: place).presets.last?.settings == settings)
        let odd = try JSONDecoder().decode(ExportFileLimit.self, from: Data(#"{"isOn":true,"value":-4}"#.utf8))
        #expect(odd.value == 1 && odd.unit == .kilobytes && !odd.shrinks)

        // The quality chosen before no longer matters, and a PNG takes no notice of any of it.
        var other = settings
        other.quality = 0.2
        #expect(settings.makesSameFile(as: other))
        other.limit.value = 2
        #expect(!settings.makesSameFile(as: other))
        for format in ExportFormat.allCases {
            (settings.format, other.format) = (format, format)
            #expect(format.takesLimit == (format == .jpeg || format == .webp))
            #expect(format.takesLimit || format.hasQuality || settings.makesSameFile(as: other), "\(format)")
        }
    }

    @Test func exportAgainKeepsToItAndSaysWhenItCant() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ExportFileLimitTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = EditorSession(), photo = try photo(600, 400)
        session.createDocument(width: 600, height: 400)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        session.sourceImageURL = URL(fileURLWithPath: "/nowhere/One.jpg")
        let controller = ProjectController(session: session), choices = ExportChoices(defaults: nil)
        controller.exportChoices = choices
        choices.last = LastExport(settings: settings(.jpeg, bytes: 40_000), folder: ExportFolder(folder))
        await controller.exportAgain()
        let file = folder.appendingPathComponent("One." + ExportFormat.jpeg.fileExtension)
        #expect(try Data(contentsOf: file).count <= 40_000)
        let said = try #require(session.notice?.text)
        choices.last = LastExport(settings: settings(.jpeg, bytes: 1000), folder: ExportFolder(folder))
        await controller.exportAgain()
        #expect(try #require(session.notice?.text).count > said.count + 10, "\(session.notice?.text ?? "")")
    }
}
