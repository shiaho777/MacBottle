//
//  GameLibraryView.swift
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

struct GameLibraryView: View {
    let discovering: Bool
    let switchPage: (SidebarSelection) -> Void
    let openBottle: (URL) -> Void

    @ViewBuilder private var launchStatus: some View {
        let coordinator = ProgramLaunchCoordinator.shared
        switch coordinator.phase {
        case .launching(let name, _):
            HStack {
                ProgressView().controlSize(.small)
                Text("bottle.launch.launching")
                Text(verbatim: name).foregroundStyle(.secondary)
            }
        case .provisioning(let name, let detail):
            HStack {
                ProgressView().controlSize(.small)
                Text(verbatim: name)
                Text(verbatim: detail).foregroundStyle(.secondary)
            }
        case .failed(let name, let message):
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                VStack(alignment: .leading) {
                    Text(verbatim: name).font(.headline)
                    Text(verbatim: message).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if let bottle = coordinator.activeBottleURL {
                    Button("library.openBottle") { openBottle(bottle) }
                }
                Button("bottle.launch.close") { coordinator.dismiss() }
            }
            .padding().appCard()
        default:
            EmptyView()
        }
    }

    private enum CatalogOrder: String {
        case featured, size, name
    }

    @Environment(GameOpener.self) private var opener
    @Environment(\.scenePhase) private var phase
    @AppStorage("gameLibrary.listView") private var listView = false
    @AppStorage("gameLibrary.sort") private var order = LibraryGame.Order.recent
    @AppStorage("gameLibrary.catalogSort") private var catalogOrder = CatalogOrder.featured
    @State private var catalog: GameCatalog?
    @State private var installed: [LibraryGame] = []
    @State private var detailID: String?
    @State private var query = ""
    @State private var genre: GameGenre?
    @State private var favoritesOnly = false
    @State private var syncing = false
    @State private var notice: String?
    @State private var removing: LibraryGame?
    @State private var renaming: LibraryGame?
    @State private var draft = ""
    @State private var generation = 0
    @State private var featuredID = "supertuxkart"

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func visible(in games: [CatalogGame]) -> [LibraryGame] {
        let term = search
        return installed.filter { item in
            guard !favoritesOnly || item.game.isFavorite else { return false }
            if term.isEmpty { return true }
            let names = [item.title, item.game.executableURL?.lastPathComponent ?? ""]
            if let source = games.first(where: { $0.represents(item.game) }) {
                return source.matches(term, including: names + [source.category.label])
            }
            return term.split(whereSeparator: \.isWhitespace).allSatisfy { word in
                names.contains { $0.localizedStandardContains(String(word)) }
            }
        }.sorted { $0.belongsBefore($1, order: order) }
    }

