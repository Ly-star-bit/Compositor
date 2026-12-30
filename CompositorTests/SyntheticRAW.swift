import Foundation

/// A camera RAW made here, small enough to need no file in the project: a DNG of a gray ramp, with a camera's fields, which
/// macOS's RAW engine develops as it does a real one. `neutral` is how much red its white has, as a fraction;
/// `patches` colors the ramp in squares.
enum SyntheticRAW {
    private enum Value {
        case bytes([UInt8]), text(String), shorts([UInt16]), longs([UInt32]), fractions([(Int32, Int32)], signed: Bool)
        /// The offset of a part laid out later.
        case part(String)

        var type: UInt16 {
            switch self {
            case .bytes: 1
            case .text: 2
            case .shorts: 3
            case .longs, .part: 4
            case .fractions(_, let signed): signed ? 10 : 5
            }
        }
    }

    static func write(to url: URL, width: Int = 512, height: Int = 384, artist: String = "Zhang San",
                      neutral: (Int32, Int32) = (1, 2), patches: Bool = false) throws {
        let thumbnail = (width: 64, height: 48)
        let exif: [(UInt16, Value)] = [
            (0x829A, .fractions([(1, 125)], signed: false)), (0x829D, .fractions([(28, 10)], signed: false)), (0x8827, .shorts([400])),
            (0x9003, .text("2026:05:01 18:30:12")), (0x920A, .fractions([(85, 1)], signed: false)), (0xA434, .text("Test 85mm F1.8")),
        ]
        let raw: [(UInt16, Value)] = [
            (254, .longs([0])), (256, .longs([UInt32(width)])), (257, .longs([UInt32(height)])), (258, .shorts([16])), (259, .shorts([1])),
            (262, .shorts([32803])), (273, .part("raw pixels")), (277, .shorts([1])), (278, .longs([UInt32(height)])),
            (279, .longs([UInt32(width * height * 2)])), (284, .shorts([1])), (33421, .shorts([2, 2])), (33422, .bytes([0, 1, 1, 2])),
            (50710, .bytes([0, 1, 2])), (50711, .shorts([1])), (50714, .shorts([0])), (50717, .longs([65535])),
            (50719, .longs([0, 0])), (50720, .longs([UInt32(width), UInt32(height)])),
        ]
        let main: [(UInt16, Value)] = [
            (254, .longs([1])), (256, .longs([UInt32(thumbnail.width)])), (257, .longs([UInt32(thumbnail.height)])), (258, .shorts([8, 8, 8])),
            (259, .shorts([1])), (262, .shorts([2])), (271, .text("Canon")), (272, .text("Canon EOS 5D Mark III")), (273, .part("thumbnail")),
            (274, .shorts([1])), (277, .shorts([3])), (278, .longs([UInt32(thumbnail.height)])),
            (279, .longs([UInt32(thumbnail.width * thumbnail.height * 3)])), (284, .shorts([1])), (315, .text(artist)),
            (330, .part("raw")), (34665, .part("exif")), (50706, .bytes([1, 4, 0, 0])), (50707, .bytes([1, 1, 0, 0])),
            (50708, .text("Canon EOS 5D Mark III")),
            (50721, .fractions([(6722, 10000), (-635, 10000), (-963, 10000), (-4287, 10000), (12460, 10000), (2028, 10000),
                                (-908, 10000), (2162, 10000), (5668, 10000)], signed: true)),
            (50728, .fractions([neutral, (1, 1), (6, 10)], signed: false)), (50778, .shorts([21])),
        ]
        func length(_ entries: [(UInt16, Value)]) -> Int { 2 + 12 * entries.count + 4 }
        var parts = ["exif": 8 + length(main)]
        parts["raw"] = parts["exif"]! + length(exif)
        let values = parts["raw"]! + length(raw)
        parts["thumbnail"] = values + 1024
        parts["raw pixels"] = parts["thumbnail"]! + thumbnail.width * thumbnail.height * 3
        func little(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        var stored: [UInt8] = []
        func directory(_ entries: [(UInt16, Value)]) -> [UInt8] {
            var result = little(UInt16(entries.count))
            for (tag, value) in entries {
                let (bytes, count): ([UInt8], Int) = switch value {
                case .bytes(let bytes): (bytes, bytes.count)
                case .text(let text): (Array(text.utf8) + [0], text.utf8.count + 1)
                case .shorts(let shorts): (shorts.flatMap(little), shorts.count)
                case .longs(let longs): (longs.flatMap(little), longs.count)
                case .fractions(let fractions, _): (fractions.flatMap { little($0.0) + little($0.1) }, fractions.count)
                case .part(let name): (little(UInt32(parts[name]!)), 1)
                }
                result += little(tag) + little(value.type) + little(UInt32(count))
                if bytes.count <= 4 { result += bytes + Array(repeating: 0, count: 4 - bytes.count) } else {
                    if stored.count % 2 == 1 { stored.append(0) }
                    result += little(UInt32(values + stored.count))
                    stored += bytes
                }
            }
            return result + little(UInt32(0))
        }
        var file = Array("II".utf8) + little(UInt16(42)) + little(UInt32(8)) + directory(main) + directory(exif) + directory(raw) + stored
        file += Array(repeating: 0, count: parts["thumbnail"]! - file.count)
        file += Array(repeating: 110, count: thumbnail.width * thumbnail.height * 3)
        // How much of the ramp's light each square gives the red, green and blue photosites.
        let colors: [[Double]] = patches ? [[1, 1, 1], [0.9, 0.45, 0.3], [0.35, 0.8, 0.4], [0.3, 0.5, 0.9], [0.8, 0.75, 0.3]] : [[1, 1, 1]]
        var rows: [[UInt8]] = []
        for y in 0..<(patches ? height : 1) {
            var row: [UInt8] = []
            for x in 0..<width {
                let light = Double(8000 + 40_000 * x / width), square = (x / 32 + y / 32 * 2) % colors.count
                row += little(UInt16(light * colors[square][x % 2 + y % 2]))
            }
            rows.append(row)
        }
        for y in 0..<height { file += rows[y % rows.count] }
        try Data(file).write(to: url)
    }
}
