//
//  RecipeLibraryView.swift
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

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MacBottleKit

/// Global library of every recipe MacBottle currently knows about.
///
/// This is the "what games can I run on this Mac?" view. It sits at the
/// top of the sidebar as a peer to individual bottles, so the user has a
/// single destination for browsing and searching shipped + synced
/// recipes without drilling into a particular bottle first.
///
/// Reads through `RecipeStore.shared`, which merges bundled recipes with
/// the remote sync cache. The view re-queries on every appear so post-
/// sync additions show up immediately.
struct RecipeLibraryView: View {
    var resetToken: Int = 0
    var openBottle: (URL) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var recipes: [Recipe] = []
    @State private var didLoad = false
    @State private var installedIDs: Set<String> = []
    @State private var installedGames: [InstalledGame] = []
    @State private var query: String = ""
    @State private var dropped: URL?
    @State private var identifying = false
    @State private var suggestions: [GameIdentity] = []
    @State private var filter: LibraryFilter = .all
    @State private var selectedRecipe: Recipe?
    @State private var installRequest: InstallRequest?

    private struct InstallRequest: Identifiable {
        let id = UUID()
        let recipe: Recipe
        let installerURL: URL
    }

    private enum LibraryFilter: Hashable {
        case all
        case installed
        case tier(CompatibilityTier)

        var title: LocalizedStringKey {
            switch self {
            case .all: return "library.filter.all"
            case .installed: return "library.filter.installed"
            case .tier(.benchmark): return "compatibility.benchmark"
            case .tier(.platinum): return "compatibility.platinum"
            case .tier(.gold): return "compatibility.gold"
            case .tier(.silver): return "compatibility.silver"
            case .tier(.bronze): return "compatibility.bronze"
            case .tier(.broken): return "compatibility.broken"
            }
        }

        func matches(_ recipe: Recipe, installedIDs: Set<String>) -> Bool {
            switch self {
            case .all:
                return true
            case .installed:
                return installedIDs.contains(recipe.id)
            case .tier(let tier):
                return recipe.compatibility == tier
            }
        }
    }

    private let columns = [
        GridItem(.adaptive(minimum: 214), spacing: AppSpacing.grid)
    ]

    private var filterOptions: [LibraryFilter] {
        [
            .all,
            .installed,
            .tier(.platinum),
            .tier(.gold),
            .tier(.silver),
            .tier(.bronze),
            .tier(.broken),
            .tier(.benchmark)
        ]
    }

