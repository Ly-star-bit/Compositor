import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// A `.psd` holds 2 GB. More is refused before anything is written, by the same sums that give the file its lengths; no such
/// file is made here, only counted.
@MainActor struct PSDSizeTests {
    private func document(sixteenBit: Bool, seed: Int) throws -> (snapshot: ProjectSnapshot, composite: CGImage) {
        let width = 60 + seed * 37 % 90, height = 40 + seed * 53 % 70
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        for index in 0..<(1 + seed % 4) {
            let w = 5 + (seed * 11 + index * 17) % 80, h = 5 + (seed * 7 + index * 29) % 60
            let context = try BrushRaster.context(width: w, height: h, mask: false), pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            for p in 0..<w * h { for c in 0..<4 { pixels[p * 4 + c] = c == 3 ? 255 : UInt8((p * (seed + c) / (index + 2)) & 255) } }
            let image = try #require(context.makeImage())
            session.insert(ImportedImage(image: image, thumbnail: image, name: "Layer \(index)"))
            if index == 1 { session.addLayerMask() }
        }
        if sixteenBit { session.convertLayers(toSixteenBit: true) }
        if seed % 2 == 0 { session.groupSelectedLayers() }
        let snapshot = try #require(session.projectSnapshot())
        return (snapshot, try SnapshotCompositor.composite(snapshot, sixteenBit: sixteenBit))
    }

    private func number(_ file: Data, _ at: Int) -> Int { file[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }

    /// A limit of just what a file comes to lets it through, one byte less doesn't, and its length fields lead to its end.
    @Test(arguments: [false, true]) func whatIsCheckedIsWhatIsWritten(sixteenBit: Bool) throws {
        for seed in 1...12 {
            let (snapshot, composite) = try document(sixteenBit: sixteenBit, seed: seed)
            let file = try PSDWriter.write(snapshot, composite: composite, sixteenBit: sixteenBit)
            #expect(try PSDWriter.write(snapshot, composite: composite, sixteenBit: sixteenBit, limit: file.count) == file)
            for limit in [file.count - 1, file.count / 2, 100, 0] {
                #expect(throws: PSDWriter.TooLarge(sixteenBit: sixteenBit)) {
                    try PSDWriter.write(snapshot, composite: composite, sixteenBit: sixteenBit, limit: limit)
                }
            }
            // Header, no color table, resources, then the layers: the outer length counts the inner one and the empty mask's.
            let resources = 30, layers = resources + 4 + number(file, resources), outer = number(file, layers), inner = number(file, layers + 4)
            #expect(outer == inner + 8 && inner % 2 == 0)
            let composed = file.count - (layers + 4 + outer), least = PSDWriter.leastComposite(width: composite.width, height: composite.height, sixteenBit: sixteenBit)
            #expect(sixteenBit ? composed == least : composed >= least)
            #expect(try PSDReader.read(file).width == composite.width)
        }
    }

    /// Lengths that don't fit 32 bits come out whole, so they're compared with the limit and not with what's left of them.
    @Test func sizesPastTheFormatsFieldsAreCountedWhole() {
        #expect(PSDWriter.SectionSize(records: 1001, channels: 5 << 30).layers == 5_368_710_122)
        #expect(PSDWriter.SectionSize(records: 1000, channels: 1 << 32).section == 4_294_968_304)
        #expect(PSDWriter.maxBytes == 2_147_483_647)
        // The largest canvas there is, at 16 bits, fits flattened but for its layers.
        #expect(PSDWriter.leastComposite(width: 20_000, height: 10_000, sixteenBit: true) == 1_600_000_002)
        #expect(PSDWriter.leastComposite(width: 129, height: 10, sixteenBit: false) == 2 + 4 * 10 * (2 + 4))
    }

    /// What it says is what would help: 8 bits only where there are 16.
    @Test func theMessageSaysWhatWouldHelp() throws {
        let deep = try #require(PSDWriter.TooLarge(sixteenBit: true).errorDescription), plain = try #require(PSDWriter.TooLarge(sixteenBit: false).errorDescription)
        #expect(deep != plain && [deep, plain].allSatisfy { $0.contains("2 GB") && $0.contains("TIFF") })
        #expect(deep.contains("16") && !plain.contains("16"))
    }
}
