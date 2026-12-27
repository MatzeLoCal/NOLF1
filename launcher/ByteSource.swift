// ByteSource.swift -- random access to bytes, wherever they are: a file, a
// file inside a disc image (HFSVolume.swift), a part of either. Everything the
// importer reads comes from a disc of unknown origin, so every read is bounded
// and a short one is an error, never a crash.

import Foundation

struct ImportError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

protocol ByteSource: AnyObject {
    var size: Int { get }
    /// Fills `buffer` from `offset`; throws when the range is not all there.
    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws
}

extension ByteSource {
    func bytes(at offset: Int, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            throw ImportError("The disc's data ends too early. The image may be incomplete.")
        }
        var b = [UInt8](repeating: 0, count: count)
        try b.withUnsafeMutableBytes { try read(at: offset, into: $0) }
        return b
    }

    /// Copies everything to `url`, telling `tick` how many bytes each step took.
    func copy(to url: URL, tick: (Int) throws -> Void) throws {
        let out = try OutputFile(url)
        var at = 0
        while at < size {
            let n = min(4 << 20, size - at)
            let b = try bytes(at: at, count: n)
            try b.withUnsafeBytes { try out.write($0) }
            at += n
            try tick(n)
        }
        try out.close()
    }
}

final class FileSource: ByteSource {
    let size: Int
    private let fd: Int32

    init(_ url: URL) throws {
        fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw ImportError("\(url.lastPathComponent) could not be opened: \(String(cString: strerror(errno)))") }
        size = Int(lseek(fd, 0, SEEK_END))
    }
    deinit { if fd >= 0 { close(fd) } }

    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws {
        var done = 0
        while done < buffer.count {
            let n = pread(fd, buffer.baseAddress! + done, buffer.count - done, off_t(offset + done))
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else {
                throw ImportError(n < 0 ? "Reading the disc failed: \(String(cString: strerror(errno)))"
                                        : "The disc's data ends too early. The image may be incomplete.")
            }
            done += n
        }
    }
}

/// A file being written; a write that fails (disk full) throws.
final class OutputFile {
    private var fd: Int32
    init(_ url: URL) throws {
        fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw ImportError("\(url.lastPathComponent) could not be written: \(String(cString: strerror(errno)))") }
    }
    deinit { if fd >= 0 { Darwin.close(fd) } }

    func write(_ b: UnsafeRawBufferPointer) throws {
        var done = 0
        while done < b.count {
            let n = Darwin.write(fd, b.baseAddress! + done, b.count - done)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw ImportError("Writing the game data failed: \(String(cString: strerror(errno)))") }
            done += n
        }
    }
    func close() throws {
        let r = Darwin.close(fd)
        fd = -1
        guard r == 0 else { throw ImportError("Writing the game data failed: \(String(cString: strerror(errno)))") }
    }
}

/// Bounded number reading; out of range is an error.
extension Array where Element == UInt8 {
    func be16(_ o: Int) throws -> Int {
        guard o >= 0, o + 2 <= count else { throw ImportError("The disc's file system is damaged.") }
        return Int(self[o]) << 8 | Int(self[o + 1])
    }
    func be32(_ o: Int) throws -> Int { try be16(o) << 16 | be16(o + 2) }
    func le32(_ o: Int) throws -> Int {
        guard o >= 0, o + 4 <= count else { throw ImportError("A game archive is damaged.") }
        return Int(self[o]) | Int(self[o + 1]) << 8 | Int(self[o + 2]) << 16 | Int(self[o + 3]) << 24
    }
    func slice(_ o: Int, _ n: Int) throws -> [UInt8] {
        guard o >= 0, n >= 0, o <= count, n <= count - o else { throw ImportError("The disc's data is damaged.") }
        return Array(self[o..<(o + n)])
    }
    func macText(_ o: Int, _ n: Int) throws -> String {
        String(data: Data(try slice(o, n)), encoding: .macOSRoman) ?? ""
    }
    func has(_ tag: String, at o: Int) -> Bool {
        o >= 0 && o + tag.utf8.count <= count && self[o..<(o + tag.utf8.count)].elementsEqual(tag.utf8)
    }
}
