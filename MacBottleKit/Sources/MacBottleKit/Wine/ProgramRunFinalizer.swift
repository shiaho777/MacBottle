//
//  ProgramRunFinalizer.swift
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
import CryptoKit
import Metal

enum ProgramRunFinalizer {
    static func finalize(
        runID: UUID?,
        capture: ProgramRunCapture?,
        programURL: URL,
        bottle: Bottle,
        exitCode: Int32?
    ) async -> Bool {
        let message = capture.flatMap { ProgramLaunchCoordinator.silentExitFailureMessage(capture: $0) }
        if let runID {
            let stats = capture.flatMap {
                recordThroughputEvidence(runID: runID, capture: $0, programURL: programURL, exitCode: exitCode)
            }
            let observed = capture.flatMap { RuntimeObservation.read($0) }
            await MainActor.run {
                ProgramRunLogStore.shared.finishRun(runID: runID, exitCode: exitCode,
                                                    confirmed: capture != nil && message == nil, frameStats: stats,
                                                    observation: observed)
            }
            if let message {
                await MainActor.run {
                    ProgramLaunchCoordinator.shared.reportSilentExit(
                        programURL: programURL,
                        message: message
                    )
                }
            }
        }
        BottleProcessRegistry.shared.unregisterFinished(for: bottle)
        return exitCode == 0 && message == nil
    }

    private static func recordThroughputEvidence(
        runID: UUID,
        capture: ProgramRunCapture,
        programURL: URL,
        exitCode: Int32?
    ) -> FrameTimeParser.Stats? {
        let programKey = ProgramRunLogStore.programKey(for: programURL)
        let posture = GameBoostRegistry.profile(for: programKey)?.posture ?? .balanced
        let sessionSeconds = Date().timeIntervalSince(capture.record.startedAt)
        let measured = capture.frames.finish()
        _ = FrameThroughputObserver.record(
            runID: runID,
            programKey: programKey,
            sessionSeconds: sessionSeconds,
            exitCode: exitCode,
            posture: posture,
            frameStats: measured
        )
        return measured
    }
}

public struct RuntimeSnapshot: Codable, Hashable, Sendable {
    public let route: RuntimeRoute
    public let gameVersion: String?
    public let gameBuild: String?
    public let recipeRevision: String?
    public let system: String
    public let chip: String
    public let gpu: String
    public let components: [String: String]
    public let settingsDigest: String
    public let frameLimit: Int?
    public let frameQueue: Int?
    public let shaderCache: Bool
    public let diagnostics: Bool
    public let moltenVK: MoltenVKConfiguration?
    public let dxvkAsync: Bool?
    public let cacheDisabled: Bool?

