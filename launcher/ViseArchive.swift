// ViseArchive.swift -- unpacks the Mac disc's "NOLF Installer", an Installer
// VISE 8 self-extracting archive (MindVision). The installer itself is a
// PowerPC program macOS no longer runs; its data fork holds the whole game.
//
// The format, worked out from the disc (all big-endian, positions are in the
// data fork) and proven by the archive's own CRC-32s:
//
//   0      "SVCT", u32 @36: where the catalog is
//   48     the installer program, a PEF container (see `readTable`)
//   ...    the packed files
//   catalog  "CVCT", 0x64 bytes of header, then a packed stream of records:
//     "DVCT" folder: id @1c, parent @20, name length @50 (byte), name @a0
//     "FVCT" file:   packed/plain size of the data fork @44/@48 and of the
//                    resource fork @4c/@50, CRC-32 @54, folder @58, position
//                    @64, offset in a shared block @68, name length @7a, name @c6
//     "PACK" ends the list (the install packages follow).
//
//   Small files share one packed block: same position, each at its offset. A
//   file's resource fork follows its data fork. The CRC is over both.
//
//   PACKED means raw deflate with every pair of bytes swapped, and -- for the
//   files, not the catalog -- every byte replaced through a table. Deflate's
//   stored blocks are aligned to 2 bytes instead of 1, which zlib does not
//   know, so those are copied here (`Unpacker`).

import Foundation
import zlib

final class ViseArchive {
    struct Item {
        let path: [String]
        let size: Int
        fileprivate let position, packed, offset, packedRsrc, sizeRsrc: Int
        fileprivate let crc: UInt32
        fileprivate var shared = false
    }

    private(set) var items: [Item] = []         // in the order they lie in the archive
    private let source: ByteSource
    private let table: [UInt8]
    private var block: (position: Int, bytes: [UInt8]) = (-1, [])       // the last shared one

    static func recognises(_ s: ByteSource) -> Bool {
        s.size > 4096 && ((try? s.bytes(at: 0, count: 4))?.has("SVCT", at: 0) ?? false)
    }

    init(_ source: ByteSource) throws {
        self.source = source
        table = try Self.readTable(source)
        let start = try source.bytes(at: 0, count: 40).be32(36), at = start + 0x64
        guard at < source.size, try source.bytes(at: start, count: 4).has("CVCT", at: 0) else { throw Self.damaged }
        var catalog: [UInt8] = []
        let identity = [UInt8](0...255)
        try Unpacker(source, at: at, count: source.size - at, table: identity).run {
            guard catalog.count + $0.count <= 64 << 20 else { throw Self.damaged }
            catalog.append(contentsOf: $0)
        }
        try readCatalog(catalog)
    }

    static let damaged = ImportError("The installer on the disc could not be read. The image may be damaged.")

    private func readCatalog(_ c: [UInt8]) throws {
        var folders: [Int: (parent: Int, name: String)] = [:]
        var files: [(folder: Int, name: String, item: Item)] = []
        var o = 0
        while o + 0xc6 <= c.count {
            if c.has("DVCT", at: o) {
                let n = Int(c[o + 0x50])
                folders[try c.be32(o + 0x1c)] = (try c.be32(o + 0x20), try c.macText(o + 0xa0, n))
                o += 0xa0 + n
            } else if c.has("FVCT", at: o) {
                let n = Int(c[o + 0x7a])
                files.append((try c.be32(o + 0x58), try c.macText(o + 0xc6, n),
                              Item(path: [], size: try c.be32(o + 0x48),
                                   position: try c.be32(o + 0x64), packed: try c.be32(o + 0x44), offset: try c.be32(o + 0x68),
                                   packedRsrc: try c.be32(o + 0x4c), sizeRsrc: try c.be32(o + 0x50),
                                   crc: UInt32(truncatingIfNeeded: try c.be32(o + 0x54)))))
                o += 0xc6 + n
            } else {
                // Anything else would be a damaged list, with files missing.
                guard c.has("PACK", at: o) else { throw Self.damaged }
                break
            }
        }
        var uses: [Int: Int] = [:]
        for f in files where f.item.packed > 0 { uses[f.item.position, default: 0] += 1 }
        items = files.map { f in
            var path = [f.name], at = f.folder
            while let d = folders[at], path.count < 64 { path.insert(d.name, at: 0); at = d.parent }
            let i = f.item
            return Item(path: path, size: i.size, position: i.position, packed: i.packed, offset: i.offset,
                        packedRsrc: i.packedRsrc, sizeRsrc: i.sizeRsrc, crc: i.crc, shared: uses[i.position, default: 0] > 1)
        }.sorted { ($0.position, $0.offset) < ($1.position, $1.offset) }
        guard !items.isEmpty else { throw Self.damaged }
    }

