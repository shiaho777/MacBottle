//
//  GameDetailSheet.swift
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
import ImageIO
import MacBottleKit

extension GameGenre {
    var label: String {
        switch self {
        case .action: return String(localized: "games.genre.action")
        case .adventure: return String(localized: "games.genre.adventure")
        case .puzzle: return String(localized: "games.genre.puzzle")
        case .strategy: return String(localized: "games.genre.strategy")
        case .simulation: return String(localized: "games.genre.simulation")
        case .racing: return String(localized: "games.genre.racing")
        case .other: return String(localized: "games.genre.other")
        }
    }
}

extension CatalogGame {
    var category: GameGenre { genre ?? .other }

    func represents(_ game: InstalledGame) -> Bool {
        game.id == libraryID || game.packageDigest == sha256
    }

    var localizedSummary: String {
        if Locale.preferredLanguages.first?.hasPrefix("zh") == true { return summaryZH ?? summary }
        return summary
    }

    var fileSize: String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct GameCoverImage: View {
    private static let images: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()

    private let image: NSImage
    private let verticalFocus: CGFloat

    init?(game: CatalogGame) {
        guard let url = game.coverURL else { return nil }
        verticalFocus = game.cover?.focusY ?? 0.5
        if let cached = Self.images.object(forKey: url as NSURL) {
            image = cached
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 800
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            image = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
            Self.images.setObject(image, forKey: url as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
        }
    }

    var body: some View {
        Color.clear.aspectRatio(2, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let scale = max(proxy.size.width / image.size.width, proxy.size.height / image.size.height)
                    let width = scale * image.size.width
                    let height = scale * image.size.height
                    Image(nsImage: image)
                        .resizable().interpolation(.high)
                        .frame(width: width, height: height)
                        .offset(x: (proxy.size.width - width) / 2,
                                y: (proxy.size.height - height) * verticalFocus)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

struct GameDetailSheet: View {
    let game: CatalogGame

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let cover = GameCoverImage(game: game) {
                cover
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium))
                    .frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                Text(verbatim: game.title)
                    .font(.system(size: 24, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: game.localizedSummary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text("games.release").foregroundStyle(.secondary)
                    Text(verbatim: game.version + "  ·  " + game.category.label + "  ·  " + game.fileSize)
                }
                GridRow {
                    Text("games.entry").foregroundStyle(.secondary)
                    Text(verbatim: game.executable).lineLimit(2).truncationMode(.middle)
                }
                GridRow {
                    Text("games.host").foregroundStyle(.secondary)
                    Text(verbatim: game.download.host ?? game.download.absoluteString).textSelection(.enabled)
                }
                GridRow {
                    Text("games.publisher").foregroundStyle(.secondary)
                    Link(destination: game.homepage) {
                        Label(game.homepage.host ?? game.title, systemImage: "arrow.up.right.square")
                    }
                }
            }
            DisclosureGroup("games.sourceDetails") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: game.download.absoluteString)
                    Text(verbatim: "SHA-256  " + game.sha256).monospaced()
                }
                .textSelection(.enabled)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            Label("games.trust", systemImage: "checkmark.shield")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GameTransferProgress: View {
    let stage: GamePackage.Stage

    var body: some View {
        switch stage {
        case .downloading(let value):
            bar("games.downloading", value)
        case .verifying:
            ProgressView("games.verifying").controlSize(.small)
        case .extracting(let value):
            bar("games.extracting", value)
        }
    }

    private func bar(_ label: LocalizedStringKey, _ value: Double) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(label)
                Spacer()
                Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            ProgressView(value: value)
        }
    }
}

extension GameInstaller {
    static func message(for error: Error) -> String {
        if let error = error as? GamePackageError {
            switch error {
            case .catalog: return String(localized: "games.error.catalog")
            case .download: return String(localized: "games.error.download")
            case .checksum: return String(localized: "games.error.checksum")
            case .archive: return String(localized: "games.error.archive")
            case .size: return String(localized: "games.error.size")
            case .missingEntry: return String(localized: "games.error.entry")
            }
        }
        if error is URLError { return String(localized: "games.error.download") }
        return error.localizedDescription
    }
}

struct DownloadsView: View {
    @State private var center = DownloadCenter.shared
    @State private var library: [InstalledGame] = []
    @Environment(GameOpener.self) private var opener

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                PageTitle(title: "downloads.title")
                if let message = center.historyError {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if center.jobs.isEmpty {
                    EmptyStateCard(systemImage: "arrow.down.circle", title: "downloads.empty",
                                   message: "downloads.hint", actionTitle: "games.discover") {
                        NotificationCenter.default.post(name: .showDiscover, object: nil)
                    }
                }
                if center.count > 0 {
                    SectionHeader(title: "downloads.active")
                    ForEach(center.jobs.filter { $0.status.unfinished }) { job in row(job) }
                }
                let history = center.jobs.filter { !$0.status.unfinished }
                if !history.isEmpty {
                    HStack {
                        SectionHeader(title: "downloads.history")
                        Spacer()
                        Button("downloads.clear") { center.clearHistory() }
                            .buttonStyle(BounceButtonStyle(.secondary))
                    }
                    ForEach(history) { job in row(job) }
                }
            }
            .padding(28)
        }
        .background(AppBackground())
        .navigationTitle("downloads.title")
        .onAppear { library = InstalledGameRegistry.shared.all() }
        .onReceive(NotificationCenter.default.publisher(for: .macbottleInstalledGamesChanged)) { _ in
            library = InstalledGameRegistry.shared.all()
        }
    }

    private func row(_ job: GameTransfer) -> some View {
        HStack(spacing: 15) {
            if let cover = GameCoverImage(game: job.game) {
                cover.frame(width: 112).clipShape(RoundedRectangle(cornerRadius: AppRadius.small))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: job.game.title).font(.headline)
                Text(verbatim: job.game.version + "  ·  " + job.game.fileSize + "  ·  " +
                     job.started.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                if let stage = center.stages[job.id] {
                    GameTransferProgress(stage: stage)
                } else if let message = job.message {
                    Text(verbatim: message).foregroundStyle(.orange).textSelection(.enabled)
                } else {
                    Text(LocalizedStringKey("downloads." + job.status.rawValue))
                        .foregroundStyle(job.status == .completed ? Color.green : .secondary)
                }
            }
            Spacer(minLength: 6)
            if job.status.unfinished {
                Button("create.cancel") { center.cancel(job.id) }
                    .buttonStyle(BounceButtonStyle(.secondary))
            } else if job.status == .completed && library.contains(where: job.game.represents) {
                Button("games.mine") { NotificationCenter.default.post(name: .showGameLibrary, object: nil) }
                    .buttonStyle(BounceButtonStyle(.secondary))
            } else {
                Button(job.status == .completed ? "games.download" : "setup.retry") {
                    if let source = try? GameCatalog.current().games.first(where: { $0.id == job.game.id }) {
                        opener.download(source)
                    } else {
                        opener.error = String(localized: "games.error.catalog")
                    }
                }
                .buttonStyle(BounceButtonStyle(.secondary))
                .disabled(center.contains(job.game))
            }
        }
        .padding(16)
        .appCard(radius: AppRadius.large)
    }
}

