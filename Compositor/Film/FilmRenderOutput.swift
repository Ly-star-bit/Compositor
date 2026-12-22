import Accelerate
import CoreGraphics
import Foundation

/// The engine's print as a picture: 16-bit sRGB in a layer's own layout, carrying the source's transparency.
nonisolated enum FilmOutput {
    /// How the engine cut and turned the frame (`geometry_*`), which the transparency has to follow.
    struct Geometry {
        var x = 0.0, y = 0.0, width = 1.0, height = 1.0, degrees = 0.0
        var turns = 0
        var flipH = false, flipV = false

        init(_ params: [String: FilmValue] = [:]) {
            func number(_ name: String, _ fallback: Double) -> Double {
                if case .number(let value) = params["geometry_\(name)"] { value } else { fallback }
            }
            x = number("crop_x", 0); y = number("crop_y", 0)
            width = number("crop_w", 1); height = number("crop_h", 1)
            degrees = number("rotation_deg", 0)
            turns = (Int(number("quarter_turns", 0)) % 4 + 4) % 4
            flipH = params["geometry_flip_h"] == .bool(true)
            flipV = params["geometry_flip_v"] == .bool(true)
        }
    }

    /// `rows` are the engine's RGBA16, `stride` pixels apart, in sRGB — or, with a `cube`, Cineon code in ProPhoto
    /// primaries. `source` is the transparency of the frame the engine was handed, at that frame's size.
    static func image(rows: UnsafePointer<UInt16>, width: Int, height: Int, stride: Int, cube: FilmCube?,
                      source: (alpha: [UInt16], width: Int, height: Int)?, geometry: Geometry) throws -> CGImage {
        let target = try DeepLayer.context(width: width, height: height)
        guard let data = target.data else { throw FilmError(message: String(localized: "There isn’t enough memory for this picture.")) }
        let pixels = data.assumingMemoryBound(to: UInt16.self)

        if let cube {
            try view(rows: rows, width: width, height: height, stride: stride, cube: cube, into: target)
        } else {
            for y in 0 ..< height { (pixels + y * width * 4).update(from: rows + y * stride * 4, count: width * 4) }
        }

        if let source {
            let alpha = try alpha(source.alpha, width: source.width, height: source.height,
                                  to: (width, height), geometry: geometry)
            alpha.withUnsafeBufferPointer { alpha in
                nonisolated(unsafe) let alpha = alpha, pixels = pixels
                FilmPixels.rows(height) { y in
                    for i in y * width ..< (y + 1) * width {
                        let a = UInt32(alpha[i])
                        for c in 0 ..< 3 { pixels[4 * i + c] = UInt16((UInt32(pixels[4 * i + c]) * a + 32767) / 65535) }
                        pixels[4 * i + 3] = UInt16(a)
                    }
                }
            }
        }
        guard let image = target.makeImage() else { throw FilmError(message: String(localized: "There isn’t enough memory for this picture.")) }
        return image
    }

    /// The Cineon rows read through the cube into ProPhoto, then into the target's sRGB. vImage matches the colors
    /// rather than drawing a `CGImage`: Core Graphics keeps a copy of each picture it has converted, one a render.
    private static func view(rows: UnsafePointer<UInt16>, width: Int, height: Int, stride: Int, cube: FilmCube,
                             into target: CGContext) throws {
        let failed = FilmError(message: String(localized: "There isn’t enough memory for this picture."))
        var values = [UInt16](repeating: 0, count: width * height * 4)
        try values.withUnsafeMutableBufferPointer { buffer in
            cube.values.withUnsafeBufferPointer { table in
                nonisolated(unsafe) let out = buffer.baseAddress!, rows = rows, table = table.baseAddress!
                FilmPixels.rows(height) { y in
                    FilmCube.apply(table, size: cube.size, to: rows + y * stride * 4, into: out + y * width * 4, count: width)
                }
            }
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            guard let romm = vImage_CGImageFormat(bitsPerComponent: 16, bitsPerPixel: 64,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.rommrgb)!,
                                                  bitmapInfo: info, renderingIntent: .relativeColorimetric),
                  let space = target.colorSpace,
                  let layout = vImage_CGImageFormat(bitsPerComponent: target.bitsPerComponent, bitsPerPixel: target.bitsPerPixel,
                                                    colorSpace: space, bitmapInfo: target.bitmapInfo,
                                                    renderingIntent: .relativeColorimetric) else { throw failed }
            let source = vImage_Buffer(data: buffer.baseAddress, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: width * 8)
            var destination = vImage_Buffer(data: target.data, height: vImagePixelCount(height),
                                            width: vImagePixelCount(width), rowBytes: target.bytesPerRow)
            try vImageConverter.make(sourceFormat: romm, destinationFormat: layout)
                .convert(source: source, destination: &destination)
        }
    }

    /// The source's transparency at the print's size, through the engine's own cut, turn and flips.
    static func alpha(_ values: [UInt16], width: Int, height: Int, to size: (width: Int, height: Int),
                      geometry g: Geometry) throws -> [UInt16] {
        let failed = FilmError(message: String(localized: "There isn’t enough memory for this picture."))
        let gray = CGColorSpace(name: CGColorSpace.linearGray)!
        let info = CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
                                  space: gray, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 16,
                                      bytesPerRow: size.width * 2, space: gray, bitmapInfo: info) else { throw failed }

        // Where a point of the print (from its top left) comes from in the frame: the engine's
        // `spk_geometry_source_px`.
        let outW = Double(size.width), outH = Double(size.height), sw = Double(width), sh = Double(height)
        let cropW = g.turns % 2 == 0 ? outW : outH, cropH = g.turns % 2 == 0 ? outH : outW
        let angle = g.degrees * .pi / 180
        func frame(_ px: Double, _ py: Double) -> CGPoint {
            var u = g.flipH ? outW - px : px, v = g.flipV ? outH - py : py
            switch g.turns {
            case 1: (u, v) = (v, outW - u)
            case 2: (u, v) = (outW - u, outH - v)
            case 3: (u, v) = (outH - v, u)
            default: break
            }
            let x = g.width * sw / cropW * u - g.width * sw / 2, y = g.height * sh / cropH * v - g.height * sh / 2
            return CGPoint(x: (g.x + g.width / 2) * sw + x * cos(angle) - y * sin(angle),
                           y: (g.y + g.height / 2) * sh + x * sin(angle) + y * cos(angle))
        }
        let origin = frame(0, 0), across = frame(1, 0), down = frame(0, 1)
        let map = CGAffineTransform(a: across.x - origin.x, b: across.y - origin.y, c: down.x - origin.x,
                                    d: down.y - origin.y, tx: origin.x, ty: origin.y)
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: outH)
        context.scaleBy(x: 1, y: -1)
        context.concatenate(map.inverted())
        context.translateBy(x: 0, y: sh)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        guard let drawn = context.data else { throw failed }
        return Array(UnsafeBufferPointer(start: drawn.assumingMemoryBound(to: UInt16.self), count: size.width * size.height))
    }
}

