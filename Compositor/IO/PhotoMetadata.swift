import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a photo's file says about the picture, kept with the document it was imported into and written into its exports: the
/// camera, lens, exposure, dates, author, copyright, caption and keywords, and apart from those, where it was taken.
///
/// Only the fields named here are ever read or written. What describes the file rather than the picture (orientation,
/// size, color, software) is the export's own, and thumbnails, maker notes and serial numbers stay behind.
nonisolated struct PhotoMetadata: Equatable, Sendable {
    enum Value: Equatable, Sendable {
        case text(String), number(Double), texts([String]), numbers([Double])
    }
    /// The groups the fields are kept in, and under each ImageIO's own names for them.
    enum Group: String, CaseIterable, Sendable {
        case tiff, exif, iptc, gps

        var dictionary: CFString {
            switch self {
            case .tiff: kCGImagePropertyTIFFDictionary
            case .exif: kCGImagePropertyExifDictionary
            case .iptc: kCGImagePropertyIPTCDictionary
            case .gps: kCGImagePropertyGPSDictionary
            }
        }
        var keys: Set<String> {
            switch self {
            case .tiff: Self.tiffKeys
            case .exif: Self.exifKeys
            case .iptc: Self.iptcKeys
            case .gps: Self.gpsKeys
            }
        }
        private static let tiffKeys = names([
            kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime, kCGImagePropertyTIFFArtist,
            kCGImagePropertyTIFFCopyright, kCGImagePropertyTIFFImageDescription,
        ])
        private static let exifKeys = names([
            kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifExposureProgram,
            kCGImagePropertyExifISOSpeedRatings, kCGImagePropertyExifSensitivityType, kCGImagePropertyExifRecommendedExposureIndex,
            kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifOffsetTime,
            kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifOffsetTimeDigitized, kCGImagePropertyExifSubsecTime,
            kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifSubsecTimeDigitized, kCGImagePropertyExifShutterSpeedValue,
            kCGImagePropertyExifApertureValue, kCGImagePropertyExifBrightnessValue, kCGImagePropertyExifExposureBiasValue,
            kCGImagePropertyExifMaxApertureValue, kCGImagePropertyExifSubjectDistance, kCGImagePropertyExifMeteringMode,
            kCGImagePropertyExifLightSource, kCGImagePropertyExifFlash, kCGImagePropertyExifFocalLength,
            kCGImagePropertyExifFocalLenIn35mmFilm, kCGImagePropertyExifExposureMode, kCGImagePropertyExifWhiteBalance,
            kCGImagePropertyExifDigitalZoomRatio, kCGImagePropertyExifSceneCaptureType, kCGImagePropertyExifGainControl,
            kCGImagePropertyExifSubjectDistRange, kCGImagePropertyExifLensSpecification, kCGImagePropertyExifLensMake,
            kCGImagePropertyExifLensModel,
        ])
        private static let iptcKeys = names([
            kCGImagePropertyIPTCObjectName, kCGImagePropertyIPTCHeadline, kCGImagePropertyIPTCCaptionAbstract,
            kCGImagePropertyIPTCKeywords, kCGImagePropertyIPTCByline, kCGImagePropertyIPTCBylineTitle, kCGImagePropertyIPTCCredit,
            kCGImagePropertyIPTCSource, kCGImagePropertyIPTCCopyrightNotice, kCGImagePropertyIPTCDateCreated,
            kCGImagePropertyIPTCTimeCreated,
        ])
        private static let gpsKeys = names([
            kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, kCGImagePropertyGPSLongitude, kCGImagePropertyGPSLongitudeRef,
            kCGImagePropertyGPSAltitude, kCGImagePropertyGPSAltitudeRef, kCGImagePropertyGPSDateStamp, kCGImagePropertyGPSTimeStamp,
            kCGImagePropertyGPSImgDirection, kCGImagePropertyGPSImgDirectionRef,
        ])
        private static func names(_ keys: [CFString]) -> Set<String> { Set(keys.map { $0 as String }) }
    }

    private(set) var fields: [Group: [String: Value]] = [:]
    /// The photo's size as it was imported and, for a RAW, whether its lens was corrected then: what Camera Raw's lens
    /// profiles need to know. Kept in the project, never written into an export.
    var frame: CGSize?
    var rawLensCorrected: Bool?
    var isEmpty: Bool { fields.isEmpty }
    /// Where it was taken is in it: left out of exports unless asked for.
    var hasLocation: Bool { self[.gps, kCGImagePropertyGPSLatitude] != nil && self[.gps, kCGImagePropertyGPSLongitude] != nil }

    init() {}

    /// What `properties`, ImageIO's of an image, hold of it.
    init(properties: [CFString: Any]) {
        for group in Group.allCases {
            for (key, value) in properties[group.dictionary] as? [String: Any] ?? [:] { set(group, key, Self.value(value)) }
        }
        // Older cameras name their lens only in the fields Adobe added.
        if self[.exif, kCGImagePropertyExifLensModel] == nil, let more = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any],
           let lens = more[kCGImagePropertyExifAuxLensModel] {
            set(.exif, kCGImagePropertyExifLensModel as String, Self.value(lens))
        }
    }

    /// Whether a file of this type can be the document's photo: not a movie, a drawing, a page or an animation.
    static func isPhoto(_ type: UTType?) -> Bool {
        guard let type, type.conforms(to: .image) else { return false }
        return ![UTType.gif, .svg, .pdf].contains(where: type.conforms)
    }

    /// The photo at `url`'s, empty when it says nothing. Call while the file's sandbox grant is held.
    static func read(from url: URL) -> PhotoMetadata {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return PhotoMetadata() }
        return PhotoMetadata(properties: properties)
    }

    /// The camera, lens and author in a line, or what else there is: "EOS R5 · RF85mm F1.2 L USM · Jane Doe".
    var summary: String {
        let texts = { (group: Group, keys: [CFString]) in
            keys.compactMap { key -> String? in
                switch self[group, key] {
                case .text(let text): text
                case .texts(let texts): texts.joined(separator: ", ")
                default: nil
                }
            }
        }
        var parts = texts(.tiff, [kCGImagePropertyTIFFModel]) + texts(.exif, [kCGImagePropertyExifLensModel])
        parts += texts(.tiff, [kCGImagePropertyTIFFArtist]).isEmpty ? texts(.iptc, [kCGImagePropertyIPTCByline]) : texts(.tiff, [kCGImagePropertyTIFFArtist])
        if parts.isEmpty { parts = texts(.exif, [kCGImagePropertyExifDateTimeOriginal]) + texts(.iptc, [kCGImagePropertyIPTCCaptionAbstract, kCGImagePropertyIPTCKeywords]) }
        return parts.isEmpty ? String(localized: "Kept from the photo") : parts.joined(separator: " · ")
    }

    subscript(group: Group, key: CFString) -> Value? { fields[group]?[key as String] }

    /// Long enough for any caption and keyword list, short enough that a file's metadata always fits where JPEG puts it.
    private static let longestText = 2_000, longestList = 100, longestTextInList = 128
    private mutating func set(_ group: Group, _ key: String, _ value: Value?) {
        guard group.keys.contains(key), let value = value.flatMap(Self.cleaned) else { return }
        fields[group, default: [:]][key] = value
    }
    /// A value worth keeping: no blanks cameras fill unset fields with, and no number that isn't one.
    private static func cleaned(_ value: Value) -> Value? {
        func text(_ text: String, _ longest: Int) -> String? {
            let text = String(text.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : String(text.prefix(longest))
        }
        switch value {
        case .text(let string): return text(string, longestText).map(Value.text)
        case .number(let number): return number.isFinite ? value : nil
        case .texts(let strings):
            let kept = strings.prefix(longestList).compactMap { text($0, longestTextInList) }
            return kept.isEmpty ? nil : .texts(kept)
        case .numbers(let numbers): return numbers.isEmpty || numbers.count > longestList || !numbers.allSatisfy(\.isFinite) ? nil : value
        }
    }
    private static func value(_ value: Any) -> Value? {
        switch value {
        case let text as String: .text(text)
        case let number as NSNumber: .number(number.doubleValue)
        case let texts as [String]: .texts(texts)
        case let numbers as [NSNumber]: .numbers(numbers.map(\.doubleValue))
        default: nil
        }
    }

    /// For ImageIO to write with an image, `location` with where it was taken.
    func properties(location: Bool) -> [CFString: Any] {
        // Whole numbers as such: a field that holds only those takes nothing else.
        func number(_ value: Double) -> NSNumber { Int(exactly: value).map { NSNumber(value: $0) } ?? NSNumber(value: value) }
        var result: [CFString: Any] = [:]
        for (group, values) in fields where group != .gps || location {
            result[group.dictionary] = values.mapValues { value -> Any in
                switch value {
                case .text(let text): text
                case .number(let value): number(value)
                case .texts(let texts): texts
                case .numbers(let values): values.map(number)
                }
            }
        }
        return result
    }
}

