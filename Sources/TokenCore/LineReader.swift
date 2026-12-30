import CZstd
import Foundation

struct ReadError: Error { let message: String }

/// Streams lines from a plain or zstd-compressed file without loading it whole.
enum LineReader {
    /// Calls `body(line, isComplete)` per line. `isComplete` is false only for a final
    /// line with no newline yet, i.e. one that may still be being written.
    /// Returns the offset just past the last complete line (plain files only).
    static func read(
        path: String, from offset: UInt64, body: (UnsafeRawBufferPointer, Bool) -> Void
    ) throws -> UInt64 {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw ReadError(message: "open failed: \(path)") }
        defer { close(fd) }
        if offset > 0, lseek(fd, off_t(offset), SEEK_SET) < 0 { throw ReadError(message: "seek failed") }

        var pending = Data()
        var consumed = offset

        func feed(_ chunk: UnsafeRawBufferPointer) {
            var start = 0
            while start < chunk.count,
                let hit = memchr(chunk.baseAddress! + start, 10, chunk.count - start) {
                let end = UnsafeRawPointer(hit) - chunk.baseAddress!
                let piece = UnsafeRawBufferPointer(rebasing: chunk[start..<end])
                if pending.isEmpty {
                    body(piece, true)
                    consumed += UInt64(piece.count + 1)
                } else {
                    pending.append(contentsOf: piece)
                    pending.withUnsafeBytes { body($0, true) }
                    consumed += UInt64(pending.count + 1)
                    pending.removeAll(keepingCapacity: true)
                }
                start = end + 1
            }
            if start < chunk.count { pending.append(contentsOf: chunk[start...]) }
        }

        let size = 1 << 20
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }

        if path.hasSuffix(".zst") {
            guard let stream = ZSTD_createDStream() else { throw ReadError(message: "zstd init failed") }
            defer { ZSTD_freeDStream(stream) }
            // Codex may use long-distance matching; allow the largest window.
            _ = ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, 31)
            let out = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
            defer { out.deallocate() }
            var status = 0
            while true {
                let n = Darwin.read(fd, buffer.baseAddress, size)
                if n < 0 { throw ReadError(message: "read failed: \(path)") }
                if n == 0 { break }
                var input = ZSTD_inBuffer(src: buffer.baseAddress, size: n, pos: 0)
                var outputFull = false
                while input.pos < input.size || outputFull {
                    var output = ZSTD_outBuffer(dst: out.baseAddress, size: size, pos: 0)
                    status = ZSTD_decompressStream(stream, &output, &input)
                    if ZSTD_isError(status) != 0 {
                        throw ReadError(message: "zstd: \(String(cString: ZSTD_getErrorName(status)))")
                    }
                    outputFull = output.pos == output.size
                    feed(UnsafeRawBufferPointer(rebasing: out[0..<output.pos]))
                }
            }
            if status != 0 { throw ReadError(message: "truncated zstd file: \(path)") }
        } else {
            while true {
                let n = Darwin.read(fd, buffer.baseAddress, size)
                if n < 0 { throw ReadError(message: "read failed: \(path)") }
                if n == 0 { break }
                feed(UnsafeRawBufferPointer(rebasing: buffer[0..<n]))
            }
        }
        if !pending.isEmpty { pending.withUnsafeBytes { body($0, false) } }
        return consumed
    }
}

extension UnsafeRawBufferPointer {
    func contains(_ needle: StaticString) -> Bool {
        guard let base = baseAddress else { return false }
        return memmem(base, count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
    }
}
