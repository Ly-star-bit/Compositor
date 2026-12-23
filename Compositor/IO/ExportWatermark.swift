import CoreText
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A name or a logo Export As draws over the file, and only there: the document never holds it. Its measures are shares of
/// the picture's shorter side, so a preset puts the same mark on pictures of any size.
nonisolated struct ExportWatermark: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case none = "None", text = "Text", picture = "Picture" }
    static let sizes = 0.02...1.0, margins = 0.0...0.25, angles = -90.0...90.0, spacings = 0.0...4.0

    var kind = Kind.none
    var text = ""
    var fontName = "Helvetica"
    var red: Double = 1
    var green: Double = 1
    var blue: Double = 1
    var picture: WatermarkPicture?
    var opacity: Double = 0.5
    /// How long the mark's longer side is.
    var size: Double = 0.25
    /// Row by row from the top left, 0 to 8, as Canvas Size's anchor.
    var position = 8
    /// How far it stays from the edges.
    var margin: Double = 0.03
    /// Repeated over the whole picture, in rows turned by `angle` (degrees counterclockwise), `spacing` times the mean of
    /// the mark's sides apart. Position and margin don't count then.
    var tiles = false
    var angle: Double = 30
    var spacing: Double = 1

    init(kind: Kind = .none, text: String = "", picture: WatermarkPicture? = nil) {
        self.kind = kind
        self.text = text
        self.picture = picture
    }

    /// Fields added since a preset was kept take their defaults, and numbers past their range its end.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let plain = ExportWatermark()
        func number(_ key: CodingKeys, _ range: ClosedRange<Double>, _ plain: Double) throws -> Double {
            min(range.upperBound, max(range.lowerBound, try values.decodeIfPresent(Double.self, forKey: key) ?? plain))
        }
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .none
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""
        fontName = try values.decodeIfPresent(String.self, forKey: .fontName) ?? plain.fontName
        red = try number(.red, 0...1, 1)
        green = try number(.green, 0...1, 1)
        blue = try number(.blue, 0...1, 1)
        picture = try values.decodeIfPresent(WatermarkPicture.self, forKey: .picture)
        opacity = try number(.opacity, 0...1, plain.opacity)
        size = try number(.size, Self.sizes, plain.size)
        position = min(8, max(0, try values.decodeIfPresent(Int.self, forKey: .position) ?? plain.position))
        margin = try number(.margin, Self.margins, plain.margin)
        tiles = try values.decodeIfPresent(Bool.self, forKey: .tiles) ?? false
        angle = try number(.angle, Self.angles, plain.angle)
        spacing = try number(.spacing, Self.spacings, plain.spacing)
    }

    private var words: String { text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
    /// Whether there is anything to draw: words to write, or a picture chosen.
    var isShown: Bool {
        guard opacity > 0 else { return false }
        return switch kind {
        case .none: false
        case .text: !words.isEmpty
        case .picture: picture != nil
        }
    }
}

/// The picture a watermark stamps: a copy of the person's own file, kept with the app's things, so presets go on using it
/// wherever that file goes. The sandbox gives leave to read the original only while the app is open.
nonisolated struct WatermarkPicture: Codable, Equatable, Sendable {
    /// The copy's name in `folder`: made from what's in it, so the same picture is kept once.
    let file: String
    /// What the person's own file is called.
    let name: String

    enum Failure: LocalizedError {
        case unreadable(String), missing(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): String(localized: "“\(name)” can’t be read as a picture.")
            case .missing(let name): String(localized: "The watermark’s picture “\(name)” is no longer there. Choose it again.")
            }
        }
    }

    /// The app's. Tests get a folder of their own, so nothing of theirs is left among the person's.
    static let folder = CompositorApplicationDelegate.runsTests
        ? FileManager.default.temporaryDirectory.appendingPathComponent("Watermarks-\(UUID().uuidString)", isDirectory: true)
        : URL.applicationSupportDirectory.appendingPathComponent("Compositor/Watermarks", isDirectory: true)

    /// Keeps a copy of the picture at `url`, as a PNG no larger than a watermark needs.
    static func keep(_ url: URL) throws -> WatermarkPicture {
        let name = url.lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary) else { throw Failure.unreadable(name) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw ExportError.encode }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.encode }
        let file = SHA256.hash(data: data as Data).prefix(16).map { String(format: "%02x", $0) }.joined() + ".png"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: copy.path) { try (data as Data).write(to: copy, options: .atomic) }
        return WatermarkPicture(file: file, name: name)
    }

    /// The copy's pixels, for drawing `longest` pixels across. Throws when it's gone: a photo must not go out without the
    /// mark it was to have.
    func image(longest: CGFloat = 4096) throws -> CGImage {
        // Only ever a file in the folder, whatever a preset says. A large logo is made smaller as it's read, to twice what
        // is drawn: small in one go, its fine lines would break up.
        let url = Self.folder.appendingPathComponent((file as NSString).lastPathComponent)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(16, Int(longest * 2))] as CFDictionary)
        else { throw Failure.missing(name) }
        return image
    }
}

