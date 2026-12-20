//
//  WineArchitecture.swift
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

/// The host (unix-side) architecture of a Wine engine build. Upstream
/// Wine on macOS places its compiled unix libraries under
/// `lib/wine/<arch>-unix`, so the directory present on disk identifies
/// the build. An engine may legitimately ship several (cross-compiled
/// WoW64 layouts), so detection returns the set.
public enum WineArchitecture: String, Codable, Sendable, CaseIterable {
    case x8664 = "x86_64"
    case aarch64

    public static let all: [WineArchitecture] = [.x8664, .aarch64]

    /// The `lib/wine/<arch>-unix` directory name for this architecture.
    public var unixDirectoryName: String {
        "\(rawValue)-unix"
    }

    /// Detect which architectures an engine root provides. The root is
    /// the engine's `libraryRoot` (containing `Wine/`).
    public static func available(in engineRoot: URL) -> [WineArchitecture] {
        WineArchitecture.all.filter { exists($0, in: engineRoot) }
    }

    public static func exists(_ architecture: WineArchitecture, in engineRoot: URL) -> Bool {
        let unixDir = engineRoot
            .appending(path: "Wine")
            .appending(path: "lib")
            .appending(path: "wine")
            .appending(path: architecture.unixDirectoryName)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: unixDir.path(percentEncoded: false),
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
    }
}

public enum CPUTranslator: String, Codable, Sendable {
    case native
    case rosetta = "Rosetta 2"
    case fex = "FEX"
    case crossArchitecture = "CrossArchitecture"
    case unknown
}

public enum GraphicsBackend: String, Codable, Sendable {
    case dxmt = "DXMT"
    case mullion = "Mullion"
    case dxvk = "DXVK"
    case d3dmetal = "D3DMetal"
    case vkd3d = "VKD3D-Proton"
    case wined3d = "WineD3D"
    case moltenvk = "MoltenVK"
    case builtinD3D12 = "Wine D3D12"
    case engineDefault

    public var supportedAPIs: Set<DXVersion> {
        switch self {
        case .dxmt: return [.d3d11]
        case .mullion: return [.d3d9, .d3d10, .d3d11, .d3d12]
        case .dxvk: return [.d3d9, .d3d10, .d3d11]
        case .d3dmetal: return [.d3d11, .d3d12]
        case .vkd3d, .builtinD3D12: return [.d3d12]
        case .wined3d: return [.d3d9, .d3d10, .d3d11, .opengl]
        case .moltenvk: return [.vulkan]
        case .engineDefault: return []
        }
    }

    init(_ renderer: RecipeRenderer?) {
        switch renderer {
        case .dxmt: self = .dxmt
        case .dxvk: self = .dxvk
        case .d3dmetal: self = .d3dmetal
        case .vkd3d: self = .vkd3d
        case .wined3d: self = .wined3d
        case .moltenvk: self = .moltenvk
        case nil: self = .engineDefault
        }
    }
}

public struct RuntimeRoute: Codable, Hashable, Sendable {
    public let mac: WineArchitecture
    public let wine: WineArchitecture?
    public let program: Architecture
    public let translator: CPUTranslator
    public let graphics: GraphicsBackend
    public let api: DXVersion?
    public let fallback: String?

