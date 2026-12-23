import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Photoshop files whose numbers and nesting no program writes: each opens without the part that can't be read, or is
/// refused, and the app goes on.
struct PSDDamagedFileTests {
    /// `block`, a type layer's, with its text engine's dictionary changed.
    private func changing(_ block: Data, _ text: String, to other: String) throws -> Data {
        let start = try #require(block.firstRange(of: Data("tdta".utf8))).upperBound
        let length = block[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
        let engine = try #require(String(data: block[start + 4..<start + 4 + length], encoding: .utf8))
        #expect(engine.contains(text))
        let changed = Data(engine.replacingOccurrences(of: text, with: other).utf8)
        return block[..<start] + bigEndian(UInt32(changed.count)) + changed + block[(start + 4 + length)...]
    }

    private func bigEndian(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    @Test(arguments: ["99999999999999999999999", "-99999999999999999999999", "9223372036854775807", "1e999", "7"])
    func textNumbersNoIntHolds(number: String) throws {
        let block = PSDFixture.tySh(text: "Hello")
        #expect(PSDText.parse(extra: ["TySh": block])?.style.alignment == .left)
        let font = try #require(PSDText.parse(extra: ["TySh": try changing(block, "/Font 0", to: "/Font \(number)")]))
        #expect(font.style.content == "Hello" && font.style.fontSize == 24)
        let aligned = try #require(PSDText.parse(extra: ["TySh": try changing(block, "/Justification 0", to: "/Justification \(number)")]))
        #expect(aligned.style.content == "Hello" && aligned.style.alignment == .left)
        #expect(aligned.notes == [PSDText.justifyNote])
    }

    @Test func textNestedTooDeep() throws {
        let block = PSDFixture.tySh(text: "Hello", font: "Menlo", fontSize: 31)
        func font(under open: String, _ close: String, _ count: Int) throws -> CGFloat? {
            let deep = String(repeating: open, count: count) + "1 " + String(repeating: close, count: count)
            let source = try #require(PSDText.parse(extra: ["TySh": try changing(block, "/ResourceDict", to: "/Deep \(deep)/ResourceDict")]))
            #expect(source.style.content == "Hello")
            return source.style.fontSize
        }
        for (open, close) in [("[ ", "] "), ("<< /A ", ">> ")] {
            #expect(try font(under: open, close, 40) == 31, "deeper than Photoshop goes, and read")
            #expect(try font(under: open, close, 13_000) != 31, "the text without its style")
        }
    }

    /// Lists in lists, in the settings of a layer's effects and in an artboard's.
    @Test func settingsNestedTooDeep() {
        var block = bigEndian(UInt32(16)) + bigEndian(UInt32(0)) + bigEndian(UInt32(0)) + Data("null".utf8)
        block += bigEndian(UInt32(1)) + bigEndian(UInt32(0)) + Data("Deep".utf8)
        for _ in 0..<100_000 { block += Data("VlLs".utf8) + bigEndian(UInt32(1)) }
        #expect(PSDEffects.parse(extra: ["lfx2": bigEndian(UInt32(0)) + block], fill: 255, globalAngle: 0) == nil)
        #expect(PSDText.artboard(extra: ["artb": block]) == nil)
    }

    @Test func artboardLargerThanAnyCanvas() {
        for side in [30_001, 1e19, 1e300] {
            var board = PSDRecord(id: UUID(), name: "Board")
            board.isGroup = true
            board.artboard = CGRect(x: 0, y: 0, width: 100, height: side)
            #expect(PSDDocument(width: 100, height: 100, resolution: 72, layers: [board]).artboards()?.isEmpty == true)
        }
    }

    /// A PSB's lengths take 64 bits: the layers' as a whole, and each channel's.
    @Test @MainActor func lengthsPastTheEndOfTheFile() throws {
        let context = try BrushRaster.context(width: 8, height: 8, mask: false)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage())
        var record = PSDRecord(id: UUID(), name: "Red")
        record.image = image
        record.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        let file = try PSDFixture.data(PSDDocument(width: 8, height: 8, resolution: 72, layers: [record]), composite: image, largeDocument: true)
        #expect(try PSDReader.read(file).layers.count == 1)
        // The header, no color table, the resources; then the layers' length, their own, how many there are, the first
        // one's rectangle and how many channels it has, each a number and a length.
        let resources = file[30..<34].reduce(0) { $0 << 8 | Int($1) }
        let section = 34 + resources, channels = section + 8 + 8 + 2 + 16 + 2
        for at in [section, channels + 2, channels + 12] {
            for length in [UInt64(Int.max), UInt64(Int.max) - 100, UInt64.max, 1 << 39] {
                var damaged = file
                damaged.replaceSubrange(at..<at + 8, with: bigEndian(length))
                if at == section, length == 1 << 39 { continue }
                #expect(throws: (any Error).self) { try PSDReader.read(damaged) }
            }
        }
    }

    /// A layer said to be four billion pixels a side, in a few bytes.
    @Test(arguments: 0...3) func pixelsTheFileDoesNotHold(compression: Int) {
        for side in [Int(UInt32.max), 3_000_000] {
            for crop in [nil, PSDCrop(x: 0, y: 0, width: 8, height: 8)] {
                #expect(throws: (any Error).self) {
                    try PSDChannelCoder.decode(compression: compression, width: side, height: side, data: Data(count: 64), crop: crop)
                }
            }
        }
    }
}