/// In a project: a group's fields under its name, each a string, a number or a list of either. Read as leniently as it's
/// optional: whatever isn't one of the fields above, or isn't readable, is passed over, never a reason not to open.
extension PhotoMetadata: Codable {
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    nonisolated init(from decoder: Decoder) throws {
        guard let groups = try? decoder.container(keyedBy: Key.self) else { return }
        for group in Group.allCases {
            guard let values = try? groups.nestedContainer(keyedBy: Key.self, forKey: Key(stringValue: group.rawValue)) else { continue }
            for key in values.allKeys {
                let value: Value? = if let text = try? values.decode(String.self, forKey: key) { .text(text) }
                    else if let number = try? values.decode(Double.self, forKey: key) { .number(number) }
                    else if let texts = try? values.decode([String].self, forKey: key) { .texts(texts) }
                    else if let numbers = try? values.decode([Double].self, forKey: key) { .numbers(numbers) }
                    else { nil }
                set(group, key.stringValue, value)
            }
        }
        if let sides = try? groups.decode([Double].self, forKey: Key(stringValue: "frame")), sides.count == 2, sides.allSatisfy({ $0 >= 1 && $0 <= 1e6 }) {
            frame = CGSize(width: sides[0], height: sides[1])
        }
        rawLensCorrected = try? groups.decode(Bool.self, forKey: Key(stringValue: "rawLensCorrected"))
    }
    nonisolated func encode(to encoder: Encoder) throws {
        var groups = encoder.container(keyedBy: Key.self)
        if let frame { try groups.encode([frame.width, frame.height], forKey: Key(stringValue: "frame")) }
        try groups.encodeIfPresent(rawLensCorrected, forKey: Key(stringValue: "rawLensCorrected"))
        for (group, fields) in fields {
            var values = groups.nestedContainer(keyedBy: Key.self, forKey: Key(stringValue: group.rawValue))
            for (key, value) in fields {
                switch value {
                case .text(let text): try values.encode(text, forKey: Key(stringValue: key))
                case .number(let number): try values.encode(number, forKey: Key(stringValue: key))
                case .texts(let texts): try values.encode(texts, forKey: Key(stringValue: key))
                case .numbers(let numbers): try values.encode(numbers, forKey: Key(stringValue: key))
                }
            }
        }
    }
}

