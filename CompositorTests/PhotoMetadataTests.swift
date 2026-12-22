import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// A photo's camera data: kept with the document it's imported into, saved in the project, and written into the exports.
@MainActor
struct PhotoMetadataTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoMetadataTests-\(UUID())", isDirectory: true)

    private func picture(_ width: Int = 60, _ height: Int = 40) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.4, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    /// A camera's file: turned on its side, with a thumbnail, a maker note and serial numbers as well as what is kept.
    private func photo(_ name: String, type: UTType = .jpeg, model: String = "EOS R5", artist: String = "张三", more: [CFString: Any]? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = more ?? [
            kCGImagePropertyOrientation: 6, kCGImagePropertyDPIWidth: 240, kCGImagePropertyDPIHeight: 240,
            kCGImageDestinationEmbedThumbnail: true,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: model, kCGImagePropertyTIFFArtist: artist,
                kCGImagePropertyTIFFCopyright: "© 张三 2026", kCGImagePropertyTIFFImageDescription: "海边的日落",
                kCGImagePropertyTIFFDateTime: "2026:05:01 18:30:12", kCGImagePropertyTIFFSoftware: "Firmware 1.8",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifExposureTime: 0.004, kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifDateTimeOriginal: "2026:05:01 18:30:12", kCGImagePropertyExifOffsetTimeOriginal: "+08:00",
                kCGImagePropertyExifFocalLength: 85, kCGImagePropertyExifLensModel: "RF85mm F1.2 L USM",
                kCGImagePropertyExifLensSpecification: [85, 85, 1.2, 1.2], kCGImagePropertyExifExposureBiasValue: -0.333,
                kCGImagePropertyExifBodySerialNumber: "SERIAL-1", kCGImagePropertyExifLensSerialNumber: "SERIAL-2",
            ],
            kCGImagePropertyIPTCDictionary: [
                kCGImagePropertyIPTCKeywords: ["人像", "sunset"], kCGImagePropertyIPTCCaptionAbstract: "海边的日落",
                kCGImagePropertyIPTCByline: [artist], kCGImagePropertyIPTCCopyrightNotice: "© 张三 2026",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.23, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.47, kCGImagePropertyGPSLongitudeRef: "E",
            ],
            kCGImagePropertyMakerAppleDictionary: ["1": 14],
        ]
        CGImageDestinationAddImage(destination, try picture(), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil, "it still opens")
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @Test func everyFormatWithAPlaceForItCarriesTheCameraDataAndNothingElseOfTheFile() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = EditorSession()
        await session.importImages([try photo("IMG_1.jpg")])
        let document = try #require(session.document)
        #expect(document.width == 40 && document.height == 60, "the photo stands upright")
        let snapshot = try #require(session.projectSnapshot())
        for format in ExportFormat.flat where format.holdsPhotoMetadata && (format != .heic || ImageExporter.writesHEIC) {
            for location in [false, true] {
                var settings = ExportSettings(format: format, size: ExportSize(rule: .percent, value: 50))
                settings.includesLocation = location
                let rasters = try await ImageExporter.shared.rasters(snapshot, for: [settings])
                let data = try await ImageExporter.shared.file(settings, from: rasters).data
                let found = try properties(data), name = "\(format)"
                let tiff = try #require(found[kCGImagePropertyTIFFDictionary] as? [CFString: Any], "\(name)")
                let exif = try #require(found[kCGImagePropertyExifDictionary] as? [CFString: Any], "\(name)")
                let iptc = try #require(found[kCGImagePropertyIPTCDictionary] as? [CFString: Any], "\(name)")
                #expect(tiff[kCGImagePropertyTIFFMake] as? String == "Canon" && tiff[kCGImagePropertyTIFFModel] as? String == "EOS R5", "\(name)")
                #expect(tiff[kCGImagePropertyTIFFArtist] as? String == "张三", "\(name)")
                #expect(tiff[kCGImagePropertyTIFFCopyright] as? String == "© 张三 2026", "\(name)")
                #expect(tiff[kCGImagePropertyTIFFImageDescription] as? String == "海边的日落", "\(name)")
                #expect(exif[kCGImagePropertyExifExposureTime] as? Double == 0.004 && exif[kCGImagePropertyExifFNumber] as? Double == 2.8, "\(name)")
                #expect(exif[kCGImagePropertyExifISOSpeedRatings] as? [Int] == [400], "\(name)")
                #expect(exif[kCGImagePropertyExifLensModel] as? String == "RF85mm F1.2 L USM", "\(name)")
                #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:05:01 18:30:12", "\(name)")
                #expect(iptc[kCGImagePropertyIPTCKeywords] as? [String] == ["人像", "sunset"], "\(name)")
                #expect(iptc[kCGImagePropertyIPTCCaptionAbstract] as? String == "海边的日落", "\(name)")
                // The file's own: upright, at its size, and none of what belongs to the camera's file.
                #expect([nil, 1].contains(found[kCGImagePropertyOrientation] as? Int), "\(name)")
                #expect(found[kCGImagePropertyPixelWidth] as? Int == 20 && found[kCGImagePropertyPixelHeight] as? Int == 30, "\(name)")
                #expect([nil, 20].contains(exif[kCGImagePropertyExifPixelXDimension] as? Int), "\(name)")
                #expect([nil, 30].contains(exif[kCGImagePropertyExifPixelYDimension] as? Int), "\(name)")
                #expect(tiff[kCGImagePropertyTIFFSoftware] == nil && found[kCGImagePropertyMakerAppleDictionary] == nil, "\(name)")
                for secret in ["SERIAL-1", "SERIAL-2", "Firmware"] { #expect(data.range(of: Data(secret.utf8)) == nil, "\(name) \(secret)") }
                let gps = found[kCGImagePropertyGPSDictionary] as? [CFString: Any]
                #expect((gps?[kCGImagePropertyGPSLatitude] != nil) == location, "\(name): where it was taken only when asked for")
                if location { #expect(abs((gps?[kCGImagePropertyGPSLongitude] as? Double ?? 0) - 121.47) < 0.001, "\(name)") }
            }
        }
        // Export PNG… and the agents' export have no such checkbox, so neither writes it.
        let png = try properties(try await ImageExporter.shared.pngData(snapshot))
        #expect(png[kCGImagePropertyGPSDictionary] == nil && (png[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] != nil)
    }

    @Test func webPKeepsItsPictureAndTransparencyWithMetadataAdded() async throws {
        let context = try BrushRaster.context(width: 31, height: 17, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 15, height: 17))
        let image = try #require(context.makeImage())
        let photo = PhotoMetadata(properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "X-T5"]])
        for quality in [0.8, 1] {
            for opaque in [false, true] {
                let picture = opaque ? try await ImageExporter.shared.flattened(ExportRaster(image: image), over: CGColor(gray: 1, alpha: 1)) : image
                let plain = try await ImageExporter.shared.webp(ExportRaster(image: picture), quality: quality)
                let tagged = try await ImageExporter.shared.webp(ExportRaster(image: picture, photo: photo), quality: quality)
                let found = try properties(tagged.data)
                #expect((found[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "X-T5")
                #expect((found[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifPixelXDimension] as? Int == 31)
                #expect(try pixels(tagged.preview) == pixels(plain.preview), "the picture is untouched at \(quality)")
                #expect(tagged.data.count % 2 == 0 && tagged.data.count == 8 + Int(tagged.data[4..<8].reversed().reduce(0) { $0 << 8 | UInt32($1) }))
            }
        }
    }

    @Test func heicKeepsThePictureAndItsTransparency() async throws {
        guard ImageExporter.writesHEIC else { return }
        let context = try BrushRaster.context(width: 64, height: 48, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 48))
        let raster = ExportRaster(image: try #require(context.makeImage()), resolution: 300)
        let high = try await ImageExporter.shared.heic(raster, quality: 1), low = try await ImageExporter.shared.heic(raster, quality: 0.1)
        #expect(try properties(high.data)[kCGImagePropertyDPIWidth] as? Double == 300)
        #expect(high.data.count >= low.data.count)
        let found = try pixels(high.preview), row = 64 * 4 * 20
        for (channel, value) in [204, 51, 26, 255].enumerated() { #expect(abs(Int(found[row + 8 * 4 + channel]) - value) <= 6) }
        #expect(found[row + 56 * 4 + 3] == 0, "clear stays clear")
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        return Array(UnsafeRawBufferPointer(start: context.data, count: context.bytesPerRow * image.height))
    }

    @Test func theFirstPhotoImportedIsTheDocuments() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try photo("1.jpg", model: "First"), second = try photo("2.jpg", model: "Second")
        let plain = try photo("plain.png", type: .png, more: [:])
        func model(_ session: EditorSession) -> PhotoMetadata.Value? { session.document?.photo?[.tiff, kCGImagePropertyTIFFModel] }

        // Onto a new canvas as much as into an empty tab, and undo takes it back with the layer.
        let session = EditorSession()
        session.createDocument(width: 100, height: 100)
        await session.importImages([first])
        await session.importImages([second])
        #expect(model(session) == .text("First"))
        session.undo(); session.undo()
        #expect(session.document?.photo == nil)
        await session.importImages([second])
        #expect(model(session) == .text("Second"))

        // One that says nothing is still the first: the next one's camera didn't take it.
        let bare = EditorSession()
        await bare.importImages([plain])
        #expect(bare.document?.photo?.isEmpty == true)
        await bare.importImages([first])
        #expect(bare.document?.photo?.isEmpty == true)
        #expect(bare.projectSnapshot()?.manifest.photo == nil, "and there's nothing to save")
    }

    @Test func itStaysThroughSizeCropAndRotation() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = EditorSession()
        await session.importImages([try photo("1.jpg")])
        let photo = try #require(session.document?.photo)
        session.rotateCanvas(clockwise: true)
        #expect(session.document?.width == 60 && session.document?.photo == photo)
        let snapshot = try #require(session.projectSnapshot())
        let small = try await ImageResizer.shared.resize(snapshot, to: ImageSizeOptions(width: 30, height: 20, resolution: 72))
        session.applyImageSize(small)
        #expect(session.document?.width == 30 && session.document?.photo == photo)
    }

    @Test func aProjectKeepsItAndOlderOnesClaimNone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = EditorSession()
        await session.importImages([try photo("1.jpg")])
        let photo = try #require(session.document?.photo)
        let url = folder.appendingPathComponent("Kept.comp")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let opened = EditorSession()
        opened.installProject(try await ProjectStore.shared.load(from: url), from: url)
        #expect(opened.document?.photo == photo)
        #expect(photo.hasLocation)

        // From before: no camera data in it, so its photo's is unknown, and another import's isn't it.
        let manifest = url.appendingPathComponent("manifest.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        #expect(json["version"] as? Int == ProjectManifest.beforeVersion25, "an additive field: older builds open it")
        json["photo"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        opened.installProject(try await ProjectStore.shared.load(from: url), from: url)
        await opened.importImages([try self.photo("2.jpg", model: "Another")])
        #expect(opened.document?.photo?.isEmpty == true)

        // Written by something else, or wrongly: what can't be read, or isn't a photo's, is passed over.
        for damaged in ["nonsense", ["tiff": 5], ["tiff": ["Model": ["a": 1], "Orientation": 6, "Make": "Leica"], "exif": ["PixelXDimension": 9, "FNumber": 2], "future": ["x": "y"]]] as [Any] {
            json["photo"] = damaged
            try JSONSerialization.data(withJSONObject: json).write(to: manifest)
            let photo = try await ProjectStore.shared.load(from: url).manifest.photo
            if damaged is [String: [String: Any]] {
                let kept: [PhotoMetadata.Group: [String: PhotoMetadata.Value]] = [.tiff: ["Make": .text("Leica")], .exif: ["FNumber": .number(2)]]
                #expect(photo?.fields == kept)
            } else { #expect(photo?.isEmpty == true) }
        }
    }

    @Test func whatCamerasLeaveUnsetIsNotKept() throws {
        let photo = PhotoMetadata(properties: [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "   ", kCGImagePropertyTIFFCopyright: "\0\0", kCGImagePropertyTIFFModel: "Z 8\0"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: Double.nan, kCGImagePropertyExifLensSpecification: [24, 70, Double.infinity, 2.8]],
            kCGImagePropertyExifAuxDictionary: [kCGImagePropertyExifAuxLensModel: "24-70mm f/2.8", kCGImagePropertyExifAuxSerialNumber: "123"],
        ])
        let kept: [PhotoMetadata.Group: [String: PhotoMetadata.Value]] = [.tiff: ["Model": .text("Z 8")], .exif: ["LensModel": .text("24-70mm f/2.8")]]
        #expect(photo.fields == kept)
        #expect(try JSONDecoder().decode(PhotoMetadata.self, from: JSONEncoder().encode(photo)) == photo)
        #expect(!photo.hasLocation && photo.summary == "Z 8 · 24-70mm f/2.8")
    }

    /// JPEG gives EXIF 64 KB: a caption of any length must not cost the export.
    @Test func endlessCaptionsAndKeywordsStillExport() async throws {
        let long = String(repeating: "落日", count: 40_000), many = (0..<5_000).map { "关键词关键词关键词关键词关键词关键词关键词关键词关键词\($0)" }
        let photo = PhotoMetadata(properties: [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: long, kCGImagePropertyTIFFArtist: long, kCGImagePropertyTIFFCopyright: long, kCGImagePropertyTIFFMake: long, kCGImagePropertyTIFFModel: long],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: long, kCGImagePropertyExifLensMake: long],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: many, kCGImagePropertyIPTCCaptionAbstract: long, kCGImagePropertyIPTCHeadline: long],
        ])
        for format in ExportFormat.flat where format.holdsPhotoMetadata && (format != .heic || ImageExporter.writesHEIC) {
            let raster = ExportRaster(image: try picture(), photo: photo)
            let data = try await ImageExporter.shared.file(ExportSettings(format: format), from: ExportRasters(raster: raster)).data
            let found = try properties(data)
            #expect((found[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?[kCGImagePropertyIPTCKeywords] != nil, "\(format)")
        }
    }
}
