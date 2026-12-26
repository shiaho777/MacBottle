//
//  Recipe.swift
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

// MARK: - Recipe

/// A recipe describes how to run a specific Windows game on macOS via a bottle.
///
/// Recipes are authored as JSON files under `MacBottleKit/Sources/MacBottleKit/Recipes/`
/// and shipped inside the MacBottleKit bundle as embedded resources. See
/// `docs/RECIPE_AUTHORING.md` for the contribution workflow and the field-by-field
/// schema table. The machine-readable contract is this `Recipe` type itself:
/// CI's `RecipeLint` validates every JSON file by decoding it through `Recipe`,
/// so this struct is the single source of truth for the schema.
///
/// The `Recipe` type is intentionally flat and append-only: new optional
/// fields may be added, existing fields are never renamed or removed. The
/// `schema` field identifies the contract version.
public struct Recipe: Codable, Hashable, Sendable, Identifiable {
    public let schema: Int

    /// Stable machine identifier. Convention: `<platform>.<platformID>`.
    ///
    /// Examples:
    /// - `steam.2358720`   — Black Myth: Wukong on Steam
    /// - `generic.skyrim-se` — installer-based or out-of-platform title
    public let id: String

    /// Human-readable title. Not localized at the recipe level; we localize
    /// display strings in the UI layer based on the bottle's locale.
    public let title: String

    /// Optional HTTPS URL to a game icon image (PNG or JPEG, ~460×215 or
    /// square, under 200 KB recommended). Rendered in the program settings
    /// UI. When missing the UI falls back to a neutral SF Symbol glyph.
    ///
    /// For Steam titles, conventional sources are
    /// `https://cdn.cloudflare.steamstatic.com/steam/apps/<appid>/header.jpg`
    /// or `.../library_600x900.jpg`. Recipe authors are free to host the
    /// icon anywhere HTTPS-reachable, but the URL is fetched by the client
    /// at runtime so its availability directly affects user experience.
    public let iconURL: URL?

    /// DirectX API requirement of the game. Affects renderer selection.
    public let dxVersion: DXVersion

    /// Minimum macOS version required. Semantic version, e.g. `14.0`.
    public let minMacOS: String

    /// Preferred renderer backend. See `RecipeRenderer`.
    public let renderer: RecipeRenderer

    /// How the game's content is obtained. Drives which installer flow
    /// the UI presents when the user clicks "Install" on a Library card.
    /// Optional for backward compatibility with pre-v0.7 recipes that
    /// only carried configuration, not install plumbing.
    public let installer: InstallerKind?

    /// Relative path inside the bottle's drive_c where the main
    /// executable lives after installation, e.g.
    /// `Program Files (x86)/Steam/steamapps/common/Black Myth Wukong/b1/Binaries/Win64/b1-Win64-Shipping.exe`.
    /// Used as a hint in the "pick main .exe" dialog after install. Nil
    /// means "no canonical path known; ask the user".
    public let mainExe: String?

    /// Optional list of winetricks verbs required before first launch.
    ///
    /// Examples: `vcrun2022`, `dotnet48`, `corefonts`.
    public let winetricks: [String]

    /// Environment variables that must be set when launching the game.
    ///
    /// These are merged on top of the bottle's own settings. Recipe env
    /// wins on conflicts, because the recipe is the narrower, more
    /// game-specific source of truth.
    public let env: [String: String]

    /// Optional Windows registry modifications applied before first launch.
    public let registry: [RegistryEntry]

    /// Human-authored compatibility tier. See `CompatibilityTier`.
    public let compatibility: CompatibilityTier
    public let measurements: [Measurement]?

    public let variants: [Variant]?
    public let dependencyReasons: [String: String]?

    public enum VariantSource: String, Codable, Sendable {
        case curated, candidate
    }

    public struct Variant: Codable, Hashable, Identifiable, Sendable {
        public let id: String
        public let executable: String
        public let api: DXVersion
        public let architecture: Architecture?
        public let translator: CPUTranslator?
        public let gameVersion: String?
        public let engineID: String?
        public let renderer: RecipeRenderer
        public let fallback: [RecipeRenderer]?
        public let issues: String?
        public let source: VariantSource
        public let reference: String?

        public var graphics: GraphicsBackend {
            if renderer == .dxmt && (engineID == "metalsharp-arm64" || engineID == "mach9-mullion") {
                return .mullion
            }
            return GraphicsBackend(renderer)
        }

