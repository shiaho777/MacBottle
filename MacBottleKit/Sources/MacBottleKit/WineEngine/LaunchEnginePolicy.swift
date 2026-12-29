//
//  LaunchEnginePolicy.swift
//  MacBottleKit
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

import Foundation
import os.log

public enum LaunchEnginePolicy {
    public static let autoSelectDefaultsKey = "macbottle.autoSelectEngine"
    public static let autoEngineToken = "auto"

    public static var autoSelectEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoSelectDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: autoSelectDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoSelectDefaultsKey)
        }
    }

    public struct Decision: Sendable, Equatable {
        public let engineID: String
        public let reason: String
        public let importProfile: PEImportProfile?
        public internal(set) var recipeRenderer: RecipeRenderer?
        public let bottlePinned: Bool
        public internal(set) var graphicsAPI: DXVersion?
        var option: CompatibilityOption?
    }

    /// What `applyForLaunch` decided and which engine the launch must
    /// actually run under. `engine` is resolved eagerly so the spawn
    /// path never has to re-read the mutable registry after an await
    /// point.
    public struct AppliedLaunch: Sendable {
        public let decision: Decision
        public let engine: any WineEngine
    }

    static func graphicsAPI(profile: PEImportProfile?, recipe: Recipe?, arguments: [String]) -> DXVersion? {
        for argument in arguments.reversed() {
            switch argument.lowercased() {
            case "-dx9", "-d3d9", "-force-d3d9": return .d3d9
            case "-dx10", "-d3d10": return .d3d10
            case "-dx11", "-d3d11", "-force-d3d11": return .d3d11
            case "-dx12", "-d3d12", "-force-d3d12": return .d3d12
            case "-vulkan", "-force-vulkan": return .vulkan
            case "-opengl", "-force-glcore": return .opengl
            default: continue
            }
        }
        return recipe?.dxVersion ?? profile?.requiredGraphicsAPI
    }

    static func preferredRenderer(api: DXVersion?, profile: PEImportProfile?) -> RecipeRenderer? {
        switch api {
        case .d3d11, .d3d12: return .d3dmetal
        case .vulkan: return .moltenvk
        case .d3d9: return profile?.architecture == .x32 ? .wined3d : .dxvk
        case .d3d10: return .dxvk
        case .opengl: return .wined3d
        case nil: return profile?.preferredRenderer
        }
    }

    public static func decide(
        executable: URL,
        recipe: Recipe?,
        bottleDXVKEnabled: Bool,
        bottleEngineID: String? = nil,
        arguments: [String] = []
    ) -> Decision {
        let profile = PEImportScanner.gameProfile(at: executable)
        let api = recipe?.api(for: executable, profile: profile, arguments: arguments)
            ?? graphicsAPI(profile: profile, recipe: nil, arguments: arguments)
        let generic = recipe?.entries(for: executable, cpu: profile?.architecture).first {
            $0.source == .curated && $0.api == api && $0.translator == nil && $0.engineID == nil
        }
        let requested = generic?.renderer ?? recipe?.renderer
        func result(_ id: String, _ reason: String, pinned: Bool = false) -> Decision {
            Decision(engineID: id, reason: reason, importProfile: profile,
                     recipeRenderer: requested, bottlePinned: pinned, graphicsAPI: api)
        }
        if let pinned = normalizedBottleEngineID(bottleEngineID) {
            return result(pinned, "bottle.engine=\(pinned)", pinned: true)
        }
        let modern = WineEngineCatalog.modernIdentifier
        let renderer = requested ?? preferredRenderer(api: api, profile: profile)
        if recipe == nil, profile?.architecture == .x32 { return result(modern, "classic32") }
        if renderer == .d3dmetal, profile?.architecture.isARM != true, profile?.architecture != .x32,
           canUseD3DMetalEngine(api: api) || (recipe == nil && !WineEngineCatalog.d3dMetalEngine().isInstalled()
               && canInstallD3DMetalEngine()) {
            return result(WineEngineCatalog.d3dMetalIdentifier, "d3dmetal")
        }
        if api == .d3d12 || renderer == .vkd3d || renderer == .dxmt || requested == .dxvk {
            let arch = profile?.architecture
            let candidates = [WineEngineRegistry.shared.current] + WineEngineCatalog.allEngines()
            var seen = Set<String>()
            var fallback: String?
            for engine in candidates where seen.insert(engine.identifier).inserted {
                guard engine.isInstalled(), engine.supportsProgram(arch) else { continue }
                if api == .d3d12 {
                    let provider = LaunchRuntime.renderer(requested: renderer, engine: engine, dxvkDefault: false,
                                                          detected: profile?.preferredRenderer, api: api,
                                                          architecture: arch)
                    if let provider, renderer != .vkd3d || provider == .vkd3d {
                        return result(engine.identifier, provider.rawValue)
                    }
                    if fallback == nil, provider != nil || engine.hasBuiltinD3D12(for: arch) {
                        fallback = engine.identifier
                    }
                } else if renderer == .dxvk && engine.supportsDXVK(for: arch) {
                    return result(engine.identifier, "dxvk")
                } else if renderer == .dxmt && engine.supportsDXMT(for: arch) {
                    return result(engine.identifier, "dxmt")
                }
            }
            if let fallback { return result(fallback, "d3d12 fallback") }
        }
        if let requested { return result(modern, "recipe.renderer=\(requested.rawValue)") }
        if let profile { return result(modern, "pe.\(profile.primaryGraphicsAPI.rawValue)") }
        if bottleDXVKEnabled { return result(modern, "bottle.dxvk") }
        return result(WineEngineRegistry.shared.current.identifier, "keep-current")
    }

    static func unsupportedD3D12(engine: any WineEngine, architecture: Architecture?) -> NSError {
        let alternatives = WineEngineCatalog.allEngines().filter {
            $0.identifier != engine.identifier && $0.isInstalled() && $0.supportsProgram(architecture)
                && $0.canRunD3D12(for: architecture)
        }.map(\.displayName)
        let names = alternatives.isEmpty ? "D3DMetal / VKD3D-Proton" : alternatives.joined(separator: ", ")
        let message = String(localized: "runtime.noD3D12 %@ %@",
                             defaultValue: "No D3D12 backend found in %@. Select %@ or allow the engine default.")
        return NSError(domain: "MacBottle.Runtime", code: 3, userInfo: [
            NSLocalizedDescriptionKey: String(format: message, engine.displayName, names)
        ])
    }

    private static func pin(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw != autoEngineToken else { return nil }
        return raw
    }

    static func resolve(program: URL, bottle: Bottle, recipe: Recipe?, engineID: String?,
                        replay: LaunchRuntime?, arguments: [String] = [],
                        override: CompatibilityOption? = nil) throws -> AppliedLaunch {
        let settings = bottle.settingsSnapshot
        let automatic = autoSelectEnabled
        let explicit = replay?.engineID ?? pin(engineID) ?? pin(settings.engineID)
        let fixed = explicit ?? (automatic ? nil : WineEngineRegistry.shared.current.identifier)
        if fixed == nil || override != nil {
            let options = try ProgramSettings.saved(for: program, bottle: bottle.url) ?? ProgramSettings()
            let planner = CompatibilityPlanner.make(url: program, bottle: settings, settings: options,
                                                    recipe: recipe, arguments: arguments)
            let history = ProgramRunLogStore.history(url: program, bottle: bottle)
            var engines = planner.engines
            var choices = planner.ranked(engines: engines, history: history)
            if override == nil, planner.meetsMinimum,
               planner.decision.engineID == WineEngineCatalog.d3dMetalIdentifier,
               !engines.contains(where: { $0.identifier == planner.decision.engineID && $0.isInstalled() }),
               choices.first?.source != .verified, choices.first?.source != .measured,
               let installed = try? WineEngineCatalog.ensureD3DMetalEngine() {
                engines.insert(installed, at: 0)
                choices = planner.ranked(engines: engines, history: history)
            }
            let option = override.map { requested in
                choices.first {
                    $0.engineID == requested.engineID && $0.build == requested.build
                        && $0.renderer == requested.renderer
                }
            } ?? choices.first
            guard let option, let engine = engines.first(where: {
                $0.identifier == option.engineID && $0.isInstalled() && Wine.buildID(for: $0) == option.build
                    && $0.supportsProgram(planner.decision.importProfile?.architecture)
            }) else {
                throw planner.unavailable(engines: engines, stale: override != nil)
            }
            var result = Decision(engineID: option.engineID, reason: option.source.rawValue,
                                  importProfile: planner.decision.importProfile,
                                  recipeRenderer: planner.rule(engine)?.renderer ?? recipe?.renderer,
                                  bottlePinned: override != nil, graphicsAPI: planner.decision.graphicsAPI)
            result.option = override == nil ? option : option.selectedManually
            return AppliedLaunch(decision: result, engine: engine)
        }
        guard let id = fixed else { throw CocoaError(.fileNoSuchFile) }
        if id == WineEngineCatalog.d3dMetalIdentifier, replay == nil, engineID == nil,
           !WineEngineCatalog.d3dMetalEngine().isInstalled(), canInstallD3DMetalEngine() {
            _ = try WineEngineCatalog.ensureD3DMetalEngine()
        }
        let current = WineEngineRegistry.shared.current
        let selected = current.identifier == id ? current : WineEngineCatalog.engine(id: id)
        guard let engine = selected, engine.isInstalled() else {
            throw NSError(domain: "MacBottle.Runtime", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(format: String(localized: "runtime.missing %@"), id)
            ])
        }
        if let replay, !replay.matches(engine: engine)
            || replay.snapshot?.matchesFiles(url: program, engine: engine, recipe: replay.recipe) == false {
            throw NSError(domain: "MacBottle.Runtime", code: 2, userInfo: [
                NSLocalizedDescriptionKey: String(format: String(localized: "runtime.changed %@"), replay.buildID)
            ])
        }
        let profile = PEImportScanner.gameProfile(at: program)
        let api = replay?.snapshot?.route.api ?? recipe?.api(for: program, profile: profile, arguments: arguments)
            ?? graphicsAPI(profile: profile, recipe: nil, arguments: arguments)
        var decision = Decision(engineID: id, reason: "Program selection", importProfile: profile,
                                recipeRenderer: recipe?.renderer, bottlePinned: true, graphicsAPI: api)
        try engine.checkProgram(profile?.architecture)
        let options = try ProgramSettings.saved(for: program, bottle: bottle.url) ?? ProgramSettings()
        let planner = CompatibilityPlanner(url: program, bottle: settings, settings: options,
                                           recipe: recipe, arguments: arguments, decision: decision)
        if let rule = planner.rule(engine) { decision.recipeRenderer = rule.renderer }
        decision.option = try planner.manual(engine, replay: replay)
        return AppliedLaunch(decision: decision, engine: engine)
    }

    @discardableResult
    public static func applyForLaunch(
        executable: URL,
        recipe: Recipe?,
        bottleDXVKEnabled: Bool,
        bottleEngineID: String? = nil,
        activate: Bool = true,
        arguments: [String] = []
    ) -> AppliedLaunch {
        let decision = decide(
            executable: executable,
            recipe: recipe,
            bottleDXVKEnabled: bottleDXVKEnabled,
            bottleEngineID: bottleEngineID,
            arguments: arguments
        )

        let shouldApply: Bool
        if decision.bottlePinned {
            shouldApply = true
        } else {
            shouldApply = autoSelectEnabled
        }

        guard shouldApply else {
            Logger.wineKit.info(
                "LaunchEnginePolicy auto-select off; keep \(WineEngineRegistry.shared.current.identifier)"
            )
            let current = WineEngineRegistry.shared.current
            return AppliedLaunch(decision: Self.decision(decision, reportingActualEngineID: current.identifier),
                                 engine: current)
        }

        if decision.engineID == WineEngineRegistry.shared.current.identifier {
            return AppliedLaunch(decision: decision, engine: WineEngineRegistry.shared.current)
        }

        do {
            if decision.engineID == WineEngineCatalog.d3dMetalIdentifier {
                _ = try WineEngineCatalog.ensureD3DMetalEngine()
            }
            guard let engine = WineEngineCatalog.engine(id: decision.engineID),
                  engine.isInstalled() else {
                let actual = WineEngineRegistry.shared.current
                Logger.wineKit.error(
                    // swiftlint:disable:next line_length
                    "LaunchEnginePolicy selected \(decision.engineID) but it is unavailable; running \(actual.identifier)"
                )
                return AppliedLaunch(
                    decision: Self.decision(decision, reportingActualEngineID: actual.identifier),
                    engine: actual
                )
            }
            if activate { WineEngineRegistry.shared.setCurrent(engine, persist: false) }
            Logger.wineKit.info(
                "LaunchEnginePolicy temporary engine \(decision.engineID) (\(decision.reason))"
            )
            return AppliedLaunch(decision: decision, engine: engine)
        } catch {
            let actual = WineEngineRegistry.shared.current
            Logger.wineKit.error(
                "LaunchEnginePolicy failed to select \(decision.engineID): \(error.localizedDescription)"
            )
            return AppliedLaunch(
                decision: Self.decision(decision, reportingActualEngineID: actual.identifier),
                engine: actual
            )
        }
    }

    /// Rewrites a decision whose engine could not be applied so it names
    /// the engine that will actually run. Callers key behavior off the
    /// reported engine ID (e.g. disabling DXVK for d3dmetal), so a
    /// phantom ID would misconfigure the launch.
    static func decision(_ original: Decision, reportingActualEngineID actualID: String) -> Decision {
        guard original.engineID != actualID else { return original }
        return Decision(
            engineID: actualID,
            reason: "\(original.reason) (\(original.engineID) unavailable → \(actualID))",
            importProfile: original.importProfile,
            recipeRenderer: original.recipeRenderer,
            bottlePinned: original.bottlePinned,
            graphicsAPI: original.graphicsAPI
        )
    }

    /// Restores the user's saved selection. When `applied` is given, the
    /// restore only happens if the registry still holds what that launch
    /// applied — a concurrent launch or an explicit user choice wins.
    public static func restoreUserSelection(for applied: AppliedLaunch? = nil) {
        let target: any WineEngine
        if let id = UserDefaults.standard.string(forKey: WineEngineRegistry.selectionDefaultsKey),
           let engine = WineEngineCatalog.engine(id: id),
           engine.isInstalled() {
            target = engine
        } else {
            target = CrossOverEngine.default
        }
        if let applied {
            _ = WineEngineRegistry.shared.restoreIfCurrent(
                expectedIdentifier: applied.engine.identifier,
                engine: target
            )
        } else {
            WineEngineRegistry.shared.setCurrent(target, persist: false)
        }
    }

    public static func normalizedBottleEngineID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != autoEngineToken else { return nil }
        if WineEngineCatalog.engine(id: trimmed) != nil {
            return trimmed
        }
        return nil
    }

    private static func canUseD3DMetalEngine(api: DXVersion?) -> Bool {
        let engine = WineEngineCatalog.d3dMetalEngine()
        return engine.isInstalled() && engine.supportsMetal(api)
    }

    private static func canInstallD3DMetalEngine() -> Bool {
        WineEngineCatalog.preferredBackupLibraries() != nil
            || WineEngineCatalog.d3dMetalEngine().isInstalled()
    }
}

