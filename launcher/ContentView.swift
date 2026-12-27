// ContentView.swift -- the launcher's one window.

import SwiftUI
import AppKit

struct ContentView: View {
    @AppStorage("gamePath") private var gamePath = ""
    @AppStorage("width") private var width = 1024
    @AppStorage("height") private var height = 768
    @AppStorage("software") private var software = false
    @AppStorage("mode") private var modeRaw = LaunchOptions.Mode.play.rawValue
    @AppStorage("mission") private var mission = 1
    @AppStorage("level") private var level = "M01S01"
    @AppStorage("trace") private var trace = false
    @AppStorage("bubbles") private var bubbles = true
    @AppStorage("bounce") private var bounce = true

    @StateObject private var runner = GameRunner()
    @StateObject private var importer = DiscImporter()
    @State private var install: GameInstall?
    @State private var showAdvanced: Bool

    init(showAdvanced: Bool = false) { _showAdvanced = State(initialValue: showAdvanced) }
    @State private var confirmReset = false
    @State private var message: String?

    private static let sizes: [(Int, Int)] = [(1024, 768), (1280, 720), (1440, 900),
                                              (1600, 900), (1920, 1080), (2560, 1440)]

    private var mode: LaunchOptions.Mode { LaunchOptions.Mode(rawValue: modeRaw) ?? .play }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading) {
                header
                gameFolder
                Divider()
                playRow
                displayRow
                // Full width, flush left: a DisclosureGroup centres content narrower
                // than itself, so short captions pulled the whole block to the middle.
                ScrollView {
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        advanced.padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
                footer
            }
            .padding(12)
            .frame(width: 400)
            .background(
                RoundedRectangle(cornerRadius: 30)
                    .fill(Color("OverlayBackground"))
                    .overlay(RoundedRectangle(cornerRadius: 30)
                        .strokeBorder(Color("OverlayStroke"), lineWidth: 1.2))
            )
            Spacer()
        }
        .padding(EdgeInsets(top: 240, leading: 24, bottom: 24, trailing: 24))
        .frame(minWidth: 1024, minHeight: 600)
        .background(Image("LauncherBackground")
            .resizable()
            .scaledToFill())
        .onAppear(perform: rescan)
        .onChange(of: gamePath) { _, _ in rescan() }
        .confirmationDialog("Start with a fresh profile?", isPresented: $confirmReset) {
            Button("Move saves aside") { resetProfile() }
        } message: {
            Text("All saved games and mission progress are moved to \"Profile Backups\" in Application Support. Nothing is deleted.")
        }

    }

    // MARK: - parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            Text("No One Lives Forever").font(.largeTitle.bold())
            Text(verbatim: "Version: \(appVersion)").foregroundStyle(.secondary)
        }
    }

    private var gameFolder: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Game data").font(.headline)
            HStack {
                Text(gamePath.isEmpty ? "No folder chosen" : gamePath == Paths.gameData.path ? "Imported from disc" : gamePath)
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(gamePath.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Choose…", action: chooseFolder).disabled(importer.working || runner.isRunning)
                Button("Import disc…", action: chooseDiscs).disabled(importer.working || runner.isRunning)
            }
            if importer.state != .idle {
                importStatus
            } else if gamePath.isEmpty {
                Text("Choose the folder of your No One Lives Forever installation, or import the game from its discs or disc images. The game data is not part of this app.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let gi = install {
                if gi.usable {
                    Label("Game of the Year data found.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    ForEach(gi.notes, id: \.self) { Label($0, systemImage: "info.circle").foregroundStyle(.secondary) }
                } else {
                    ForEach(gi.problems, id: \.self) { Label($0, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)       // no text cut short
    }

    @ViewBuilder
    private var importStatus: some View {
        switch importer.state {
        case .idle:
            EmptyView()
        case .working(let text, let part):
            HStack {
                ProgressView(value: part) { Text(text).font(.callout).lineLimit(1).truncationMode(.middle) }
                Button("Cancel") { importer.cancel() }
            }
        case .needsOtherDisc(let text):
            Label(text, systemImage: "opticaldisc").foregroundStyle(.orange)
            HStack {
                Button("Choose the other disc…", action: chooseDiscs)
                Button("Cancel") { importer.cancel() }
            }
        case .failed(let why):
            Label(why, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            Button("OK") { importer.cancel() }
        }
    }

    private var playRow: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                Text(runner.isRunning ? "Running…" : playTitle)
                    .font(.title2.bold()).frame(minWidth: 180)
                    .foregroundStyle(Color.white)
            }
            .tint(Color("Button"))
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(runner.isRunning || importer.working || !(install?.usable ?? false))
            if runner.isRunning {
                Button("Quit game", role: .destructive) { runner.stop() }
            }
        }
    }

    private var playTitle: String {
        switch mode {
        case .play:    return "Play"
        case .mission: return "Play (missions unlocked)"
        case .viewer:  return "Open level viewer"
        }
    }

    // The fixed sizes plus the stored one when it is not among them: a size
    // chosen in the game's Options > Display is written back here (HANDOVER
    // 5dw), and a Picker shows nothing for a selection it has no row for.
    private var sizeChoices: [String] {
        var all = Self.sizes
        if !all.contains(where: { $0.0 == width && $0.1 == height }) { all.append((width, height)) }
        all.sort { ($0.0 * $0.1, $0.0) < ($1.0 * $1.1, $1.0) }
        return all.map { "\($0.0)x\($0.1)" }
    }

    private var displayRow: some View {
        Picker("Window size", selection: Binding(
            get: { "\(width)x\(height)" },
            set: { v in let p = v.split(separator: "x"); width = Int(p[0]) ?? 1024; height = Int(p[1]) ?? 768 })) {
            ForEach(sizeChoices, id: \.self) { t in
                let p = t.split(separator: "x")
                Text(verbatim: "\(p[0]) × \(p[1])").tag(t)
            }
        }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Renderer", selection: $software) {
                Text("Metal (fast)").tag(false)
                Text("Software").tag(true)
            }
            .pickerStyle(.segmented).frame(maxWidth: 320)

            Picker("Start", selection: $modeRaw) {
                Text("The game's menus").tag(LaunchOptions.Mode.play.rawValue)
                Text("Unlock missions up to…").tag(LaunchOptions.Mode.mission.rawValue)
                Text("Level viewer (walk around, no game)").tag(LaunchOptions.Mode.viewer.rawValue)
            }
            .frame(maxWidth: 420)

            if mode == .mission {
                Picker("Mission", selection: $mission) {
                    ForEach(Missions.all) { m in Text("\(m.index). \(m.title)").tag(m.index) }
                }
                .frame(maxWidth: 420)
                Text("Raises the game's own progress so Single Player › Select mission offers it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if mode == .viewer {
                Picker("Level", selection: $level) {
                    ForEach(Missions.all) { m in
                        Section(m.title) { ForEach(m.levels, id: \.self) { Text($0).tag($0) } }
                    }
                }
                .frame(maxWidth: 420)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Bubbles in aquariums", isOn: $bubbles)
                Text("Off: as in the original at today's frame rates — no bubbles at all.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Sparks bounce off floors", isOn: $bounce)
                Text("Sparks and blood drops. Off: as in the original — they fall through.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Toggle("Write a detailed log (for bug reports)", isOn: $trace)

            HStack {
                Button("Fresh profile…") { confirmReset = true }.disabled(runner.isRunning)
                Button("Show saves") { reveal(Paths.profile) }
                Button("Show logs") { reveal(Paths.logs) }
            }
        }
    }

    private var footer: some View {
        Group {
            switch runner.state {
            case .idle:
                Text(message ?? " ")
            case .running:
                Text("The game is running.")
            case .ended(let code):
                Text(code == 0 ? "The game ended normally." : "The game ended with status \(code).")
            case .crashed(let sig):
                HStack {
                    Text("The game crashed (signal \(sig)).").foregroundStyle(.red)
                    if let l = runner.log { Button("Show log") { NSWorkspace.shared.activateFileViewerSelecting([l]) } }
                }
            case .failed(let why):
                Text(why).foregroundStyle(.red)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    // MARK: - actions

    private func rescan() {
        install = gamePath.isEmpty ? nil : GameInstall.scan(URL(fileURLWithPath: gamePath))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use this folder"
        panel.message = "Choose your No One Lives Forever folder"
        if panel.runModal() == .OK, let url = panel.url { gamePath = url.path }
    }

    private func chooseDiscs() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.message = "Choose the game disc, or a disc image (ISO). If the game came on two discs, you can choose both at once."
        guard panel.runModal() == .OK else { return }
        importer.add(panel.urls) { folder in
            gamePath = folder.path
            rescan()        // the path is the same after a second import
        }
    }

    private func play() {
        guard let gi = install, gi.usable else { return }
        var o = LaunchOptions()
        o.mode = mode; o.width = width; o.height = height; o.software = software
        o.mission = mission; o.level = level; o.trace = trace; o.bubbles = bubbles; o.bounce = bounce
        message = nil
        runner.start(gi, o)
    }

    private func resetProfile() {
        do {
            if let dest = try Profile.reset() { message = "Saves moved to \(dest.lastPathComponent) in Profile Backups." }
            else { message = "The profile was already fresh." }
        } catch { message = "Could not reset the profile: \(error.localizedDescription)" }
    }

    private func reveal(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
}