nonisolated extension ExportWatermark {
    /// `image` with the mark over it, at the depth it has. What's transparent stays so around the mark.
    func drawn(on image: CGImage) throws -> CGImage {
        guard isShown else { return image }
        try Task.checkCancellation()
        return try autoreleasepool {
            let width = CGFloat(image.width), height = CGFloat(image.height), short = min(width, height)
            let canvas = CGSize(width: width, height: height), turn = tiles ? angle * .pi / 180 : 0
            let mark = try mark(longest: max(1, size * short), turned: turn)
            let context = try ImageExporter.context(like: image, width: image.width, height: image.height)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.setAlpha(opacity)
            let middles = tiles ? tileCenters(mark.sides, turned: turn, over: canvas, reach: mark.image)
                : [center(of: mark.sides, on: canvas, margin: margin * short)]
            for middle in middles {
                // On whole pixels: the mark was drawn at its size and angle already, and is only stamped here.
                context.draw(mark.image, in: CGRect(x: (middle.x - CGFloat(mark.image.width) / 2).rounded(),
                                                    y: (middle.y - CGFloat(mark.image.height) / 2).rounded(),
                                                    width: CGFloat(mark.image.width), height: CGFloat(mark.image.height)))
            }
            guard let marked = context.makeImage() else { throw ExportError.render }
            return marked
        }
    }

    /// Where the single mark's middle goes, y up. One too large for its margin stays on the picture.
    private func center(of mark: CGSize, on canvas: CGSize, margin: CGFloat) -> CGPoint {
        func along(_ place: Int, _ size: CGFloat, _ length: CGFloat) -> CGFloat {
            let start = place == 0 ? margin : place == 1 ? (length - size) / 2 : length - size - margin
            return min(max(0, length - size), max(0, start)) + size / 2
        }
        return CGPoint(x: along(position % 3, mark.width, canvas.width),
                       y: canvas.height - along(position / 3, mark.height, canvas.height))
    }

    /// Rows of marks over the whole canvas, y up, every other one moved on by half a step, counted from the middle.
    private func tileCenters(_ sides: CGSize, turned: CGFloat, over canvas: CGSize, reach: CGImage) -> [CGPoint] {
        let gap = spacing * (sides.width + sides.height) / 2
        let across = max(2, sides.width + gap), down = max(2, sides.height + gap)
        let far = hypot(canvas.width, canvas.height) / 2
        let rows = Int((far / down).rounded(.up)) + 1, columns = Int((far / across).rounded(.up)) + 1
        let seen = CGRect(origin: .zero, size: canvas).insetBy(dx: -CGFloat(reach.width) / 2, dy: -CGFloat(reach.height) / 2)
        var centers: [CGPoint] = []
        for row in -rows...rows {
            for column in -columns...columns {
                let x = (CGFloat(column) + (row.isMultiple(of: 2) ? 0 : 0.5)) * across, y = CGFloat(row) * down
                let point = CGPoint(x: canvas.width / 2 + x * cos(turned) - y * sin(turned),
                                    y: canvas.height / 2 + x * sin(turned) + y * cos(turned))
                if seen.contains(point) { centers.append(point) }
            }
        }
        return centers
    }

    /// The mark by itself on nothing, its longer side `longest` pixels, turned already; `sides` is how large it is unturned.
    private func mark(longest: CGFloat, turned: CGFloat) throws -> (image: CGImage, sides: CGSize) {
        let sides: CGSize
        let draw: (CGContext) -> Void
        if kind == .picture, let picture {
            let logo = try picture.image(longest: longest)
            let scale = longest / CGFloat(max(logo.width, logo.height))
            sides = CGSize(width: CGFloat(logo.width) * scale, height: CGFloat(logo.height) * scale)
            draw = { context in
                context.interpolationQuality = .high
                context.draw(logo, in: CGRect(x: -sides.width / 2, y: -sides.height / 2, width: sides.width, height: sides.height))
            }
        } else {
            // Measured by the letters' own outlines, so the margins are the same whatever the font leaves around them.
            func written(_ size: CGFloat) -> (line: CTLine, box: CGRect) {
                let color = CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
                let text = NSAttributedString(string: words, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(fontName as CFString, size, nil),
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                ])
                let line = CTLineCreateWithAttributedString(text)
                let outlines = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                return (line, outlines.width >= 0.01 && outlines.height >= 0.01 ? outlines : CTLineGetBoundsWithOptions(line, []))
            }
            let measured = written(100).box
            let (line, box) = written(100 * longest / max(1, measured.width, measured.height))
            sides = CGSize(width: max(1, box.width), height: max(1, box.height))
            draw = { context in
                context.textPosition = CGPoint(x: -box.midX, y: -box.midY)
                CTLineDraw(line, context)
            }
        }
        // A pixel to spare all round, for soft edges.
        let width = Int((abs(sides.width * cos(turned)) + abs(sides.height * sin(turned))).rounded(.up)) + 2
        let height = Int((abs(sides.width * sin(turned)) + abs(sides.height * cos(turned))).rounded(.up)) + 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ExportError.render }
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: turned)
        draw(context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return (image, sides)
    }
}

nonisolated extension ExportFormat {
    /// The formats a watermark is drawn on: single pictures and animations, not the ones that keep the document's own
    /// layers or data.
    var takesWatermark: Bool { self != .psd && self != .channelPack }
}
