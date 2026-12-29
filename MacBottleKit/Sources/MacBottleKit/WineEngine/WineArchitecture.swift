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
            if let source = decision?.option?.source, [.manual, .verified, .measured].contains(source) {
                reason = source.rawValue
            } else if let api, !GraphicsBackend(preference).supportedAPIs.contains(api) {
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

struct MetalSharpError: LocalizedError {
    let errorDescription: String?
    let status: Int32

    init(_ message: String, status: Int32 = -1) {
        errorDescription = message
        self.status = status
    }
}

public enum MullionMode: String, Codable, Sendable, CaseIterable {
    case standard, compat, pool
    case version8 = "v8"

    var bridgeMode: Self { self == .version8 ? .pool : self }

    static func resolve(_ explicit: Self?, environment: [String: String]) -> Self {
        if let explicit { return explicit }
        guard environment["MACBOTTLE_MULLION_ICB"] == "1" else { return .standard }
        return environment["MACBOTTLE_MULLION_ICB_POOL"] == "1" ? .pool : .compat
    }

    func apply(to environment: inout [String: String]) {
        environment["MACBOTTLE_MULLION_ICB"] = self == .standard ? nil : "1"
        environment["MACBOTTLE_MULLION_ICB_POOL"] = bridgeMode == .pool ? "1" : nil
        if self == .version8 { MullionV8.configure(&environment) }
    }

    func validate(route: RuntimeRoute, version: String, components: [String: String], receipt: String?) throws {
        guard self != .standard else { return }
        guard route.translator == .fex, route.program == .x64, route.graphics == .mullion else {
            throw MetalSharpError("Mullion ICB requires x64, FEX and the dxmt backend.")
        }
        let folder = "lib/mullion/aarch64-unix/"
        let originalCore = "fcaf6723b565edd10c36fa3460c0615eb1d903d363ff95670d8597d6f6fb5928"
        guard version == "17.0", let bridge = components[folder + "winemetal.so"],
              let core = components["lib/mullion/aarch64-windows/d3d12core.dll"],
              bridge.count == 64, core.count == 64,
              components[folder + "original.so"] == "a5b8110a016fc228e874197a8bf40127473e7da7b92b2a816a8a7770fe31737d",
              receipt == (core == originalCore ? bridge : "\(bridge)\n\(core)") else {
            if self == .version8 { throw MullionV8.unavailable }
            throw MetalSharpError(String(localized: "runtime.icbMismatch",
                defaultValue: "Choose a matching MacBottle ICB build of MetalSharp 17.0 or use standard Mullion."))
        }
    }
}

public struct MetalSharpSelection: Codable, Hashable, Sendable {
    public let app: URL
    public let backend: String
    public let crossArchitecture: Bool

    public let mullionMode: MullionMode?
    public let componentID: String?

    public init(app: URL, backend: String, crossArchitecture: Bool = false,
                mullionMode: MullionMode? = nil, componentID: String? = nil) {
        let path = app.resolvingSymlinksInPath().standardizedFileURL.path
        self.app = URL(filePath: path, directoryHint: .isDirectory)
        self.backend = backend
        self.crossArchitecture = crossArchitecture
        self.mullionMode = mullionMode
        self.componentID = componentID
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        self.init(app: try data.decode(URL.self, forKey: .app),
                  backend: try data.decode(String.self, forKey: .backend),
                  crossArchitecture: try data.decode(Bool.self, forKey: .crossArchitecture),
                  mullionMode: try data.decodeIfPresent(MullionMode.self, forKey: .mullionMode),
                  componentID: try data.decodeIfPresent(String.self, forKey: .componentID))
    }

    var runtimeID: String {
        if mach9 != nil { return backend }
        if isMullionP4 { return "mullion-v8-p4" }
        return mullionMode == .version8 ? MullionV8.identifier : "metalsharp-arm64"
    }

    public var isMullionP4: Bool {
        mullionMode == .version8 && app.standardizedFileURL.path == MullionV8.p4App.standardizedFileURL.path
    }

    var version: String? {
        Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    func resolved(route: RuntimeRoute, version: String, environment: [String: String]) throws -> Self {
        if let mach9 {
            guard !crossArchitecture, mullionMode == nil,
                  !environment.keys.contains(where: { $0.hasPrefix("MACBOTTLE_MULLION_") }) else {
                throw Mach9Runtime.unsupported
            }
            let components = RuntimeSnapshot.metalSharpFiles(self, route: route)
            try mach9.validate(components)
            let fingerprint = RuntimeSnapshot.digest(components)
            guard componentID == nil || componentID == fingerprint else {
                throw MetalSharpError(String(localized: "runtime.armChanged"))
            }
            return Self(app: app, backend: backend, componentID: fingerprint)
        }
        let mode = MullionMode.resolve(mullionMode, environment: environment)
        var environment = environment
        if mode == .version8 {
            guard #available(macOS 26, *), route.mac == .aarch64, route.program == .x64,
                  route.translator == .fex, route.graphics == .mullion,
                  Bundle(url: app)?.bundleIdentifier == "com.metalsharp.wine" else {
                throw MullionV8.unavailable
            }
            mode.apply(to: &environment)
        }
        let components = RuntimeSnapshot.metalSharpFiles(self, route: route)
        if mode == .version8 {
            let required = ["MacOS/wine", "lib/wine/aarch64-windows/libarm64ecfex.dll",
                            "lib/mullion/aarch64-windows/d3d12.dll", RuntimeSnapshot.ChunkBuild.fused.receipt]
            guard required.allSatisfy({ components[$0] != nil }) else { throw MullionV8.unavailable }
        }
        let chunks = environment["MACBOTTLE_MULLION_ICB_CHUNKS"] == "1"
        let compact = environment["MACBOTTLE_MULLION_ICB_COMPACT"] == "1"
        let batch = environment["MACBOTTLE_MULLION_ICB_BATCH"] == "1"
        let stream = environment["MACBOTTLE_MULLION_ICB_STREAM"] == "1"
        let plan = environment["MACBOTTLE_MULLION_ICB_PLAN"] == "1"
        let adaptive = environment["MACBOTTLE_MULLION_ICB_ADAPTIVE"] == "1"
        let fuse = environment["MACBOTTLE_MULLION_ICB_FUSE"] == "1"
        if chunks || compact || batch || stream || plan || adaptive || fuse {
            let builds = RuntimeSnapshot.ChunkBuild.allCases.filter { components[$0.receipt] != nil }
            guard mode.bridgeMode == .pool, chunks, route.graphics == .mullion,
                  builds.count == 1, let build = builds.first,
                  build.supports(stream: stream, compact: compact, plan: plan, adaptive: adaptive, fuse: fuse),
                  let core = components["lib/mullion/aarch64-windows/d3d12core.dll"],
                  let bridge = components["lib/mullion/aarch64-unix/winemetal.so"],
                  let receipt = try? String(contentsOf: app.appending(path: "Contents/" + build.receipt),
                                            encoding: .utf8),
                  receipt == bridge + "\n" + core + "\n" else {
                if mode == .version8 { throw MullionV8.unavailable }
                throw MetalSharpError("ICB options require pool mode and a matching chunk build. "
                    + "Streaming requires compact mode and v3+. "
                    + "Use planning on v6+ or adaptive scheduling on v7+. Fusion requires planning on v8.")
            }
        }
        if environment["MACBOTTLE_MULLION_PRESENT_GATE"] != nil {
            guard mode == .version8, environment["MACBOTTLE_MULLION_PRESENT_GATE"] == "1",
                  let proof = components[MullionV8.pacingReceipt],
                  proof == components[RuntimeSnapshot.ChunkBuild.fused.receipt] else {
                throw MetalSharpError("Present pacing requires a matching --chunks-paced v8 build.")
            }
        }
        if isMullionP4 || components[MullionV8.p4Receipt] != nil {
            try MullionV8.validateP4(components)
        }
        let fingerprint = RuntimeSnapshot.digest(components)
        guard componentID == nil || componentID == fingerprint else {
            throw MetalSharpError(String(localized: "runtime.armChanged",
                defaultValue: "ARM64 engine files changed. Test the engine again or restore Wine."))
        }
        if mode != .standard {
            let folder = app.appending(path: "Contents/lib/mullion/aarch64-unix")
            let pair = folder.appending(path: "macbottle-icb-v3.sha256")
            let file = FileManager.default.fileExists(atPath: pair.path)
                ? pair : folder.appending(path: "macbottle-icb-v2.sha256")
            let hash = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            try mode.validate(route: route, version: version, components: components, receipt: hash)
        }
        return Self(app: app, backend: backend, crossArchitecture: crossArchitecture,
                    mullionMode: route.graphics == .mullion ? mode : nil, componentID: fingerprint)
    }

    func workspace(target: URL, bottle: Bottle, version: String) throws -> URL {
        let root = URL.applicationSupportDirectory.appending(path: Bundle.macBottleBundleIdentifier)
            .appending(path: "FEXTrials")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let appKey = ProgramRunLogStore.programKey(for: app.appending(path: version))
        let key = ProgramRunLogStore.bottleKey(for: bottle) + "-" + ProgramRunLogStore.programKey(for: target)
        let suffix = mullionMode == .version8 ? "-mullion-v8" : (crossArchitecture ? "-cross" : "")
        return root.appending(path: [key, appKey, backend].joined(separator: "-") + suffix)
    }

    public func trial(target: URL, arguments: [String], directory: URL,
                      settings: ProgramSettings) async throws -> Int32 {
        let launch = try MetalSharpLaunch(selection: self, settings: settings, strict: true)
        return try await Task.detached {
            let (process, lock) = try launch.prepare(target: target, arguments: arguments, directory: directory,
                                                     environment: settings.environment, capture: nil)
            defer { try? lock.close() }
            let record = directory.appending(path: "observation.json")
            if FileManager.default.fileExists(atPath: record.path) {
                guard try record.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                try FileManager.default.removeItem(at: record)
            }
            try process.run()
            let sampling = Task.detached { await RuntimeObservation.observe(process, app: self.app) }
            process.waitUntilExit()
            sampling.cancel()
            if let observation = await sampling.value {
                try JSONEncoder().encode(observation).write(to: record, options: .atomic)
            }
            return process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus
        }.value
    }
}

enum MetalSharpPrefix {
    static func bootstrapEnvironment(_ environment: [String: String]) -> [String: String] {
        let excluded = ["WINE_COMPATDB", "MACBOTTLE_MULLION_PRESENT_GATE", "MULLION_CACHE_ROOT",
                        "DXMT_SHADER_CACHE", "FEX_DISKCACHE", "MULLION_SHADER_CACHE", "DXVK_SHADER_CACHE",
                        "METALSHARP_PIPELINE_CACHE", "DXVK_PIPELINE_REPLAY", "MACBOTTLE_MULLION_ICB",
                        "MACBOTTLE_MULLION_GPU_TRACE", KosmicKrispDriver.key]
        var boot = environment.filter { key, _ in !excluded.contains(where: key.hasPrefix) }
        let overrides = boot["WINEDLLOVERRIDES"] ?? ""
        if !overrides.localizedCaseInsensitiveContains("explorer") {
            boot["WINEDLLOVERRIDES"] = overrides.isEmpty ? "explorer.exe=d" : overrides + ";explorer.exe=d"
        }
        return boot
    }

    static func initialize(in directory: URL, invoke: ([String]) throws -> Int32) throws -> Bool {
        let ready = directory.appending(path: ".initialized")
        let registry = directory.appending(path: "prefix/system.reg")
        func registryWritten() -> Bool {
            ((try? registry.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
        }
        if FileManager.default.fileExists(atPath: ready.path) {
            if registryWritten() { return false }
            try FileManager.default.removeItem(at: ready)
        }
        let key = #"HKLM\System\CurrentControlSet\Services\RpcSs"#
        let status = try invoke(["reg.exe", "query", key, "/v", "ImagePath"])
        guard status == 0 else {
            throw MetalSharpError("Wine could not verify the RpcSs service (\(status)). See wineboot output.",
                                  status: status)
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while !registryWritten(), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard registryWritten() else {
            throw MetalSharpError("Wine returned without creating the trial registry. See the wineboot output.")
        }
        try Data().write(to: ready, options: .atomic)
        return true
    }
}

struct MetalSharpLaunch: Sendable {
    let selection: MetalSharpSelection
    let app: URL
    let backend: RecipeRenderer
    let crossArchitecture: Bool
    let dxvkQueue: Int
    let dxvkFps: Int?
    let dxvkAsync: Bool
    let noDxvkCache: Bool
    let mvkMode: String?

    init(selection: MetalSharpSelection, settings: ProgramSettings, strict: Bool = false) throws {
        guard let backend = RecipeRenderer(rawValue: selection.mach9 == nil ? selection.backend : "dxmt"),
              [.dxmt, .dxvk, .vkd3d, .d3dmetal].contains(backend) else {
            throw MetalSharpError("Unsupported MetalSharp graphics backend.")
        }
        self.selection = selection
        app = selection.app
        self.backend = backend
        crossArchitecture = selection.crossArchitecture
        let useDXVK = strict || backend == .dxvk
        dxvkQueue = useDXVK ? settings.dxvkFrameQueueLimit : 0
        dxvkFps = useDXVK ? settings.dxvkFrameLimit : nil
        dxvkAsync = useDXVK && settings.dxvkAsync == true
        noDxvkCache = useDXVK && settings.disableDXVKCache == true
        mvkMode = useDXVK || backend == .vkd3d ? settings.moltenVKMode?.rawValue : nil
    }

    private func validatedGraphicsMode() throws -> MoltenVKMode? {
        guard (0...3).contains(dxvkQueue), (1...360).contains(dxvkFps ?? 60) else {
            throw MetalSharpError("DXVK queue depth must be 0–3 and the frame rate must be 1–360.")
        }
        if backend != .dxvk && (dxvkAsync || dxvkQueue != 0 || dxvkFps != nil || noDxvkCache) {
            throw MetalSharpError("DXVK options require --backend dxvk.")
        }
        let mode = mvkMode.flatMap(MoltenVKMode.init(rawValue:))
        if mvkMode != nil && (mode == nil || (backend != .dxvk && backend != .vkd3d)) {
            throw MetalSharpError("Use driver, shaderControlled or synchronous with dxvk or vkd3d.")
        }
        return mode
    }

    private func validatedArchitecture(of target: URL, fex: URL) throws -> Architecture {
        guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw MetalSharpError("Windows executable unavailable: \(target.path)")
        }
        let cpu = try PEFile(url: target).architecture
        guard cpu != .unknown else { throw MetalSharpError("Unsupported Windows CPU architecture.") }
        if cpu == .x32 {
            let wow = fex.deletingLastPathComponent().appending(path: "libwow64fex.dll")
            guard #available(macOS 26.4, *), FileManager.default.fileExists(atPath: wow.path) else {
                throw MetalSharpError("32-bit x86 requires macOS 26.4 or newer and the WoW64 FEX module.")
            }
            guard backend != .d3dmetal else { throw MetalSharpError("D3DMetal needs a 64-bit program.") }
        }
        return cpu
    }

    private func checkComponents(system: OperatingSystemVersion, cpu: Architecture) throws {
        let files = FileManager.default
        let runtime = app.appending(path: "Contents/share/metalsharp/runtime")
        if crossArchitecture || backend == .d3dmetal {
            guard system.majorVersion >= 27 else {
                throw MetalSharpError("This ARM64 graphics or translation option requires macOS 27 or newer.")
            }
            if crossArchitecture && cpu != .x64 {
                throw MetalSharpError("CrossArchitecture requires an x86-64 program.")
            }
            var required: [String] = []
            if crossArchitecture { required.append("CrossArchitecture") }
            if backend == .d3dmetal { required.append("D3DMetal") }
            let paths = try files.contentsOfDirectory(at: runtime, includingPropertiesForKeys: nil)
            guard paths.contains(where: { path in
                required.allSatisfy { component in
                    let file = path.appending(path: "external/\(component).framework/\(component)")
                    return files.fileExists(atPath: file.path)
                }
            }) else { throw MetalSharpError("Missing runtime components: " + required.joined(separator: ", ")) }
        }
    }

    static func configureCaches(route: RuntimeRoute, prefix: URL, target: URL,
                                chunkBuild: RuntimeSnapshot.ChunkBuild? = nil, componentID: String? = nil,
                                environment: inout [String: String]) {
        func folder(_ name: String) -> URL? {
            let variant = chunkBuild?.variant ?? "icb-v1"
            let icb = name == "Mullion" && (chunkBuild != nil || environment["MACBOTTLE_MULLION_ICB"] == "1")
            let mode = icb ? variant : nil
            let scope = componentID.map { RuntimeSnapshot.digest([$0, mode ?? ""]) } ?? mode
            let url = prefix.appending(path: "drive_c/.macbottle/\(name)")
                .appending(path: RuntimeSnapshot.trialCacheID(target, variant: scope))
            guard (try? RuntimeCacheManager.prepare(url, prefix: prefix, executable: target)) != nil
            else { return nil }
            return url
        }
        if route.translator == .fex, environment["FEX_DISKCACHE"] == "1",
           environment["FEX_DISKCACHEPATH"] == nil, let cache = folder("FEX") {
            environment["FEX_DISKCACHEPATH"] = WinePath.windowsPath(for: cache, inBottle: prefix) + "\\"
        }
        if route.graphics == .dxmt, environment["DXMT_SHADER_CACHE"] != "0",
           environment["DXMT_SHADER_CACHE_PATH"] == nil, let cache = folder("DXMT") {
            environment["DXMT_SHADER_CACHE_PATH"] = cache.path
        }
        if route.graphics == .mullion, environment["MULLION_SHADER_CACHE"] != "0",
           environment["MULLION_CACHE_ROOT"] == nil, environment["MULLION_SHADER_CACHE_PATH"] == nil,
           let cache = folder("Mullion") {
            environment["MULLION_SHADER_CACHE_PATH"] = cache.path
            environment["MULLION_CACHE_ROOT"] = cache.path
        }
    }

    private func lockWorkspace(_ directory: URL, version: String) throws -> FileHandle {
        let files = FileManager.default
        let marker = directory.appending(path: ".macbottle-fex-trial.json")
        var identity = ["bundle": app.resolvingSymlinksInPath().path,
                        "version": version, "backend": selection.backend]
        if crossArchitecture { identity["translator"] = "CrossArchitecture" }
        if !files.fileExists(atPath: directory.path) {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try JSONEncoder().encode(identity).write(to: marker, options: .atomic)
        }
        let saved = try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: marker))
        guard saved == identity else {
            throw MetalSharpError("Choose a new trial directory or one created for this engine build and backend.")
        }
        let lock = try FileHandle(forReadingFrom: marker)
        guard flock(lock.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw MetalSharpError("This trial is running. Wait for it to finish before starting another program.")
        }
        return lock
    }

    func prepare(target: URL, arguments: [String], directory: URL, environment overrides: [String: String],
                 capture: ProgramRunCapture?) throws -> (Process, FileHandle) {
        guard #available(macOS 15, *) else { throw MetalSharpError("ARM64/FEX requires macOS 15 or newer.") }
        #if !arch(arm64)
        throw MetalSharpError("Run the arm64 MacBottleCmd on Apple Silicon.")
        #else
        let mode = try validatedGraphicsMode()
        let files = FileManager.default
        let mach9 = selection.mach9
        let wine = mach9?.wine ?? app.appending(path: "Contents/MacOS/wine")
        let library = mach9 == nil ? "lib/wine/" : Mach9Runtime.library
        let fex = app.appending(path: "Contents/" + library + "aarch64-windows/libarm64ecfex.dll")
        guard let version = selection.version, files.isExecutableFile(atPath: wine.path),
              files.fileExists(atPath: fex.path) else {
            if mach9 != nil { throw Mach9Runtime.incomplete }
            throw MetalSharpError("Select an ARM64 MetalSharp-Wine app bundle with FEX installed.")
        }
        if mach9 == nil && Bundle(url: app)?.bundleIdentifier != "com.metalsharp.wine" {
            throw MetalSharpError("Select an ARM64 MetalSharp-Wine app bundle with FEX installed.")
        }
        let cpu = try validatedArchitecture(of: target, fex: fex)
        let system = ProcessInfo.processInfo.operatingSystemVersion
        if let minimum = Bundle(url: app)?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String,
           minimum.compare("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                           options: .numeric) == .orderedDescending {
            throw MetalSharpError("Wine \(version) requires macOS \(minimum) or newer.")
        }
        guard RuntimeRoute.architectures(of: wine).contains(.aarch64),
              let renderer = RecipeRenderer(rawValue: backend.rawValue) else {
            throw MetalSharpError("The trial requires an arm64 Wine executable.")
        }
        let route = try selection.route(cpu: cpu, renderer: renderer, target: target, version: version,
                                        arguments: arguments, recipe: capture?.record.runtime?.recipe)
        if let fallback = route.fallback { throw MetalSharpError(fallback) }
        if mach9 == nil { try checkComponents(system: system, cpu: cpu) }
        let verified = try selection.resolved(route: route, version: version, environment: overrides)
        let driver = try KosmicKrispDriver.resolve(overrides[KosmicKrispDriver.key],
                                                   supported: backend == .dxvk || backend == .vkd3d,
                                                   environment: overrides)
        let lock = try lockWorkspace(directory, version: version)
        let prefix = directory.appending(path: "prefix")
        let keys = ["HOME", "PATH", "TMPDIR", "LANG", "LC_ALL", "USER", "LOGNAME", "DISPLAY", "TERM"]
        var environment = ProcessInfo.processInfo.environment.filter { keys.contains($0.key) }
        let reserved = ["WINEPREFIX", "GRAPHICS_BACKEND", "METALSHARP_CROSSARCHITECTURE", "HOME", "PATH"]
        for (key, value) in overrides where !reserved.contains(key) { environment[key] = value }
        if capture != nil && ProgramRunLogStore.verboseWineDebugEnabled {
            environment["WINEDEBUG"] = ProgramRunLogStore.verboseWineDebugChannels
        }
        verified.mullionMode?.apply(to: &environment)
        environment["WINEPREFIX"] = prefix.path
        if let mach9 {
            guard environment["WINE_COMPATDB"] == nil && environment["WINE_COMPATDB_FILE"] == nil else {
                throw MetalSharpError("Remove custom WINE_COMPATDB rules before using an isolated Mach9 trial.")
            }
            environment["WINE_COMPATDB"] = try mach9.rule(for: target)
        } else {
            environment["GRAPHICS_BACKEND"] = backend.rawValue
        }
        if crossArchitecture { environment["METALSHARP_CROSSARCHITECTURE"] = "1" }
        let requested = route.translator.rawValue
        func report(_ message: String) {
            let handle = capture?.fileHandle ?? FileHandle.standardError
            handle.write(Data(("MacBottle trial " + message + "\n").utf8))
        }
        if let mode = verified.mullionMode { report("mullionMode=\(mode.rawValue)") }
        report("engine=\(version) cpu=\(cpu) backend=\(selection.backend) requested=\(requested)")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let routeData = try encoder.encode(route)
        if let json = String(data: routeData, encoding: .utf8) { report("route=" + json) }
        try routeData.write(to: directory.appending(path: "route.json"), options: .atomic)
        if capture == nil { print("\(selection.runtimeID) \(version) · \(selection.backend) · \(prefix.path)") }
        if let fingerprint = verified.componentID {
            report("components=" + fingerprint)
        }
        let started = ContinuousClock.now
        let initialized = try MetalSharpPrefix.initialize(in: directory) { args in
            report("stage=wineboot")
            let process = Process()
            process.executableURL = wine
            process.arguments = args
            process.currentDirectoryURL = directory
            process.environment = MetalSharpPrefix.bootstrapEnvironment(environment)
            if let capture {
                let log = directory.appending(path: "wineboot.log")
                try Data().write(to: log, options: .atomic)
                let handle = try FileHandle(forWritingTo: log)
                process.standardOutput = handle
                process.standardError = handle
                capture.fileHandle.write(line: "wineboot log: \(log.path)\n")
            }
            try process.run()
            process.waitUntilExit()
            return process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus
        }
        if initialized {
            let elapsed = started.duration(to: .now).components
            let millis = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            report("bootstrapMs=\(millis) rpcssRegistration=verified")
        }
        let build = RuntimeSnapshot.ChunkBuild.allCases.first {
            files.fileExists(atPath: app.appending(path: "Contents/" + $0.receipt).path)
        }
        let cacheScope = RuntimeSnapshot.digest([version, verified.componentID ?? "", RuntimeSnapshot.digest(route),
                                                 verified.mullionMode?.rawValue ?? "", mvkMode ?? ""])
        Self.configureCaches(route: route, prefix: prefix, target: target,
                             chunkBuild: build, componentID: cacheScope, environment: &environment)
        if backend == .dxvk {
            try DXVKGameConf.configureTrial(prefix: prefix, executable: target, asynchronous: dxvkAsync,
                                            queue: dxvkQueue, frameLimit: dxvkFps, disableCache: noDxvkCache,
                                            componentID: cacheScope, environment: &environment)
            report("dxvkAsync=\(dxvkAsync) queue=\(dxvkQueue) fps=\(dxvkFps ?? 0)")
        }
        if let driver {
            driver.apply(to: &environment)
            report("vulkanDriverRequested=KosmicKrisp")
        } else if let mode {
            MoltenVKConfiguration(mode: mode, environment: [:], inherited: [:]).apply(to: &environment)
            report("mvkMode=\(mode.rawValue)")
        }
        report("stage=program")
        let process = Process()
        process.executableURL = wine
        process.arguments = [target.path] + arguments
        process.environment = environment
        process.currentDirectoryURL = target.deletingLastPathComponent()
        return (process, lock)
        #endif
    }
}

struct MetalSharpRequest: Sendable {
    let settings: ProgramSettings
    let recipe: Recipe?
    let environment: [String: String]
    let replay: LaunchRuntime?
}

extension MetalSharpSelection {
    func launch(target: URL, arguments: [String], bottle: Bottle, request: MetalSharpRequest) async throws -> Int32 {
        var recorded = false
        do {
            return try await execute(target: target, arguments: arguments, bottle: bottle, request: request,
                                     recorded: &recorded)
        } catch {
            if !recorded {
                await ProgramRunLogStore.recordPreparationFailure(url: target, bottle: bottle,
                                                                  message: error.localizedDescription)
            }
            throw error
        }
    }

    private func execute(target: URL, arguments: [String], bottle: Bottle, request: MetalSharpRequest,
                         recorded: inout Bool) async throws -> Int32 {
        var settings = request.settings
        let recipe = request.recipe
        let replay = request.replay
        var environment = request.environment
        environment[KosmicKrispDriver.key] = settings.environment[KosmicKrispDriver.key]
        guard recipe?.installer != .steam || !SteamLibraryMarker.isMarked(bottle) else {
            throw MetalSharpError("Steam games need their original Steam prefix. Restore the previous Wine engine.")
        }
        guard let version else { throw MetalSharpError("The selected MetalSharp Wine app is unavailable.") }
        let backend = try MetalSharpLaunch(selection: self, settings: settings).backend
        let cpu = try PEFile(url: target).architecture
        let route = try self.route(cpu: cpu, renderer: backend, target: target, version: version,
                                   arguments: arguments, recipe: recipe)
        let resolved = try resolved(route: route, version: version, environment: environment)
        settings.metalSharp = resolved
        let launch = try MetalSharpLaunch(selection: resolved, settings: settings)
        let snapshot = RuntimeSnapshot(url: target, selection: resolved, recipe: recipe, route: route,
                                       settings: settings, bottle: bottle.settingsSnapshot, args: arguments)
        let runtime = LaunchRuntime(metalSharp: resolved, version: version, snapshot: snapshot,
                                    recipe: recipe)
        guard replay == nil || replay == runtime else {
            throw MetalSharpError("The ARM64 engine, game or settings have changed. Start a new run.")
        }
        let directory = try workspace(target: target, bottle: bottle, version: version)
        let capture = try ProgramRunLogStore.prepareRunCapture(programURL: target, bottle: bottle, runtime: runtime)
        recorded = true
        let store = await ProgramRunLogStore.shared
        let id = capture.record.id
        await store.adoptPreparedCapture(capture)
        do {
            let (process, lock) = try launch.prepare(target: target, arguments: arguments, directory: directory,
                                                     environment: environment, capture: capture)
            defer {
                try? lock.close()
                RuntimeCacheManager.schedule(for: bottle)
            }
            let audit = RuntimeCacheAudit(prefix: directory.appending(path: "prefix"), runtime: runtime,
                                          environment: process.environment ?? [:], bottle: bottle)
            let events = try process.runStream(name: target.lastPathComponent, fileHandle: capture.fileHandle,
                                               quiet: true, systemLog: false, frameRecorder: capture.frames)
            BottleProcessRegistry.shared.register(process, bottle: bottle)
            await store.attachHostProcess(runID: id, processID: process.processIdentifier)
            await ProgramLaunchCoordinator.shared.observedProcess(programURL: target)
            let observation = Task { await RuntimeObservation.observe(process, app: self.app) }
            for await _ in events {}
            observation.cancel()
            var mapped = await observation.value
            if mach9 != nil { mapped?.scopedConfiguration = target.lastPathComponent }
            let code = process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus
            let succeeded = await ProgramRunFinalizer.finalize(runID: id, capture: capture, programURL: target,
                                                   bottle: bottle, exitCode: code, cacheAudit: audit,
                                                   mapped: mapped,
                                                   signal: process.terminationReason == .exit
                                                       ? nil : process.terminationStatus)
            return succeeded || code != 0 ? code : -1
        } catch {
            try? capture.fileHandle.write(contentsOf: Data((error.localizedDescription + "\n").utf8))
            try? capture.fileHandle.close()
            await store.finishRun(runID: id, exitCode: (error as? MetalSharpError)?.status ?? -1)
            throw error
        }
    }
}

public enum MullionV8 {
    public static let identifier = "mullion-v8"
    static let pacingReceipt = "lib/mullion/aarch64-unix/macbottle-pacing.sha256"
    static let p4Receipt = "lib/mullion/aarch64-unix/macbottle-p4.sha256"

    static func validateP4(_ components: [String: String]) throws {
        guard let proof = components[p4Receipt], proof == components[RuntimeSnapshot.ChunkBuild.fused.receipt] else {
            throw MetalSharpError(String(localized: "runtime.armChanged"))
        }
    }

    public static var app: URL {
        CrossOverEngine.applicationFolder.appending(path: "ARM64Engines")
            .appending(path: identifier).appending(path: "MetalSharp-Wine.app", directoryHint: .isDirectory)
    }

    public static var p4App: URL {
        app.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "mullion-v8-p4/MetalSharp-Wine.app", directoryHint: .isDirectory)
    }

    public static var available: Bool { isAvailable(useP4: false) }

    public static func isAvailable(useP4: Bool) -> Bool {
        #if arch(arm64)
        guard #available(macOS 26, *) else { return false }
        let root = (useP4 ? p4App : app).appending(path: "Contents")
        let files = FileManager.default
        return files.isExecutableFile(atPath: root.appending(path: "MacOS/wine").path)
            && files.fileExists(atPath: root.appending(path: RuntimeSnapshot.ChunkBuild.fused.receipt).path)
            && (!useP4 || files.fileExists(atPath: root.appending(path: p4Receipt).path))
        #else
        return false
        #endif
    }

    public static func selection(useP4: Bool = false) async throws -> MetalSharpSelection {
        try await Task.detached(priority: .userInitiated) {
            let selection = MetalSharpSelection(app: useP4 ? p4App : app, backend: "dxmt", mullionMode: .version8)
            guard isAvailable(useP4: useP4), let version = selection.version else { throw unavailable }
            let route = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: false)
            return try selection.resolved(route: route, version: version, environment: [:])
        }.value
    }

    static var unavailable: MetalSharpError {
        MetalSharpError(String(localized: "runtime.v8Unavailable",
            defaultValue: "Mullion v8 requires its engine, Apple silicon, macOS 26+ and an x64 Windows program."))
    }

    static func configure(_ environment: inout [String: String]) {
        for flag in ["CHUNKS", "COMPACT", "STREAM", "PLAN", "FUSE"] {
            environment["MACBOTTLE_MULLION_ICB_" + flag] = "1"
        }
        environment["MACBOTTLE_MULLION_ICB_ADAPTIVE"] = nil
        environment["MACBOTTLE_MULLION_ICB_BATCH"] = nil
    }
}