extension Notification.Name {
    static let showDiscover = Notification.Name("app.macbottle.showDiscover")
}

@MainActor
extension InstalledGame {
    var environment: Bottle? {
        guard !needsEnvironment else { return nil }
        return BottleVM.shared.bottles.first { $0.url == bottleURL && $0.isAvailable && !$0.inFlight }
    }

    var environmentAvailable: Bool { needsEnvironment || environment != nil }

    var environmentBusy: Bool {
        if let executableURL, ProgramLaunchCoordinator.shared.isLaunching(programURL: executableURL) { return true }
        if needsEnvironment { return false }
        guard let environment else { return true }
        return BottleForceStop.inUse(environment)
            || (previousEnvironment.flatMap { url in BottleVM.shared.bottles.first { $0.url == url } }
                .map { $0.inFlight || BottleForceStop.inUse($0) } ?? false)
    }
}

struct GameInfoView: View {
    let item: LibraryGame
    let source: CatalogGame?
    let play: () -> Void
    let choose: () -> Void
    let favorite: () -> Void
    let openEnvironment: () -> Void

    @Environment(GameOpener.self) private var opener
    @State private var section = 0
    @State private var program: Program?
    @State private var destination: Bottle?
    @State private var resetting = false

    private var game: InstalledGame { item.game }
    private var usable: Bool { item.playableFile != nil && game.environmentAvailable }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: item.title)
                    .font(.system(size: 24, weight: .bold, design: .rounded)).lineLimit(1)
                Spacer()
                Button(action: favorite) {
                    Image(systemName: game.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(game.isFavorite ? Color.orange : Color.secondary)
                }
                .buttonStyle(BounceButtonStyle(.icon))
                .help(game.isFavorite ? "games.unfavorite" : "games.favorite")
                Button(action: play) {
                    Label(item.playableFile == nil ? "open.locate" : "open.run", systemImage: "play.fill")
                }
                .buttonStyle(BounceButtonStyle(.primary))
                .keyboardShortcut("r", modifiers: .command)
                .disabled(item.playableFile.map {
                    ProgramLaunchCoordinator.shared.isLaunching(programURL: $0)
                } ?? false)
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            Picker("games.details", selection: $section) {
                Text("games.details").tag(0)
                Text("games.preferences").tag(1)
                Text("activity.logs").tag(2)
            }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 390).padding(.vertical, 14)
            if section == 0 {
                overview
            } else if let bottle = game.environment, let file = item.playableFile, let program {
                if section == 1 {
                    ProgramView(program: program, gameTitle: item.title).id(program.url)
                } else {
                    ProgramLogsView(bottle: bottle, programURL: file).id(bottle.url)
                }
            } else {
                VStack(spacing: 18) {
                    Text(!game.environmentAvailable ? "games.bottleHint" :
                        (item.playableFile == nil ? "open.locate" : "env.onFirstPlay"))
                    prepareButton
                    if item.playableFile == nil { Button("games.changeEntry", action: choose) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AppBackground())
        .navigationTitle(item.title)
        .onChange(of: game, initial: true) { loadProgram() }
        .onChange(of: opener.presented?.id) { if opener.presented == nil { loadProgram() } }
        .confirmationDialog("env.reset", isPresented: $resetting, titleVisibility: .visible) {
            Button("env.reset") { opener.playWhenAvailable(game, prepare: true, fresh: true) }
            Button("create.cancel", role: .cancel) {}
        } message: {
            Text("env.resetHint")
        }
        .confirmationDialog("env.switch", isPresented: Binding(
            get: { destination != nil }, set: { if !$0 { destination = nil } }
        ), titleVisibility: .visible, presenting: destination) { bottle in
            Button("env.switch") { switchTo(bottle) }
            Button("create.cancel", role: .cancel) {}
        } message: { bottle in
            Text(verbatim: bottle.settings.name + "\n" + String(localized: "env.switchHint"))
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 20) {
                    if let cover = source.flatMap({ GameCoverImage(game: $0) }) {
                        cover.frame(maxWidth: 270).clipShape(RoundedRectangle(cornerRadius: AppRadius.medium))
                    } else {
                        GameIcon(file: item.playableFile, size: 84)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        if let source {
                            Text(verbatim: source.localizedSummary).fixedSize(horizontal: false, vertical: true)
                            Link(source.homepage.host ?? source.title, destination: source.homepage)
                        }
                        Text(verbatim: [game.version ?? String(localized: "games.local"),
                                        item.lastLaunch?.formatted(.relative(presentation: .named))]
                            .compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(18).appCard()
                VStack(alignment: .leading, spacing: 12) {
                    Label("games.entry", systemImage: "doc.badge.gearshape").font(.headline)
                    Text(verbatim: game.executableURL?.path ?? String(localized: "open.locate"))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        if let file = item.playableFile {
                            Button("games.showFiles") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        }
                        Button("games.changeEntry", action: choose)
                    }
                    .buttonStyle(BounceButtonStyle(.secondary))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18).appCard()
                environmentSection
            }
            .frame(maxWidth: 950).padding(.horizontal, 24).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
    }

    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("env.title", systemImage: "cpu").font(.headline)
            if let bottle = game.environment {
                Text(verbatim: bottle.settings.name + " · " + MacBottleTheme.engineLabel(for: bottle.settings.engineID))
                let references = InstalledGameRegistry.shared.all().filter {
                    $0.id != game.id && !$0.needsEnvironment && $0.bottleURL == bottle.url
                }
                if !references.isEmpty { Text("env.shared").foregroundStyle(.orange) }
            } else {
                Text(game.needsEnvironment ? "env.onFirstPlay" : "games.bottleHint").foregroundStyle(.secondary)
            }
            HStack {
                prepareButton
                if game.environment != nil {
                    Button("library.openBottle", action: openEnvironment)
                }
                if game.canSwitchEnvironment, usable {
                    environmentMenu
                }
            }
            .buttonStyle(BounceButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18).appCard()
    }

    private var prepareButton: some View {
        Button("games.prepare", systemImage: "arrow.down.circle") {
            opener.playWhenAvailable(game, prepare: true)
        }
        .disabled(!usable)
    }

    private var environmentMenu: some View {
        let options = BottleVM.shared.bottles.filter { $0.url != game.bottleURL && $0.isAvailable && !$0.inFlight }
        let others = options.filter { $0.url != game.previousEnvironment }
        return Menu("env.switch") {
            if !game.needsEnvironment { Button("env.reset") { resetting = true } }
            if let previous = options.first(where: { $0.url == game.previousEnvironment }) {
                Button("env.restore") { destination = previous }
            }
            if !others.isEmpty {
                Section("env.reuse") {
                    ForEach(others) { bottle in
                        Button(bottle.settings.name) { destination = bottle }
                    }
                }
            }
        }
        .fixedSize()
        .disabled(game.needsEnvironment && options.isEmpty)
    }

    private func loadProgram() {
        guard let bottle = game.environment, let file = item.playableFile else {
            program = nil
            return
        }
        let selected = bottle.programs.first { $0.url == file } ?? Program(url: file, bottle: bottle)
        if !bottle.programs.contains(selected) { bottle.programs.append(selected) }
        program = selected
    }

    private func switchTo(_ bottle: Bottle) {
        guard !game.environmentBusy, !BottleForceStop.inUse(bottle), bottle.isAvailable, !bottle.inFlight,
              let file = item.playableFile, !BottleVM.shared.preparingGames.contains(file.path) else {
            opener.error = String(localized: "env.busy")
            return
        }
        do {
            try InstalledGameRegistry.shared.bind(game, to: bottle.url)
            if let repair = game.automaticRepair {
                let target = bottle.programs.first { $0.url == file } ?? Program(url: file, bottle: bottle)
                target.settings.automaticCompatibility = repair
            }
            NotificationCenter.default.post(name: .macbottleInstalledGamesChanged, object: nil)
        } catch {
            opener.error = error.localizedDescription
        }
    }
}