extension LaunchRuntime {
    static func plannedRenderer(requested: RecipeRenderer?, engine: any WineEngine, dxvkDefault: Bool,
                                graphics: (profile: PEImportProfile?, api: DXVersion?),
                                allowEngineDefault: Bool) throws -> RecipeRenderer? {
        let (profile, api) = graphics
        let choice = renderer(requested: requested, engine: engine, dxvkDefault: dxvkDefault,
                              detected: profile?.preferredRenderer, api: api, architecture: profile?.architecture)
        if api == .d3d12, choice == nil, !allowEngineDefault,
           !engine.hasBuiltinD3D12(for: profile?.architecture) {
            throw LaunchEnginePolicy.unsupportedD3D12(engine: engine, architecture: profile?.architecture)
        }
        return choice
    }

    static func renderer(
        requested: RecipeRenderer?, engine: any WineEngine, dxvkDefault: Bool,
        detected: RecipeRenderer?, api: DXVersion?, architecture: Architecture? = nil
    ) -> RecipeRenderer? {
        guard architecture?.isARM != true else { return nil }
        let metal = architecture != .x32 && engine.supportsMetal(api)
        var useDXVK: Bool {
            guard engine.supportsDXVK(for: architecture) else { return false }
            guard api == .d3d9 || api == .d3d10 else { return true }
            let folder = architecture == .x32 ? "x32" : "x64"
            let dll = api == .d3d9 ? "d3d9.dll" : "d3d10core.dll"
            return RendererDeployment.validDLL(at: engine.dxvkFolder.appending(path: folder + "/" + dll), arch: folder)
        }
        if api == .d3d12 {
            guard architecture != .x32 else { return nil }
            if requested == .vkd3d { return engine.supportsVKD3D ? .vkd3d : (metal ? .d3dmetal : nil) }
            if metal { return .d3dmetal }
            return engine.supportsVKD3D ? .vkd3d : nil
        }
        let preference = api == .d3d11 && requested == .vkd3d ? .d3dmetal : requested
        switch preference {
        case .dxmt where engine.supportsDXMT(for: architecture): return .dxmt
        case .vkd3d where architecture != .x32 && engine.supportsVKD3D: return .vkd3d
        case .dxvk where useDXVK: return .dxvk
        case .moltenvk, .wined3d: return requested
        case .d3dmetal where metal: return .d3dmetal
        case .d3dmetal where api == .d3d11 && engine.supportsDXMT(for: architecture): return .dxmt
        case .d3dmetal where api == .d3d11 && useDXVK: return .dxvk
        case .vkd3d where metal: return .d3dmetal
        case .d3dmetal, .vkd3d: return nil
        case .dxvk, .dxmt: return dxvkDefault && useDXVK ? .dxvk : .wined3d
        case nil:
            if detected == .moltenvk { return .moltenvk }
            if metal, detected == .d3dmetal { return .d3dmetal }
            return dxvkDefault && useDXVK ? .dxvk : nil
        }
    }
}

