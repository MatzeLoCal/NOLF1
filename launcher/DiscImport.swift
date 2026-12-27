// DiscImport.swift -- copies the game off its discs into Application Support,
// so the discs are not needed afterwards.
//
// It is not tied to a kind of disc: a source is anything whose FILES can be
// read, and the game is recognised by those files.
//
//   how the files are reached (`DiscSource.open`)
//     a folder or a mounted disc     as it is
//     a disc image                   its plain HFS volume (HFSVolume.swift),
//                                    which macOS cannot mount; else whatever
//                                    hdiutil can mount
//     the Mac disc's NOLF Installer  unpacked (ViseArchive.swift), whether
//                                    chosen itself or found on one of the above
//
//   what is taken (`pick`)
//     the archives of the game's list, startup.txt and autoexec.cfg; and from
//     a Mac install what lies beside NOLF.REZ: its string table, two fonts
//     and the loose "nolf" folder (music, voices, sounds, characters)
//
// The Windows Game of the Year edition is two discs. They may be given together
// or one after the other: what is there is kept in a staging folder until the
// game is complete, and only then takes the place of an earlier import.
//
// Command line (no window): NOLF1 --import <destination folder> <source>...

import Foundation

/// One file of a source, however it is stored there.
struct DiscFile {
    let path: [String]
    let size: Int
    let extract: (URL, (Int) throws -> Void) throws -> Void
    var name: String { path.last?.lowercased() ?? "" }
}

/// An opened disc, image, folder or installer; unmounted when let go.
final class DiscSource {
    let name: String
    private(set) var files: [DiscFile] = []
    private var device: String?

    private init(_ name: String) { self.name = name }
    deinit { if let d = device { DiskImage.detach(d) } }

    static func open(_ url: URL) throws -> DiscSource {
        let s = DiscSource(url.lastPathComponent)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw ImportError("\(s.name) does not exist any more.")
        }
        if isDir.boolValue {
            s.files = try list(url)
            return s
        }

        let file = try FileSource(url)
        if ViseArchive.recognises(file) { s.files = try unpack(file); return s }
        var damage: Error?
        do {
            if let hfs = try HFSVolume(file) {
                s.files = try installed(hfs.items.lazy.filter { $0.size > 1 << 20 }.map { i in { try hfs.open(i) } })
                    ?? hfs.items.map { i in DiscFile(path: i.path, size: i.size) { try hfs.open(i).copy(to: $0, tick: $1) } }
                if s.files.contains(where: { $0.name.hasSuffix(".rez") }) { return s }
            }
        } catch { damage = error }
        do {
            let image = try DiskImage.attach(url)
            s.device = image.device
            s.files = try image.volumes.flatMap { try list($0) }
        } catch { throw damage ?? error }
        return s
    }

    /// The files below a folder -- or, when there is an installer among them
    /// that holds the game, the installer's.
    private static func list(_ root: URL) throws -> [DiscFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else {
            throw ImportError("\(root.lastPathComponent) could not be read.")
        }
        let depth = root.standardizedFileURL.pathComponents.count
        var out: [DiscFile] = [], programs: [URL] = []
        for case let u as URL in e {
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            guard out.count < 100_000 else {
                throw ImportError("\(root.lastPathComponent) holds too much. Choose the game disc itself, or the folder it was copied to.")
            }
            let path = Array(u.standardizedFileURL.pathComponents.dropFirst(depth)), size = v.fileSize ?? 0
            if size > 1 << 20, u.pathExtension.isEmpty { programs.append(u) }
            out.append(DiscFile(path: path, size: size) { try FileSource(u).copy(to: $0, tick: $1) })
        }
        return try installed(programs.lazy.map { u in { try FileSource(u) } }) ?? out
    }

    /// The files of the first of these that is an installer holding the game;
    /// nil when none is. (A disc may have other installers on it.)
    private static func installed<S: Sequence>(_ candidates: S) throws -> [DiscFile]? where S.Element == () throws -> ByteSource {
        var damage: Error?
        for open in candidates {
            guard let f = try? open(), ViseArchive.recognises(f) else { continue }
            do {
                let files = try unpack(f)
                if files.contains(where: { $0.name == "nolf.rez" }) { return files }
            } catch { damage = damage ?? error }
        }
        if let damage { throw damage }
        return nil
    }

    private static func unpack(_ s: ByteSource) throws -> [DiscFile] {
        let a = try ViseArchive(s)
        return a.items.map { i in DiscFile(path: i.path, size: i.size) { try a.extract(i, to: $0, tick: $1) } }
    }
}

