import CoreGraphics
import Foundation
import ImageIO

/// The size a file is to stay under, for the formats whose quality can be lowered until it does.
nonisolated struct ExportFileLimit: Codable, Equatable, Sendable {
    enum Unit: String, Codable, CaseIterable, Sendable {
        case kilobytes = "KB", megabytes = "MB"
        /// Counted by the thousand, as the Finder and this dialog show sizes.
        var bytes: Double { self == .kilobytes ? 1000 : 1_000_000 }
    }
    var isOn = false
    var value: Double = 500
    var unit = Unit.kilobytes
    /// The picture is made smaller rather than its quality taken below `lowestKept`.
    var shrinks = false

    static let values: ClosedRange<Double> = 1...100_000
    /// The quality, in percent, `shrinks` doesn't go below.
    static let lowestKept = 50

    var bytes: Int { Int((value * unit.bytes).rounded()) }
    /// "500 KB".
    var title: String { "\(value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))) \(unit.rawValue)" }

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self), other = Self()
        isOn = try values.decodeIfPresent(Bool.self, forKey: .isOn) ?? other.isOn
        value = Self.clamped(try values.decodeIfPresent(Double.self, forKey: .value) ?? other.value)
        unit = try values.decodeIfPresent(Unit.self, forKey: .unit) ?? other.unit
        shrinks = try values.decodeIfPresent(Bool.self, forKey: .shrinks) ?? other.shrinks
    }
    static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(values.upperBound, max(values.lowerBound, (value * 100).rounded() / 100)) : Self().value
    }

    /// The highest quality in `range`, in percent, whose file is no larger than `limit`; nil when even the lowest one's is.
    /// `size` makes the file, which takes a while for a large picture. `estimate` tells about how large it will be from a
    /// part of it, and is corrected by each file made, so two or three do. Where the estimate is the size itself, the
    /// answer is exact; elsewhere a file within 3% under the limit will do.
    static func quality(in range: ClosedRange<Int>, limit: Int, estimate: (Int) throws -> Double, size: (Int) throws -> Int) rethrows -> Int? {
        var fits = range.lowerBound - 1, exceeds = range.upperBound + 1, correction = 1.0, made = 0
        while exceeds - fits > 1 {
            var quality = (fits + exceeds) / 2
            // An estimate that keeps missing isn't followed one percent at a time.
            if made < 4 {
                var low = fits, high = exceeds
                while high - low > 1 {
                    let middle = (low + high) / 2
                    if try estimate(middle) * correction <= Double(limit) { low = middle } else { high = middle }
                }
                quality = max(fits + 1, low)
            }
            let bytes = try size(quality), expected = try estimate(quality)
            made += 1
            if bytes <= limit { fits = quality } else { exceeds = quality }
            if bytes <= limit, Double(bytes) >= Double(limit) * 0.97, Double(bytes) != expected { break }
            correction = expected > 0 ? Double(bytes) / expected : 1
        }
        return fits < range.lowerBound ? nil : fits
    }
}

/// A file as an export writes it, and how it looks read back.
nonisolated struct ExportedFile: @unchecked Sendable {
    let data: Data
    let preview: CGImage
    /// The picture's size, and the quality it was written at: what a limit on the file's size came to.
    let width: Int
    let height: Int
    let quality: Double
    /// Larger than the limit all the same.
    var isOverLimit = false
}