public struct CompatibilityOption: Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case manual, verified, measured, recipe, detected, standard
    }

    public let engineID: String
    public let build: String
    public let renderer: RecipeRenderer?
    public let graphics: GraphicsBackend
    public let source: Source
    public let successes: Int
    public let performance: RuntimePerformance?

    public func matches(_ runtime: LaunchRuntime?) -> Bool {
        runtime?.buildID == build && runtime?.renderer == renderer
    }
}

struct CompatibilityPlanner {
    let url: URL
    let bottle: BottleSettings
    let settings: ProgramSettings
    let recipe: Recipe?
    let arguments: [String]
    let decision: LaunchEnginePolicy.Decision

    private struct Pair: Hashable {
        let engine: String
        let renderer: RecipeRenderer?
    }

    private struct Evidence {
        var rejected = false
        var lastFailed: Bool?
        var history = PerformanceHistory()
        var lastSuccess = Date.distantPast
        var lastAutomatic: Date?

        mutating func include(_ run: ProgramRunRecord, learn: Bool) {
            if run.visualIssue == true { rejected = true }
            guard learn, !history.full, run.hasEngineEvidence, run.visualIssue != true else { return }
            let scope = run.verificationScope
            guard scope != .unverified else { return }
            if let actual = run.observation?.translator, actual != run.runtime?.snapshot?.route.translator { return }
            let failed = scope == .failed || run.crashDetected == true || run.observation?.presentationFailed == true
            if lastFailed == nil { lastFailed = failed }
            history.record(run, success: !failed)
            guard !failed else { return }
            if run.choiceSource == .verified && lastAutomatic == nil { lastAutomatic = run.startedAt }
            lastSuccess = max(lastSuccess, run.startedAt)
        }
    }

