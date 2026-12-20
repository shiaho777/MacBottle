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
        public let recipeRenderer: RecipeRenderer?
        public let bottlePinned: Bool
        public internal(set) var graphicsAPI: DXVersion?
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
        if let profile, profile.graphicsAPIs.contains(.d3d11), profile.graphicsAPIs.contains(.d3d12) {
            for argument in arguments.reversed() {
                switch argument.lowercased() {
                case "-dx11", "-d3d11", "-force-d3d11": return .d3d11
                case "-dx12", "-d3d12", "-force-d3d12": return .d3d12
                default: continue
                }
            }
        }
        return recipe?.dxVersion ?? profile?.requiredGraphicsAPI
    }

    public static func decide(
        executable: URL,
        recipe: Recipe?,
        bottleDXVKEnabled: Bool,
        bottleEngineID: String? = nil,
        arguments: [String] = []
    ) -> Decision {
        let profile = PEImportScanner.scan(url: executable)
        let api = graphicsAPI(profile: profile, recipe: recipe, arguments: arguments)
        func result(_ id: String, _ reason: String, pinned: Bool = false) -> Decision {
            Decision(engineID: id, reason: reason, importProfile: profile,
                     recipeRenderer: recipe?.renderer, bottlePinned: pinned, graphicsAPI: api)
        }
        if let pinned = normalizedBottleEngineID(bottleEngineID) {
            return result(pinned, "bottle.engine=\(pinned)", pinned: true)
        }
        let modern = WineEngineCatalog.modernIdentifier
        let renderer = recipe?.renderer ?? profile?.preferredRenderer
        if recipe == nil, profile?.architecture == .x32 { return result(modern, "classic32") }
        if renderer == .d3dmetal, profile?.architecture.isARM != true, profile?.architecture != .x32,
           canUseD3DMetalEngine(api: api) || (recipe == nil && !WineEngineCatalog.d3dMetalEngine().isInstalled()
               && canInstallD3DMetalEngine()) {
            return result(WineEngineCatalog.d3dMetalIdentifier, "d3dmetal")
        }
        if api == .d3d12 || renderer == .vkd3d || renderer == .dxmt || recipe?.renderer == .dxvk {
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
        if let recipe { return result(modern, "recipe.renderer=\(recipe.renderer.rawValue)") }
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

    static func resolve(program: URL, bottle: Bottle, recipe: Recipe?, engineID: String?,
                        replay: LaunchRuntime?, arguments: [String] = []) throws -> AppliedLaunch {
        let settings = bottle.settingsSnapshot
        let pin = settings.engineID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bottleID = pin == autoEngineToken || pin?.isEmpty == true ? nil : pin
        guard let id = replay?.engineID ?? engineID ?? bottleID else {
            let selected = applyForLaunch(executable: program, recipe: recipe, bottleDXVKEnabled: settings.dxvk,
                                          activate: false, arguments: arguments)
            let architecture = selected.decision.importProfile?.architecture
            let needsD3D12 = selected.decision.graphicsAPI == .d3d12
            let compatible = selected.engine.supportsProgram(architecture)
            if autoSelectEnabled && (!compatible || (needsD3D12 && !selected.engine.canRunD3D12(for: architecture))) {
                let engines = [WineEngineRegistry.shared.current] + WineEngineCatalog.allEngines()
                if let other = engines.first(where: {
                    $0.isInstalled() && $0.supportsProgram(architecture)
                        && (!needsD3D12 || $0.canRunD3D12(for: architecture))
                }) {
                    let resolved = decision(selected.decision, reportingActualEngineID: other.identifier)
                    return AppliedLaunch(decision: resolved, engine: other)
                }
            }
            try selected.engine.checkProgram(architecture)
            return selected
        }
        if id == WineEngineCatalog.d3dMetalIdentifier, replay == nil, engineID == nil,
           !WineEngineCatalog.d3dMetalEngine().isInstalled(), canInstallD3DMetalEngine() {
            _ = try WineEngineCatalog.ensureD3DMetalEngine()
        }
        guard let engine = WineEngineCatalog.engine(id: id), engine.isInstalled() else {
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
        let profile = PEImportScanner.scan(url: program)
        let api = graphicsAPI(profile: profile, recipe: recipe, arguments: arguments)
        let decision = Decision(engineID: id, reason: "Program selection", importProfile: profile,
                                recipeRenderer: recipe?.renderer, bottlePinned: true, graphicsAPI: api)
        try engine.checkProgram(decision.importProfile?.architecture)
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
        var useDXVK: Bool { engine.supportsDXVK(for: architecture) }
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