    private static let systemVersion = ProcessInfo.processInfo.operatingSystemVersionString
    private static let gpuName = MTLCreateSystemDefaultDevice()?.name ?? "unknown"
    private static let chipName: String = {
        var count = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &count, nil, 0) == 0, count > 0 else { return "unknown" }
        var name = [CChar](repeating: 0, count: count)
        guard sysctlbyname("machdep.cpu.brand_string", &name, &count, nil, 0) == 0 else { return "unknown" }
        return String(validatingCString: name) ?? "unknown"
    }()

    private struct Component: Sendable {
        let stamp: String
        let digest: String
        let shaderCache: Bool
    }

    private static let cached = LockedBox<[String: Component]>([:])

    private static func digest<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stamp(_ url: URL) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        let modified = info.st_mtimespec
        let changed = info.st_ctimespec
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(modified.tv_sec):\(modified.tv_nsec)"
            + ":\(changed.tv_sec):\(changed.tv_nsec)"
    }

    private static func component(_ url: URL) -> Component? {
        guard let stamp = stamp(url) else { return nil }
        let path = url.path
        if let item = cached.withLock({ $0[path] }), item.stamp == stamp { return item }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let shaderCache = path.hasSuffix(".dll") && data.range(of: Data("DXVK_SHADER_CACHE_PATH".utf8)) != nil
        let entry = Component(stamp: stamp, digest: digest, shaderCache: shaderCache)
        cached.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[path] = entry
        }
        return entry
    }

    private static func componentFiles(engine: any WineEngine, route: RuntimeRoute) -> [URL] {
        let root = engine.libraryRoot
        let bits = route.program == .x32 ? "x32" : "x64"
        let guest = route.program == .x32 ? "i386" : (route.program.isARM ? "aarch64" : "x86_64")
        let wine = root.appending(path: "Wine/lib/wine")
        let builtin = wine.appending(path: guest + "-windows")
        let unix = wine.appending(path: (route.wine ?? .x8664).unixDirectoryName)
        var files = [engine.wineBinary, engine.wineserverBinary, unix.appending(path: "ntdll.so")]
        if route.translator == .fex {
            let bridge = route.program == .x32 ? "libwow64fex.dll" : "libarm64ecfex.dll"
            files.append(wine.appending(path: "aarch64-windows/" + bridge))
        }
        switch route.graphics {
        case .dxvk, .dxmt:
            let dir = route.graphics == .dxvk ? engine.dxvkFolder : engine.dxmtFolder
            for name in ["dxgi.dll", "d3d9.dll", "d3d10core.dll", "d3d11.dll"] {
                let file = dir.appending(path: bits + "/" + name)
                files.append(FileManager.default.fileExists(atPath: file.path) ? file : builtin.appending(path: name))
            }
        case .vkd3d:
            files += engine.vkd3dPayload ?? []
        case .d3dmetal:
            files.append(root.appending(path: "Wine/lib/external/D3DMetal.framework/D3DMetal"))
            files += ["d3d11.so", "d3d12.so"].map { unix.appending(path: $0) }
        case .builtinD3D12:
            files += ["d3d12.dll", "d3d12core.dll", "dxgi.dll"].map { builtin.appending(path: $0) }
        case .engineDefault, .wined3d:
            files += ["wined3d.dll", "d3d11.dll", "d3d9.dll"].map { builtin.appending(path: $0) }
        case .moltenvk, .mullion: break
        }
        if [.dxvk, .vkd3d, .moltenvk, .builtinD3D12].contains(route.graphics) {
            files += [builtin.appending(path: "winevulkan.dll"), unix.appending(path: "winevulkan.so"),
                      root.appending(path: "Wine/lib/libMoltenVK.dylib")]
        }
        return files
    }

    private static func inspect(_ engine: any WineEngine, route: RuntimeRoute) -> ([String: String], Bool) {
        var hashes: [String: String] = [:]
        var shaderCache = false
        for file in componentFiles(engine: engine, route: route) {
            guard let entry = component(file) else { continue }
            let key = file.path.replacingOccurrences(of: engine.libraryRoot.path + "/", with: "")
            hashes[key] = entry.digest
            shaderCache = shaderCache || entry.shaderCache
        }
        return (hashes, shaderCache)
    }

    private static func configuration(url: URL, settings: ProgramSettings?, bottle: BottleSettings,
                                      args: [String]) -> String {
        var options = settings ?? ProgramSettings()
        options.lastLaunchedAt = nil
        options.engineID = nil
        options.recipeID = nil
        let host = ProcessInfo.processInfo.environment.filter { key, _ in
            ["DXVK_", "VKD3D_", "MVK_CONFIG_", "D3DM_", "WINE", "MTL_", "MULLION_"].contains {
                key.hasPrefix($0)
            }
        }
        let local = url.deletingLastPathComponent().appending(path: "dxvk.conf")
        let boost = GameBoostRegistry.profile(for: ProgramRunLogStore.programKey(for: url))
        return digest([digest(options), digest(args), digest(host), digest(boost), stamp(local) ?? "",
                       digest(bottle.dxvkHud), digest(bottle.enhancedSync),
                       digest(bottle.windowsVersion), digest([bottle.dxvk, bottle.dxvkAsync, bottle.avxEnabled,
                                                            bottle.dxrEnabled, bottle.metalHud, bottle.metalTrace])])
    }

    init(url: URL, engine: any WineEngine, recipe: Recipe?, route: RuntimeRoute, settings: ProgramSettings?,
         bottle: BottleSettings, args: [String], frameLimit: Int?, frameQueue: Int?,
         moltenVK: MoltenVKConfiguration? = nil, dxvkAsync: Bool? = nil) {
        self.route = route
        self.moltenVK = moltenVK
        self.dxvkAsync = dxvkAsync
        cacheDisabled = route.graphics == .dxvk ? settings?.disableDXVKCache == true : nil
        system = Self.systemVersion
        chip = Self.chipName
        gpu = Self.gpuName
        let version = Self.version(of: url, recipe: recipe)
        gameVersion = version
        gameBuild = Self.stamp(url).map { Self.digest([$0, version ?? ""]) }
        recipeRevision = recipe.map(Self.digest)
        let result = Self.inspect(engine, route: route)
        components = result.0
        shaderCache = result.1 && route.graphics == .dxvk
        settingsDigest = Self.configuration(url: url, settings: settings, bottle: bottle, args: args)
        self.frameLimit = frameLimit
        self.frameQueue = frameQueue
        diagnostics = ProgramRunLogStore.verboseWineDebugEnabled
    }

    private static func version(of url: URL, recipe: Recipe?) -> String? {
        if let id = recipe?.id, id.hasPrefix("steam."), let app = UInt64(id.dropFirst(6)) {
            var directory = url.deletingLastPathComponent()
            for _ in 0..<12 {
                if directory.lastPathComponent.lowercased() == "steamapps" {
                    let file = directory.appending(path: "appmanifest_\(app).acf")
                    if let text = try? String(contentsOf: file, encoding: .utf8),
                       let line = text.split(separator: "\n").first(where: { $0.lowercased().contains("\"buildid\"") }),
                       let build = line.split(separator: "\"").compactMap({ UInt64($0) }).first {
                        return "Steam \(build)"
                    }
                    break
                }
                directory.deleteLastPathComponent()
            }
        }
        guard let binary = try? PEFile(url: url), let section = binary.sections.first(where: { $0.name == ".rsrc" }),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        try? file.seek(toOffset: UInt64(section.pointerToRawData))
        let key = Data("VS_VERSION_INFO\0".utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
        guard let data = try? file.read(upToCount: min(Int(section.sizeOfRawData), 4 * 1024 * 1024)),
              let end = data.range(of: key)?.upperBound else { return nil }
        let offset = (end + 3) & ~3
        guard offset + 16 <= data.count else { return nil }
        return data.withUnsafeBytes { bytes -> String? in
            func word(_ index: Int) -> UInt32 { bytes.loadUnaligned(fromByteOffset: offset + index, as: UInt32.self) }
            guard word(0) == 0xfeef04bd else { return nil }
            let high = word(8)
            let low = word(12)
            return "\(high >> 16).\(high & 65535).\(low >> 16).\(low & 65535)"
        }
    }

    static func trialCacheID(_ url: URL) -> String {
        digest([url.standardizedFileURL.path, stamp(url) ?? "", systemVersion, chipName, gpuName])
    }

    var cacheID: String {
        Self.digest([gameBuild ?? "", system, chip, gpu, route.graphics.rawValue, Self.digest(components)])
    }

    func matchesFiles(url: URL, engine: any WineEngine, recipe: Recipe?) -> Bool {
        guard let gameBuild, let stamp = Self.stamp(url), system == Self.systemVersion,
              chip == Self.chipName, gpu == Self.gpuName, !components.isEmpty,
              route.wine == engine.hostArchitecture, recipeRevision == recipe.map(Self.digest),
              gameBuild == Self.digest([stamp, Self.version(of: url, recipe: recipe) ?? ""]) else { return false }
        return components == Self.inspect(engine, route: route).0
    }

    func matchesSettings(_ settings: ProgramSettings?, url: URL, bottle: BottleSettings, arguments: [String]) -> Bool {
        diagnostics == ProgramRunLogStore.verboseWineDebugEnabled
            && settingsDigest == Self.configuration(url: url, settings: settings, bottle: bottle, args: arguments)
    }
}

