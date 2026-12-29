//
//  FileOpenView.swift
//  MacBottle
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import SwiftUI
import MacBottleKit
import UniformTypeIdentifiers

@MainActor
@Observable
final class GameOpener {
    static let shared = GameOpener()

    struct Request: Identifiable {
        let id = UUID()
        let url: URL
        let bottle: URL?
        let review: Bool
        let installed: InstalledGame?
        let source: CatalogGame?
        var prepareOnly = false
        var requiresEngine = false
        var freshEnvironment = false

        var isArchive: Bool {
            source != nil || (!url.hasDirectoryPath && url.pathExtension.lowercased() == "zip")
        }

        var isBatch: Bool {
            !url.hasDirectoryPath && ["bat", "cmd"].contains(url.pathExtension.lowercased())
        }
    }

    var pending: Request?
    var presented: Request?
    var error: String?
    private var queued: [Request] = []

    static var needsSetup: Bool {
        !EngineInstaller.isEngineInstalled() || (WineEngineRegistry.shared.current.requiresRosetta &&
            (!Rosetta2.isSupported || !Rosetta2.isRosettaInstalled))
    }

    func playWhenAvailable(_ game: InstalledGame, prepare: Bool = false, fresh: Bool = false) {
        guard let file = game.executableURL else { return }
        let request = Request(url: file, bottle: game.needsEnvironment ? nil : game.bottleURL,
                              review: false, installed: game, source: nil, prepareOnly: prepare,
                              requiresEngine: true, freshEnvironment: fresh)
        enqueue(request)
    }

    func enqueue(_ request: Request) {
        if !queued.contains(where: { $0.url == request.url }) { queued.append(request) }
        advance()
    }

    func advance() {
        guard presented == nil, pending == nil, !queued.isEmpty else { return }
        pending = queued.removeFirst()
    }

    func acceptDrop(_ items: [NSItemProvider]) -> Bool {
        guard items.count == 1, let item = items.first,
              item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return false }
        let review = NSEvent.modifierFlags.contains(.option)
        _ = item.loadObject(ofClass: URL.self) { url, _ in
            Task { @MainActor in
                guard let url, url.isFileURL else {
                    self.error = String(localized: "open.invalid")
                    return
                }
                self.open(url, review: review)
            }
        }
        return true
    }

    func open(_ url: URL, in bottle: URL? = nil, review: Bool = false, installed: InstalledGame? = nil) {
        guard url.isFileURL else { return }
        guard presented == nil, pending == nil else {
            if (presented ?? pending)?.url != url { error = String(localized: "open.busy") }
            return
        }
        pending = Request(url: url, bottle: bottle, review: review, installed: installed, source: nil,
                          requiresEngine: installed != nil || bottle != nil)
    }

    func download(_ game: CatalogGame) {
        if DownloadCenter.shared.contains(game) {
            NotificationCenter.default.post(name: .showDownloads, object: nil)
            return
        }
        guard pending == nil, presented == nil else {
            error = String(localized: "open.busy")
            return
        }
        pending = Request(url: game.download, bottle: nil, review: false, installed: nil, source: game)
    }

    func pick(in bottle: URL? = nil, review: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .zip, .exe, UTType(filenameExtension: "msi") ?? .data]
        panel.message = String(localized: "open.pick.message")
        panel.prompt = String(localized: "open.pick.action")
        panel.begin { result in
            if result == .OK, let url = panel.url { self.open(url, in: bottle, review: review) }
        }
    }
}

struct FileOpenView: View {
    let request: GameOpener.Request
    let currentBottle: URL?

    @Environment(BottleVM.self) private var bottleVM
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [GameEntry] = []
    @State private var selected: GameEntry?
    @State private var selectedBottle: URL?
    @State private var installing = false
    @State private var autoRepair: Bool?
    @State private var advanced = false
    @State private var working = false
    @State private var preparation: String?
    @State private var error: String?
    @State private var pendingInstall: InstalledGame?
    @State private var detectedProgram: Program?
    @State private var waitingForInstaller = false
    @State private var records: [InstalledGame] = []
    @State private var folder: URL?