    /// Writes one file and checks it against the archive's CRC-32.
    func extract(_ f: Item, to url: URL, tick: (Int) throws -> Void) throws {
        let out = try OutputFile(url)
        defer { try? out.close() }
        guard f.packed > 0 else { return }

        if f.shared {
            if block.position != f.position {
                var b: [UInt8] = []
                try Unpacker(source, at: f.position, count: f.packed, table: table).run {
                    guard b.count + $0.count <= 256 << 20 else { throw Self.damaged }
                    b.append(contentsOf: $0)
                }
                block = (f.position, b)
            }
            let data = try block.bytes.slice(f.offset, f.size)
            var crc = Self.crc(0, data)
            if crc != f.crc, f.sizeRsrc > 0 { crc = Self.crc(crc, try block.bytes.slice(f.offset + f.size, f.sizeRsrc)) }
            guard crc == f.crc else { throw Self.damaged }
            try data.withUnsafeBytes { try out.write($0) }
            try tick(data.count)
            return
        }

        var crc: UInt = 0, n = 0
        try Unpacker(source, at: f.position, count: f.packed, table: table).run {
            crc = crc32_z(crc, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
            n += $0.count
            guard n <= f.size else { throw Self.damaged }
            try out.write($0)
            try tick($0.count)
        }
        if crc != UInt(f.crc), f.packedRsrc > 0 {
            try Unpacker(source, at: f.position + f.packed, count: f.packedRsrc, table: table).run {
                crc = crc32_z(crc, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
            }
        }
        guard n == f.size, crc == UInt(f.crc) else { throw Self.damaged }
    }

    private static func crc(_ start: UInt32, _ b: [UInt8]) -> UInt32 {
        b.withUnsafeBufferPointer { UInt32(truncatingIfNeeded: crc32_z(UInt(start), $0.baseAddress, $0.count)) }
    }

    // MARK: - the byte table

    /// The table is not known in advance: it is taken from the installer
    /// program on the disc, which carries it to unpack itself. The program is a
    /// PEF container (Mac OS Runtime Architectures, chapter 8); the table is in
    /// its initialised data: 256 bytes, each value once, starting like this:
    private static let tableStart: [UInt8] = [0x6a, 0xb7, 0x36, 0xec, 0x15, 0xd9, 0xc8, 0x73]

    private static func readTable(_ s: ByteSource) throws -> [UInt8] {
        let pef = 48
        let h = try s.bytes(at: pef, count: 40)
        guard h.has("Joy!peffpwpc", at: 0) else { throw damaged }
        for i in 0..<min(try h.be16(32), 32) {
            let sec = try s.bytes(at: pef + 40 + 28 * i, count: 28)
            let packed = try sec.be32(16), at = pef + (try sec.be32(20))
            guard sec[24] == 2, packed <= 16 << 20 else { continue }        // pattern-initialised data
            let d = try unpackPattern(try s.bytes(at: at, count: packed), limit: min(try sec.be32(12), 16 << 20))
            var o = 0
            while o + 256 <= d.count {
                if d[o] == tableStart[0], d[o..<(o + 8)].elementsEqual(tableStart) {
                    let t = Array(d[o..<(o + 256)])
                    if Set(t).count == 256 { return t }
                }
                o += 1
            }
        }
        throw ImportError("This is an installer of a kind the importer does not know.")
    }

    /// PEF's packed data section: runs of zeros, literals and repeats.
    private static func unpackPattern(_ b: [UInt8], limit: Int) throws -> [UInt8] {
        var out: [UInt8] = [], i = 0
        func argument() throws -> Int {
            var v = 0
            for _ in 0..<5 {
                guard i < b.count else { throw damaged }
                let c = b[i]; i += 1
                v = v << 7 | Int(c & 0x7f)
                if c & 0x80 == 0 { return v }
            }
            throw damaged
        }
        func zeros(_ n: Int) throws {
            guard n <= limit - out.count else { throw damaged }
            out.append(contentsOf: repeatElement(0, count: n))
        }
        func copy(_ from: Int, _ n: Int) throws {
            guard n <= b.count - from, n <= limit - out.count else { throw damaged }
            out.append(contentsOf: b[from..<(from + n)])
        }
        while i < b.count {
            let op = b[i] >> 5
            var n = Int(b[i] & 31)
            i += 1
            if n == 0 { n = try argument() }
            switch op {
            case 0: try zeros(n)
            case 1: try copy(i, n); i += n
            case 2:
                let times = try argument() + 1
                let from = i
                try copy(from, n); i += n
                if n > 0 { for _ in 1..<max(times, 1) { try copy(from, n) } }
            case 3, 4:
                let custom = try argument(), times = try argument(), from = i
                if op == 3 { guard n <= b.count - i else { throw damaged }; i += n }
                if n > 0 || custom > 0 {
                    for _ in 0..<times {
                        if op == 3 { try copy(from, n) } else { try zeros(n) }
                        try copy(i, custom); i += custom
                    }
                    if op == 3 { try copy(from, n) } else { try zeros(n) }
                }
            default: throw damaged
            }
        }
        return out
    }
}

/// One packed stream, decoded a piece at a time (NOLF.REZ alone is 310 MB
/// packed). Swap, substitute, inflate; stops at each deflate block to look
/// whether the next is a stored one, which it copies itself.
private final class Unpacker {
    private let source: ByteSource
    private let start, count, length: Int       // length: count, rounded up to a pair
    private let table: [UInt8]
    private var buffer: [UInt8] = []            // plain deflate bytes from `at`
    private var at = 0

    init(_ source: ByteSource, at start: Int, count: Int, table: [UInt8]) {
        self.source = source; self.start = start; self.count = count; self.table = table
        length = (count + 1) & ~1
    }

    /// Makes `p` available in the buffer.
    private func load(_ p: Int) throws {
        if p >= at && p < at + buffer.count { return }
        guard p >= 0, p < length else { throw ViseArchive.damaged }
        at = max(0, p - 16) & ~1
        let n = min(1 << 20, length - at), real = min(n, count - at)
        var raw = try source.bytes(at: start + at, count: real)
        if real < n { raw.append(0) }
        raw.withUnsafeMutableBufferPointer { b in
            table.withUnsafeBufferPointer { t in
                var i = 0
                while i < n { let x = b[i]; b[i] = t[Int(b[i + 1])]; b[i + 1] = t[Int(x)]; i += 2 }
            }
        }
        buffer = raw
    }
    private func byte(_ p: Int) throws -> Int { try load(p); return Int(buffer[p - at]) }
    private func bit(_ p: Int) throws -> Int { try byte(p >> 3) >> (p & 7) & 1 }

    func run(_ sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        var z = z_stream()
        guard inflateInit2_(&z, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw ViseArchive.damaged }
        defer { inflateEnd(&z) }
        var out = [UInt8](repeating: 0, count: 1 << 18)
        var pos = 0                             // the next byte zlib has not taken
        while true {
            // At a block's start: zlib may have taken a byte it has bits left of.
            let bits = pos * 8 - Int(z.data_type & 7)
            let last = try bit(bits) == 1
            let type = try bit(bits + 1) | bit(bits + 2) << 1

            if type == 0 {
                var p = (bits + 3 + 15) / 16 * 2
                let n = try byte(p) | byte(p + 1) << 8, inverse = try byte(p + 2) | byte(p + 3) << 8
                guard n ^ inverse == 0xffff, p + 4 + n <= length else { throw ViseArchive.damaged }
                p += 4
                var stored: [UInt8] = []
                stored.reserveCapacity(n)
                while stored.count < n {
                    let q = p + stored.count
                    try load(q)
                    stored.append(contentsOf: buffer[(q - at)..<min(buffer.count, q - at + n - stored.count)])
                }
                try stored.withUnsafeBytes { try sink($0) }
                if last { return }
                // The next blocks may refer back into what was copied here.
                var history = [UInt8](repeating: 0, count: 32768), have: UInt32 = 0
                guard inflateGetDictionary(&z, &history, &have) == Z_OK else { throw ViseArchive.damaged }
                history = Array((history[0..<Int(have)] + stored).suffix(32768))
                guard inflateReset(&z) == Z_OK,
                      history.isEmpty || inflateSetDictionary(&z, history, UInt32(history.count)) == Z_OK else { throw ViseArchive.damaged }
                z.data_type = 0
                pos = (p + n + 1) & ~1
                continue
            }

            // One compressed block.
            while true {
                try load(pos)
                var status: Int32 = 0, got = 0
                let from = pos - at, have = buffer.count - from
                buffer.withUnsafeMutableBufferPointer { b in
                    out.withUnsafeMutableBufferPointer { o in
                        z.next_in = b.baseAddress! + from
                        z.avail_in = UInt32(have)
                        z.next_out = o.baseAddress!
                        z.avail_out = UInt32(o.count)
                        status = inflate(&z, Z_BLOCK)
                        got = o.count - Int(z.avail_out)
                    }
                }
                let used = have - Int(z.avail_in)
                pos += used
                guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR,
                      used > 0 || got > 0 || status != Z_BUF_ERROR else { throw ViseArchive.damaged }
                if got > 0 { try out.withUnsafeBytes { try sink(UnsafeRawBufferPointer(rebasing: $0[0..<got])) } }
                if status == Z_STREAM_END { return }
                if z.data_type & 128 != 0 { break }
            }
            if last { return }
        }
    }
}