    var body: some View {
        Group {
            if !didLoad {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if recipes.isEmpty && installedGames.isEmpty {
                emptyState
            } else {
                content
            }
        }
        .background(AppBackground())
        .dropDestination(for: URL.self) { items, _ in
            guard items.count == 1, let file = items.first, file.isFileURL,
                  file.pathExtension.lowercased() == "exe" else { return false }
            identify(file)
            return true
        }
        .defaultScrollAnchor(.top)
        .id(resetToken)
        .navigationTitle("library.title")
        .navigationSubtitle(Text(verbatim: statsLine))
        .searchable(text: $query, placement: .toolbar, prompt: "library.search")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    pickInstaller()
                } label: {
                    Label("library.installExe", systemImage: "plus.app")
                }
                .help("library.installExe")
            }
            ToolbarItem {
                Button {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .data]
                    if panel.runModal() == .OK, let url = panel.url { identify(url) }
                } label: {
                    Label("identity.identify", systemImage: "doc.viewfinder")
                }
                .help("identity.drop")
            }
        }
        .task {
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .macbottleRecipesChanged)) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .macbottleInstalledGamesChanged)) { _ in
            reload()
        }
        .sheet(item: $selectedRecipe) { recipe in
            GameDetailSheet(recipe: recipe)
        }
        .sheet(item: $installRequest) { request in
            GameDetailSheet(recipe: request.recipe, installerURL: request.installerURL)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MacBottleTheme.sectionSpacing) {
                if let dropped {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(verbatim: dropped.lastPathComponent).font(.headline)
                            Spacer()
                            Button("game.detail.cancel") { self.dropped = nil }
                        }
                        if identifying {
                            ProgressView().controlSize(.small)
                        } else if suggestions.isEmpty {
                            Text("identity.none").foregroundStyle(.secondary)
                        }
                        ForEach(suggestions, id: \.recipe.id) { match in
                            IdentityRow(match: match) {
                                Button("identity.details") { selectedRecipe = match.recipe }
                            }
                        }
                    }
                } else if query.isEmpty && filter == .all {
                    headerSection
                }
                libraryToolbar
                resultsSection
            }
            .padding(.horizontal, MacBottleTheme.pagePadding)
            .padding(.top, MacBottleTheme.pagePadding)
            .padding(.bottom, AppSpacing.doubleExtraLarge)
        }
    }

    @ViewBuilder
    private var headerSection: some View {
        if continueGames.isEmpty {
            welcomeCard
        } else {
            continueSection
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        if filtered.isEmpty && filteredLocalGames.isEmpty {
            filteredEmptyState
        } else {
            LazyVGrid(columns: columns, spacing: AppSpacing.grid) {
                ForEach(filtered) { recipe in
                    recipeCell(recipe)
                }
                ForEach(filteredLocalGames) { game in
                    installationCard(game)
                }
            }
        }
    }

    private func recipeCell(_ recipe: Recipe) -> some View {
        Button {
            selectedRecipe = recipe
        } label: {
            RecipeCard(
                recipe: recipe,
                installed: installedIDs.contains(recipe.id)
            )
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(verbatim: recipe.compatibility.localizedName + ", " + recipe.renderer.displayName))
        .contextMenu {
            Button("library.details", systemImage: "info.circle") {
                selectedRecipe = recipe
            }
            if let game = installedGames.first(where: { $0.recipeID == recipe.id }) {
                Button("library.openBottle", systemImage: "shippingbox") {
                    openBottle(game.bottleURL)
                }
            }
            Divider()
            Button("library.copyID", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(recipe.id, forType: .string)
            }
        }
    }

    private var localGames: [InstalledGame] {
        let catalogIDs = Set(recipes.map(\.id))
        return installedGames.filter { !catalogIDs.contains($0.recipeID) }
    }

    private var filteredLocalGames: [InstalledGame] {
        guard filter == .all || filter == .installed else { return [] }
        return localGames.filter { game in
            query.isEmpty || installationName(game).localizedCaseInsensitiveContains(query)
                || bottleName(for: game.bottleURL).localizedCaseInsensitiveContains(query)
        }
    }

    private func installationName(_ game: InstalledGame) -> String {
        guard let path = game.mainExe, let name = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last else {
            return bottleName(for: game.bottleURL)
        }
        return String(name)
    }

    private var statsLine: String {
        String(
            format: String(localized: "library.stats %lld %lld"),
            recipes.count + localGames.count,
            installedGames.count
        )
    }

    private var continueGames: [InstalledGame] {
        installedGames
            .sorted { $0.installedAt > $1.installedAt }
            .prefix(4)
            .map { $0 }
    }

    private var filtered: [Recipe] {
        recipes.filter { recipe in
            let matchesQuery = query.isEmpty
                || recipe.title.localizedCaseInsensitiveContains(query)
                || recipe.id.localizedCaseInsensitiveContains(query)
                || GameIdentity.aliases(for: recipe.id).contains { $0.localizedCaseInsensitiveContains(query) }
            return matchesQuery && filter.matches(recipe, installedIDs: installedIDs)
        }
    }

    private var welcomeCard: some View {
        HStack(spacing: 18) {
            AppIconTile(systemImage: "gamecontroller.fill", size: 56)

            VStack(alignment: .leading, spacing: 4) {
                Text("library.welcome.title")
                    .font(.title3.weight(.bold))
                Text("library.welcome.message")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button("library.installExe") {
                pickInstaller()
            }
            .appPrimaryButton()
            .controlSize(.large)
        }
        .padding(AppSpacing.page)
        .appCard()
    }

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("library.recentInstallations")
                    .font(.headline)
                Spacer()
                Text(verbatim: "\(continueGames.count)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(continueGames) { game in
                        installationCard(game)
                            .frame(width: 300)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func installationCard(_ game: InstalledGame) -> some View {
        let recipe = recipes.first { $0.id == game.recipeID }
        return ContinuePlayingCard(
            title: recipe?.title ?? installationName(game),
            iconURL: recipe?.iconURL,
            tier: recipe?.compatibility,
            bottleName: bottleName(for: game.bottleURL)
        ) {
            if let recipe {
                selectedRecipe = recipe
            } else {
                openBottle(game.bottleURL)
            }
        }
    }

    private var libraryToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("library.browse")
                    .font(.headline)
                Spacer()
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppSpacing.small) {
                    ForEach(filterOptions, id: \.self) { option in
                        AppFilterChip(title: option.title, isSelected: filter == option, count: count(for: option)) {
                            withAnimation(AppMotion.standard(reduceMotion: reduceMotion)) {
                                filter = option
                            }
                        }
                    }
                }
                .fixedSize()

                Picker("library.browse", selection: $filter) {
                    ForEach(filterOptions, id: \.self) { option in
                        (Text(option.title) + Text(verbatim: " (\(count(for: option)))")).tag(option)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var filteredEmptyState: some View {
        VStack(spacing: 14) {
            AppIconTile(systemImage: "line.3.horizontal.decrease.circle", size: 56)
            Text("library.empty.filtered.title")
                .font(.title3.weight(.semibold))
            Text("library.empty.filtered.message")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("library.empty.filtered.reset") {
                withAnimation(AppMotion.standard(reduceMotion: reduceMotion)) {
                    filter = .all
                    query = ""
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var emptyState: some View {
        EmptyStateCard(
            systemImage: "gamecontroller.fill",
            title: "library.empty.title",
            message: "library.empty.message",
            actionTitle: "library.installExe"
        ) {
            pickInstaller()
        }
        .background(AppBackground())
    }

    private func count(for option: LibraryFilter) -> Int {
        switch option {
        case .all: return recipes.count + localGames.count
        case .installed: return installedGames.count
        case .tier: return recipes.filter { option.matches($0, installedIDs: installedIDs) }.count
        }
    }

    private func bottleName(for url: URL) -> String {
        BottleVM.shared.bottles
            .first(where: { $0.url == url })?
            .settings.name ?? url.lastPathComponent
    }

    private func identify(_ file: URL) {
        dropped = file
        identifying = true
        suggestions = []
        let catalog = recipes
        Task {
            let found = await Task.detached { GameIdentity.identify(file, recipes: catalog) }.value
            guard dropped == file else { return }
            suggestions = found
            identifying = false
        }
    }

    private func pickInstaller() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [
            UTType(filenameExtension: "exe") ?? .data,
            UTType(filenameExtension: "msi") ?? .data
        ].compactMap { $0 }
        panel.allowsOtherFileTypes = true
        panel.message = String(localized: "library.installExe.panel")
        panel.prompt = String(localized: "library.installExe.prompt")
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            let title = url.deletingPathExtension().lastPathComponent
            let recipe = Recipe(
                id: "generic.\(UUID().uuidString.lowercased())",
                title: title,
                dxVersion: .d3d11,
                minMacOS: "14.0",
                renderer: .d3dmetal,
                installer: .custom,
                compatibility: .silver
            )
            installRequest = InstallRequest(recipe: recipe, installerURL: url)
        }
    }

    private func reload() {
        let all = RecipeStore.shared.loadAll()
        recipes = all.values.sorted { $0.title.lowercased() < $1.title.lowercased() }
        _ = InstalledGameRegistry.shared.reconcileExistingBottles()
        installedGames = InstalledGameRegistry.shared.all()
        installedIDs = Set(installedGames.map(\.recipeID))
        didLoad = true
    }
}

/// A wide, low card in the Continue-playing rail.
private struct ContinuePlayingCard: View {
    let title: String
    let iconURL: URL?
    let tier: CompatibilityTier?
    let bottleName: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CachedAsyncImage(
                    url: iconURL,
                    success: { image in
                        image.resizable().scaledToFill()
                    },
                    placeholder: {
                        ZStack {
                            Rectangle().fill(AppColor.tint)
                            ProgressView().controlSize(.small)
                        }
                    },
                    failure: {
                        ZStack {
                            Rectangle().fill(AppColor.tint)
                            Image(systemName: "gamecontroller")
                                .foregroundStyle(.secondary)
                        }
                    }
                )
                .frame(width: 104, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(verbatim: bottleName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let tier {
                        CompatibilityBadge(tier: tier)
                    }
                }

                Spacer(minLength: 6)

                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(AppColor.symbol)
                    .frame(width: 30, height: 30)
                    .background(AppColor.tint, in: Circle())
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appCard(highlighted: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text("library.recentInstallations"))
    }
}

private struct RecipeCard: View {
    let recipe: Recipe
    let installed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            coverArt
                .overlay(alignment: .topTrailing) {
                    if installed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(AppColor.onAccent, AppColor.accent)
                            .padding(8)
                            .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                    }
                }

            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: recipe.title)
                    .font(.headline)
                    .lineLimit(2, reservesSpace: true)
                    .help(recipe.title)

                HStack(spacing: 6) {
                    CompatibilityBadge(tier: recipe.compatibility)
                    RendererBadge(renderer: recipe.renderer)
                    Spacer(minLength: 0)
                }
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous))
        .appCard(highlighted: hovering)
        .onHover { hovering = $0 }
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: hovering)
    }

    private var coverArt: some View {
        CachedAsyncImage(
            url: recipe.iconURL,
            success: { image in
                image.resizable().scaledToFill()
            },
            placeholder: {
                ZStack {
                    Rectangle().fill(AppColor.tint)
                    ProgressView().controlSize(.small)
                }
            },
            failure: {
                ZStack {
                    Rectangle().fill(AppColor.tint)
                    Image(systemName: "gamecontroller")
                        .font(.title)
                        .foregroundStyle(.secondary)
                }
            }
        )
        .aspectRatio(460.0 / 215.0, contentMode: .fit)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: MacBottleTheme.cardRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: MacBottleTheme.cardRadius
            )
        )
    }
}

/// Notification broadcast when the recipe store contents change (sync
/// apply, manual reset). Views that cache decoded recipes listen for it.
extension Notification.Name {
    static let macbottleRecipesChanged = Notification.Name("app.macbottle.recipesChanged")
}