    private func available(in games: [CatalogGame]) -> [CatalogGame] {
        let ids = Set(installed.map(\.id))
        let digests = Set(installed.compactMap { $0.game.packageDigest })
        let term = search
        let filtered = games.filter {
            !ids.contains($0.libraryID) && !digests.contains($0.sha256) &&
                (term.isEmpty || $0.matches(term, including: [$0.category.label]))
        }
        switch catalogOrder {
        case .featured: return filtered
        case .size: return filtered.sorted { $0.bytes < $1.bytes }
        case .name: return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    var body: some View {
        let games = catalog?.games ?? []
        let mine = visible(in: games)
        let downloads = available(in: games)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                launchStatus
                pageHeader
                if !search.isEmpty {
                    if mine.isEmpty && downloads.isEmpty {
                        ContentUnavailableView.search(text: search)
                    }
                    if !mine.isEmpty {
                        SectionHeader(title: "games.mine")
                        myGames(mine)
                    }
                    if !downloads.isEmpty {
                        SectionHeader(title: "games.discover")
                        discover(downloads)
                    }
                } else if discovering {
                    discover(downloads)
                } else {
                    myGames(mine)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 32)
            .frame(maxWidth: 1536, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .id(discovering)
        .onChange(of: discovering) {
            genre = nil
            query = ""
            favoritesOnly = false
        }
        .background(AppBackground())
        .navigationTitle("library.title")
        .navigationDestination(item: $detailID) { id in
            if let item = installed.first(where: { $0.id == id }) {
                GameInfoView(item: item, source: catalog?.games.first { $0.represents(item.game) },
                             play: { play(item, available: item.game.environmentAvailable) },
                             choose: { chooseFile(item) },
                             favorite: { edit(item, favorite: !item.game.isFavorite) },
                             openEnvironment: { openBottle(item.game.bottleURL) })
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "library.search")
        .task {
            do {
                catalog = try GameCatalog.current()
            } catch {
                notice = GameInstaller.message(for: error)
            }
        }
        .task(id: generation) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: .macbottleInstalledGamesChanged)) { _ in
            generation += 1
        }
        .onChange(of: opener.presented?.id) { _, id in
            if id == nil { generation += 1 }
        }
        .onChange(of: phase) { _, value in
            if value == .active { generation += 1 }
        }
        .onChange(of: query) { _, _ in
            genre = nil
            favoritesOnly = false
        }
        .alert("games.rename", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { item in
            TextField("games.name", text: $draft)
            Button("games.save") { edit(item, title: draft) }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 120)
            Button("create.cancel", role: .cancel) {}
        }
        .confirmationDialog("games.removeTitle", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("open.remove", role: .destructive) {
                do {
                    try InstalledGameRegistry.shared.remove(id: item.id)
                    changed()
                } catch {
                    opener.error = error.localizedDescription
                }
            }
            Button("create.cancel", role: .cancel) {}
        } message: { item in
            Text(verbatim: item.title + "\n" + String(localized: "games.removeHint"))
        }
    }

    private var pageHeader: some View {
        HStack(spacing: 10) {
            PageTitle(title: discovering ? "games.discover" : "games.mine")
            Spacer(minLength: 6)
            if discovering {
                if syncing {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(BounceButtonStyle(.icon))
                    .help("games.refresh")
                    .accessibilityLabel("games.refresh")
                }
            } else if !installed.isEmpty {
                Button {
                    listView.toggle()
                } label: {
                    Image(systemName: listView ? "square.grid.2x2" : "list.bullet")
                }
                .buttonStyle(BounceButtonStyle(.icon))
                .help(listView ? "games.gridView" : "games.listView")
                .accessibilityLabel(listView ? "games.gridView" : "games.listView")
                Button {
                    favoritesOnly.toggle()
                } label: {
                    Image(systemName: favoritesOnly ? "star.fill" : "star")
                        .foregroundStyle(favoritesOnly ? Color.orange : .primary)
                }
                .buttonStyle(BounceButtonStyle(.icon))
                .help("games.favorites")
                .accessibilityLabel("games.favorites")
                .accessibilityAddTraits(favoritesOnly ? .isSelected : [])
                Menu {
                    Picker("programs.sort.section", selection: $order) {
                        Text("games.recent").tag(LibraryGame.Order.recent)
                        Text("games.added").tag(LibraryGame.Order.added)
                        Text("games.byName").tag(LibraryGame.Order.title)
                    }
                } label: {
                    Label("programs.sort.section", systemImage: "arrow.up.arrow.down")
                }
                .labelStyle(.iconOnly)
                .menuIndicator(.hidden)
                .fixedSize()
                .controlSize(.large)
                .help("programs.sort.section")
            }
            Button {
                opener.pick(review: true)
            } label: {
                Label("open.add", systemImage: "plus")
            }
            .buttonStyle(BounceButtonStyle(discovering ? .secondary : .primary))
            .help("open.pick.message")
        }
    }

    @ViewBuilder private func myGames(_ items: [LibraryGame]) -> some View {
        if installed.isEmpty && search.isEmpty {
            dropTarget
        } else if items.isEmpty && favoritesOnly {
            emptyFilter("games.noFavorites") { favoritesOnly = false }
        } else {
            let layout: GridItem.Size = listView ? .flexible() : .adaptive(minimum: 244)
            LazyVGrid(columns: [GridItem(layout, spacing: AppSpacing.grid)], spacing: listView ? 10 : 20) {
                ForEach(items) { item in
                    installedCard(item)
                }
            }
        }
    }

    private var dropTarget: some View {
        VStack(spacing: 18) {
            Button {
                opener.pick(review: true)
            } label: {
                VStack(spacing: 10) {
                    AppIconTile(systemImage: "folder.badge.plus", size: 64)
                        .padding(.bottom, 8)
                    Text("games.dropTitle").font(.title2.bold())
                    Text("games.dropHint").font(.body).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 370)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 48)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .appCard(radius: AppRadius.large)
            }
            .buttonStyle(BounceButtonStyle(.card))
            Button {
                switchPage(.discover)
            } label: {
                Label("games.discover", systemImage: "safari.fill")
            }
            .buttonStyle(BounceButtonStyle(.secondary))
        }
    }

}

extension GameLibraryView {
    private func installedCard(_ item: LibraryGame) -> some View {
        let game = item.game
        let ready = item.playableFile != nil
        let source = catalog?.games.first { $0.represents(game) }
        let available = game.environmentAvailable
        let cover = source.flatMap { GameCoverImage(game: $0) }
        let hint: LocalizedStringKey = available ? (ready ? "open.run" : "open.locate") : "games.bottleHint"
        return VStack(spacing: 10) {
            if !listView {
                Button { play(item, available: available) } label: {
                    Group {
                        if let cover {
                            cover
                        } else {
                            AppColor.canvas.aspectRatio(2, contentMode: .fit)
                                .overlay { GameIcon(file: item.playableFile, size: 72) }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: !available ? "exclamationmark.triangle" : (ready ? "play.fill" : "folder"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.65), in: Circle())
                            .padding(10)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(BounceButtonStyle(.card))
                .help(hint)
                .focusable(false)
                .accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                Button { detailID = item.id } label: {
                    HStack(spacing: 12) {
                        if listView {
                            if let cover {
                                cover.frame(width: 100).clipShape(RoundedRectangle(cornerRadius: 10))
                            } else {
                                GameIcon(file: item.playableFile)
                            }
                        }
                        installedTitle(item, available: available)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(BounceButtonStyle(.card))
                .help("games.details")
                .accessibilityHint("games.details")
                if listView {
                    Button { play(item, available: available) } label: { Image(systemName: "play.fill") }
                        .buttonStyle(BounceButtonStyle(.icon)).help(hint)
                }
                gameControls(item)
            }
            .padding(.horizontal, listView ? 4 : 7)
        }
        .padding(listView ? 12 : 6)
        .padding(.bottom, listView ? 0 : 6)
        .appCard(radius: listView ? AppRadius.medium : AppRadius.large)
        .contextMenu { actions(item) }
    }

    private func play(_ item: LibraryGame, available: Bool) {
        let game = item.game
        if !available {
            opener.error = String(localized: "games.bottleHint")
        } else if item.playableFile != nil {
            opener.playWhenAvailable(game)
        } else if game.mainExe == nil {
            opener.open(game.bottleURL, in: game.bottleURL, installed: game)
        } else {
            chooseFile(item)
        }
    }

    private func installedTitle(_ item: LibraryGame, available: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.title).font(.system(size: 15, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.8)
            Group {
                if !available {
                    Text("games.bottleUnavailable").foregroundStyle(.orange)
                } else if item.playableFile == nil {
                    Text("open.locate").foregroundStyle(.orange)
                } else if item.game.needsEnvironment {
                    Text("env.onFirstPlay")
                } else if let date = item.lastLaunch {
                    Text(verbatim: date.formatted(.relative(presentation: .named)))
                } else {
                    Text(verbatim: item.game.version ?? String(localized: "games.local"))
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    private func gameControls(_ item: LibraryGame) -> some View {
        let game = item.game
        return HStack(spacing: 8) {
            Button {
                edit(item, favorite: !game.isFavorite)
            } label: {
                Image(systemName: game.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(game.isFavorite ? Color.orange : Color.secondary)
                    .frame(width: 22, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(BounceButtonStyle())
            .help(game.isFavorite ? "games.unfavorite" : "games.favorite")
            .accessibilityLabel(game.isFavorite ? "games.unfavorite" : "games.favorite")
            Menu {
                actions(item)
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("open.advanced")
        }
    }

    @ViewBuilder private func actions(_ item: LibraryGame) -> some View {
        let game = item.game
        Button("games.details", systemImage: "info.circle") { detailID = item.id }
        if let file = item.playableFile {
            Button("games.prepare", systemImage: "checkmark.icloud") {
                opener.playWhenAvailable(game, prepare: true)
            }
            .disabled(!game.environmentAvailable)
            Button("open.advanced", systemImage: "slider.horizontal.3") {
                opener.open(file, in: game.bottleURL, review: true, installed: game)
            }
            Button("games.showFiles", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
        Button("button.rename", systemImage: "pencil") {
            draft = item.title
            renaming = item
        }
        Button("games.changeEntry", systemImage: "doc.badge.gearshape") { chooseFile(item) }
        if !game.needsEnvironment {
            Button("library.openBottle", systemImage: "gearshape") { openBottle(game.bottleURL) }
        }
        if let url = game.installerURL {
            Button("open.reinstall") { opener.open(url, in: game.bottleURL, review: true) }
        }
        Divider()
        Button("open.remove", role: .destructive) { removing = item }
    }

    private func discover(_ games: [CatalogGame]) -> some View {
        let genres = Set(games.map(\.category))
        let selection = genres.count > 1 ? genre.flatMap { genres.contains($0) ? $0 : nil } : nil
        let filtered = games.filter { selection == nil || $0.category == selection }
        return VStack(alignment: .leading, spacing: 18) {
            if let notice {
                Text(verbatim: notice).font(.callout).foregroundStyle(.secondary)
            }
            if selection == nil, search.isEmpty, catalogOrder == .featured, games.count > 1 {
                let featured = games.filter { $0.coverURL != nil }
                if !featured.isEmpty {
                    FeaturedGameView(games: featured, selection: $featuredID)
                }
            }
            if !games.isEmpty {
                HStack(spacing: 12) {
                    if genres.count > 1 {
                        let categories = GameGenre.allCases.filter(genres.contains)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                AppFilterChip(title: "library.filter.all", isSelected: selection == nil,
                                              systemImage: "square.grid.2x2.fill", iconColor: AppColor.ink) {
                                    genre = nil
                                }
                                ForEach(categories, id: \.self) { category in
                                    AppFilterChip(title: LocalizedStringKey(category.label),
                                                  isSelected: selection == category,
                                                  systemImage: category.icon.name, iconColor: category.icon.color) {
                                        genre = selection == category ? nil : category
                                    }
                                }
                            }
                            .fixedSize()
                            Menu {
                                Picker("games.genre", selection: $genre) {
                                    Text("library.filter.all").tag(nil as GameGenre?)
                                    ForEach(categories, id: \.self) { category in
                                        Label(category.label, systemImage: category.icon.name)
                                            .tag(Optional(category))
                                    }
                                }
                            } label: {
                                Label(selection?.label ?? String(localized: "games.genre"),
                                      systemImage: "line.3.horizontal.decrease.circle")
                            }
                            .fixedSize()
                        }
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Picker("programs.sort.section", selection: $catalogOrder) {
                            Text("games.featured").tag(CatalogOrder.featured)
                            Text("games.bySize").tag(CatalogOrder.size)
                            Text("games.byName").tag(CatalogOrder.name)
                        }
                    } label: {
                        Label(sortLabel, systemImage: "arrow.up.arrow.down")
                            .font(.callout.weight(.medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("programs.sort.section")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 218), spacing: 18)], spacing: 24) {
                    ForEach(filtered) { game in
                        DownloadCard(game: game) { opener.download(game) }
                    }
                }
            } else if search.isEmpty && catalog != nil {
                EmptyStateCard(systemImage: "checkmark.circle", title: "games.allAdded",
                               message: "games.mine", actionTitle: "activity.openLibrary") {
                    switchPage(.library)
                }
            }
        }
    }

    private var sortLabel: LocalizedStringKey {
        switch catalogOrder {
        case .featured: return "games.featured"
        case .size: return "games.bySize"
        case .name: return "games.byName"
        }
    }

    private func emptyFilter(_ message: LocalizedStringKey, reset: @escaping () -> Void) -> some View {
        HStack {
            Text(message).foregroundStyle(.secondary)
            Button("library.empty.filtered.reset", action: reset).buttonStyle(.link)
        }
        .frame(maxWidth: .infinity)
        .padding().appCard()
    }

    private func chooseFile(_ item: LibraryGame) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.exe]
        panel.directoryURL = item.playableFile?.deletingLastPathComponent()
            ?? item.game.sourceFolder ?? item.game.bottleURL.appending(path: "drive_c")
        panel.prompt = String(localized: "games.save")
        panel.message = String(localized: "games.changeHint")
        panel.begin { result in
            guard result == .OK, let file = panel.url else { return }
            guard let entry = try? GameEntry.discover(file).first else {
                opener.error = String(localized: "games.invalidEntry")
                return
            }
            edit(item, entry: entry)
        }
    }

    private func edit(_ item: LibraryGame, title: String? = nil, favorite: Bool? = nil, entry: GameEntry? = nil) {
        do {
            try InstalledGameRegistry.shared.update(id: item.id, title: title, favorite: favorite, entry: entry)
            changed()
        } catch is GameEntry.DiscoveryError {
            opener.error = String(localized: "games.invalidEntry")
        } catch {
            opener.error = error.localizedDescription
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: .macbottleInstalledGamesChanged, object: nil)
    }

    private func reload() async {
        let names = Dictionary(BottleVM.shared.bottles.map { ($0.url, $0.settings.name) },
                               uniquingKeysWith: { first, _ in first })
        let items = await Task.detached(priority: .userInitiated) {
            let store = InstalledGameRegistry.shared
            return store.all().map { LibraryGame($0, bottleName: names[$0.bottleURL]) }
        }.value
        guard !Task.isCancelled else { return }
        installed = items
        if let detailID, !items.contains(where: { $0.id == detailID }) { self.detailID = nil }
        if items.isEmpty { favoritesOnly = false }
    }

    private func refresh() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let latest = try await GameCatalog.refresh()
            notice = latest == catalog ? String(localized: "games.current") : String(localized: "games.updated")
            catalog = latest
        } catch {
            notice = String(localized: "games.refreshFailed")
        }
    }
}

private extension GameGenre {
    var icon: (name: String, color: Color) {
        switch self {
        case .action: return ("bolt.fill", .orange)
        case .adventure: return ("map.fill", .teal)
        case .puzzle: return ("puzzlepiece.extension.fill", .purple)
        case .strategy: return ("flag.fill", .indigo)
        case .simulation: return ("leaf.fill", .green)
        case .racing: return ("car.fill", .pink)
        case .other: return ("gamecontroller.fill", AppColor.ink)
        }
    }
}

private struct FeaturedGameView: View {
    let games: [CatalogGame]
    @Binding var selection: String
    @Environment(GameOpener.self) private var opener
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let game = games.first(where: { $0.id == selection }) ?? games.first,
           let cover = GameCoverImage(game: game) {
            HStack(spacing: AppSpacing.extraLarge) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .symbolEffect(.bounce, value: reduceMotion ? "" : game.id)
                                .accessibilityHidden(true)
                            Text("games.spotlight")
                        }
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(AppColor.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(AppColor.surface, in: Capsule())
                        .fixedSize()
                        Text(verbatim: game.category.label + "  ·  " + game.fileSize)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    Text(verbatim: game.title)
                        .font(.system(size: 31, weight: .heavy, design: .rounded))
                        .tracking(-0.6)
                        .lineLimit(2).minimumScaleFactor(0.76)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: game.localizedSummary)
                        .font(.system(size: 14, design: .rounded))
                        .foregroundStyle(.primary.opacity(0.76))
                        .lineSpacing(2)
                        .lineLimit(3)
                    Spacer(minLength: 10)
                    HStack(spacing: 8) {
                        download(game)
                        Spacer(minLength: 0)
                        if games.count > 1 {
                            arrow(-1, symbol: "chevron.left", title: "games.previous")
                            arrow(1, symbol: "chevron.right", title: "games.next")
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { opener.download(game) } label: {
                    cover
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous))
                }
                .buttonStyle(BounceButtonStyle(.card))
                .id(game.id)
                .transition(.asymmetric(insertion: .scale(scale: 0.9).combined(with: .opacity),
                                        removal: .opacity))
                .frame(maxWidth: .infinity)
                .focusable(false)
                .accessibilityHidden(true)
            }
            .padding(AppSpacing.large)
            .frame(minHeight: 218, maxHeight: 310)
            .fixedSize(horizontal: false, vertical: true)
            .appCard(radius: AppRadius.large, highlighted: true)
            .animation(reduceMotion ? nil : AppMotion.rebound, value: game.id)
        }
    }

    private func download(_ game: CatalogGame) -> some View {
        Button { opener.download(game) } label: {
            Label("games.download", systemImage: "arrow.down")
        }
        .buttonStyle(BounceButtonStyle(.primary))
        .accessibilityLabel(Text(verbatim: game.title) + Text(" ") + Text("games.download"))
    }

    private func arrow(_ step: Int, symbol: String, title: LocalizedStringKey) -> some View {
        Button {
            guard !games.isEmpty else { return }
            let index = games.firstIndex { $0.id == selection } ?? 0
            selection = games[(index + games.count + step) % games.count].id
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(BounceButtonStyle(.icon))
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct DownloadCard: View {
    let game: CatalogGame
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 11) {
                Group {
                    if let cover = GameCoverImage(game: game) {
                        cover
                    } else {
                        AppColor.surface.aspectRatio(2, contentMode: .fit)
                            .overlay { Image(systemName: "gamecontroller").font(.largeTitle) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous))
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: game.title)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.78)
                        Text(verbatim: game.category.label + "  ·  " + game.fileSize)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(hovering ? AppColor.onAccent : AppColor.ink)
                        .frame(width: 32, height: 32)
                        .background(hovering ? AppColor.accent : AppColor.tint, in: Circle())
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(BounceButtonStyle(.card))
        .help(game.title + "\n" + game.localizedSummary)
        .accessibilityHint("games.download")
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : AppMotion.quick, value: hovering)
    }
}