public struct RuntimeObservation: Codable, Sendable, Hashable {
    public var translator: CPUTranslator?
    public var graphics: GraphicsBackend?
    public var modules: [String] = []

    init?(_ output: String) {
        let known = ["libwow64fex.dll", "libarm64ecfex.dll", "d3d9.dll", "d3d11.dll", "d3d12.dll",
                     "d3d12core.dll", "dxgi.dll", "winevulkan.dll", "vulkan-1.dll"]
        var seen = Set<String>()
        for line in output.split(separator: "\n") {
            let text = line.lowercased()
            if text.hasPrefix("module=") || (text.contains(":loaddll:") && text.contains("loaded ")) {
                for name in known where text.contains(name) {
                    seen.insert(name)
                    if name.hasSuffix("fex.dll") { translator = .fex }
                }
            }
            if text.hasPrefix("[mvk-info] moltenvk version") { seen.insert("MoltenVK") }
            if graphics == nil, text.hasPrefix("info:  dxvk: v") || text.hasPrefix("info: dxvk: v") {
                graphics = .dxvk
            }
            if text.hasPrefix("info:  vkd3d-proton:") { graphics = .vkd3d }
        }
        modules = seen.sorted()
        if modules.isEmpty && graphics == nil && translator == nil { return nil }
    }

