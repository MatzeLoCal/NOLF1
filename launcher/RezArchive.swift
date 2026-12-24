// RezArchive.swift -- looks up names in a .rez archive's directory (LithTech's
// RezMgr, version 1; the engine's own reader is ltrezfile.cpp). Used to tell
// what a NOLF.REZ holds, nothing is unpacked.

import Foundation

enum RezArchive {
    /// The names (upper case, with extension) in one directory of the archive,
    /// e.g. ["WORLDS", "GOTY"]; empty when there is no such directory.
    static func names(in url: URL, directory: [String]) -> Set<String> {
        (try? read(url, directory)) ?? []
    }

    private static func read(_ url: URL, _ directory: [String]) throws -> Set<String> {
        let f = try FileSource(url)
        let head = try f.bytes(at: 127, count: 12)
        guard try head.le32(0) == 1 else { return [] }
        var at = try head.le32(4), size = try head.le32(8), files: Set<String> = []
        for depth in 0...directory.count {
            guard size <= 16 << 20 else { return [] }
            let b = try f.bytes(at: at, count: size)
            var i = 0, next: (Int, Int)?
            files = []
            func text() throws -> String {
                guard i <= b.count, let e = b[i...].firstIndex(of: 0) else { throw ImportError("A game archive is damaged.") }
                defer { i = e + 1 }
                return String(decoding: b[i..<e], as: UTF8.self).uppercased()
            }
            while i < b.count {
                let isDir = try b.le32(i) == 1, pos = try b.le32(i + 4), n = try b.le32(i + 8)
                i += 16
                if isDir {
                    if try text() == directory[safe: depth] { next = (pos, n) }
                } else {
                    let type = String(decoding: try b.slice(i + 4, 4).filter { $0 != 0 }.reversed(), as: UTF8.self)
                    let keys = try b.le32(i + 8)
                    i += 12
                    files.insert(try text() + "." + type.uppercased())
                    _ = try text()
                    i += 4 * keys
                }
            }
            if depth == directory.count { return files }
            guard let n = next else { return [] }
            (at, size) = n
        }
        return files
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