extension ImageExporter {
    /// The JPEG or WebP no larger than `settings.limit`, at the highest quality that allows. When none does, it's the
    /// smallest there is, and says so. `picture` makes the picture at a size, everything drawn on it.
    func limited(_ settings: ExportSettings, width: Int, height: Int, cmyk: CMYKProfile?,
                 picture: (_ width: Int, _ height: Int) throws -> ExportRaster) throws -> ExportedFile {
        let limit = settings.limit.bytes
        // 100% is lossless in WebP: another way of writing it, not the next quality up.
        let highest = settings.format == .webp ? 99 : 100
        func encoder(_ raster: ExportRaster) throws -> (Double) throws -> Data {
            if settings.format == .webp {
                let ready = try webpPixels(raster)
                return { try self.webpData(ready, quality: $0) }
            }
            let ready = try jpegPicture(raster, options: settings.options, cmyk: cmyk)
            return { try self.jpegData(ready, quality: $0) }
        }
        // What every file has in it whatever the picture: the camera data, a printer's profile.
        func besides(_ raster: ExportRaster) throws -> Int {
            var least = raster
            least.image = raster.image.cropping(to: CGRect(x: 0, y: 0, width: 8, height: 8)) ?? raster.image
            return try encoder(least)(0).count
        }
        /// The best file of a picture at `lowest` or more, in percent; without one, how large it is at `lowest`, about.
        func best(_ raster: ExportRaster, lowest: Int) throws -> (found: (quality: Int, data: Data)?, least: Double) {
            let encode = try encoder(raster)
            var files: [Int: Data] = [:]
            func file(_ quality: Int) throws -> Data {
                if let made = files[quality] { return made }
                try Task.checkCancellation()
                let data = try autoreleasepool { try encode(Double(quality) / 100) }
                files = files.filter { $0.value.count <= limit }
                files[quality] = data
                return data
            }
            var estimate: (Int) throws -> Double = { Double(try file($0).count) }
            if let part = try Self.sample(of: raster.image) {
                var small = raster
                small.image = part
                let encodePart = try encoder(small), rest = Double(try besides(raster))
                let share = Double(raster.image.width * raster.image.height) / Double(part.width * part.height)
                var known: [Int: Double] = [:]
                estimate = { quality in
                    if let size = known[quality] { return size }
                    try Task.checkCancellation()
                    let size = rest + max(0, Double(try autoreleasepool { try encodePart(Double(quality) / 100).count }) - rest) * share
                    known[quality] = size
                    return size
                }
                // Far too large at its lowest: there's no need to make it to know.
                if lowest > 0, try estimate(lowest) > Double(limit) * 1.5 { return (nil, try estimate(lowest)) }
            }
            if let quality = try ExportFileLimit.quality(in: lowest...highest, limit: limit, estimate: estimate, size: { try file($0).count }) {
                return ((quality, try file(quality)), 0)
            }
            return (nil, Double(try file(lowest).count))
        }
        func finished(_ data: Data, quality: Int, width: Int, height: Int) throws -> ExportedFile {
            try Task.checkCancellation()
            return ExportedFile(data: data, preview: try Self.readBack(data, longSide: max(width, height)), width: width, height: height,
                                quality: Double(quality) / 100, isOverLimit: data.count > limit)
        }

        let whole = try picture(width, height)
        // Smaller pictures only help when there's room for a picture at all.
        if settings.limit.shrinks {
            let rest = Double(try besides(whole))
            var size = (width: width, height: height), raster = whole
            while rest < Double(limit) {
                let (found, least) = try best(raster, lowest: ExportFileLimit.lowestKept)
                if let found { return try finished(found.data, quality: found.quality, width: size.width, height: size.height) }
                guard max(size.width, size.height) > 16 else { break }
                // By area, and a little more, as fewer pixels hold more detail each.
                let scale = min(0.95, max(0.1, ((Double(limit) - rest) / max(1, least - rest)).squareRoot() * 0.98))
                size = (max(1, Int((Double(size.width) * scale).rounded())), max(1, Int((Double(size.height) * scale).rounded())))
                raster = try picture(size.width, size.height)
            }
        }
        if let found = try best(whole, lowest: 0).found { return try finished(found.data, quality: found.quality, width: width, height: height) }
        return try finished(encoder(whole)(0), quality: 0, width: width, height: height)
    }

    /// Sixteen squares from all over a large picture, side by side, whose file is about as large for its size as the
    /// whole one's. Nil for a picture small enough to be tried itself.
    private static func sample(of image: CGImage) throws -> CGImage? {
        let side = 256, count = 4
        guard image.width >= side * count, image.height >= side * count, image.width * image.height >= 4_000_000 else { return nil }
        let context = try context(like: image, width: side * count, height: side * count)
        for row in 0..<count {
            for column in 0..<count {
                let square = CGRect(x: (image.width - side) * column / (count - 1), y: (image.height - side) * row / (count - 1), width: side, height: side)
                guard let part = image.cropping(to: square) else { throw ExportError.render }
                context.draw(part, in: CGRect(x: column * side, y: row * side, width: side, height: side))
            }
        }
        guard let sample = context.makeImage() else { throw ExportError.render }
        return sample
    }
}
