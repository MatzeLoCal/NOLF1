// HFSVolume.swift -- reads plain HFS ("Mac OS Standard"), the file system of
// the 2001 Mac disc. macOS dropped it (10.15), so an image of that disc does
// not mount any more, and hdiutil says "no mountable file systems".
//
// Read-only, data forks only, and only what is needed to list the files and
// read them: the partition map, the master directory block, and the catalog and
// extents B-trees. Format: Inside Macintosh: Files, chapter 2. HFS+ is not
// handled here; macOS mounts that itself.

import Foundation

final class HFSVolume {
    struct Item {
        let path: [String]
        let size: Int
        fileprivate let id: Int
        fileprivate let extents: [(start: Int, count: Int)]
    }

    private(set) var name = ""
    private(set) var items: [Item] = []
    private let source: ByteSource
    private var firstBlock = 0      // byte offset of allocation block 0
    private var blockSize = 0
    private var overflow: [Int: [(at: Int, extents: [(start: Int, count: Int)])]] = [:]

    /// nil when there is no plain HFS volume in there.
    init?(_ source: ByteSource) throws {
        self.source = source
        guard source.size >= 4096 else { return nil }
        var base = 0
        let map = try source.bytes(at: 512, count: 512)
        if map.has("PM", at: 0) {
            let n = min(try map.be32(4), 64)
            for i in 0..<n {
                guard 512 * (i + 2) <= source.size else { break }
                let p = try source.bytes(at: 512 * (i + 1), count: 512)
                if p.has("PM", at: 0), p.has("Apple_HFS\0", at: 48) { base = 512 * (try p.be32(8)); break }
            }
        }
        guard base + 1536 <= source.size else { return nil }
        let m = try source.bytes(at: base + 1024, count: 512)
        // "H+" at 124: only a wrapper around an HFS+ volume.
        guard m.has("BD", at: 0), !m.has("H+", at: 124) else { return nil }

        blockSize = try m.be32(20)
        firstBlock = base + 512 * (try m.be16(28))
        guard blockSize >= 512, blockSize % 512 == 0, blockSize < 1 << 28 else { return nil }
        name = try m.macText(37, min(Int(m[36]), 27))

        let extentsTree = try readAll(size: try m.be32(130), Self.extents(m, 134), id: 3)
        try leaves(extentsTree) { key, r, data in
            guard try r.be16(key) >> 8 >= 7, r[key + 1] == 0 else { return }       // data forks
            overflow[try r.be32(key + 2), default: []].append((try r.be16(key + 6), try Self.extents(r, data)))
        }

        var folders: [Int: (parent: Int, name: String)] = [:]
        var found: [(parent: Int, name: String, size: Int, id: Int, extents: [(start: Int, count: Int)])] = []
        let catalog = try readAll(size: try m.be32(146), Self.extents(m, 150), id: 4)
        try leaves(catalog) { key, r, data in
            guard try r.be16(key) >> 8 >= 6, data < r.count else { return }
            let parent = try r.be32(key + 2)
            let name = try r.macText(key + 7, Int(try r.slice(key + 6, 1)[0]))
            switch r[data] {
            case 1: folders[try r.be32(data + 6)] = (parent, name)
            case 2: found.append((parent, name, try r.be32(data + 26), try r.be32(data + 20), try Self.extents(r, data + 74)))
            default: break
            }
        }
        for f in found {
            var path = [f.name], at = f.parent
            while at > 2, let d = folders[at], path.count < 64 { path.insert(d.name, at: 0); at = d.parent }
            items.append(Item(path: path, size: f.size, id: f.id, extents: f.extents))
        }
    }

    func open(_ item: Item) throws -> ByteSource {
        Fork(source, size: item.size, runs: try runs(size: item.size, item.extents, id: item.id))
    }

    // MARK: - where a file is

    private static func extents(_ b: [UInt8], _ o: Int) throws -> [(start: Int, count: Int)] {
        try (0..<3).map { (try b.be16(o + 4 * $0), try b.be16(o + 4 * $0 + 2)) }
    }

    /// A file's pieces as byte ranges of the image. The first three are in its
    /// catalog record, the rest in the extents tree.
    private func runs(size: Int, _ first: [(start: Int, count: Int)], id: Int) throws -> [(offset: Int, count: Int)] {
        var out: [(offset: Int, count: Int)] = []
        var blocks = 0, group = first
        while true {
            for e in group where e.count > 0 {
                out.append((firstBlock + e.start * blockSize, e.count * blockSize))
                blocks += e.count
            }
            if blocks * blockSize >= size { return out }
            guard let next = overflow[id]?.first(where: { $0.at == blocks }), next.extents.contains(where: { $0.count > 0 }) else {
                throw ImportError("The disc's file system is damaged.")
            }
            group = next.extents
        }
    }

    private func readAll(size: Int, _ e: [(start: Int, count: Int)], id: Int) throws -> [UInt8] {
        guard size <= 64 << 20 else { throw ImportError("The disc's file system is damaged.") }
        return try Fork(source, size: size, runs: try runs(size: size, e, id: id)).bytes(at: 0, count: size)
    }

    // MARK: - B-trees

    /// Every leaf record: (offset of its key, the node, offset of its data).
    private func leaves(_ tree: [UInt8], _ body: (Int, [UInt8], Int) throws -> Void) throws {
        guard tree.count >= 512 else { return }
        var node = try tree.be32(24), left = tree.count / 512
        while node != 0 {
            guard left > 0 else { throw ImportError("The disc's file system is damaged.") }
            left -= 1
            let n = try tree.slice(node * 512, 512)
            for i in 0..<(try n.be16(10)) {
                let at = try n.be16(510 - 2 * i)
                let key = try Int(n.slice(at, 1)[0])
                if key > 0 { try body(at, n, (at + 1 + key + 1) & ~1) }
            }
            node = try n.be32(0)
        }
    }

    private final class Fork: ByteSource {
        let size: Int
        private let source: ByteSource
        private let runs: [(offset: Int, count: Int)]
        init(_ source: ByteSource, size: Int, runs: [(offset: Int, count: Int)]) { self.source = source; self.size = size; self.runs = runs }

        func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws {
            var skip = offset, done = 0
            for r in runs where done < buffer.count {
                if skip >= r.count { skip -= r.count; continue }
                let n = min(r.count - skip, buffer.count - done)
                try source.read(at: r.offset + skip, into: UnsafeMutableRawBufferPointer(rebasing: buffer[done..<(done + n)]))
                done += n
                skip = 0
            }
            guard done == buffer.count else { throw ImportError("The disc's data ends too early. The image may be incomplete.") }
        }
    }
}