    private func collect(_ history: [ProgramRunRecord], engines: [any WineEngine]) -> [Pair: Evidence] {
        var results: [Pair: Evidence] = [:]
        var checks: [LaunchRuntime: Bool] = [:]
        let learn = settings.learningGoal != .disabled && recipe?.compatibility != .benchmark
            && !["b1_benchmark.exe", "gravitymark.exe"].contains(url.lastPathComponent.lowercased())
        var seen = Set<UUID>()
        for run in history.sorted(by: { $0.startedAt > $1.startedAt }) {
            guard run.status != .running, let runtime = run.runtime,
                  runtime.metalSharp == nil,
                  let snapshot = runtime.snapshot,
                  snapshot.route.api == decision.graphicsAPI || (decision.graphicsAPI == nil
                      && run.choiceSource != .manual && run.runtimeConfirmed == true),
                  let engine = engines.first(where: { $0.identifier == runtime.engineID }) else { continue }
            let eligible = learn && !snapshot.diagnostics && run.excludedFromLearning != true
                && run.exitCode != nil && run.exitCode != 130 && run.exitCode != 137 && run.exitCode != 143
                && run.startedAt >= (settings.learningSince ?? .distantPast)
            guard eligible || run.visualIssue == true else { continue }
            if checks[runtime] == nil {
                checks[runtime] = runtime.matches(engine: engine)
                    && snapshot.matchesSettings(settings, url: url, bottle: bottle, arguments: arguments)
                    && snapshot.matchesFiles(url: url, engine: engine, recipe: recipe)
            }
            guard checks[runtime] == true, seen.insert(run.id).inserted else { continue }
            let key = Pair(engine: runtime.engineID, renderer: runtime.renderer)
            results[key, default: Evidence()].include(run, learn: eligible)
        }
        return results
    }

