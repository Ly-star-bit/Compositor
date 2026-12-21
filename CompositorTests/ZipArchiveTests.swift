import Compression
import Foundation
import Testing
@testable import Compositor

/// The .zip reader the shape model is unpacked with: stored and deflated files, folders, and names kept within the
/// folder it unpacks into.
struct ZipArchiveTests {
    /// A .zip of `entries` (name, contents, deflated?), as a tool would write it: each file's header and data, then the
    /// central directory, then its end.
    private func zip(_ entries: [(name: String, contents: Data, deflate: Bool)]) -> Data {
        var body = Data(), directory = Data()
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)]) }
        func le32(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)]) }
        for entry in entries {
            var packed = entry.contents
            if entry.deflate {
                var out = [UInt8](repeating: 0, count: entry.contents.count + 1024)
                let size = entry.contents.withUnsafeBytes {
                    compression_encode_buffer(&out, out.count, $0.bindMemory(to: UInt8.self).baseAddress!, entry.contents.count, nil, COMPRESSION_ZLIB)
                }
                packed = Data(out.prefix(size))
            }
            let name = Data(entry.name.utf8), offset = body.count, method = entry.deflate ? 8 : 0
            // The file's own header: version, flags, method, time, date, check, sizes, name and extra lengths.
            for piece in [le32(0x0403_4b50), le16(20), le16(0), le16(method), le16(0), le16(0), le32(0),
                          le32(packed.count), le32(entry.contents.count), le16(name.count), le16(0), name, packed] { body.append(piece) }
            // Its line in the directory: as above, then comment length, disk, attributes, and where its header is.
            for piece in [le32(0x0201_4b50), le16(20), le16(20), le16(0), le16(method), le16(0), le16(0), le32(0),
                          le32(packed.count), le32(entry.contents.count), le16(name.count), le16(0), le16(0), le16(0), le16(0),
                          le32(0), le32(offset), name] { directory.append(piece) }
        }
        var end = Data()
        for piece in [le32(0x0605_4b50), le16(0), le16(0), le16(entries.count), le16(entries.count),
                      le32(directory.count), le32(body.count), le16(0)] { end.append(piece) }
        var whole = body
        whole.append(directory)
        whole.append(end)
        return whole
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func storedAndDeflatedFilesComeOutAsTheyWent() throws {
        let work = folder()
        defer { try? FileManager.default.removeItem(at: work) }
        let text = Data("Manifest".utf8)
        // Large and repetitive enough to deflate over several of the reader's pieces.
        let weights = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 % 251) })
        let archive = work.appendingPathComponent("model.zip")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try zip([("Model.mlpackage/", Data(), false), ("Model.mlpackage/Manifest.json", text, false),
                 ("Model.mlpackage/Data/weights/weight.bin", weights, true)]).write(to: archive)
        let out = work.appendingPathComponent("out", isDirectory: true)
        try ZipArchive.extract(archive, into: out)
        #expect(try Data(contentsOf: out.appendingPathComponent("Model.mlpackage/Manifest.json")) == text)
        #expect(try Data(contentsOf: out.appendingPathComponent("Model.mlpackage/Data/weights/weight.bin")) == weights)
    }

    @Test func aNameThatClimbsOutIsRefused() throws {
        let work = folder()
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        for name in ["../escaped.txt", "/etc/escaped.txt", "a/../../escaped.txt"] {
            let archive = work.appendingPathComponent("bad.zip")
            try zip([(name, Data("no".utf8), false)]).write(to: archive)
            #expect(throws: ZipArchive.Failure.self) { try ZipArchive.extract(archive, into: work.appendingPathComponent("out")) }
        }
        #expect(!FileManager.default.fileExists(atPath: work.appendingPathComponent("escaped.txt").path))
    }

    @Test func somethingThatIsNotAZipIsRefused() throws {
        let work = folder()
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let archive = work.appendingPathComponent("not.zip")
        try Data("not a zip at all, nowhere near".utf8).write(to: archive)
        #expect(throws: ZipArchive.Failure.self) { try ZipArchive.extract(archive, into: work.appendingPathComponent("out")) }
    }
}