    static func read(_ capture: ProgramRunCapture) -> Self? {
        guard let file = try? FileHandle(forReadingFrom: capture.fileURL) else { return nil }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: capture.outputStartOffset)) != nil,
              let data = try? file.read(upToCount: 512 * 1024),
              let marker = data.range(of: Data(ProgramRunCapture.outputMarker.utf8)) else { return nil }
        let bytes = data[marker.upperBound...]
        let output = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1)
        return output.flatMap(Self.init)
    }
}

public enum VerificationScope: String, Sendable {
    case unverified
    case changed
    case failed
    case launched
    case programFrames
    case displayFrames
}

public extension ProgramRunRecord {
    var verificationScope: VerificationScope {
        guard let runtime, runtime.snapshot?.gameBuild != nil, runtime.hasKnownBuild,
              runtime.snapshot?.components.isEmpty == false, status != .running else { return .unverified }
        guard status == .finished, exitCode == 0, runtimeConfirmed == true else { return .failed }
        if let layer = metalFrameTrace, layer.stats.sampleCount >= 100 { return .displayFrames }
        if let stats = frameStats, stats.sampleCount >= 100 { return .programFrames }
        return .launched
    }

    func comparableFrames(with other: ProgramRunRecord, display: Bool) -> [FrameTimeParser.Stats]? {
        guard id != other.id, programKey == other.programKey, bottleKey == other.bottleKey,
              runtime?.buildID == other.runtime?.buildID, runtime?.engineID == other.runtime?.engineID,
              let lhs = runtime?.snapshot, let rhs = other.runtime?.snapshot,
              lhs.gameBuild == rhs.gameBuild, lhs.recipeRevision == rhs.recipeRevision, lhs.system == rhs.system,
              lhs.gpu == rhs.gpu, lhs.chip == rhs.chip, lhs.components == rhs.components, lhs.route == rhs.route,
              lhs.diagnostics == rhs.diagnostics, lhs.frameLimit == rhs.frameLimit,
              display == false || metalFrameTrace?.processName == other.metalFrameTrace?.processName else {
            return nil
        }
        let samples = [self, other].compactMap { run -> FrameTimeParser.Stats? in
            guard [.programFrames, .displayFrames].contains(run.verificationScope),
                  let stats = display ? run.metalFrameTrace?.stats : run.frameStats,
                  stats.sampleCount >= 100, stats.source == (display ? "metalTrace" : "program"),
                  stats.p99Milliseconds != nil, stats.longFramesPerMinute != nil else { return nil }
            return stats
        }
        guard samples.count == 2, samples[0].targetFPS == samples[1].targetFPS else { return nil }
        return samples
    }

    func verification(url: URL, bottle: BottleSettings, settings: ProgramSettings,
                      recipe: Recipe?) -> VerificationScope {
        guard let runtime, let snapshot = runtime.snapshot, verificationScope != .unverified else { return .unverified }
        let command = settings.launchMode == .command ? settings.launchCommand : settings.arguments
        let args = ShellArgumentParser.parse(command)
        let pin = settings.engineID ?? bottle.engineID
        let decision = LaunchEnginePolicy.decide(executable: url, recipe: recipe, bottleDXVKEnabled: bottle.dxvk,
                                                  bottleEngineID: pin, arguments: args)
        let expected: String
        if let pin, !pin.isEmpty, pin != LaunchEnginePolicy.autoEngineToken {
            expected = pin
        } else if LaunchEnginePolicy.autoSelectEnabled,
                  WineEngineCatalog.engine(id: decision.engineID)?.isInstalled() == true {
            expected = decision.engineID
        } else {
            expected = WineEngineRegistry.shared.current.identifier
        }
        guard runtime.engineID == expected, let engine = WineEngineCatalog.engine(id: expected),
              engine.isInstalled(), runtime.matches(engine: engine),
              snapshot.matchesFiles(url: url, engine: engine, recipe: recipe),
              snapshot.matchesSettings(settings, url: url, bottle: bottle, arguments: args) else { return .changed }
        let renderer = LaunchRuntime.renderer(requested: recipe?.renderer, engine: engine,
            dxvkDefault: RuntimeLaunchOptimizer.effectiveDXVKEnabled(
                profile: RuntimeLaunchOptimizer.profile(forExecutableAt: url), bottleDXVKEnabled: bottle.dxvk
            ), detected: decision.importProfile?.preferredRenderer, api: decision.graphicsAPI,
            architecture: decision.importProfile?.architecture)
        return renderer == runtime.renderer ? verificationScope : .changed
    }
}