    private func comparisonMetrics(_ evidence: [Pair: Evidence],
                                   verified: [Pair: Evidence]) -> [Pair: RuntimePerformance] {
        let goal = settings.learningGoal ?? .balanced
        var result = evidence.mapValues { $0.history.summary(comparing: nil, goal: goal) }
        guard goal != .stability else { return result }
        let groups = Dictionary(grouping: verified.keys) { key -> [Double] in
            guard let stats = result[key] else { return [] }
            return [stats.crashRate, stats.startupRate, stats.completionRate]
        }
        for group in groups.values where group.count > 1 {
            let histories = group.compactMap { verified[$0]?.history }
            guard let series = PerformanceHistory.commonSeries(histories) else { continue }
            var peers = [Pair: RuntimePerformance]()
            for key in group {
                guard let metrics = verified[key]?.history.summary(comparing: series, goal: goal),
                      metrics.compared else { continue }
                peers[key] = metrics
            }
            stabilize(&peers, verified: verified)
            result.merge(peers) { _, measured in measured }
        }
        return result
    }

    private func stabilize(_ peers: inout [Pair: RuntimePerformance], verified: [Pair: Evidence]) {
        guard let best = peers.values.min(by: { $0.preferred(over: $1) == true }),
              let fastest = best.frames, let cost = fastest.comparisonCost else { return }
        var close = peers.filter { _, performance in
            guard let frames = performance.frames, let score = frames.comparisonCost else { return false }
            let margin = min(fastest.sessions, frames.sessions) < 3 ? 0.10 : 0.05
            let variation = max(fastest.variation ?? 0, frames.variation ?? 0)
            return score <= cost * (1 + min(0.20, max(margin, variation)))
        }
        let rates = close.compactMapValues { $0.frames?.recentHitchesPerMinute }
        if best.goal != .throughput, rates.count == close.count, let lowest = rates.values.min() {
            close = close.filter { key, _ in
                guard let rate = rates[key] else { return true }
                return rate < max(lowest * 2, lowest + 2)
            }
        }
        let previous = close.keys.compactMap { key in
            verified[key]?.lastAutomatic.map { (key, $0) }
        }.max { $0.1 < $1.1 }?.0
        let count = peers.count
        for key in Array(peers.keys) {
            peers[key]?.comparisonCount = count
            peers[key]?.closeToBest = close[key] != nil
            peers[key]?.heldPrevious = close.count > 1 && key == previous
        }
    }