    @State private var package: GamePackage?
    @State private var stage: GamePackage.Stage?
    @State private var prepared = false
    @State private var gameName = ""

    private var showDownload: Bool {
        request.source != nil && selected == nil && stage == nil && !working && pendingInstall == nil
    }

    private var adding: Bool {
        guard let selected, selected.kind != .utility, !installing, request.installed == nil else { return false }
        return !associated.contains { $0.matches(selected.url) }
    }

    private var bottles: [Bottle] {
        bottleVM.bottles.filter { $0.isAvailable && !$0.inFlight }
    }

    private var automatic: [Bottle] {
        guard !request.freshEnvironment, let selected else { return [] }
        return selected.matchingBottles(in: bottleVM.bottles, records: records)
    }

    private var title: LocalizedStringKey {
        if pendingInstall != nil { return "open.finish" }
        if request.isBatch { return "button.run" }
        if request.prepareOnly { return "games.prepare" }
        if adding { return "games.addPlay" }
        return installing ? "open.install" : "open.run"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !showDownload {
                HStack(spacing: 14) {
                    AppIconTile(systemImage: installing ? "shippingbox" : "gamecontroller.fill", size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: detectedProgram?.name ?? request.installed?.title
                             ?? request.source?.title ?? request.url.lastPathComponent)
                            .font(.title2.bold()).lineLimit(2).truncationMode(.middle)
                        if !prepared && (selected != nil || request.isBatch || pendingInstall != nil) {
                            Text(subtitle).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if prepared {
                Label("env.prepared", systemImage: "checkmark.circle.fill")
                    .fixedSize(horizontal: false, vertical: true)
            } else if let stage {
                GameTransferProgress(stage: stage)
            } else if showDownload, let source = request.source {
                ScrollView {
                    GameDetailSheet(game: source)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(530, max(320, (NSScreen.main?.visibleFrame.height ?? 800) - 210)))
            } else if working || (entries.isEmpty && !request.isBatch && error == nil && pendingInstall == nil) {
                ProgressView {
                    if let preparation {
                        Text(verbatim: preparation)
                    } else {
                        Text(working ? "open.preparing" : "open.scanning")
                    }
                }.controlSize(.small)
            } else if waitingForInstaller {
                ProgressView("open.waitForInstaller").controlSize(.small)
            } else if let detectedProgram {
                Text(verbatim: detectedProgram.url.path).lineLimit(2).truncationMode(.middle)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } else if pendingInstall == nil {
                options
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button(pendingInstall == nil && !prepared ? "create.cancel" : "game.detail.close") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(working)
                Spacer()
                if prepared {
                    EmptyView()
                } else if showDownload {
                    Button("games.downloadOnly") { beginDownload(play: false) }
                    Button("games.downloadPlay") { beginDownload(play: true) }
                        .appPrimaryButton().keyboardShortcut(.defaultAction)
                } else if let pendingInstall, let detectedProgram {
                    Button("open.locate") { locate(in: pendingInstall) }
                    Button("open.run") {
                        detectedProgram.run()
                        dismiss()
                    }
                    .appPrimaryButton().keyboardShortcut(.defaultAction)
                } else if let pendingInstall, waitingForInstaller {
                    Button("open.locate") { locate(in: pendingInstall) }
                } else if let pendingInstall {
                    Button("open.locate") { locate(in: pendingInstall) }.disabled(working)
                        .appPrimaryButton().keyboardShortcut(.defaultAction)
                } else if selected != nil || request.isBatch {
                    if adding {
                        Button("games.addOnly") { Task { await launch(playAfter: false) } }
                            .disabled(working || (selectedBottle == nil && automatic.count > 1))
                    }
                    Button(title) { Task { await launch() } }
                        .appPrimaryButton().keyboardShortcut(.defaultAction)
                        .disabled(working || (request.isBatch && selectedBottle == nil)
                                  || (selectedBottle == nil && automatic.count > 1))
                }
            }
        }
        .padding(AppSpacing.page)
        .frame(width: 520)
        .background(AppBackground())
        .interactiveDismissDisabled(working)
        .task { if request.source == nil { await inspect() } }
        .onDisappear {
            if !working { discardPackage() }
        }
    }

    private func beginDownload(play: Bool) {
        guard let source = request.source else { return }
        DownloadCenter.shared.enqueue(source, play: play)
        dismiss()
    }

    private func discardPackage() {
        guard let package, package.existing == nil else { return }
        self.package = nil
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: package.folder) }
    }