/// The Digital Intermediate's view: the bundle's `.cube`, from Cineon log to ProPhoto RGB.
nonisolated struct FilmCube: Sendable {
    let size: Int
    /// RGB triples, red fastest.
    let values: [Float]

    init(data folder: URL) throws {
        let bytes = try Data(contentsOf: folder.appendingPathComponent("DIView-Cineon-to-ProPhoto.cube"))
        var size = 0
        var values: [Float] = []
        for line in bytes.split(separator: UInt8(ascii: "\n")) {
            guard let first = line.first else { continue }
            if first == UInt8(ascii: "L") {
                // LUT_3D_SIZE 65
                size = String(decoding: line, as: UTF8.self).split(separator: " ").last.flatMap { Int($0) } ?? 0
                values.reserveCapacity(size * size * size * 3)
            } else if first == UInt8(ascii: "-") || first == UInt8(ascii: ".") || (first >= UInt8(ascii: "0") && first <= UInt8(ascii: "9")) {
                for part in line.split(separator: UInt8(ascii: " ")) {
                    if let value = Float(String(decoding: part, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) {
                        values.append(value)
                    }
                }
            }
        }
        guard size > 1, values.count == size * size * size * 3 else {
            throw FilmError(message: String(localized: "The film data is damaged."))
        }
        self.size = size
        self.values = values
    }

    /// Reads `count` RGBA16 pixels through the table, trilinear between its points, and writes them opaque. Plain
    /// scalar code: it runs on every pixel, and stays quick in a build without optimization.
    static func apply(_ table: UnsafePointer<Float>, size: Int, to source: UnsafePointer<UInt16>,
                      into out: UnsafeMutablePointer<UInt16>, count: Int) {
        let top = Float(size - 1) / 65535
        let dr = 3, dg = 3 * size, db = 3 * size * size
        var i = 0
        while i < count {
            let pr = Float(source[4 * i]) * top, pg = Float(source[4 * i + 1]) * top, pb = Float(source[4 * i + 2]) * top
            var r = Int(pr), g = Int(pg), b = Int(pb)
            if r > size - 2 { r = size - 2 }
            if g > size - 2 { g = size - 2 }
            if b > size - 2 { b = size - 2 }
            let fr = pr - Float(r), fg = pg - Float(g), fb = pb - Float(b)
            let cell = table + r * dr + g * dg + b * db
            var c = 0
            while c < 3 {
                let p = cell + c
                let x00 = p[0] + (p[dr] - p[0]) * fr
                let x10 = p[dg] + (p[dg + dr] - p[dg]) * fr
                let x01 = p[db] + (p[db + dr] - p[db]) * fr
                let x11 = p[db + dg] + (p[db + dg + dr] - p[db + dg]) * fr
                let near = x00 + (x10 - x00) * fg
                let far = x01 + (x11 - x01) * fg
                var v = near + (far - near) * fb
                if v < 0 { v = 0 } else if v > 1 { v = 1 }
                out[4 * i + c] = UInt16(v * 65535 + 0.5)
                c += 1
            }
            out[4 * i + 3] = 65535
            i += 1
        }
    }
}