    var compatibleDefault: RecipeRenderer? {
        guard let recipe else { return nil }
        guard let api = decision.graphicsAPI, recipe.variants != nil,
              !GraphicsBackend(recipe.renderer).supportedAPIs.contains(api) else { return recipe.renderer }
        switch api {
        case .vulkan: return .moltenvk
        case .d3d12, .d3d11: return .d3dmetal
        case .d3d10, .d3d9: return .dxvk
        case .opengl: return .wined3d
        }
    }

    func rule(_ engine: any WineEngine) -> Recipe.Variant? {
        guard let recipe, recipe.variants != nil else { return nil }
        let route = RuntimeRoute.resolve(engine: engine, decision: decision, renderer: nil, api: decision.graphicsAPI)
        return recipe.variant(for: url, route: route, engine: engine.identifier)
    }

    private func measurements() -> [Recipe.Measurement] {
        guard RuntimeSnapshot.chipName != "unknown", let rows = recipe?.measurements, !rows.isEmpty,
              let version = RuntimeSnapshot.version(of: url, recipe: recipe) else { return [] }
        return rows.filter {
            $0.gameVersion == version && $0.system == RuntimeSnapshot.systemVersion
                && $0.chip == RuntimeSnapshot.chipName
                && ($0.api ?? recipe?.dxVersion) == decision.graphicsAPI
                && ($0.executable.map { url.path.lowercased().hasSuffix("/" + $0.lowercased()) } ?? true)
        }
    }

    var meetsMinimum: Bool {
        guard let recipe else { return true }
        let version = recipe.minMacOS.split(separator: ".").compactMap { Int($0) }
        guard version.count >= 2 else { return false }
        let minimum = OperatingSystemVersion(majorVersion: version[0], minorVersion: version[1],
                                             patchVersion: version.count > 2 ? version[2] : 0)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(minimum)
    }