        func matches(_ url: URL, architecture cpu: Architecture?, version: String?) -> Bool {
            let path = url.standardizedFileURL.path.lowercased()
            return path.hasSuffix("/" + executable.lowercased())
                && (architecture == nil || architecture == cpu)
                && (gameVersion == nil || gameVersion == version)
        }

        var specificity: Int {
            executable.split(separator: "/").count * 16 + (gameVersion == nil ? 0 : 8)
                + (engineID == nil ? 0 : 4) + (translator == nil ? 0 : 2) + (architecture == nil ? 0 : 1)
        }
    }

    public struct Measurement: Codable, Hashable, Sendable {
        public let gameVersion: String
        public let chip: String
        public let system: String
        public let engineBuild: String
        public let renderer: RecipeRenderer
        public var executable: String?
        public var translator: CPUTranslator?
        public var api: DXVersion?
        public var engineID: String?
        public var source: String?
        public var averageFPS: Double?
        public var p99Milliseconds: Double?
    }

    /// Free-form notes shown to the user in the UI. May contain Markdown.
    /// Kept short; long explanations belong in the game's README sidecar.
    public let notes: String?

    public init(
        schema: Int = 1,
        id: String,
        title: String,
        iconURL: URL? = nil,
        dxVersion: DXVersion,
        minMacOS: String,
        renderer: RecipeRenderer,
        installer: InstallerKind? = nil,
        mainExe: String? = nil,
        winetricks: [String] = [],
        env: [String: String] = [:],
        registry: [RegistryEntry] = [],
        compatibility: CompatibilityTier,
        measurements: [Measurement]? = nil,
        variants: [Variant]? = nil,
        dependencyReasons: [String: String]? = nil,
        notes: String? = nil
    ) {
        self.schema = schema
        self.id = id
        self.title = title
        self.iconURL = iconURL
        self.dxVersion = dxVersion
        self.minMacOS = minMacOS
        self.renderer = renderer
        self.installer = installer
        self.mainExe = mainExe
        self.winetricks = winetricks
        self.env = env
        self.registry = registry
        self.compatibility = compatibility
        self.measurements = measurements
        self.variants = variants
        self.dependencyReasons = dependencyReasons
        self.notes = notes
    }

    // MARK: - Codable

    enum CodingKeys: String, CodingKey {
        case schema
        case id
        case title
        case iconURL = "icon_url"
        case dxVersion = "dx_version"
        case minMacOS = "min_macos"
        case renderer
        case installer
        case mainExe = "main_exe"
        case winetricks
        case env
        case registry
        case compatibility
        case measurements
        case variants
        case dependencyReasons = "dependency_reasons"
        case notes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schema = try container.decode(Int.self, forKey: .schema)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.iconURL = try container.decodeIfPresent(URL.self, forKey: .iconURL)
        self.dxVersion = try container.decode(DXVersion.self, forKey: .dxVersion)
        self.minMacOS = try container.decode(String.self, forKey: .minMacOS)
        self.renderer = try container.decode(RecipeRenderer.self, forKey: .renderer)
        self.installer = try container.decodeIfPresent(InstallerKind.self, forKey: .installer)
        self.mainExe = try container.decodeIfPresent(String.self, forKey: .mainExe)
        self.winetricks = try container.decodeIfPresent([String].self, forKey: .winetricks) ?? []
        self.env = try container.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        self.registry = try container.decodeIfPresent([RegistryEntry].self, forKey: .registry) ?? []
        self.compatibility = try container.decode(CompatibilityTier.self, forKey: .compatibility)
        measurements = try container.decodeIfPresent([Measurement].self, forKey: .measurements)
        variants = try container.decodeIfPresent([Variant].self, forKey: .variants)
        dependencyReasons = try container.decodeIfPresent([String: String].self, forKey: .dependencyReasons)
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes)
    }
}

// MARK: - Supporting types

public enum DXVersion: String, Codable, CaseIterable, Sendable {
    case d3d9, d3d10, d3d11, d3d12, vulkan, opengl
}