/// Disc images, through macOS's own hdiutil. Read-only, and not shown in Finder.
enum DiskImage {
    private static let lock = NSLock()
    private static var attached: Set<String> = []

    static func attach(_ url: URL) throws -> (device: String?, volumes: [URL]) {
        // One the player has mounted already is used as it is, and left mounted.
        if let info = run(["info", "-plist"]), let images = info["images"] as? [[String: Any]] {
            for i in images where (i["image-path"] as? String).map({ same($0, url) }) ?? false {
                let v = volumes(i)
                if !v.isEmpty { return (nil, v) }
            }
        }
        let info = run(["attach", url.path, "-readonly", "-nobrowse", "-noautoopen", "-plist"]) ?? [:]
        let entities = info["system-entities"] as? [[String: Any]] ?? []
        // The whole disc has the shortest name (/dev/disk4, /dev/disk4s1).
        let device = entities.compactMap { $0["dev-entry"] as? String }.min { ($0.count, $0) < ($1.count, $1) }
        if let d = device { lock.withLock { _ = attached.insert(d) } }
        let v = volumes(info)
        guard !v.isEmpty else {
            if let d = device { detach(d) }
            throw ImportError("macOS cannot open \(url.lastPathComponent). Convert it to an ISO image, or choose the mounted disc or a folder its files were copied to.")
        }
        return (device, v)
    }

    static func detach(_ device: String) {
        guard lock.withLock({ attached.remove(device) }) != nil else { return }
        if run(["detach", device]) == nil { _ = run(["detach", device, "-force"]) }
    }
    /// For when the app quits in the middle of an import.
    static func detachAll() { for d in lock.withLock({ attached }) { detach(d) } }

    private static func same(_ path: String, _ url: URL) -> Bool {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
    }
    private static func volumes(_ info: [String: Any]) -> [URL] {
        (info["system-entities"] as? [[String: Any]] ?? []).compactMap { $0["mount-point"] as? String }.map { URL(fileURLWithPath: $0) }
    }

    /// nil when hdiutil failed; an empty dictionary when it had nothing to say.
    private static func run(_ args: [String]) -> [String: Any]? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }
}

/// The import itself. Blocking; the window runs it on a queue of its own.
final class DiscImport: @unchecked Sendable {     // used from one queue
    enum Outcome { case complete(URL), needsOtherDisc(String) }

    let destination: URL
    let staging: URL
    /// What is being copied and how far this step is (0...1). May throw, to stop.
    var progress: (String, Double) throws -> Void = { _, _ in }

    init(destination: URL) {
        self.destination = destination
        staging = destination.deletingLastPathComponent().appendingPathComponent(destination.lastPathComponent + " (importing)", isDirectory: true)
    }

    func discard() { try? FileManager.default.removeItem(at: staging) }

    /// Copies what the sources hold, and finishes when the game is complete.
    func add(_ urls: [URL]) throws -> Outcome {
        for u in urls {
            try progress("Opening \(u.lastPathComponent)…", 0)
            let s = try DiscSource.open(u)
            let files = Self.pick(s.files)
            guard files.contains(where: { $0.file.name.hasSuffix(".rez") }) else {
                throw ImportError("No game data was found on \(s.name). Choose a No One Lives Forever game disc, or an image of one.")
            }
            // A Mac disc holds the whole game: nothing of another edition may
            // stay beside it.
            if files.contains(where: { $0.to == ["cres.dll"] }) { discard() }
            try copy(files, from: s.name)
        }
        return try finish()
    }

    // MARK: - what to take