    func ranked(engines: [any WineEngine], history: [ProgramRunRecord]) -> [CompatibilityOption] {
        guard meetsMinimum else { return [] }
        let profile = decision.importProfile
        let api = decision.graphicsAPI
        let arch = profile?.architecture
        var ids = Set<String>()
        let available = engines.filter {
            $0.isInstalled() && $0.supportsProgram(arch) && ids.insert($0.identifier).inserted
        }
        let evidence = collect(history, engines: available)
        let verified = evidence.filter { $0.value.lastFailed == false && !$0.value.rejected }
        let metrics = comparisonMetrics(evidence, verified: verified)
        let tested = measurements()
        let dxvk = RuntimeLaunchOptimizer.effectiveDXVKEnabled(
            profile: RuntimeLaunchOptimizer.profile(forExecutableAt: url), bottleDXVKEnabled: bottle.dxvk
        )
        var options: [CompatibilityOption] = []
        var seen = Set<Pair>()
        func add(_ engine: any WineEngine, _ renderer: RecipeRenderer?, _ source: CompatibilityOption.Source) {
            let pair = Pair(engine: engine.identifier, renderer: renderer)
            guard !seen.contains(pair), evidence[pair]?.rejected != true else { return }
            if let renderer {
                guard api.map(GraphicsBackend(renderer).supportedAPIs.contains) != false,
                      LaunchRuntime.renderer(requested: renderer, engine: engine, dxvkDefault: false,
                                             detected: nil, api: api, architecture: arch) == renderer else { return }
            } else if api == .d3d12 && !engine.hasBuiltinD3D12(for: arch) && settings.allowEngineDefault != true {
                return
            }
            seen.insert(pair)
            let route = RuntimeRoute.resolve(engine: engine, decision: decision, renderer: renderer, api: api)
            options.append(CompatibilityOption(engineID: engine.identifier, build: Wine.buildID(for: engine),
                                               renderer: renderer, graphics: route.graphics, source: source,
                                               successes: metrics[pair]?.completions ?? 0,
                                               performance: metrics[pair]))
        }

        let ranked = metrics.filter { verified[$0.key] != nil }.sorted { lhs, rhs in
            let (left, right) = (lhs.value, rhs.value)
            if let preferred = left.preferred(over: right) { return preferred }
            let lastLeft = verified[lhs.key]?.lastSuccess ?? .distantPast
            let lastRight = verified[rhs.key]?.lastSuccess ?? .distantPast
            if lastLeft != lastRight { return lastLeft > lastRight }
            if lhs.key.engine != rhs.key.engine { return lhs.key.engine < rhs.key.engine }
            return (lhs.key.renderer?.rawValue ?? "") < (rhs.key.renderer?.rawValue ?? "")
        }
        for (pair, _) in ranked {
            if let engine = available.first(where: { $0.identifier == pair.engine }) {
                add(engine, pair.renderer, .verified)
            }
        }
        for row in tested {
            for engine in available where Wine.buildID(for: engine) == row.engineBuild {
                let route = RuntimeRoute.resolve(engine: engine, decision: decision, renderer: row.renderer, api: api)
                guard row.engineID == nil || row.engineID == engine.identifier,
                      row.translator == nil || row.translator == route.translator else { continue }
                add(engine, row.renderer, .measured)
            }
        }
        if let recipe {
            let matches = available.compactMap { engine in rule(engine).map { (engine, $0) } }
                .sorted { $0.1.specificity > $1.1.specificity }
            for (engine, rule) in matches { add(engine, rule.renderer, .recipe) }
            for (engine, rule) in matches {
                for fallback in rule.fallback ?? [] { add(engine, fallback, .recipe) }
            }
            for engine in available { add(engine, recipe.renderer, .recipe) }
        }
        if let preferred = LaunchEnginePolicy.preferredRenderer(api: api, profile: profile),
           api != nil || profile?.graphicsAPIs.isEmpty == false {
            for engine in available { add(engine, preferred, .detected) }
            for engine in available {
                let choice = LaunchRuntime.renderer(requested: preferred, engine: engine,
                                                    dxvkDefault: dxvk, detected: preferred,
                                                    api: api, architecture: arch)
                if let choice { add(engine, choice, .detected) }
            }
        }
        let dynamicDX11 = profile?.graphicsAPIs == [.d3d11]
        if let candidate = api ?? (dynamicDX11 ? DXVersion.d3d11 : nil) {
            for engine in available {
                for renderer: RecipeRenderer in [.d3dmetal, .dxmt, .dxvk, .vkd3d, .moltenvk]
                    where GraphicsBackend(renderer).supportedAPIs.contains(candidate) {
                    add(engine, renderer, .detected)
                }
                if api == .d3d12, engine.hasBuiltinD3D12(for: arch) { add(engine, nil, .detected) }
            }
        }
        for engine in available {
            let choice = LaunchRuntime.renderer(requested: compatibleDefault, engine: engine, dxvkDefault: dxvk,
                                                detected: profile?.preferredRenderer, api: api, architecture: arch)
            add(engine, choice, .standard)
        }
        for engine in available {
            if api == nil || api.map(GraphicsBackend.wined3d.supportedAPIs.contains) == true {
                add(engine, .wined3d, .standard)
            }
            add(engine, nil, .standard)
        }
        return options.sorted {
            func failed(_ option: CompatibilityOption) -> Bool {
                evidence[Pair(engine: option.engineID, renderer: option.renderer)]?.lastFailed == true
            }
            return !failed($0) && failed($1)
        }
    }
}

extension CompatibilityOption {
    var selectedManually: Self {
        Self(engineID: engineID, build: build, renderer: renderer, graphics: graphics,
             source: .manual, successes: successes, performance: performance)
    }

    public static func alternatives(url: URL, bottle: Bottle, recipe: Recipe?,
                                    settings: ProgramSettings, extraArguments: [String] = []) -> [Self] {
        guard settings.launchMode == .file, !settings.useNativeJava else { return [] }
        let args = ShellArgumentParser.parse(settings.arguments) + extraArguments
        let planner = CompatibilityPlanner.make(url: url, bottle: bottle.settingsSnapshot, settings: settings,
                                                recipe: recipe, arguments: args)
        let history = ProgramRunLogStore.history(url: url, bottle: bottle)
        return planner.ranked(engines: planner.engines, history: history)
    }
}

extension CompatibilityPlanner {
    static func make(url: URL, bottle: BottleSettings, settings: ProgramSettings, recipe: Recipe?,
                     arguments: [String]) -> Self {
        let decision = LaunchEnginePolicy.decide(executable: url, recipe: recipe, bottleDXVKEnabled: bottle.dxvk,
                                                 arguments: arguments)
        return Self(url: url, bottle: bottle, settings: settings, recipe: recipe,
                    arguments: arguments, decision: decision)
    }