    private func loadPackage() async throws {
        let url = request.url
        let records = associated
        let task = Task.detached(priority: .userInitiated) {
            try await GamePackage.prepare(url: url, game: nil, records: records) { value in
                Task { @MainActor in
                    if stage != nil { stage = value }
                }
            }
        }
        stage = .verifying
        defer { stage = nil }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        package = result
        if Task.isCancelled {
            discardPackage()
            throw CancellationError()
        }
        folder = result.folder
        entries = result.entries
        if let existing = result.existing, !existing.needsEnvironment { selectedBottle = existing.bottleURL }
        if let entry = result.preferred ?? entries.first { choose(entry) }
    }

    private func defaultTitle(for entry: GameEntry) -> String {
        if let title = package?.existing?.title ?? request.source?.title { return title }
        if request.isArchive { return request.url.deletingPathExtension().lastPathComponent }
        if ["game", "setup", "install", "launcher", "start"].contains(entry.name.lowercased()) {
            return entry.url.deletingLastPathComponent().lastPathComponent
        }
        return entry.name
    }

    private func title(for entry: GameEntry) -> String {
        let trimmed = gameName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultTitle(for: entry) : trimmed
    }

    private var subtitle: LocalizedStringKey {
        if waitingForInstaller { return "open.autoLocate" }
        if detectedProgram != nil { return "open.detectedGame" }
        if pendingInstall != nil { return "open.finish" }
        if request.isBatch { return bottles.isEmpty ? "run.noBottle" : "run.bottle" }
        if entries.count > 1 { return "open.choose" }
        if selected?.kind == .utility { return "open.utility" }
        if installing { return "open.install.hint" }
        return "open.hint"
    }

