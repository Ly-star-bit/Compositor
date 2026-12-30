import CoreGraphics
import CoreImage
import Foundation

/// A source as the engine takes it: linear ProPhoto RGB, with its transparency kept aside.
nonisolated struct FilmPixels {
    let width, height: Int
    /// Tightly packed, three a pixel, not premultiplied; top row first.
    var rgb: [Float]
    /// One a pixel, or nil for a source that is opaque all over.
    var alpha: [UInt16]?
    let isRAW: Bool

    /// The engine's own limit, checked before the memory is taken.
    static let maxPixels = 151_301_008

    private init(width: Int, height: Int, rgb: [Float], alpha: [UInt16]?, isRAW: Bool) {
        (self.width, self.height, self.rgb, self.alpha, self.isRAW) = (width, height, rgb, alpha, isRAW)
    }

    /// ProPhoto with a straight transfer curve, keeping light brighter than white.
    static var space: CGColorSpace {
        let romm = CGColorSpace(name: CGColorSpace.rommrgb)!
        return CGColorSpaceCreateExtendedLinearized(romm) ?? CGColorSpaceCreateLinearized(romm) ?? romm
    }

    private static func check(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw FilmError(message: String(localized: "The picture is empty.")) }
        guard width <= maxPixels / height else {
            throw FilmError(message: String(localized: "The picture is too large for film simulation."))
        }
    }

    /// A picture of any depth and color space. Its transparent parts take the average color of the rest, so they
    /// don't sway the meter or darken what the film spreads from them.
    init(picture: CGImage) throws {
        let width = picture.width, height = picture.height
        try Self.check(width: width, height: height)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16,
                                      space: Self.space, bitmapInfo: info), let data = context.data else {
            throw FilmError(message: String(localized: "There isn’t enough memory for this picture."))
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        let drawn = data.assumingMemoryBound(to: Float.self)

        var sum = SIMD4<Double>()
        var opaque = true
        if ![.none, .noneSkipFirst, .noneSkipLast].contains(picture.alphaInfo) {
            for i in 0 ..< width * height {
                let pixel = drawn + 4 * i
                sum += SIMD4(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]), Double(pixel[3]))
                if pixel[3] < 0.99999 { opaque = false }
            }
        }
        let average = sum.w > 0 ? SIMD3(Float(sum.x / sum.w), Float(sum.y / sum.w), Float(sum.z / sum.w)) : SIMD3(repeating: 0.18)

        var alpha = opaque ? [] : [UInt16](repeating: 0, count: width * height)
        let rgb = [Float](unsafeUninitializedCapacity: width * height * 3) { out, count in
            alpha.withUnsafeMutableBufferPointer { alpha in
                nonisolated(unsafe) let out = out, alpha = alpha, drawn = drawn
                Self.rows(height) { y in
                    for i in y * width ..< (y + 1) * width {
                        let pixel = drawn + 4 * i, a = min(max(pixel[3], 0), 1)
                        var color = average
                        if opaque || a >= 0.99999 { color = SIMD3(pixel[0], pixel[1], pixel[2]) }
                        else if a > 0 { color = SIMD3(pixel[0], pixel[1], pixel[2]) / a }
                        for c in 0 ..< 3 { out[3 * i + c] = max(color[c], 0) }
                        if !opaque { alpha[i] = UInt16((a * 65535).rounded()) }
                    }
                }
            }
            count = width * height * 3
        }
        withExtendedLifetime(context) {}
        self.init(width: width, height: height, rgb: rgb, alpha: opaque ? nil : alpha, isRAW: false)
    }

    /// A camera RAW in scene-linear light: no tone curve, gamut or local tone mapping, since the film brings its
    /// own, and highlights above white are kept. White balance and baseline exposure stay as the camera set them, moved
    /// where the decoder starts dark or green of the camera's own preview, as an import is (`RawPreviewCalibration`).
    /// `asShot`: the file's starting settings, when they're known already.
    init(raw url: URL, asShot: RawDevelopSettings? = nil) throws {
        guard let filter = CIRAWFilter(imageURL: url) else {
            throw FilmError(message: String(localized: "This camera RAW can’t be read."))
        }
        filter.boostAmount = 0
        filter.isGamutMappingEnabled = false
        if filter.isLocalToneMapSupported { filter.localToneMapAmount = 0 }
        if let shot = asShot ?? RawImporter.asShot(url) {
            // Set only when there's something to set: writing the camera's own value back can shift it by a rounding.
            if shot.previewExposure != 0 { filter.exposure += shot.previewExposure }
            if shot.previewTintOffset != 0 { filter.neutralTint = min(150, max(-150, shot.tint + shot.previewTintOffset)) }
        }
        guard let image = filter.outputImage else { throw FilmError(message: String(localized: "This camera RAW can’t be read.")) }
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        try Self.check(width: width, height: height)
        // Half floats, as `RawImporter` works in: a decode in full floats takes a third more memory.
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
                                          .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
        var wide = [Float](repeating: 0, count: width * height * 4)
        wide.withUnsafeMutableBytes { buffer in
            context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 16, bounds: extent, format: .RGBAf,
                           colorSpace: Self.space)
        }
        let rgb = [Float](unsafeUninitializedCapacity: width * height * 3) { out, count in
            wide.withUnsafeBufferPointer { wide in
                nonisolated(unsafe) let out = out, wide = wide
                Self.rows(height) { y in
                    for i in y * width ..< (y + 1) * width {
                        for c in 0 ..< 3 { out[3 * i + c] = max(wide[4 * i + c], 0) }
                    }
                }
            }
            count = width * height * 3
        }
        context.clearCaches()
        self.init(width: width, height: height, rgb: rgb, alpha: nil, isRAW: true)
    }

    /// A copy of `crop`, or itself when that is all of it.
    func cropped(to crop: FilmCrop) -> FilmPixels {
        if crop == FilmCrop(x: 0, y: 0, width: width, height: height) { return self }
        var rgb: [Float] = []
        var alpha: [UInt16]? = self.alpha == nil ? nil : []
        rgb.reserveCapacity(crop.width * crop.height * 3)
        alpha?.reserveCapacity(crop.width * crop.height)
        for y in crop.y ..< crop.y + crop.height {
            let start = y * width + crop.x
            rgb.append(contentsOf: self.rgb[3 * start ..< 3 * (start + crop.width)])
            if let whole = self.alpha { alpha?.append(contentsOf: whole[start ..< start + crop.width]) }
        }
        return FilmPixels(width: crop.width, height: crop.height, rgb: rgb, alpha: alpha, isRAW: isRAW)
    }

    /// `body` for every row, in bands across the cores.
    static func rows(_ height: Int, _ body: @Sendable (Int) -> Void) {
        let bands = min(height, ProcessInfo.processInfo.activeProcessorCount * 4)
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            for y in height * band / bands ..< height * (band + 1) / bands { body(y) }
        }
    }
}
