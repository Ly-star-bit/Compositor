import Compression
import Foundation

/// Unpacks a .zip, as the shape model comes: its files stored or deflated, read through its central directory. The
/// app is sandboxed, so it does this itself rather than run a tool for it. Every name is kept within the folder it
/// unpacks into: one that climbs out of it (`..`) or starts at the root throws.
nonisolated enum ZipArchive {
    enum Failure: Error { case malformed, unsupported, unsafePath }

    /// Unpacks `zip` into `folder`, made if it isn't there.
    static func extract(_ zip: URL, into folder: URL) throws {
        let data = try Data(contentsOf: zip, options: .alwaysMapped)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            func u16(_ at: Int) throws -> Int {
                guard at >= 0, at + 2 <= buffer.count else { throw Failure.malformed }
                return Int(buffer[at]) | Int(buffer[at + 1]) << 8
            }
            func u32(_ at: Int) throws -> Int {
                guard at >= 0, at + 4 <= buffer.count else { throw Failure.malformed }
                return Int(buffer[at]) | Int(buffer[at + 1]) << 8 | Int(buffer[at + 2]) << 16 | Int(buffer[at + 3]) << 24
            }
            // The end of the central directory: its signature, searched for back from the end past any comment.
            var end = -1
            for at in stride(from: buffer.count - 22, through: max(0, buffer.count - 22 - 65_535), by: -1) {
                if try u32(at) == 0x0605_4b50 { end = at; break }
            }
            guard end >= 0 else { throw Failure.malformed }
            let count = try u16(end + 10), directorySize = try u32(end + 12)
            var entry = try u32(end + 16)
            // Archives too big for these fields keep the real ones elsewhere (Zip64), which this doesn't read.
            guard count != 0xFFFF, entry != 0xFFFF_FFFF, entry + directorySize <= end else { throw Failure.unsupported }
            for _ in 0..<count {
                guard try u32(entry) == 0x0201_4b50 else { throw Failure.malformed }
                let flags = try u16(entry + 8), method = try u16(entry + 10)
                let packed = try u32(entry + 20), size = try u32(entry + 24)
                let nameLength = try u16(entry + 28), extraLength = try u16(entry + 30), commentLength = try u16(entry + 32)
                let header = try u32(entry + 42)
                guard entry + 46 + nameLength <= buffer.count else { throw Failure.malformed }
                let name = String(decoding: UnsafeRawBufferPointer(rebasing: buffer[(entry + 46)..<(entry + 46 + nameLength)]), as: UTF8.self)
                entry += 46 + nameLength + extraLength + commentLength
                guard flags & 1 == 0, packed != 0xFFFF_FFFF, size != 0xFFFF_FFFF, header != 0xFFFF_FFFF else { throw Failure.unsupported }
                let target = try destination(of: name, in: folder)
                if name.hasSuffix("/") {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    continue
                }
                // The file's own header, whose name and extra field may differ in length from the directory's.
                guard try u32(header) == 0x0403_4b50 else { throw Failure.malformed }
                let start = header + 30 + (try u16(header + 26)) + (try u16(header + 28))
                guard start >= 0, start + packed <= buffer.count else { throw Failure.malformed }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let packedBytes = UnsafeRawBufferPointer(rebasing: buffer[start..<(start + packed)])
                switch method {
                case 0:
                    guard packed == size else { throw Failure.malformed }
                    try Data(packedBytes).write(to: target)
                case 8:
                    try inflate(packedBytes, size: size, to: target)
                default:
                    throw Failure.unsupported
                }
            }
        }
    }

    /// Where `name` unpacks to within `folder`; a name that would land outside it throws.
    static func destination(of name: String, in folder: URL) throws -> URL {
        let parts = name.split(separator: "/", omittingEmptySubsequences: true)
        guard !name.hasPrefix("/"), !name.contains("\\"), !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." })
        else { throw Failure.unsafePath }
        return parts.reduce(folder) { $0.appendingPathComponent(String($1)) }
    }

    /// Deflated `packed` (raw, as zip keeps it), `size` bytes once inflated, written to `target` a piece at a time.
    private static func inflate(_ packed: UnsafeRawBufferPointer, size: Int, to target: URL) throws {
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw Failure.malformed }
        let file = try FileHandle(forWritingTo: target)
        defer { try? file.close() }
        let chunk = 1 << 20
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { output.deallocate() }
        var stream = compression_stream(dst_ptr: output, dst_size: chunk, src_ptr: output, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure.malformed
        }
        defer { compression_stream_destroy(&stream) }
        stream.src_ptr = packed.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(output)
        stream.src_size = packed.count
        var written = 0
        while true {
            stream.dst_ptr = output
            stream.dst_size = chunk
            let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            guard status != COMPRESSION_STATUS_ERROR else { throw Failure.malformed }
            let made = chunk - stream.dst_size
            if made > 0 {
                try file.write(contentsOf: Data(bytesNoCopy: output, count: made, deallocator: .none))
                written += made
            }
            if status == COMPRESSION_STATUS_END { break }
            // Nothing more in, and nothing more out: the data stopped short of its end.
            if made == 0, stream.src_size == 0 { throw Failure.malformed }
        }
        guard written == size else { throw Failure.malformed }
    }
}