    @ViewBuilder private var options: some View {
        if let selected {
            if entries.count > 1 {
                Picker("open.entry", selection: Binding(get: { selected }, set: { choose($0) })) {
                    ForEach(entries) { entry in
                        Text(verbatim: relativePath(entry.url)).tag(entry)
                    }
                }
            }
            if adding {
                TextField("games.name", text: $gameName)
                Text(request.isArchive ? "games.archiveHint" : "games.folderHint")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: request.isArchive ? relativePath(selected.url) : selected.url.path)
                .lineLimit(2).truncationMode(.middle)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            DisclosureGroup("open.advanced", isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 12) {
                    if !request.isArchive, request.installed == nil, selected.url.pathExtension.lowercased() != "msi" {
                        Toggle("open.asInstaller", isOn: $installing)
                    }
                    if !installing && selected.kind != .utility {
                        Toggle("compat.autoRepair", isOn: Binding(
                            get: { autoRepair ?? savedAutoRepair(for: selected) },
                            set: { autoRepair = $0 }
                        ))
                        .help(Text("compat.autoRepair.help"))
                    }
                    if let game = request.installed, !game.needsEnvironment {
                        LabeledContent("env.title", value: game.environment?.settings.name ?? game.bottleURL.path)
                    } else {
                        bottlePicker
                    }
                }.padding(.top, 8)
            }
        } else if request.isBatch {
            bottlePicker
        }
    }

    private func savedAutoRepair(for entry: GameEntry) -> Bool {
        guard let prefix = selectedBottle ?? automatic.first?.url else { return true }
        return (try? ProgramSettings.saved(for: entry.url, bottle: prefix))?.automaticCompatibility ?? true
    }

    private func relativePath(_ url: URL) -> String {
        guard let folder, url.path.hasPrefix(folder.path + "/") else { return url.lastPathComponent }
        return String(url.path.dropFirst(folder.path.count + 1))
    }

    private var bottlePicker: some View {
        Picker("run.bottle", selection: $selectedBottle) {
            if !request.isBatch {
                if automatic.count > 1 {
                    Text("open.chooseBottle").tag(URL?.none)
                } else if let match = automatic.first {
                    Text(verbatim: match.settings.name).tag(URL?.none)
                } else {
                    Text("open.new").tag(URL?.none)
                }
            }
            ForEach(bottles) { bottle in
                Text(verbatim: bottle.settings.name).tag(Optional(bottle.url))
            }
        }
    }

    private func choose(_ entry: GameEntry) {
        selected = entry
        gameName = defaultTitle(for: entry)
        autoRepair = request.installed?.automaticRepair ?? associated.first { $0.matches(entry.url) }?.automaticRepair
        let previous = associated.first { $0.matches(entry.url) }
        installing = previous.map { $0.installerURL?.path == entry.url.path } ?? (entry.kind == .installer)
        advanced = advanced || request.review || automatic.count > 1 || entry.kind == .utility
        error = nil
    }

    private var associated: [InstalledGame] {
        records.filter { selectedBottle == nil || selectedBottle == $0.bottleURL }
    }

    private func inspect() async {
        selectedBottle = request.installed?.needsEnvironment == true || request.freshEnvironment ? nil : request.bottle
        if request.isBatch {
            selectedBottle = request.bottle ?? bottles.first(where: { $0.url == currentBottle })?.url
                ?? bottles.first?.url
            if !request.review && (request.bottle != nil || bottles.count == 1) { await launch() }
            return
        }
        if let installed = request.installed, installed.mainExe == nil || request.url == installed.bottleURL {
            pendingInstall = installed
            return
        }
        let url = request.url
        do {
            records = InstalledGameRegistry.shared.all()
            if request.isArchive {
                try await loadPackage()
                return
            }
            folder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                ? url.resolvingSymlinksInPath() : nil
            let task = Task.detached(priority: .userInitiated) { [folder, associated] in
                let items = try GameEntry.discover(url)
                return (items, GameEntry.preferred(in: items, folder: folder, records: associated))
            }
            let (items, preferred) = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            try Task.checkCancellation()
            entries = items
            guard let entry = preferred ?? entries.first else { throw GameEntry.DiscoveryError.noGame }
            choose(entry)
            if folder != nil && adding { return }
            guard !request.review, entry.kind != .utility, automatic.count <= 1 || request.bottle != nil,
                  preferred != nil else { return }
            if installing {
                pendingInstall = associated.first { $0.installerURL?.path == entry.url.path && $0.mainExe == nil }
            } else {
                await launch()
            }
        } catch is CancellationError {
            return
        } catch GameEntry.DiscoveryError.tooLarge {
            error = String(localized: "open.tooLarge")
        } catch GameEntry.DiscoveryError.noGame {
            error = String(localized: "open.empty")
        } catch {
            self.error = request.isArchive ? GameInstaller.message(for: error) : String(localized: "open.invalid")
        }
    }

    private func launch(playAfter: Bool = true) async {
        guard !working else { return }
        working = true
        error = nil
        defer {
            working = false
            preparation = nil
        }
        do {
            if request.isBatch, let bottle = bottles.first(where: { $0.url == selectedBottle }) {
                try await Wine.runBatchFile(url: request.url, bottle: bottle)
                dismiss()
                return
            }
            guard let entry = selected else { return }
            guard bottleVM.preparingGames.insert(entry.url.path).inserted else {
                error = String(localized: "open.busy")
                return
            }
            defer { bottleVM.preparingGames.remove(entry.url.path) }
            records = InstalledGameRegistry.shared.all()
            if selectedBottle == nil && automatic.count > 1 {
                advanced = true
                return
            }
            guard FileManager.default.isReadableFile(atPath: entry.url.path) else {
                error = String(localized: "open.invalid")
                return
            }
            if request.prepareOnly && (installing || entry.kind == .utility) {
                error = String(localized: "games.invalidEntry")
                return
            }
            if !installing && entry.kind != .utility {
                try await registerOrPlay(entry, play: playAfter)
                return
            }
            if GameOpener.needsSetup {
                GameOpener.shared.enqueue(.init(url: entry.url, bottle: selectedBottle, review: true,
                                                installed: nil, source: nil, requiresEngine: true))
                dismiss()
                return
            }
            let bottle = try await resolveBottle(entry)
            if entry.kind == .utility && !installing {
                Program(url: entry.url, bottle: bottle).run()
                dismiss()
                return
            }
            let existing = records.first {
                $0.bottleURL == bottle.url && $0.installerURL?.resolvingSymlinksInPath().path == entry.url.path
            }
            let game = existing ?? InstalledGame.local(entry: entry, bottle: bottle.url,
                                                       folder: folder, installing: true)
            if existing == nil { try save(game) }
            pendingInstall = game
            runInstaller(entry.url, in: bottle, game: game)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func registerOrPlay(_ entry: GameEntry, play: Bool) async throws {
        let store = InstalledGameRegistry.shared
        let target = selectedBottle ?? automatic.first?.url
        let matches = records.filter { $0.matches(entry.url) }
        let previous = request.installed ?? package?.existing ?? matches.first {
            $0.bottleURL == target || $0.needsEnvironment
        }
        var game: InstalledGame
        if let previous {
            guard let current = store.game(id: previous.id), current.matches(entry.url) else {
                throw CocoaError(.fileNoSuchFile)
            }
            game = current
            if request.prepareOnly && !request.freshEnvironment && game.environmentBusy {
                error = String(localized: "env.busy")
                return
            }
            if request.freshEnvironment {
                guard game == previous, game.canSwitchEnvironment, !game.environmentBusy else {
                    error = String(localized: "env.busy")
                    return
                }
                gameName = game.title ?? title(for: entry)
                selectedBottle = nil
                let fresh = try await resolveBottle(entry)
                let program = try prepareProgram(entry.url, in: fresh, game: game, register: false)
                preparation = String(localized: "games.prepare")
                try await program.prepareOffline()
                guard !game.environmentBusy else { throw CocoaError(.fileWriteNoPermission) }
                try store.bind(game, to: fresh.url)
                NotificationCenter.default.post(name: .macbottleInstalledGamesChanged, object: nil)
                prepared = true
                return
            }
            if let folder, game.sourceFolder != folder { game = game.remembering(folder) }
            if game.needsEnvironment {
                game = game.withAutomaticRepair(autoRepair)
                if let target { game = game.usingEnvironment(target) }
            }
            if game != current { try save(game) }
        } else if let target {
            game = InstalledGame.local(entry: entry, bottle: target, folder: folder, installing: false,
                                       title: title(for: entry), packageDigest: package?.digest).owning(package)
            try save(game)
        } else {
            guard matches.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            game = .deferred(entry: entry, folder: folder, title: title(for: entry), archive: package,
                             automaticRepair: autoRepair)
            try save(game)
        }
        if !play {
            if !game.needsEnvironment, let autoRepair, let bottle = bottles.first(where: { $0.url == game.bottleURL }) {
                let program = try prepareProgram(entry.url, in: bottle, game: game, register: false)
                program.settings.automaticCompatibility = autoRepair
            }
            dismiss()
            return
        }
        if GameOpener.needsSetup {
            GameOpener.shared.playWhenAvailable(game, prepare: request.prepareOnly)
            dismiss()
            return
        }
        let bottle: Bottle
        if game.needsEnvironment {
            gameName = game.title ?? title(for: entry)
            bottle = try await resolveBottle(entry)
            game = try store.bind(game, to: bottle.url)
            NotificationCenter.default.post(name: .macbottleInstalledGamesChanged, object: nil)
        } else if let existing = bottles.first(where: { $0.url == game.bottleURL }) {
            bottle = existing
        } else {
            throw CocoaError(.fileNoSuchFile)
        }
        let program = try prepareProgram(entry.url, in: bottle, game: game, register: false)
        if request.prepareOnly {
            preparation = String(localized: "games.prepare")
            try await program.prepareOffline()
            prepared = true
        } else {
            program.run()
            dismiss()
        }
    }

    private func resolveBottle(_ entry: GameEntry) async throws -> Bottle {
        if let url = selectedBottle ?? automatic.first?.url {
            guard let match = bottles.first(where: { $0.url == url }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return match
        }
        var progress: (@MainActor @Sendable (String) -> Void)?
        if autoRepair != false && !installing && entry.kind == .game {
            progress = { message in preparation = message }
        }
        let bottle = try await bottleVM.createBottle(named: title(for: entry), game: entry.url,
                                                     preparation: progress)
        selectedBottle = bottle.url
        return bottle
    }

    private func save(_ game: InstalledGame) throws {
        try InstalledGameRegistry.shared.record(game)
        package = nil
        NotificationCenter.default.post(name: .macbottleInstalledGamesChanged, object: nil)
    }

    private func finish(_ url: URL, in bottle: Bottle, game: InstalledGame, register: Bool, play: Bool) throws {
        let program = try prepareProgram(url, in: bottle, game: game, register: register)
        if play { program.run() }
        dismiss()
    }

    private func prepareProgram(_ url: URL, in bottle: Bottle, game: InstalledGame, register: Bool) throws -> Program {
        let program = bottle.programs.first { $0.url == url } ?? Program(url: url, bottle: bottle)
        if register { try save(game) }
        if let autoRepair, !installing { program.settings.automaticCompatibility = autoRepair }
        if !bottle.programs.contains(program) { bottle.programs.append(program) }
        return program
    }

    private func runInstaller(_ url: URL, in bottle: Bottle, game: InstalledGame) {
        let installer = Program(url: url, bottle: bottle)
        guard game.mainExe == nil, !NSEvent.modifierFlags.contains(.shift) else {
            installer.run()
            return
        }
        installer.markLaunched()
        let prefix = bottle.url
        waitingForInstaller = true
        Task {
            defer { waitingForInstaller = false }
            let previous = await Task.detached { try? GameEntry.installedPrograms(in: prefix) }.value
            do {
                let status = try await installer.launchWithProgress()
                guard status == 0, let previous else { return }
                let scan = Task.detached { try? GameEntry.installedGame(in: prefix, since: previous) }
                guard let entry = await scan.value,
                      let pending = InstalledGameRegistry.shared.game(id: game.id),
                      pending.bottleURL == prefix, pending.mainExe == nil, pending.installerURL == game.installerURL,
                      bottle.isAvailable else { return }
                detectedProgram = try prepareProgram(entry.url, in: bottle, game: pending.selecting(entry.url),
                                                     register: true)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func locate(in game: InstalledGame) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.exe]
        panel.directoryURL = game.bottleURL.appending(path: "drive_c")
        panel.prompt = String(localized: "open.run")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let bottle = bottles.first(where: { $0.url == game.bottleURL }),
                  let entry = try GameEntry.discover(url).first, entry.kind != .utility,
                  entry.kind != .installer, entry.url != game.installerURL else {
                error = String(localized: "open.invalid")
                return
            }
            try finish(entry.url, in: bottle, game: game.selecting(entry.url), register: true, play: true)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
