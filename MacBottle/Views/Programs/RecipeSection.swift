//
//  RecipeSection.swift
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

/// Per-program section that lets the user pick a shipped recipe.
///
/// A recipe is a JSON document under
/// `MacBottleKit/Sources/MacBottleKit/Recipes/` describing how to run a specific
/// Windows game. When attached to a program, the recipe's environment
/// overrides are merged into the program's launch env by
/// `Program.generateEnvironment()`. See `docs/ARCHITECTURE.md`.
struct RecipeSection: View {
    @Bindable var program: Program
    @Binding var isExpanded: Bool

    /// Sorted for a stable picker order. Reloaded on appear and whenever
    /// the store changes (remote sync apply), so newly synced recipes are
    /// pickable without recreating the view.
    @State private var recipes: [Recipe] = []
    @State private var matches: [GameIdentity] = []

    var body: some View {
        Section("recipe.section.header", isExpanded: $isExpanded) {
            Picker("recipe.section.attach", selection: recipeIDBinding) {
                Text("recipe.section.none").tag(String?.none)
                if let id = recipeIDBinding.wrappedValue, !recipes.contains(where: { $0.id == id }) {
                    Text(verbatim: id).tag(Optional(id))
                }
                ForEach(recipes) { recipe in
                    Text(verbatim: "\(recipe.title)  ·  \(recipe.compatibility.localizedName)")
                        .tag(Optional(recipe.id))
                }
            }

            if let recipe = attachedRecipe {
                RecipeHeaderView(recipe: recipe)
                RecipeDetailRows(recipe: recipe)
                RecipeVariantRows(recipe: recipe, program: program)
            } else if program.settings.recipeID != nil {
                Label("recipe.section.missing", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(matches, id: \.recipe.id) { match in
                    IdentityRow(match: match) {
                        if match.evidence != .related {
                            Button("identity.attach") { program.settings.recipeID = match.recipe.id }
                        }
                    }
                }
                Text("recipe.section.help")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            reload()
        }
        .task(id: recipes) {
            let url = program.url
            let catalog = recipes
            let found = await Task.detached { GameIdentity.identify(url, recipes: catalog) }.value
            if !Task.isCancelled { matches = found }
        }
        .onReceive(NotificationCenter.default.publisher(for: .macbottleRecipesChanged)) { _ in
            reload()
        }
    }

    private func reload() {
        recipes = RecipeStore.shared
            .loadAll()
            .values
            .sorted { $0.title.lowercased() < $1.title.lowercased() }
    }

    private var recipeIDBinding: Binding<String?> {
        Binding(
            get: { attachedRecipe?.id ?? program.settings.recipeID },
            set: { program.settings.recipeID = $0 }
        )
    }

    private var attachedRecipe: Recipe? {
        guard let id = program.settings.recipeID else { return nil }
        return recipes.first { $0.id == id } ?? RecipeStore.shared.recipe(id: id)
    }
}

/// Read-only summary of the selected recipe's key fields.
private struct RecipeDetailRows: View {
    let recipe: Recipe

    var body: some View {
        LabeledContent("recipe.section.compatibility") {
            CompatibilityBadge(tier: recipe.compatibility)
        }
        LabeledContent("recipe.section.renderer") {
            RendererBadge(renderer: recipe.renderer)
        }
        LabeledContent("recipe.section.directx") {
            Text(verbatim: recipe.dxVersion.rawValue)
        }
        if !recipe.winetricks.isEmpty {
            LabeledContent("recipe.section.winetricks") {
                Text(verbatim: recipe.dependencySummary)
                    .font(.system(.callout, design: .monospaced))
            }
        }
        if !recipe.env.isEmpty {
            LabeledContent("recipe.section.envVars") {
                Text(verbatim: "\(recipe.env.count)")
                    .foregroundStyle(.secondary)
            }
        }
        if let notes = recipe.notes, !notes.isEmpty {
            Text(verbatim: notes)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

}

/// Large header row with the recipe's title and cover art.
///
/// Icons are fetched asynchronously from the URL declared in the recipe.
/// Failures fall back to a neutral SF Symbol so the UI stays coherent
/// whether or not the network is reachable — by design the app must be
/// fully usable offline with only bundled recipes.
private struct RecipeHeaderView: View {
    let recipe: Recipe

    // Steam header art is 460×215; cap the displayed height so the row
    // stays compact even on very tall cover art from other sources.
    private static let artHeight: CGFloat = 72

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let url = recipe.iconURL {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        case .failure:
                            fallbackGlyph
                        case .empty:
                            ProgressView().controlSize(.small)
                        @unknown default:
                            fallbackGlyph
                        }
                    }
                } else {
                    fallbackGlyph
                }
            }
            .frame(width: Self.artHeight * (460.0 / 215.0), height: Self.artHeight)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.separator, lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: recipe.title)
                    .font(.headline)
                Text(verbatim: recipe.id)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var fallbackGlyph: some View {
        ZStack {
            Rectangle().fill(AppColor.tint)
            Image(systemName: "gamecontroller")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }
}

extension Recipe {
    var dependencySummary: String {
        winetricks.map { verb in
            if let reason = dependencyReasons?[verb] { return verb + " · " + reason }
            return verb
        }.joined(separator: "\n")
    }
}

struct IdentityRow<Actions: View>: View {
    let match: GameIdentity
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: match.recipe.title).font(.headline)
                Text(verbatim: [match.product, match.umuID, match.recipe.id].compactMap { $0 }
                    .joined(separator: " · ")).font(.caption.monospaced())
                switch match.evidence {
                case .product: Text("identity.product")
                case .executable: Text("identity.filename").foregroundStyle(.secondary)
                case .related: Text("identity.related").foregroundStyle(.orange)
                }
            }
            Spacer()
            actions()
        }
    }
}