    /// The game's files among a source's, and where each goes.
    static func pick(_ files: [DiscFile]) -> [(to: [String], file: DiscFile)] {
        // The shallowest wins: the Mac disc has a second autoexec.cfg in its
        // "LOW memory files" folder.
        func best(_ name: String) -> DiscFile? {
            files.filter { $0.name == name }.min { ($0.path.count, $0.path.joined(separator: "/")) < ($1.path.count, $1.path.joined(separator: "/")) }
        }
        var out: [(to: [String], file: DiscFile)] = []
        for n in GameInstall.standardTrees where n.hasSuffix(".rez") {
            if let f = best(n) { out.append(([n], f)) }
        }
        for n in ["startup.txt", "autoexec.cfg"] { if let f = best(n) { out.append(([n], f)) } }

        // An installed game's loose files, beside its NOLF.REZ. Not its program
        // files -- a second, older string table among them would win over the
        // right one -- and not the movies, which the port does not play.
        if let main = best("nolf.rez") {
            let base = Array(main.path.dropLast())
            let program: Set<String> = ["dll", "lto", "exe", "mov", "avi", "bik"]
            for f in files where f.path.count > base.count && f.path.starts(with: base) {
                let rest = Array(f.path.dropFirst(base.count))
                if rest.count == 1, ["cres.dll", "fontdata.fnt", "consolefont.pcx"].contains(f.name) { out.append(([f.name], f)) }
                if rest.count > 1, rest[0].lowercased() == "nolf",
                   !program.contains((f.name as NSString).pathExtension), !f.name.hasPrefix("."),
                   // A name becomes a path here: nothing may lead out of the folder.
                   rest.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0") }) {
                    out.append((["nolf"] + rest.dropFirst(), f))
                }
            }
        }
        return out
    }

    // MARK: - copying

    private func copy(_ files: [(to: [String], file: DiscFile)], from name: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let total = files.reduce(0) { $0 + $1.file.size }
        if let free = try? staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < Int64(total) + 200 << 20 {
            throw ImportError("There is not enough free disk space: the import needs \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)).")
        }
        var done = 0, shown = -1
        func tick(_ n: Int) throws {
            done += n
            let permille = total > 0 ? done * 1000 / total : 1000
            if permille != shown { shown = permille; try progress("Copying from \(name)…", Double(permille) / 1000) }
        }
        try tick(0)
        for f in files {
            let to = f.to.reduce(staging) { $0.appendingPathComponent($1) }
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Under another name until it is whole, so a stopped import leaves
            // nothing that looks finished.
            let part = to.appendingPathExtension("part")
            do {
                try f.file.extract(part, tick)
                if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
                try fm.moveItem(at: part, to: to)
            } catch {
                try? fm.removeItem(at: part)
                throw error
            }
        }
    }

    // MARK: - is it all there?

    private func finish() throws -> Outcome {
        let have = Set(((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).map { $0.lowercased() })
        if !have.contains("nolf.rez") {
            return .needsOtherDisc("The other game disc is needed too: the main archive, NOLF.REZ, is not on this one.")
        }
        if !have.contains("nolf2.rez"), !GameInstall.holdsGameOfTheYear(staging.appendingPathComponent("nolf.rez")) {
            return .needsOtherDisc("The other game disc is needed too: NOLF2.REZ is not on this one.")
        }
        let gi = GameInstall.scan(staging)
        guard gi.usable else {
            discard()
            throw ImportError(gi.problems.joined(separator: " "))
        }
        try progress("Finishing…", 1)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: staging) }
        else { try fm.moveItem(at: staging, to: destination) }
        return .complete(destination)
    }
}

/// The import as the window sees it.
@MainActor
final class DiscImporter: ObservableObject {
    enum State: Equatable { case idle, working(String, Double), needsOtherDisc(String), failed(String) }
    @Published private(set) var state = State.idle

    private let job = DiscImport(destination: Paths.gameData)
    private let queue = DispatchQueue(label: "disc-import", qos: .userInitiated)
    private let stop = StopFlag()

    var working: Bool { if case .working = state { return true } else { return false } }

    /// `done` gets the folder the game was imported to.
    func add(_ urls: [URL], done: @escaping (URL) -> Void) {
        guard !working, !urls.isEmpty else { return }
        // Anything but the second disc starts over.
        var fresh = true
        if case .needsOtherDisc = state { fresh = false }
        state = .working("Opening…", 0)
        stop.set(false)
        queue.async { [job, stop] in
            if fresh { job.discard() }
            job.progress = { text, part in
                if stop.isSet { throw CancellationError() }
                DispatchQueue.main.async { if self.working { self.state = .working(text, part) } }
            }
            let result = Result { try job.add(urls) }
            if case .failure(let e) = result, e is CancellationError { job.discard() }
            DispatchQueue.main.async {
                switch result {
                case .success(.complete(let url)): self.state = .idle; done(url)
                case .success(.needsOtherDisc(let text)): self.state = .needsOtherDisc(text)
                case .failure(let e): self.state = e is CancellationError ? .idle : .failed(e.localizedDescription)
                }
            }
        }
    }

    func cancel() {
        if working { stop.set(true); return }
        state = .idle
        queue.async { [job] in job.discard() }
    }
}

private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set(_ v: Bool) { lock.withLock { value = v } }
}