    var engines: [any WineEngine] {
        let all = [WineEngineRegistry.shared.current] + WineEngineCatalog.allEngines()
        return all.sorted { $0.identifier == decision.engineID && $1.identifier != decision.engineID }
    }

    func manual(_ engine: any WineEngine, replay: LaunchRuntime?) throws -> CompatibilityOption {
        let dxvk = RuntimeLaunchOptimizer.effectiveDXVKEnabled(
            profile: RuntimeLaunchOptimizer.profile(forExecutableAt: url), bottleDXVKEnabled: bottle.dxvk
        )
        let match = rule(engine)
        let preferences = match.map { [$0.renderer] + ($0.fallback ?? []) } ?? []
        let supported = preferences.first { renderer in
            LaunchRuntime.renderer(requested: renderer, engine: engine, dxvkDefault: dxvk, detected: nil,
                                   api: decision.graphicsAPI,
                                   architecture: decision.importProfile?.architecture) == renderer
        }
        let renderer = try replay.map { $0.renderer } ?? LaunchRuntime.plannedRenderer(
            requested: supported ?? match?.renderer ?? compatibleDefault, engine: engine, dxvkDefault: dxvk,
            graphics: (decision.importProfile, decision.graphicsAPI),
            allowEngineDefault: settings.allowEngineDefault == true
        )
        let route = RuntimeRoute.resolve(engine: engine, decision: decision, renderer: renderer,
                                         api: decision.graphicsAPI)
        return CompatibilityOption(engineID: engine.identifier, build: Wine.buildID(for: engine),
                                   renderer: renderer, graphics: route.graphics, source: .manual, successes: 0,
                                   performance: nil)
    }

    func unavailable(engines: [any WineEngine], stale: Bool) -> NSError {
        if !meetsMinimum, let minimum = recipe?.minMacOS {
            let format = String(localized: "compat.minimum %@", defaultValue: "This recipe requires macOS %@ or later.")
            return NSError(domain: "MacBottle.Runtime", code: 6, userInfo: [
                NSLocalizedDescriptionKey: String(format: format, minimum)
            ])
        }
        let installed = engines.filter { $0.isInstalled() }
        let arch = decision.importProfile?.architecture
        if !stale, let engine = installed.first, !installed.contains(where: { $0.supportsProgram(arch) }) {
            do { try engine.checkProgram(arch) } catch { return error as NSError }
        }
        if !stale, decision.graphicsAPI == .d3d12,
           let engine = installed.first(where: { $0.supportsProgram(arch) }),
           !installed.contains(where: { $0.supportsProgram(arch) && $0.canRunD3D12(for: arch) }) {
            return LaunchEnginePolicy.unsupportedD3D12(engine: engine, architecture: arch)
        }
        let message = String(localized: "compat.unavailable",
                             defaultValue: "No compatible choice remains. Check installed engines and visual reports.")
        return NSError(domain: "MacBottle.Runtime", code: 5, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

extension CompatibilityPlanner {
    static func nextBackend(after current: CompatibilityOption, api: DXVersion?,
                            options: [CompatibilityOption]) -> CompatibilityOption? {
        guard current.source != .manual else { return nil }
        let eligible = options.filter { option in
            guard option.graphics != current.graphics, option.graphics != .engineDefault,
                  option.graphics != .mullion, option.source != .manual else { return false }
            if let api { return option.graphics.supportedAPIs.contains(api) }
            return !option.graphics.supportedAPIs.isDisjoint(with: current.graphics.supportedAPIs)
        }
        if let first = eligible.first, [.verified, .measured, .recipe].contains(first.source) { return first }
        return eligible.first { $0.engineID == current.engineID } ?? eligible.first
    }

    func fallback(from applied: LaunchEnginePolicy.AppliedLaunch,
                  history: [ProgramRunRecord]) -> LaunchEnginePolicy.AppliedLaunch? {
        guard !applied.decision.bottlePinned, let current = applied.decision.option else { return nil }
        let available = engines
        let options = ranked(engines: available, history: history)
        guard let option = Self.nextBackend(after: current, api: decision.graphicsAPI, options: options),
              let engine = available.first(where: {
                  $0.identifier == option.engineID && Wine.buildID(for: $0) == option.build
              }) else { return nil }
        var next = LaunchEnginePolicy.Decision(engineID: option.engineID, reason: "recovery",
                                               importProfile: decision.importProfile,
                                               recipeRenderer: rule(engine)?.renderer ?? recipe?.renderer,
                                               bottlePinned: false, graphicsAPI: decision.graphicsAPI)
        next.option = option
        return LaunchEnginePolicy.AppliedLaunch(decision: next, engine: engine)
    }
}