struct RecipeVariantRows: View {
    let recipe: Recipe
    let program: Program?
    @State private var active = Set<String>()

    var body: some View {
        if let variants = recipe.variants, !variants.isEmpty {
            DisclosureGroup("recipe.variants") {
                ForEach(variants) { variant in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: variant.executable + " · " + variant.api.rawValue.uppercased())
                            .font(.callout.weight(.medium))
                        Text(verbatim: [variant.gameVersion, variant.architecture?.rawValue,
                                        variant.translator?.rawValue, variant.engineID, variant.graphics.rawValue]
                            .compactMap { $0 }.joined(separator: " · "))
                        if let fallback = variant.fallback, !fallback.isEmpty {
                            LabeledContent("recipe.fallback", value: fallback.map(\.rawValue).joined(separator: " → "))
                        }
                        if let issues = variant.issues { Text(verbatim: issues) }
                        if variant.source == .candidate {
                            Text("recipe.candidate").foregroundStyle(.orange)
                            if let reference = variant.reference { Text(verbatim: reference).font(.caption) }
                        }
                        if active.contains(variant.id) { Text("recipe.entryMatch").foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
            }
            .task(id: [recipe.id, program?.url.path ?? "", program?.settings.arguments ?? ""]) {
                guard let program else { return }
                let url = program.url
                let args = program.settings.arguments
                let rules = await Task.detached { [recipe] in recipe.matchingEntries(for: url, arguments: args) }.value
                if !Task.isCancelled { active = Set(rules.map(\.id)) }
            }
        }
        ForEach(recipe.measurements ?? [], id: \.self) { row in
            VStack(alignment: .leading) {
                Text(verbatim: [row.gameVersion, row.executable, row.api?.rawValue, row.translator?.rawValue,
                                row.engineBuild, row.renderer.rawValue].compactMap { $0 }.joined(separator: " · "))
                Text(verbatim: [row.chip, row.system, row.source, row.averageFPS.map { "\($0) FPS" },
                                row.p99Milliseconds.map { "P99 \($0) ms" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
            }
        }
    }
}

struct LearningControls: View {
    @Bindable var program: Program

    @AppStorage(LaunchEnginePolicy.autoSelectDefaultsKey) private var automatic = true

    private var active: Bool {
        func isAutomatic(_ value: String?) -> Bool {
            guard let value else { return true }
            return value.isEmpty || value == LaunchEnginePolicy.autoEngineToken
        }
        return automatic && isAutomatic(program.settings.engineID) && isAutomatic(program.bottle.settings.engineID)
    }

    private var goal: Binding<LearningGoal> {
        Binding(get: { program.settings.learningGoal ?? .balanced },
                set: { program.settings.learningGoal = $0 == .balanced ? nil : $0 })
    }

    var body: some View {
        Picker("learning.goal", selection: goal) {
            ForEach(LearningGoal.allCases, id: \.self) { value in
                Text(LocalizedStringKey("learning." + value.rawValue)).tag(value)
            }
        }
        if !active {
            Text("learning.manual").font(.caption).foregroundStyle(.secondary)
        }
        if goal.wrappedValue != .disabled {
            TextField("learning.workload", text: Binding(
                get: { program.settings.workload ?? "" },
                set: { program.settings.workload = $0.isEmpty ? nil : String($0.prefix(64)) }
            ), prompt: Text("learning.example"))
            .multilineTextAlignment(.trailing)
            LabeledContent {
                if let date = program.settings.learningSince {
                    Text(date, format: .dateTime.month().day().hour().minute())
                    Button("learning.restore") { program.settings.learningSince = nil }
                } else {
                    Button("learning.reset") { program.settings.learningSince = Date() }
                }
            } label: {
                Text("learning.history")
                Text("learning.help")
            }
        } else {
            Text("learning.disabledHelp").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct LearningRecordRow: View {
    let run: ProgramRunRecord
    @State private var excluded: Bool?
    @State private var failure: String?

    var body: some View {
        if let workload = run.runtime?.snapshot?.workload {
            LabeledContent("learning.workload", value: workload)
        }
        Text(LocalizedStringKey("cache.phase." + run.cachePhase.rawValue))
            .font(.caption).foregroundStyle(.secondary)
        if run.requestedReadAhead {
            let bytes = run.caches?.reduce(0) { $0 + ($1.readAheadBytes ?? 0) } ?? 0
            let amount = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
            LabeledContent("cache.requested", value: amount)
        }
        if run.status != .running, run.runtime?.metalSharp == nil, run.exitCode != nil {
            Toggle("learning.exclude", isOn: Binding(
                get: { excluded ?? run.excludedFromLearning ?? false },
                set: { value in
                    do {
                        try ProgramRunLogStore.shared.excludeFromLearning(value, for: run)
                        excluded = value
                        failure = nil
                    } catch {
                        failure = error.localizedDescription
                    }
                }
            ))
            .help(Text("learning.excludeHelp"))
            if let failure { Text(verbatim: failure).foregroundStyle(.red) }
        }
    }
}

struct LearningReason: View {
    let metrics: RuntimePerformance

    var body: some View {
        if let goal = metrics.goal {
            HStack {
                Text(LocalizedStringKey("learning." + goal.rawValue))
                if let count = metrics.comparisonCount, count > 1 {
                    Text("learning.compared \(count)")
                } else if goal != .stability {
                    Text("learning.stabilityOnly")
                }
                if let seconds = metrics.medianSpawnSeconds, seconds >= 0, seconds < 86_400 {
                    Text("learning.spawn \(Int(seconds * 1_000))")
                }
            }
            if metrics.heldPrevious == true {
                Text("learning.held").foregroundStyle(Color.accentColor)
            }
            if let skipped = metrics.skippedFrames, skipped > 0 {
                Text("learning.skipped \(skipped)")
            }
        }
    }
}
