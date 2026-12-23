import AppKit
import CoreText

/// What a face is called besides its PostScript name, the one projects hold and the app goes by.
nonisolated struct FontFaceNames: Sendable {
    /// The name macOS's own font menus show, where the face has one in the app's language ("苹方-简 中粗体"); otherwise the
    /// PostScript name.
    let shown: String
    /// Whether that is a name in the app's language.
    let isLocalized: Bool
    /// The family's names in every language its file has them in, a line each, `folded` to be searched.
    let families: String
    /// So are all its names: the PostScript name, and the family's, the face's and the style's in every language.
    let all: String

    init(_ name: String) {
        // Asked for a face that isn't installed, CoreText answers for another.
        guard let font = NSFont(name: name, size: NSFont.systemFontSize) else {
            (shown, isLocalized, families, all) = (name, false, "", Self.folded(name))
            return
        }
        var language: Unmanaged<CFString>?
        let own = CTFontCopyLocalizedName(font, kCTFontFullNameKey, &language) as String?
        let isOwn = (language?.takeRetainedValue() as String?).map { !$0.hasPrefix("en") } ?? false
        shown = isOwn ? own ?? name : name
        isLocalized = isOwn && own != nil
        let filed = Self.filed(in: CTFontCopyTable(font, CTFontTableTag(kCTFontTableName), []) as Data? ?? Data())
        let families = Set(filed.filter { $0.isFamily }.map(\.text) + [font.familyName].compactMap { $0 })
        self.families = Self.folded(families.joined(separator: "\n"))
        all = Self.folded(families.union(filed.map(\.text)).union([name, shown]).joined(separator: "\n"))
    }

    /// Without what a search takes no notice of: case and accents. Done once, or each key typed goes over every name of
    /// every face for it.
    static func folded(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// The names in a font file's table of them: its families', styles' and faces', in each language it holds. CoreText
    /// gives them in the app's language only, and a font may be looked for by the name another one has for it.
    private static func filed(in table: Data) -> [(isFamily: Bool, text: String)] {
        let bytes = [UInt8](table)
        func number(_ offset: Int) -> Int { offset + 1 < bytes.count ? Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) : 0 }
        let strings = number(4)
        return (0..<number(2)).compactMap { index in
            let record = 6 + 12 * index
            let (platform, script, kind) = (number(record), number(record + 2), number(record + 6))
            let start = strings + number(record + 10), end = start + number(record + 8)
            // Family, style and full name, and the family and style of a family with more than four faces.
            guard [1, 2, 4, 16, 17].contains(kind), start < end, end <= bytes.count else { return nil }
            // UTF-16, but in a Macintosh record, which is in the encoding of its script.
            let encoding = platform == 1 ? CFStringEncoding(script) : CFStringBuiltInEncodings.UTF16BE.rawValue
            guard let text = bytes[start..<end].withUnsafeBufferPointer({
                CFStringCreateWithBytes(nil, $0.baseAddress, $0.count, encoding, false) as String?
            }), !text.isEmpty else { return nil }
            return (kind == 1 || kind == 16, text)
        }
    }
}

/// The faces' names, read once for the app: all of them take about a sixth of a second, so `prepare` does it in the
/// background when the Type bar first appears, ahead of the font list opening.
enum FontNames {
    private static var known: [String: FontFaceNames] = [:]

    static func of(_ face: String) -> FontFaceNames {
        if let names = known[face] { return names }
        let names = FontFaceNames(face)
        known[face] = names
        return names
    }

    static func prepare(_ faces: [String]) async -> [String: FontFaceNames] {
        let made = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: faces.map { ($0, FontFaceNames($0)) })
        }.value
        known.merge(made) { current, _ in current }
        return made
    }
}