/// Metadata in WebP, which libwebp's simple encoder leaves out and ImageIO doesn't write: the same EXIF and XMP as in the
/// other formats, in the chunks the container has for them.
nonisolated enum WebPMetadata {
    /// `webp`, a file as libwebp writes it, with `properties` in it; as it was when there's nothing to add or it isn't
    /// built as expected.
    static func adding(_ properties: [CFString: Any], to webp: Data, width: Int, height: Int) -> Data {
        guard !properties.isEmpty, let written = blocks(properties, width: width, height: height),
              var chunks = chunks(webp, from: 12, riff: true), !chunks.isEmpty else { return webp }
        // The extended header, saying what's in the file: made for a file of a single picture chunk, or the one it has.
        if chunks[0].name != "VP8X" {
            var header = Data([0, 0, 0, 0])
            // A lossless picture says in its own header whether it's see-through (bit 28 after its signature byte).
            if chunks[0].name == "VP8L", chunks[0].body.count > 4, chunks[0].body[chunks[0].body.startIndex + 4] & 0x10 != 0 { header[0] |= 0x10 }
            for side in [width - 1, height - 1] { header.append(contentsOf: [UInt8(side & 255), UInt8(side >> 8 & 255), UInt8(side >> 16 & 255)]) }
            chunks.insert((name: "VP8X", body: header), at: 0)
        }
        guard chunks[0].body.count >= 10 else { return webp }
        var header = Data(chunks[0].body)
        chunks.removeAll { $0.name == "EXIF" || $0.name == "XMP " }
        if let exif = written.exif { header[0] |= 0x08; chunks.append((name: "EXIF", body: exif)) }
        if let xmp = written.xmp { header[0] |= 0x04; chunks.append((name: "XMP ", body: xmp)) }
        chunks[0].body = header
        var body = Data("WEBP".utf8)
        for chunk in chunks {
            body.append(contentsOf: chunk.name.utf8)
            withUnsafeBytes(of: UInt32(chunk.body.count).littleEndian) { body.append(contentsOf: $0) }
            body.append(chunk.body)
            if chunk.body.count % 2 == 1 { body.append(0) }
        }
        var file = Data("RIFF".utf8)
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { file.append(contentsOf: $0) }
        file.append(body)
        return file
    }

    private typealias Chunk = (name: String, body: Data)

    /// The EXIF and XMP ImageIO makes of `properties`, taken out of a PNG of one pixel it wrote them to.
    private static func blocks(_ properties: [CFString: Any], width: Int, height: Int) -> (exif: Data?, xmp: Data?)? {
        let data = NSMutableData()
        guard let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, pixel, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let chunks = chunks(data as Data, from: 8, riff: false) else { return nil }
        let exif = chunks.first { $0.name == "eXIf" }.map { sized(Data($0.body), width: width, height: height) }
        // "XML:com.adobe.xmp", then a compression flag and method, and two empty names, each ended by a zero.
        let start = Data("XML:com.adobe.xmp\0\0\0\0\0".utf8)
        let xmp = chunks.first { $0.name == "iTXt" && $0.body.starts(with: start) }.map { Data($0.body.dropFirst(start.count)) }
        return exif == nil && xmp == nil ? nil : (exif, xmp)
    }

    /// WebP's chunks (RIFF: the name, then the length, low byte first, and evened out), or PNG's (the length, high byte
    /// first, then the name, and a checksum after).
    private static func chunks(_ data: Data, from start: Int, riff: Bool) -> [Chunk]? {
        var found: [Chunk] = [], offset = start
        while offset + 8 <= data.count {
            let first = data.startIndex + offset
            let count = data[(first + (riff ? 4 : 0))..<(first + (riff ? 8 : 4))]
            let length = (riff ? count.reversed() : Array(count)).reduce(0) { $0 << 8 | Int($1) }
            guard offset + 8 + length <= data.count,
                  let name = String(data: data[(first + (riff ? 0 : 4))..<(first + (riff ? 4 : 8))], encoding: .ascii) else { return nil }
            found.append((name, data[(first + 8)..<(first + 8 + length)]))
            offset += 8 + length + (riff ? length % 2 : 4)
        }
        return found
    }

    /// `exif` with the picture's size in place of the one pixel's it was written with.
    private static func sized(_ exif: Data, width: Int, height: Int) -> Data {
        var exif = exif
        let big = exif.starts(with: Data("MM".utf8))
        func number(_ offset: Int, _ bytes: Int) -> Int? {
            guard offset >= 0, offset + bytes <= exif.count else { return nil }
            let read = exif[offset..<(offset + bytes)]
            return (big ? Array(read) : read.reversed()).reduce(0) { $0 << 8 | Int($1) }
        }
        func entry(_ tag: Int, in directory: Int) -> Int? {
            guard let count = number(directory, 2) else { return nil }
            return (0..<count).map { directory + 2 + $0 * 12 }.first { number($0, 2) == tag }
        }
        guard let main = number(4, 4), let pointer = entry(0x8769, in: main), let details = number(pointer + 8, 4) else { return exif }
        for (tag, side) in [(0xA002, width), (0xA003, height)] {
            guard let entry = entry(tag, in: details), let kind = number(entry + 2, 2), kind == 3 || kind == 4, entry + 12 <= exif.count else { continue }
            // Written as a long whatever it was, which holds any side.
            let long = withUnsafeBytes(of: big ? UInt32(side).bigEndian : UInt32(side).littleEndian) { Array($0) }
            let type: [UInt8] = big ? [0, 4] : [4, 0]
            exif.replaceSubrange((entry + 2)..<(entry + 4), with: type)
            exif.replaceSubrange((entry + 8)..<(entry + 12), with: long)
        }
        return exif
    }
}