public enum RecipeRenderer: String, Codable, CaseIterable, Sendable {
    /// Apple's Game Porting Toolkit (D3DMetal). Default for DX11/12 on Apple Silicon.
    case d3dmetal
    /// DXVK (DirectX → Vulkan → Metal via MoltenVK). Useful for DX10/11.
    case dxvk
    /// Wine's built-in DirectX → OpenGL translation. Last resort.
    case wined3d
    /// The game's own Vulkan renderer → winevulkan → MoltenVK → Metal.
    /// DXVK is not in the path; this is what "native Vulkan" means on
    /// macOS, where the only Vulkan implementation is MoltenVK.
    case moltenvk
    /// D3D11 → Metal directly through DXMT (one hop, optional payload
    /// dropped into the engine's DXMT folder).
    case dxmt
    /// D3D12 → Vulkan through vkd3d-proton (optional payload dropped
    /// into the engine's VKD3D folder).
    case vkd3d
}

/// How the user is expected to acquire the game's content after
/// MacBottle creates a bottle for them.
public enum InstallerKind: String, Codable, CaseIterable, Sendable {
    /// Game is on Steam and requires the Windows Steam client. MacBottle
    /// can auto-download SteamSetup.exe from Steam's CDN.
    case steam
    /// Game ships as a GOG offline installer. User picks the .exe.
    case gog
    /// Any other installer (a setup.exe, an MSI, a retail disc rip).
    /// User picks the file themselves.
    case custom
}

/// Compatibility tier mirrors ProtonDB's five-level scale.
///
/// - `platinum`: runs perfectly out of the box
/// - `gold`: runs perfectly with minor tweaks
/// - `silver`: playable with noticeable issues
/// - `bronze`: runs but with significant issues
/// - `broken`: does not run or crashes on launch
public enum CompatibilityTier: String, Codable, CaseIterable, Sendable {
    case benchmark
    case platinum
    case gold
    case silver
    case bronze
    case broken
}

public struct RegistryEntry: Codable, Hashable, Sendable {
    public enum ValueType: String, Codable, Sendable {
        case string  = "REG_SZ"
        case dword   = "REG_DWORD"
        case binary  = "REG_BINARY"
    }

    public let path: String
    public let key: String
    public let type: ValueType
    public let value: String

    public init(path: String, key: String, type: ValueType, value: String) {
        self.path = path
        self.key = key
        self.type = type
        self.value = value
    }
}

extension Recipe {
    func entries(for url: URL, cpu: Architecture?) -> [Variant] {
        guard let variants, !variants.isEmpty else { return [] }
        let version = variants.contains { $0.gameVersion != nil } ? RuntimeSnapshot.version(of: url, recipe: self) : nil
        return variants.filter { $0.matches(url, architecture: cpu, version: version) }
            .sorted { $0.specificity > $1.specificity }
    }

    func api(for url: URL, profile: PEImportProfile?, arguments: [String]) -> DXVersion {
        let entries = entries(for: url, cpu: profile?.architecture).filter { $0.source == .curated }
        guard !entries.isEmpty else {
            return LaunchEnginePolicy.graphicsAPI(profile: profile, recipe: self, arguments: arguments) ?? dxVersion
        }
        for argument in arguments.reversed() {
            switch argument.lowercased() {
            case "-dx11", "-d3d11", "-force-d3d11": return .d3d11
            case "-dx12", "-d3d12", "-force-d3d12": return .d3d12
            case "-vulkan", "-force-vulkan": return .vulkan
            default: continue
            }
        }
        if let required = profile?.requiredGraphicsAPI { return required }
        let unique = Set(entries.map(\.api))
        return unique.count == 1 ? unique.first ?? dxVersion : dxVersion
    }

    func variant(for url: URL, route: RuntimeRoute, engine: String) -> Variant? {
        entries(for: url, cpu: route.program).first {
            $0.source == .curated && $0.api == route.api
                && ($0.engineID == nil || $0.engineID == engine)
                && ($0.translator == nil || $0.translator == route.translator)
        }
    }

    func requestedRenderer(variantID: String?) -> RecipeRenderer {
        variants?.first { $0.id == variantID }?.renderer ?? renderer
    }

    public func matchingEntries(for url: URL, arguments: String) -> [Variant] {
        let profile = PEImportScanner.scan(url: url)
        let api = api(for: url, profile: profile, arguments: ShellArgumentParser.parse(arguments))
        return entries(for: url, cpu: profile?.architecture).filter { $0.api == api }
    }
}
