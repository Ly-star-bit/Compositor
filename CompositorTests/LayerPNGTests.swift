import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import zlib
@testable import Compositor

/// A layer's file, packed on every core, reads back as the one ImageIO writes: the same samples, color space, alpha and Exif.
@MainActor @Suite(.serialized)
struct LayerPNGTests {
    nonisolated enum Kind: String, CaseIterable { case gray, opaque, transparent, deep }

    /// Noise, flat areas and gradients, so every filter gets its turn; colors never above their alpha, as layers' aren't.
    nonisolated static func picture(_ kind: Kind, _ width: Int, _ height: Int, seed: UInt64) throws -> CGImage {
        var state = seed | 1
        func random() -> Int { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Int(truncatingIfNeeded: state >> 11) & 0xFFFF }
        let style = random() % 4
        func value(_ x: Int, _ y: Int, _ c: Int) -> Int {
            switch style {
            case 0: random()
            case 1: (x * 211 + y * 97 + c * 9000) & 0xFFFF
            case 2: (y / 7 * 5000 + c * 777) & 0xFFFF
            default: (x / 5 + y / 5) % 2 == 0 ? 40_000 + c * 300 : random() / 16
            }
        }
        if kind == .deep {
            let context = try DeepLayer.context(width: width, height: height), stride = context.bytesPerRow / 2
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
            for y in 0..<height {
                for x in 0..<width {
                    let alpha = style == 1 ? 65535 : [0, 65535, random(), 1 + random() / 300][random() % 4], p = y * stride + x * 4
                    for c in 0..<3 { pixels[p + c] = UInt16(value(x, y, c) * alpha / 65535) }
                    pixels[p + 3] = UInt16(alpha)
                }
            }
            return try #require(context.makeImage())
        }
        let context = try BrushRaster.context(width: width, height: height, mask: kind == .gray), stride = context.bytesPerRow
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                if kind == .gray { pixels[y * stride + x] = UInt8(value(x, y, 0) >> 8); continue }
                let alpha = kind == .opaque ? 255 : [0, 255, random() >> 8, 3][random() % 4], p = y * stride + x * 4
                for c in 0..<3 { pixels[p + c] = UInt8((value(x, y, c) >> 8) * alpha / 255) }
                pixels[p + 3] = UInt8(alpha)
            }
        }
        return try #require(context.makeImage())
    }

    nonisolated static func imageIO(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// What ImageIO reads from a file: every sample, and all it says about them.
    /// Part of a picture, as a merge or a filter trims its result to, whose rows lie apart in the whole one's.
    @Test(arguments: Kind.allCases) func partsOfPictures(_ kind: Kind) throws {
        for (index, rect) in [CGRect(x: 0, y: 31, width: 300, height: 189), CGRect(x: 13, y: 7, width: 200, height: 100),
                              CGRect(x: 299, y: 219, width: 1, height: 1)].enumerated() {
            let part = try #require(try Self.picture(kind, 300, 220, seed: UInt64(index * 7 + 5)).cropping(to: rect))
            let file = try #require(LayerPNG.encode(part, rows: 9))
            #expect(try Decoded(file) == Decoded(Self.imageIO(part)), "\(rect)")
        }
    }

    nonisolated struct Decoded: Equatable {
        let samples: Data
        let about: [String]
        let properties: NSDictionary

        init(_ file: Data) throws {
            let source = try #require(CGImageSourceCreateWithData(file as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
            #expect(CGImageSourceGetStatus(source) == .statusComplete && CGImageSourceGetCount(source) == 1)
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
            let data = try #require(image.dataProvider?.data) as Data, row = image.width * image.bitsPerPixel / 8
            var samples = Data(capacity: row * image.height)
            for y in 0..<image.height { samples.append(data[data.startIndex + y * image.bytesPerRow..<data.startIndex + y * image.bytesPerRow + row]) }
            self.samples = samples
            about = ["\(image.width) × \(image.height)", "\(image.bitsPerComponent) of \(image.bitsPerPixel)", "\(image.bitmapInfo.rawValue)",
                     "\(image.renderingIntent.rawValue) \(image.shouldInterpolate)", image.colorSpace?.name as String? ?? "none"]
            properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil))
        }
    }

    /// The file taken apart without ImageIO: every chunk's checksum, one compressed stream that ends where it should with
    /// its own checksum right, and a known filter before each row.
    nonisolated static func takeApart(_ file: Data) throws -> (chunks: [String], rows: [UInt8]) {
        let bytes = [UInt8](file)
        func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        #expect(bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        var chunks: [String] = [], packed: [UInt8] = [], at = 8, row = 0, height = 0
        while at < bytes.count {
            let count = number(at), name = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self), body = Array(bytes[at + 8..<at + 8 + count])
            let checked = Array(bytes[at + 4..<at + 8 + count])
            #expect(Int(crc32(0, checked, uInt(checked.count))) == number(at + 8 + count), "\(name)")
            if name == "IDAT" { packed += body; if chunks.last != name { chunks.append(name) } }
            else { chunks.append(name + " " + body.map { String($0, radix: 16) }.joined(separator: " ")) }
            if name == "IHDR" {
                height = number(at + 12)
                row = number(at + 8) * Int(body[8]) / 8 * (body[9] == 6 ? 4 : 1)
            }
            at += 12 + count
        }
        #expect(at == bytes.count && chunks.last == "IEND ")
        // A byte more than it should come to, so that one too many shows.
        var rows = [UInt8](repeating: 0, count: height * (row + 1) + 1), length = uLongf(rows.count), used = uLong(packed.count)
        #expect(uncompress2(&rows, &length, packed, &used) == Z_OK)
        #expect(Int(length) == height * (row + 1) && Int(used) == packed.count)
        rows.removeLast()
        #expect(stride(from: 0, to: rows.count, by: row + 1).allSatisfy { rows[$0] < 5 })
        return (chunks, rows)
    }

    /// The pixels a layer read from this file has: what `ProjectStore` does with it.
    nonisolated static func layerPixels(_ file: Data, _ kind: Kind) throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(file as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        if kind == .gray { return try Decoded(file).samples }
        let context = kind == .deep ? try DeepLayer.canonical(image) : try BrushRaster.copy(image)
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * context.height)
    }

    private static func check(_ image: CGImage, _ kind: Kind, rows: Int?, _ what: Comment) throws {
        let file = try #require(LayerPNG.encode(image, rows: rows), what), old = try imageIO(image)
        _ = try takeApart(file)
        #expect(try Decoded(file) == Decoded(old), what)
        let input = try #require(image.dataProvider?.data) as Data
        #expect(try layerPixels(file, kind) == input, what)
    }

    @Test(arguments: Kind.allCases) func everySizeReadsBackAsImageIOsFileDoes(_ kind: Kind) throws {
        var state = UInt64(9_176_543)
        func random(_ range: ClosedRange<Int>) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return range.lowerBound + Int(state >> 33) % range.count }
        var sizes = [(1, 1), (1, 2), (2, 1), (1, 257), (257, 1), (3, 3), (16, 16), (17, 5), (1, 3000), (3000, 1)]
        for _ in 0..<50 { sizes.append((random(1...300), random(1...300))) }
        for (index, size) in sizes.enumerated() {
            let image = try Self.picture(kind, size.0, size.1, seed: UInt64(index * 7919 + 13)), rows = [1, 2, 3, random(1...size.1 + 1), size.1][index % 5]
            try Self.check(image, kind, rows: rows, "\(kind) \(size.0) × \(size.1), \(rows) rows to a band")
        }
    }

    /// Bands of the size a save uses, several of them, the last one short.
    @Test(arguments: Kind.allCases) func aLargePictureReadsBackAsImageIOsFileDoes(_ kind: Kind) throws {
        try Self.check(try Self.picture(kind, 1501, 1103, seed: 77), kind, rows: nil, "\(kind)")
    }

    /// Every color at every alpha, what a layer can't hold (a color above its alpha) among them.
    @Test func everyColorAtEveryAlphaIsWrittenAsImageIOWritesIt() throws {
        let context = try BrushRaster.context(width: 256, height: 256, mask: false), pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<256 { for x in 0..<256 { for c in 0..<3 { pixels[y * context.bytesPerRow + x * 4 + c] = UInt8(x) }; pixels[y * context.bytesPerRow + x * 4 + 3] = UInt8(y) } }
        let image = try #require(context.makeImage()), file = try #require(LayerPNG.encode(image))
        #expect(try Decoded(file) == Decoded(Self.imageIO(image)))
    }

    /// Anything laid out in another way is ImageIO's to write.
    @Test func anotherLayoutIsLeftToImageIO() throws {
        func made(_ space: CFString, _ bits: Int, _ info: UInt32) throws -> CGImage {
            let channels = info & CGBitmapInfo.alphaInfoMask.rawValue == CGImageAlphaInfo.none.rawValue ? 1 : 4
            return try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: bits, bytesPerRow: 8 * channels * bits / 8,
                                          space: CGColorSpace(name: space)!, bitmapInfo: info)?.makeImage())
        }
        let last = CGImageAlphaInfo.premultipliedLast.rawValue, first = CGImageAlphaInfo.premultipliedFirst.rawValue
        #expect(LayerPNG.encode(try made(CGColorSpace.sRGB, 8, last | CGBitmapInfo.byteOrder32Big.rawValue)) != nil)
        #expect(LayerPNG.encode(try made(CGColorSpace.displayP3, 8, last | CGBitmapInfo.byteOrder32Big.rawValue)) == nil)
        #expect(LayerPNG.encode(try made(CGColorSpace.sRGB, 8, first | CGBitmapInfo.byteOrder32Little.rawValue)) == nil)
        #expect(LayerPNG.encode(try made(CGColorSpace.sRGB, 8, CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)) == nil)
        #expect(LayerPNG.encode(try made(CGColorSpace.linearGray, 8, CGImageAlphaInfo.none.rawValue)) == nil)
        #expect(LayerPNG.encode(try made(CGColorSpace.extendedSRGB, 16, last | CGBitmapInfo.byteOrder16Little.rawValue | CGBitmapInfo.floatComponents.rawValue)) == nil)
    }
}
