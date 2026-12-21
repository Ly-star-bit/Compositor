import Foundation
import ImageIO

/// What the camera recorded for a picture: shown under the histogram panel, never saved in a project, so a document
/// opened from disk has none.
struct ExposureInfo: Equatable, Sendable {
    var iso: Int?
    /// Seconds.
    var shutter: Double?
    /// The f-number.
    var aperture: Double?

    var isEmpty: Bool { iso == nil && shutter == nil && aperture == nil }

    /// Reads the file's EXIF, if it has any. Call while the file's sandbox grant is held.
    static func read(from url: URL) -> ExposureInfo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        let ratings = exif[kCGImagePropertyExifISOSpeedRatings]
        let info = ExposureInfo(iso: (ratings as? [Int])?.first ?? ratings as? Int,
                                shutter: exif[kCGImagePropertyExifExposureTime] as? Double,
                                aperture: exif[kCGImagePropertyExifFNumber] as? Double)
        return info.isEmpty ? nil : info
    }

    var isoText: String? { iso.map { "ISO \($0)" } }

    /// "1/125 s" for a fraction of a second, "2 s" for longer.
    var shutterText: String? {
        guard let shutter, shutter > 0 else { return nil }
        guard shutter < 1 else { return "\(shutter.formatted(.number.precision(.fractionLength(0...1)))) s" }
        return "1/\(Int((1 / shutter).rounded())) s"
    }

    var apertureText: String? { aperture.map { "f/\($0.formatted(.number.precision(.fractionLength(0...1))))" } }
}
