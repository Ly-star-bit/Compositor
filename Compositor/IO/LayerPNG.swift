import Accelerate
import CoreGraphics
import Foundation
import zlib

/// Writes a layer's or a mask's PNG on every core: ImageIO compresses on one, most of what saving a large document takes.
/// The file is the one ImageIO writes but for how its pixels are cut up and packed: the same header, color space and Exif
/// block, the same samples (vImage takes the alpha out of the colors, as it does for ImageIO), filtered by the same rule.
nonisolated enum LayerPNG {
    private enum Layout { case gray, color, deep }

    /// About how many bytes of pixels to compress at a time.
    private static let bandBytes = 1 << 20

    /// The file, or nil for a picture that isn't laid out as layers and masks are, and for one that can't be packed: ImageIO
    /// writes those. `rows`: how many to a band, chosen by their size when nil.
    static func encode(_ image: CGImage, rows: Int? = nil) -> Data? {
        guard let layout = layout(of: image), let provided = image.dataProvider?.data, let bytes = CFDataGetBytePtr(provided) else { return nil }
        // Held to the end: a painted layer's bytes stay only while its data does.
        return withExtendedLifetime(provided) {
            let width = image.width, height = image.height, pixel = layout == .gray ? 1 : layout == .color ? 4 : 8
            let row = width * pixel, stride = image.bytesPerRow
            guard stride >= row, CFDataGetLength(provided) >= stride * (height - 1) + row else { return nil }
            let band = max(1, rows ?? bandBytes / (row + 1))
            let starts = Array(Swift.stride(from: 0, to: height, by: band))
            let base = UnsafeRawPointer(bytes)
            guard let bands = try? ParallelWork.map(starts, pixels: band * width, { start in
                try pack(start..<min(height, start + band), of: height, base: base, stride: stride, width: width, pixel: pixel, layout: layout)
            }) else { return nil }
            var file = Data()
            file.reserveCapacity(bands.reduce(256) { $0 + $1.bytes.count + 12 })
            file.append(contentsOf: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            chunk("IHDR", big(width) + big(height) + [layout == .deep ? 16 : 8, layout == .gray ? 0 : 6, 0, 0, 0], to: &file)
            if layout != .gray { chunk("sRGB", [0], to: &file) }
            chunk("eXIf", exif(width: width, height: height, color: layout != .gray), to: &file)
            var sum = adler32(0, nil, 0)
            for (index, packed) in bands.enumerated() {
                sum = adler32_combine(sum, packed.sum, packed.count)
                var bytes = packed.bytes
                if index == 0 { bytes = Data([0x78, 0x01]) + bytes }
                if index == bands.count - 1 { bytes.append(contentsOf: big(Int(sum))) }
                chunk("IDAT", bytes, to: &file)
            }
            chunk("IEND", [], to: &file)
            return file
        }
    }

    /// How `image` holds its pixels, nil for any way but the ones `BrushRaster.context` and `DeepLayer.context` make and a
    /// mask read from a file has.
    private static func layout(of image: CGImage) -> Layout? {
        guard image.width > 0, image.height > 0, !image.isMask, image.decode == nil else { return nil }
        let info = image.bitmapInfo.rawValue
        switch (image.bitsPerComponent, image.bitsPerPixel) {
        case (8, 8):
            guard info == CGImageAlphaInfo.none.rawValue, let name = image.colorSpace?.name,
                  name == CGColorSpaceCreateDeviceGray().name || name == CGColorSpace.genericGrayGamma2_2 else { return nil }
            return .gray
        case (8, 32):
            // Part of a picture, as a merge or a filter trims its result to, comes without its byte order, which is the same.
            guard info & ~CGBitmapInfo.byteOrder32Big.rawValue == CGImageAlphaInfo.premultipliedLast.rawValue,
                  image.colorSpace?.name == CGColorSpace.sRGB else { return nil }
            return .color
        case (16, 64):
            guard info == CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue,
                  image.colorSpace?.name == CGColorSpace.sRGB else { return nil }
            return .deep
        default: return nil
        }
    }

    /// A band of rows, compressed to end on a whole byte so that the next can follow it, and what the file's checksum needs.
    private struct Band {
        let bytes: Data
        let sum: uLong
        let count: Int
    }

    private static func pack(_ rows: Range<Int>, of height: Int, base: UnsafeRawPointer, stride: Int, width: Int, pixel: Int,
                             layout: Layout) throws -> Band {
        let row = width * pixel
        // The row above is filtered against, the band before's last one.
        let from = max(0, rows.lowerBound - 1), taken = rows.upperBound - from
        var straight: [UInt8] = []
        if layout != .gray {
            straight = try [UInt8](unsafeUninitializedCapacity: taken * row) { out, count in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: base + from * stride), height: vImagePixelCount(taken),
                                           width: vImagePixelCount(width), rowBytes: stride)
                var target = vImage_Buffer(data: out.baseAddress!, height: vImagePixelCount(taken), width: vImagePixelCount(width), rowBytes: row)
                let flags = vImage_Flags(kvImageDoNotTile)
                guard (layout == .color ? vImageUnpremultiplyData_RGBA8888(&source, &target, flags)
                       : vImageUnpremultiplyData_RGBA16U(&source, &target, flags)) == kvImageNoError else { throw ProjectError.encode }
                if layout == .deep {
                    var samples = vImage_Buffer(data: out.baseAddress!, height: vImagePixelCount(taken), width: vImagePixelCount(width * 4), rowBytes: row)
                    var swapped = samples
                    guard vImageByteSwap_Planar16U(&samples, &swapped, flags) == kvImageNoError else { throw ProjectError.encode }
                }
                count = taken * row
            }
        }
        let size = rows.count * (row + 1)
        let filtered = [UInt8](unsafeUninitializedCapacity: size) { out, count in
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 5 * row) { scratch in
                func filter(_ first: UnsafePointer<UInt8>, stride: Int) {
                    let above = rows.lowerBound > 0 ? first : nil
                    png_filter_rows(above.map { $0 + stride } ?? first, above, stride, rows.count, row, pixel, out.baseAddress!, scratch.baseAddress!)
                }
                if layout == .gray { filter((base + from * stride).assumingMemoryBound(to: UInt8.self), stride: stride) }
                else { straight.withUnsafeBufferPointer { filter($0.baseAddress!, stride: row) } }
            }
            count = size
        }
        let last = rows.upperBound == height
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_BEST_SPEED, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw ProjectError.encode }
        defer { deflateEnd(&stream) }
        var packed = Data(count: Int(deflateBound(&stream, uLong(size))) + 64)
        let done = filtered.withUnsafeBufferPointer { source in
            packed.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> Int? in
                stream.next_in = UnsafeMutablePointer(mutating: source.baseAddress!)
                stream.avail_in = uInt(size)
                stream.next_out = target.bindMemory(to: UInt8.self).baseAddress!
                stream.avail_out = uInt(target.count)
                let status = deflate(&stream, last ? Z_FINISH : Z_SYNC_FLUSH)
                guard status == (last ? Z_STREAM_END : Z_OK), stream.avail_in == 0, stream.avail_out > 0 else { return nil }
                return target.count - Int(stream.avail_out)
            }
        }
        guard let done else { throw ProjectError.encode }
        packed.removeSubrange(done...)
        return Band(bytes: packed, sum: adler32(adler32(0, nil, 0), filtered, uInt(size)), count: size)
    }

    // MARK: Chunks

    private static func big(_ value: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(value).bigEndian) { Array($0) } }

    private static func chunk(_ name: String, _ body: some Collection<UInt8>, to file: inout Data) {
        file.append(contentsOf: big(body.count))
        let start = file.count
        file.append(contentsOf: name.utf8)
        file.append(contentsOf: body)
        let sum = file.withUnsafeBytes { crc32(crc32(0, nil, 0), $0.bindMemory(to: UInt8.self).baseAddress! + start, uInt(file.count - start)) }
        file.append(contentsOf: big(Int(sum)))
    }

    /// The Exif block ImageIO writes: the color space, 1 for sRGB, which a gray picture's leaves out, and the size.
    private static func exif(width: Int, height: Int, color: Bool) -> [UInt8] {
        func entry(_ tag: [UInt8], _ kind: UInt8, _ value: [UInt8]) -> [UInt8] { tag + [0, kind] + big(1) + value }
        var block: [UInt8] = [0x4D, 0x4D, 0, 42] + big(8)
        block += [0, 1] + entry([0x87, 0x69], 4, big(26)) + big(0)
        block += [0, color ? 3 : 2]
        if color { block += entry([0xA0, 0x01], 3, [0, 1, 0, 0]) }
        block += entry([0xA0, 0x02], 4, big(width)) + entry([0xA0, 0x03], 4, big(height)) + big(0)
        return block
    }
}
