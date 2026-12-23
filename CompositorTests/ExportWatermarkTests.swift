import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// Export As's watermark: where the mark lands and how large, at every depth and in every kind of file, and that only the
/// file ever has it.
@MainActor
struct ExportWatermarkTests {
    /// A picture of one color; clear all round its middle half when it `hasHoles`.
    private func photo(_ width: Int, _ height: Int, gray: CGFloat = 0.5, hasHoles: Bool = false) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(hasHoles ? CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2) : CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    /// A solid red logo, twice as wide as it's high, in a file of its own.
    private func logo() throws -> URL {
        let context = try BrushRaster.context(width: 200, height: 100, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Logo-\(UUID().uuidString).png")
        let image = try #require(context.makeImage())
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
        return url
    }
    private func stamp() throws -> ExportWatermark {
        let url = try logo()
        defer { try? FileManager.default.removeItem(at: url) }
        var mark = ExportWatermark(kind: .picture, picture: try WatermarkPicture.keep(url))
        mark.opacity = 1
        return mark
    }

    /// Premultiplied RGBA, the top row first.
    private func pixels(_ image: CGImage) throws -> [[UInt8]] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return withExtendedLifetime(context) {
            (0..<image.height).flatMap { y in (0..<image.width).map { x in (0..<4).map { bytes[y * context.bytesPerRow + x * 4 + $0] } } }
        }
    }
    /// The box around everything that isn't as it was.
    private func changed(_ after: CGImage, from before: CGImage) throws -> CGRect {
        let a = try pixels(before), b = try pixels(after)
        var box = CGRect.null
        for index in a.indices where zip(a[index], b[index]).contains(where: { abs(Int($0) - Int($1)) > 2 }) {
            box = box.union(CGRect(x: index % before.width, y: index / before.width, width: 1, height: 1))
        }
        return box
    }
    private func decoded(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    @Test func theMarkGoesInAnyOfNinePlacesSizedByTheShorterSide() throws {
        var mark = try stamp()
        mark.size = 0.25
        mark.margin = 0.1
        for (width, height) in [(400, 200), (200, 400)] {
            let photo = try photo(width, height)
            for position in 0..<9 {
                mark.position = position
                let box = try changed(try mark.drawn(on: photo), from: photo)
                // Its longer side is a quarter of 200, and it stays a tenth of 200 away from the edges.
                #expect(box.size == CGSize(width: 50, height: 25), "\(position) on \(width) × \(height): \(box)")
                let x = [20, (width - 50) / 2, width - 70][position % 3], y = [20, (height - 25) / 2, height - 45][position / 3]
                #expect(abs(box.minX - CGFloat(x)) <= 1 && abs(box.minY - CGFloat(y)) <= 1, "\(position) on \(width) × \(height): \(box)")
            }
        }
        // As long as the shorter side, it can't keep its margin, but stays on the picture.
        mark.size = 1
        mark.position = 8
        let photo = try photo(200, 200)
        #expect(try changed(try mark.drawn(on: photo), from: photo) == CGRect(x: 0, y: 80, width: 200, height: 100))
    }

    @Test func wordsKeepTheirMarginsColorAndStrength() throws {
        var mark = ExportWatermark(kind: .text, text: "  HOH\nHOH ")
        (mark.red, mark.green, mark.blue) = (1, 0, 0)
        mark.size = 0.5
        mark.margin = 0.05
        mark.opacity = 0.5
        let photo = try photo(600, 400, gray: 0)
        let after = try mark.drawn(on: photo)
        let box = try changed(after, from: photo)
        // Measured by the letters themselves: 200 across, and 20 from the right and bottom edges.
        #expect(abs(box.width - 200) <= 2 && abs(box.maxX - 580) <= 2 && abs(box.maxY - 380) <= 2, "\(box)")
        let strongest = try pixels(after).map { $0[0] }.max() ?? 0
        #expect(abs(Int(strongest) - 128) <= 2, "half of full red over black: \(strongest)")
        #expect(try pixels(after).allSatisfy { $0[1] == 0 && $0[2] == 0 && $0[3] == 255 })
        // Chinese is written whatever the font has.
        mark.text = "晓河摄影"
        #expect(try changed(try mark.drawn(on: photo), from: photo).width > 190)
    }

    @Test func nothingToWriteLeavesThePictureItself() throws {
        let photo = try photo(40, 20)
        for mark in [ExportWatermark(), ExportWatermark(kind: .text, text: "  \n"), ExportWatermark(kind: .picture)] {
            #expect(!mark.isShown)
            #expect(try mark.drawn(on: photo) === photo)
        }
    }

    @Test func tilesReachEveryPartOfThePictureAtAnyAngle() throws {
        var mark = try stamp()
        mark.tiles = true
        mark.size = 0.1
        let photo = try photo(600, 400)
        for angle in [-90.0, -30, 0, 45, 90] {
            mark.angle = angle
            let after = try pixels(try mark.drawn(on: photo)), red = after.map { $0[0] > 200 && $0[1] < 60 }
            for row in 0..<4 {
                for column in 0..<4 {
                    let part = (row * 100..<(row + 1) * 100).reduce(0) { sum, y in
                        sum + (column * 150..<(column + 1) * 150).filter { red[y * 600 + $0] }.count
                    }
                    // With a gap of the mark's own mean side, about a fifth of the picture is covered, evenly.
                    #expect((0.1...0.35).contains(Double(part) / 15000), "\(angle)°, part \(column), \(row): \(part)")
                }
            }
        }
        // Closer together, there are more of them.
        mark.angle = 0
        func covered(_ spacing: Double) throws -> Int {
            mark.spacing = spacing
            return try pixels(try mark.drawn(on: photo)).filter { $0[0] > 200 && $0[1] < 60 }.count
        }
        #expect(try covered(0.2) > covered(1) * 2)
    }

    @Test func aTiltedTileTurnsCounterclockwise() throws {
        var mark = try stamp()
        mark.tiles = true
        mark.angle = 45
        mark.size = 0.5
        mark.spacing = 4
        let after = try pixels(try mark.drawn(on: try photo(400, 400)))
        func isRed(_ x: Int, _ y: Int) -> Bool { after[y * 400 + x][0] > 200 && after[y * 400 + x][1] < 60 }
        // The middle one, 200 long, rises to the right.
        #expect(isRed(200, 200) && isRed(255, 145) && isRed(145, 255) && !isRed(255, 255) && !isRed(145, 145))
    }

    @Test(arguments: [ExportFormat.png, .tiff]) func sixteenBitFilesKeepTheirTonesAroundTheMark(_ format: ExportFormat) async throws {
        let context = try DeepLayer.context(width: 200, height: 100)
        // A tone no 8-bit file has.
        context.setFillColor(CGColor(srgbRed: 1000.0 / 65535, green: 1000.0 / 65535, blue: 1000.0 / 65535, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let deep = try #require(context.makeImage())
        var settings = ExportSettings(format: format)
        settings.sixteenBit = true
        settings.watermark = try stamp()
        let rasters = ExportRasters(raster: ExportRaster(image: try photo(200, 100, gray: 0)), deepRaster: ExportRaster(image: deep))
        let image = try decoded(try await ImageExporter.shared.file(settings, from: rasters).data)
        #expect(image.bitsPerComponent == 16)
        let read = try DeepLayer.canonical(image)
        let values = try #require(read.data).assumingMemoryBound(to: UInt16.self)
        withExtendedLifetime(read) {
            #expect(values[0] == 1000 && values[1] == 1000 && values[3] == 65535)
            // The mark: 25 by 12.5, three pixels in from the bottom right.
            let inside = (100 - 10) * 800 + (200 - 15) * 4
            #expect(values[inside] > 65000 && values[inside + 1] < 300)
        }
    }

    @Test func transparentFilesStayClearAroundTheMark() async throws {
        var settings = ExportSettings(format: .png)
        settings.watermark = try stamp()
        settings.watermark.opacity = 0.5
        let photo = try photo(200, 200, hasHoles: true)
        for format in [ExportFormat.png, .webp, .tiff] {
            settings.format = format
            settings.quality = 1
            let made = try await ImageExporter.shared.file(settings, from: ExportRasters(raster: ExportRaster(image: photo)))
            let after = try pixels(try decoded(made.data))
            #expect(after[0][3] == 0 && after[199][3] == 0 && after[100 * 200 + 100][3] == 255, "\(format)")
            // Half red over nothing, in the bottom right corner's margin.
            let mark = after[185 * 200 + 170]
            #expect(abs(Int(mark[3]) - 128) <= 2 && abs(Int(mark[0]) - 128) <= 3 && mark[1] < 4, "\(format): \(mark)")
        }
    }

    @Test func inksPrintTheMarkToo() async throws {
        let profile = try #require(CMYK.installed().first { $0.name == "Generic CMYK Profile" }, "macOS ships Generic CMYK")
        var settings = ExportSettings(format: .tiff)
        settings.cmyk = true
        settings.watermark = try stamp()
        let raster = ExportRaster(image: try photo(200, 100, gray: 1))
        for format in [ExportFormat.tiff, .jpeg] {
            settings.format = format
            settings.quality = 1
            let image = try decoded(try await ImageExporter.shared.file(settings, from: ExportRasters(raster: raster), cmyk: profile).data)
            #expect(image.colorSpace?.model == .cmyk)
            let after = try pixels(image), mark = after[90 * 200 + 185]
            #expect(after[0][0] > 245 && after[0][1] > 245 && mark[0] > 180 && mark[1] < 110, "\(format): \(mark)")
        }
    }

    @Test func everyFrameOfAnAnimationIsMarked() async throws {
        let session = EditorSession()
        session.createDocument(width: 80, height: 80)
        let photo = try photo(80, 80)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        var mark = try stamp()
        mark.size = 0.5
        let made = try await GIFExporter.shared.encode(try #require(session.projectSnapshot()), width: 80, height: 80, options: GIFExportOptions(), watermark: mark)
        let box = try changed(try decoded(made.data), from: photo)
        #expect(abs(box.width - 40) <= 2 && abs(box.height - 20) <= 2 && box.maxX > 75, "\(box)")
    }

    @Test func thePictureChosenIsKeptAndTheSameOneOnce() throws {
        let url = try logo()
        let first = try WatermarkPicture.keep(url), again = try WatermarkPicture.keep(url)
        #expect(first == again && first.name == url.lastPathComponent)
        // Gone from where it was, a preset still has it.
        try FileManager.default.removeItem(at: url)
        #expect(try first.image().width == 200)
        #expect(throws: (any Error).self) { try WatermarkPicture.keep(url) }
        // Its copy gone as well, the export says so rather than going out without the mark.
        var mark = ExportWatermark(kind: .picture, picture: WatermarkPicture(file: "gone.png", name: "Mine.png"))
        let photo = try photo(40, 20)
        #expect(throws: WatermarkPicture.Failure.self) { try mark.drawn(on: photo) }
        // A preset can only name a file in the folder.
        mark.picture = WatermarkPicture(file: "../../\(url.lastPathComponent)", name: "Mine.png")
        #expect(throws: WatermarkPicture.Failure.self) { try mark.drawn(on: photo) }
    }

    @Test func presetsKeepItAndOlderOnesOpenWithoutOne() throws {
        #expect(try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"format":"JPEG","quality":0.5}"#.utf8)).watermark == ExportWatermark())
        var settings = ExportSettings(format: .jpeg)
        settings.watermark = ExportWatermark(kind: .text, text: "© Me")
        settings.watermark.tiles = true
        settings.watermark.fontName = "Georgia-Bold"
        let place = HeldDefaults(), choices = ExportChoices(defaults: place)
        choices.add(settings, name: "Signed")
        #expect(ExportChoices(defaults: place).presets.last?.settings == settings)
        #expect(settings.summary.contains("Watermark".localized) && !ExportSettings(format: .jpeg).summary.contains("Watermark".localized))
        // Out of range, as a file changed by hand may be.
        let odd = try JSONDecoder().decode(ExportWatermark.self, from: Data(#"{"kind":"Text","text":"A","size":90,"opacity":-1,"position":44,"angle":400}"#.utf8))
        #expect(odd.size == 1 && odd.opacity == 0 && odd.position == 8 && odd.angle == 90 && odd.margin == ExportWatermark().margin)
    }

    @Test func aPhotoshopFileTakesNone() {
        var marked = ExportSettings(format: .jpeg), plain = marked
        marked.watermark = ExportWatermark(kind: .text, text: "© Me")
        #expect(!marked.makesSameFile(as: plain))
        for format in ExportFormat.allCases {
            (marked.format, plain.format) = (format, format)
            #expect(format.takesWatermark == (format != .psd && format != .channelPack))
            #expect(marked.makesSameFile(as: plain) == !format.takesWatermark, "\(format)")
        }
        // Chosen but left empty, it changes nothing.
        (marked.format, plain.format) = (.jpeg, .jpeg)
        marked.watermark.text = ""
        #expect(marked.makesSameFile(as: plain))
    }

    @Test func exportAgainMarksTheFilesAndNotTheDocument() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ExportWatermarkTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = EditorSession(), photo = try photo(300, 200)
        session.createDocument(width: 300, height: 200)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        session.sourceImageURL = URL(fileURLWithPath: "/nowhere/One.jpg")
        let controller = ProjectController(session: session), choices = ExportChoices(defaults: nil)
        controller.exportChoices = choices
        var settings = ExportSettings(format: .png, suffix: "-signed")
        settings.watermark = try stamp()
        choices.last = LastExport(settings: settings, presets: [choices.presets[2].id], folder: ExportFolder(folder))
        let before = session.document
        await controller.exportAgain()
        #expect(session.document == before)
        let signed = try decoded(try Data(contentsOf: folder.appendingPathComponent("One-signed.png")))
        let plain = try decoded(try Data(contentsOf: folder.appendingPathComponent("One.png")))
        #expect(try changed(plain, from: photo).isNull)
        #expect(try changed(signed, from: photo).size == CGSize(width: 50, height: 25))
    }
}