    public static let host: WineArchitecture = {
        var arm: Int32 = 0
        var size = MemoryLayout.size(ofValue: arm)
        sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0)
        return arm == 1 ? .aarch64 : .x8664
    }()

    public static func trial(program: Architecture, backend: RecipeRenderer, crossArchitecture: Bool,
                             api: DXVersion? = nil, metalSharpMajor: Int? = nil) -> Self {
        let intel = program == .x32 || program == .x64
        let translator: CPUTranslator = intel ? (crossArchitecture ? .crossArchitecture : .fex) : .native
        let graphics = backend == .dxmt ? GraphicsBackend.mullion : GraphicsBackend(backend)
        var fallback: String?
        if let api, !graphics.supportedAPIs.contains(api) {
            fallback = "\(graphics.rawValue) does not support \(api.rawValue)"
        } else if graphics == .mullion, api == .d3d9, let metalSharpMajor, metalSharpMajor < 17 {
            fallback = "Mullion D3D9 requires MetalSharp 17 or newer"
        }
        return Self(mac: host, wine: .aarch64, program: program, translator: translator,
                    graphics: graphics, api: api, fallback: fallback)
    }

    public static func architectures(of executable: URL) -> Set<WineArchitecture> {
        guard let values = CFBundleCopyExecutableArchitecturesForURL(executable as CFURL) as? [NSNumber] else {
            return []
        }
        return Set(values.compactMap {
            switch $0.intValue {
            case 0x0100000c: return .aarch64
            case 0x01000007: return .x8664
            default: return nil
            }
        })
    }

    static func resolve(engine: any WineEngine, decision: LaunchEnginePolicy.Decision?,
                        renderer: RecipeRenderer?, api: DXVersion?) -> Self {
        let program = decision?.importProfile?.architecture ?? .unknown
        let wine = engine.hostArchitecture
        let translator: CPUTranslator
        switch (wine, program) {
        case (nil, _), (_, .unknown): translator = .unknown
        case (.x8664, _): translator = host == .aarch64 ? .rosetta : .native
        case (.aarch64, .x32), (.aarch64, .x64): translator = .fex
        default: translator = .native
        }
        let builtin = api == .d3d12 && renderer == nil && engine.hasBuiltinD3D12(for: program)
        let backend: GraphicsBackend = builtin ? .builtinD3D12 : GraphicsBackend(renderer)
        let preference = decision?.recipeRenderer ?? decision?.importProfile?.preferredRenderer
        var reasons: [String] = []
        if let decision, decision.reason.contains("unavailable") { reasons.append(decision.reason) }
        if let preference, preference != renderer,
           decision?.recipeRenderer != nil || decision?.importProfile?.graphicsAPIs.isEmpty == false {
            let reason: String
            if let api, !GraphicsBackend(preference).supportedAPIs.contains(api) {
                reason = "\(preference.rawValue) does not support \(api.rawValue)"
            } else if program.isARM || (program == .x32 && [.d3dmetal, .vkd3d].contains(preference)) {
                reason = "unsupported CPU \(program.rawValue)"
            } else if decision?.recipeRenderer == nil {
                reason = "engine policy \(engine.identifier)"
            } else {
                reason = "unavailable in \(engine.identifier)"
            }
            reasons.append("\(preference.rawValue) → \(backend.rawValue) (\(reason))")
        }
        if api == .d3d12 && backend == .engineDefault { reasons.append("D3D12 unverified") }
        return Self(mac: host, wine: wine, program: program, translator: translator, graphics: backend,
                    api: api, fallback: reasons.isEmpty ? nil : reasons.joined(separator: " · "))
    }
}

public extension WineEngine {
    internal var hostArchitecture: WineArchitecture? {
        let slices = RuntimeRoute.architectures(of: wineBinary)
        let available = slices.isEmpty ? Set(WineArchitecture.available(in: libraryRoot)) : slices
        if available.contains(RuntimeRoute.host) { return RuntimeRoute.host }
        return available.first
    }

    var requiresRosetta: Bool {
        RuntimeRoute.host == .aarch64 && hostArchitecture == .x8664
    }

    internal func supportsProgram(_ architecture: Architecture?) -> Bool {
        guard let wine = hostArchitecture else { return architecture?.isARM != true }
        if wine == .x8664 {
            return architecture?.isARM != true && Rosetta2.canRunIntelBinaries
        }
        guard RuntimeRoute.host == .aarch64 else { return false }
        guard architecture == .x64 || architecture == .x32 else { return true }
        let bridge = architecture == .x32 ? "libwow64fex.dll" : "libarm64ecfex.dll"
        return FileManager.default.fileExists(
            atPath: libraryRoot.appending(path: "Wine/lib/wine/aarch64-windows/" + bridge).path
        )
    }

    internal func checkProgram(_ architecture: Architecture?) throws {
        guard !supportsProgram(architecture) else { return }
        let message = String(localized: "runtime.incompatibleCPU %@",
                             defaultValue: "%@ cannot run this program on this Mac. Check the CPU and translator.")
        throw NSError(domain: "MacBottle.Runtime", code: 4, userInfo: [
            NSLocalizedDescriptionKey: String(format: message, displayName)
        ])
    }
}
