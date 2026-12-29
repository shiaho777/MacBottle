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
        exitCode: Int32?,
        cacheAudit: RuntimeCacheAudit? = nil,
        mapped: RuntimeObservation? = nil,
        signal: Int32? = nil
    ) async -> Bool {
        let message = mapped?.firstWindowSeconds == nil
            ? capture.flatMap { ProgramLaunchCoordinator.silentExitFailureMessage(capture: $0) } : nil
        var processOutput = ""
        let output = capture.flatMap { RuntimeObservation.read($0) { processOutput = $0 } }
        var evidence = mapped?.merging(output) ?? output
        let samples = capture?.frames.startupSamples
        if GameLaunchAttempt.current != nil, capture != nil {
            if evidence == nil { evidence = RuntimeObservation() }
            evidence?.firstFrameSampleSeconds = samples?.first
            evidence?.stableGameWindow = mapped?.stableGameWindow ?? false
            if evidence?.firstWindowSeconds != nil, samples?.count ?? 0 >= 3 {
                evidence?.stableGameWindow = true
            }
        }
        let observed = evidence
        let verified = GameLaunchAttempt.current == nil || observed?.stableGameWindow == true
        let presentationFailed = observed?.presentationFailed == true
        if let attempt = GameLaunchAttempt.current, let capture, let exitCode {
            let seconds = Date().timeIntervalSince(capture.record.startedAt)
            attempt.finish(output: processOutput, code: exitCode, seconds: seconds, signal: signal,
                           presentationFailed: presentationFailed,
                           startup: GameStartupEvidence(observation: observed, samples: samples?.count ?? 0))
        }
        if let runID {
            let stats = capture.flatMap {
                presentationFailed ? nil : recordThroughputEvidence(runID: runID, capture: $0,
                                                                 programURL: programURL, exitCode: exitCode)
            }
            let crash = detectedCrash(code: exitCode, signal: signal, capture: capture)
            let caches = cacheAudit?.finish()
            let confirmed = capture != nil && message == nil && verified
            await MainActor.run {
                ProgramRunLogStore.shared.finishRun(runID: runID, exitCode: exitCode,
                                                    confirmed: confirmed, frameStats: stats,
                                                    observation: observed, crashDetected: crash, caches: caches)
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
        return exitCode == 0 && message == nil && !presentationFailed && verified
    }

    static func detectedCrash(code: Int32?, signal: Int32?, capture: ProgramRunCapture?) -> Bool {
        guard let code, code != 0 else { return false }
        if let signal { return [SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGTRAP].contains(signal) }
        let exceptions: Set<UInt32> = [0xc0000005, 0xc000001d, 0xc0000094, 0xc00000fd, 0xc0000409]
        if exceptions.contains(UInt32(bitPattern: code)) { return true }
        guard let capture, let tail = ProgramRunLogStore.readTailText(url: capture.fileURL, maxBytes: 65536) else {
            return false
        }
        let lines = tail.lowercased().split(whereSeparator: \.isNewline)
        return lines.contains { $0.hasPrefix("wine: unhandled ") || $0.hasPrefix("unhandled exception:") }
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
    public let variantID: String?
    public let system: String
    public let chip: String
    public let gpu: String
    public let components: [String: String]
    public let settingsDigest: String
    public let workload: String?
    public let frameLimit: Int?
    public let frameQueue: Int?
    public let shaderCache: Bool
    public let diagnostics: Bool
    public let moltenVK: MoltenVKConfiguration?
    public let kosmicKrispRequested: Bool?
    public let dxvkAsync: Bool?
    public let cacheDisabled: Bool?

    static let systemVersion = ProcessInfo.processInfo.operatingSystemVersionString
    private static let gpuName = MTLCreateSystemDefaultDevice()?.name ?? "unknown"
    static let chipName: String = {
        var count = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &count, nil, 0) == 0, count > 0 else { return "unknown" }
        var name = [CChar](repeating: 0, count: count)
        guard sysctlbyname("machdep.cpu.brand_string", &name, &count, nil, 0) == 0 else { return "unknown" }
        let bytes = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8) ?? "unknown"
    }()

    private struct Component: Sendable {
        let stamp: String
        let digest: String
        let shaderCache: Bool
    }

    private static let cached = LockedBox<[String: Component]>([:])

    static func digest<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stamp(_ url: URL, includeMetadata: Bool = true) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        let modified = info.st_mtimespec
        let changed = info.st_ctimespec
        let content = "\(info.st_dev):\(info.st_ino):\(info.st_size):\(modified.tv_sec):\(modified.tv_nsec)"
        return includeMetadata ? content + ":\(changed.tv_sec):\(changed.tv_nsec)" : content
    }

    private static func executableStamp(_ url: URL) -> String? {
        guard let main = stamp(url, includeMetadata: false) else { return nil }
        guard url.pathExtension.lowercased() == "exe" else { return main }
        let images = GameLayout.companions(of: url)
        guard !images.isEmpty else { return main }
        return digest([main] + images.map { stamp($0, includeMetadata: false) ?? "" })
    }

    private static func component(_ url: URL) -> Component? {
        guard let stamp = stamp(url) else { return nil }
        let path = url.path
        if let item = cached.withLock({ $0[path] }), item.stamp == stamp { return item }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let shaderCache = path.hasSuffix(".dll") && ["DXVK_SHADER_CACHE_PATH", "DXMT_SHADER_CACHE_PATH"]
            .contains { data.range(of: Data($0.utf8)) != nil }
        let entry = Component(stamp: stamp, digest: digest, shaderCache: shaderCache)
        cached.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[path] = entry
        }
        return entry
    }

    static func moduleDigest(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 128 * 1024 * 1024 else { return nil }
        return component(url)?.digest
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
        options.learningGoal = nil
        options.learningSince = nil
        let host = ProcessInfo.processInfo.environment.filter { key, _ in
            ["DXVK_", "DXMT_", "VKD3D_", "MVK_CONFIG_", "D3DM_", "WINE", "MTL_", "MULLION_", "FEX_",
             "METALSHARP_"].contains {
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
        workload = settings?.workload
        self.moltenVK = moltenVK
        kosmicKrispRequested = settings?.environment[KosmicKrispDriver.key] == nil ? nil : true
        self.dxvkAsync = dxvkAsync
        cacheDisabled = route.graphics == .dxvk ? settings?.disableDXVKCache == true : nil
        system = Self.systemVersion
        chip = Self.chipName
        gpu = Self.gpuName
        let version = Self.version(of: url, recipe: recipe)
        gameVersion = version
        gameBuild = Self.executableStamp(url).map { Self.digest([$0, version ?? ""]) }
        recipeRevision = recipe.map(Self.digest)
        variantID = recipe?.variant(for: url, route: route, engine: engine.identifier)?.id
        let result = Self.inspect(engine, route: route)
        components = result.0
        shaderCache = result.1 && [.dxvk, .dxmt].contains(route.graphics)
        settingsDigest = Self.configuration(url: url, settings: settings, bottle: bottle, args: args)
        self.frameLimit = frameLimit
        self.frameQueue = frameQueue
        diagnostics = ProgramRunLogStore.verboseWineDebugEnabled
    }

    init(url: URL, selection: MetalSharpSelection, recipe: Recipe?, route: RuntimeRoute,
         settings: ProgramSettings, bottle: BottleSettings, args: [String]) {
        self.route = route
        workload = settings.workload
        system = Self.systemVersion
        chip = Self.chipName
        gpu = Self.gpuName
        let version = Self.version(of: url, recipe: recipe)
        gameVersion = version
        gameBuild = Self.executableStamp(url).map { Self.digest([$0, version ?? ""]) }
        recipeRevision = recipe.map(Self.digest)
        variantID = recipe?.variant(for: url, route: route, engine: selection.runtimeID)?.id
        components = Self.metalSharpFiles(selection, route: route)
        settingsDigest = Self.configuration(url: url, settings: settings, bottle: bottle, args: args)
        let dxvk = route.graphics == .dxvk
        frameLimit = dxvk ? settings.dxvkFrameLimit : nil
        frameQueue = dxvk ? settings.dxvkFrameQueueLimit : nil
        dxvkAsync = dxvk ? settings.dxvkAsync == true : nil
        cacheDisabled = dxvk ? settings.disableDXVKCache == true : nil
        shaderCache = dxvk && settings.disableDXVKCache != true
        let kosmic = settings.environment[KosmicKrispDriver.key] != nil
        kosmicKrispRequested = kosmic ? true : nil
        moltenVK = !kosmic && (dxvk || route.graphics == .vkd3d) ? settings.moltenVKMode.map {
            MoltenVKConfiguration(mode: $0, environment: [:], inherited: [:])
        } : nil
        diagnostics = ProgramRunLogStore.verboseWineDebugEnabled
    }

    enum ChunkBuild: Int, CaseIterable {
        case fused = 8
        case adaptive = 7
        case planned = 6
        case cooperative = 5
        case indirectGrid = 4
        case stream = 3
        case fixed = 2

        func supports(stream: Bool, compact: Bool, plan: Bool, adaptive: Bool, fuse: Bool = false) -> Bool {
            if !stream { return !plan && !adaptive && !fuse }
            guard compact, self != .fixed else { return false }
            if fuse { return self == .fused && plan && !adaptive }
            if adaptive { return rawValue >= Self.adaptive.rawValue && !plan }
            return !plan || rawValue >= Self.planned.rawValue
        }

        var variant: String { "icb-chunks-v\(rawValue)" }
        var receipt: String { "lib/mullion/aarch64-unix/macbottle-\(variant).sha256" }
    }

    static func metalSharpFiles(_ selection: MetalSharpSelection, route: RuntimeRoute) -> [String: String] {
        let root = selection.app.appending(path: "Contents")
        if let mach9 = selection.mach9 {
            var result: [String: String] = [:]
            for path in mach9.binaries + ["Info.plist", "MacOS/wine", "_CodeSignature/CodeResources"] {
                result[path] = component(root.appending(path: path))?.digest
            }
            return result
        }
        var paths = ["MacOS/wine", "Info.plist", "_CodeSignature/CodeResources", "lib/wine/aarch64-unix/ntdll.so"]
        if route.translator == .fex {
            let dll = route.program == .x32 ? "libwow64fex.dll" : "libarm64ecfex.dll"
            paths.append("lib/wine/aarch64-windows/" + dll)
        }
        let arch = route.program == .x32 ? "i386-windows" : "aarch64-windows"
        let dxvk = route.program == .x32 ? "i386-windows" : "x86_64-windows"
        if route.graphics == .mullion {
            paths += [MullionV8.pacingReceipt, MullionV8.p4Receipt]
            paths += ChunkBuild.allCases.map(\.receipt)
            paths += ["lib/mullion/aarch64-unix/winemetal.so", "lib/mullion/aarch64-unix/original.so"]
            paths += ["dxgi", "d3d9", "d3d11", "d3d12", "d3d12core"].map { "lib/mullion/\(arch)/\($0).dll" }
        }
        if route.graphics == .dxvk || route.graphics == .vkd3d {
            paths += ["dxgi", "d3d9", "d3d11"].map { "lib/dxvk/\(dxvk)/\($0).dll" }
            paths.append("lib/libMoltenVK.dylib")
        }
        if route.graphics == .vkd3d {
            paths += ["d3d12", "d3d12core"].map { "lib/vkd3d-proton/\(dxvk)/\($0).dll" }
        }
        if route.graphics == .d3dmetal || route.translator == .crossArchitecture {
            let runtime = "share/metalsharp/runtime"
            let builds = try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: runtime).path)
            for build in builds ?? [] {
                for name in ["D3DMetal", "CrossArchitecture"] {
                    paths.append("\(runtime)/\(build)/external/\(name).framework/\(name)")
                }
            }
        }
        var result: [String: String] = [:]
        for path in paths { result[path] = component(root.appending(path: path))?.digest }
        return result
    }

    static func version(of url: URL, recipe: Recipe?) -> String? {
        if let id = recipe?.id, let app = SteamAppID.parse(fromRecipeID: id),
           let library = SteamManifest.library(containing: url),
           let manifest = try? SteamManifest.read(in: library, appID: app),
           manifest.contains(url), let build = manifest.build, build > 0 {
            return "Steam \(build)"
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

    static func trialCacheID(_ url: URL, variant: String? = nil) -> String {
        var fields = [url.standardizedFileURL.path, stamp(url) ?? "", systemVersion, chipName, gpuName]
        if let variant { fields.append(variant) }
        return digest(fields)
    }

    var cacheID: String {
        let keys = [gameBuild ?? "", system, chip, gpu, route.graphics.rawValue, Self.digest(components),
                    route.program.rawValue, route.translator.rawValue, route.api?.rawValue ?? "",
                    variantID ?? "", Self.digest(moltenVK), Self.digest(dxvkAsync)]
        return Self.digest(kosmicKrispRequested == true ? keys + ["KosmicKrisp", settingsDigest] : keys)
    }

    func matchesFiles(url: URL, engine: any WineEngine, recipe: Recipe?) -> Bool {
        guard kosmicKrispRequested != true, let gameBuild, let stamp = Self.executableStamp(url),
              system == Self.systemVersion,
              chip == Self.chipName, gpu == Self.gpuName, !components.isEmpty,
              route.wine == engine.hostArchitecture, recipeRevision == recipe.map(Self.digest),
              gameBuild == Self.digest([stamp, Self.version(of: url, recipe: recipe) ?? ""]) else { return false }
        return components == Self.inspect(engine, route: route).0
    }

    func recoveredArguments(for url: URL, settings: ProgramSettings, bottle: BottleSettings) -> [String] {
        guard settings.automaticCompatibility, settings.launchMode == .file, settings.arguments.isEmpty,
              route.api == .d3d11, recipeRevision == nil, !matchesSettings(settings, url: url, bottle: bottle,
                                                                          arguments: []),
              let flag = GameLayout.dx11Argument(for: url, profile: PEImportScanner.gameProfile(at: url)),
              matchesSettings(settings, url: url, bottle: bottle, arguments: [flag]) else { return [] }
        return [flag]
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
    public var sampledPID: Int32?
    public var firstWindowSeconds: Double?
    public var firstFrameSampleSeconds: Double?
    public var stableGameWindow: Bool?

    init() {}
    public var environmentDifferences: [String]?
    public var mappedBackends: [GraphicsBackend]?
    public var scopedConfiguration: String?

    public var ambiguousMapping: Bool { (mappedBackends?.count ?? 0) > 1 }

    init(processID: Int32, differences: [String]?, scope: String?) {
        sampledPID = processID
        environmentDifferences = differences
        scopedConfiguration = scope
    }

    public var cacheMessages: [String]?
    public var presentationFailed: Bool?
    public var deviceFailure: GraphicsDeviceFailure?
    public var mullionMode: MullionMode?
    public var poolHits: Int?
    public var poolIdleLimit: UInt64?
    public var poolPinnedPeak: UInt64?
    public var poolLiveLimit: UInt64?
    public var poolActivePeak: UInt64?
    public var poolActiveBlocks: UInt64?
    public var poolLivePeak: UInt64?
    public var poolIdlePeak: UInt64?
    public var metalSamplePeak: UInt64?
    public var processFootprintPeak: UInt64?
    public var poolPaused: Bool?
    public var poolTrimming: Bool?
    public var recoveredPipelines: Int?

    func confirms(_ selection: MetalSharpSelection, route: RuntimeRoute) -> Bool {
        guard presentationFailed != true, route.translator == .native || route.translator == translator,
              graphics == route.graphics else { return false }
        if let mach9 = selection.mach9 {
            return modules.contains("compatdb.so") && modules.contains(mach9.hybrid ? "d3d12core.dll" : "d3d11.dll")
                && mappedBackends == [route.graphics]
        }
        guard let mode = selection.mullionMode, mode != .standard else { return true }
        return mode.bridgeMode == mullionMode && modules.contains("winemetal.so") && modules.contains("d3d12core.dll")
    }

    private mutating func observeMullion(_ text: String) {
        let banners = ["macbottle mullion icb v2 mode=", "macbottle mullion icb v3 mode="]
        if let banner = banners.first(where: { text.hasPrefix($0) }) {
            let values = text.dropFirst(banner.count).components(separatedBy: " idlelimit=")
            if values.count == 2, let mode = MullionMode(rawValue: values[0]), let limit = UInt64(values[1]) {
                mullionMode = mode
                poolIdleLimit = limit
            }
        } else if LaunchFailureHint.icbFailure(text) != nil {
            presentationFailed = true
        } else if text.hasPrefix("macbottle icb peak ") || text.hasPrefix("macbottle icb pool allocations=") {
            var active: UInt64?
            var blocks: UInt64?
            for field in text.split(separator: " ").dropFirst(3) {
                let pair = field.split(separator: "=", omittingEmptySubsequences: false)
                guard pair.count == 2, let bytes = UInt64(pair[1]), bytes > 0 else { continue }
                switch pair[0] {
                case "pinned": poolPinnedPeak = max(poolPinnedPeak ?? 0, bytes)
                case "limit": poolLiveLimit = bytes
                case "active": active = bytes
                case "blocks": blocks = bytes
                case "live": poolLivePeak = max(poolLivePeak ?? 0, bytes)
                case "idle": poolIdlePeak = max(poolIdlePeak ?? 0, bytes)
                case "metal": metalSamplePeak = max(metalSamplePeak ?? 0, bytes)
                case "footprint": processFootprintPeak = max(processFootprintPeak ?? 0, bytes)
                default: continue
                }
            }
            if let active, active > (poolActivePeak ?? 0) {
                poolActivePeak = active
                poolActiveBlocks = blocks
            }
        } else if text.hasPrefix("macbottle mullion icb recovered ") {
            recoveredPipelines = (recoveredPipelines ?? 0) + 1
        } else if text == "macbottle icb pool pressure=paused" {
            poolPaused = true
        } else if text == "macbottle icb pool pressure=trim" {
            poolTrimming = true
        }
    }

    init?(_ output: String, requestedBytes: Int? = nil) {
        if let requestedBytes, requestedBytes >= 0 {
            cacheMessages = ["D3DMetal read-ahead requested = \(requestedBytes) B"]
        }
        let known = ["libwow64fex.dll", "libarm64ecfex.dll", "d3d9.dll", "d3d11.dll", "d3d12.dll",
                     "d3d12core.dll", "dxgi.dll", "winevulkan.dll", "vulkan-1.dll"]
        var seen = Set<String>()
        var failedPipeline = false
        var poolHits = 0
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.lowercased()
            if text.hasPrefix("macbottle ") || text.contains("macbottle icb ") { observeMullion(text) }
            if text.contains("failed to create") && text.contains("pso of shader") { failedPipeline = true }
            if let failure = GraphicsDeviceFailure.detect(text) {
                deviceFailure = failure
            } else if text.contains("device successfully recreated") || text.contains("device lost recovered") {
                deviceFailure = nil
            }
            if failedPipeline && text.contains("d3d12window::present(): can't close command list") {
                presentationFailed = true
            }
            if text.hasPrefix("module=") || (text.contains(":loaddll:") && text.contains("loaded ")) {
                for name in known where text.contains(name) {
                    seen.insert(name)
                    if name.hasSuffix("fex.dll") { translator = .fex }
                }
            }
            if text.hasPrefix("macbottle icb pool hits="),
               let hits = Int(text.dropFirst("macbottle icb pool hits=".count).prefix(while: \.isNumber)) {
                poolHits = max(poolHits, hits)
            }
            if text.contains("cache:") || text.contains("pipeline replay:") {
                if let message = Self.cacheMessage(text), cacheMessages?.contains(message) != true,
                   (cacheMessages?.count ?? 0) < 8 {
                    cacheMessages = (cacheMessages ?? []) + [message]
                }
            }
            if text.hasPrefix("[mvk-info] moltenvk version") { seen.insert("MoltenVK") }
            if graphics == nil, text.hasPrefix("info:  dxvk: v") || text.hasPrefix("info: dxvk: v") {
                graphics = .dxvk
            }
            if text.hasPrefix("info:  vkd3d-proton:") { graphics = .vkd3d }
        }
        if deviceFailure != nil { presentationFailed = true }
        if poolHits > 0 {
            self.poolHits = poolHits
            cacheMessages = (cacheMessages ?? []) + ["Mullion ICB pool hits ≥ \(poolHits)"]
        }
        modules = seen.sorted()
        if modules.isEmpty && graphics == nil && translator == nil && cacheMessages == nil
            && presentationFailed == nil && mullionMode == nil && recoveredPipelines == nil
            && poolActivePeak == nil && poolPinnedPeak == nil { return nil }
    }

    private static func cacheMessage(_ text: String) -> String? {
        if text.contains("metalsharp: pipeline cache:") { return "metalsharp: pipeline cache: …" }
        let patterns = [
            #"cache: \d{1,12} shaders\b"#,
            #"pipeline replay: \d{1,12} recorded pipelines\b"#,
            #"pipeline replay: built \d{1,12} of \d{1,12} dispatched from \d{1,12} recorded\b"#
        ]
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .regularExpression) { return String(text[range]) }
        }
        return nil
    }

    private mutating func observeMach9(_ item: String, backends: inout Set<GraphicsBackend>) -> Bool {
        switch item {
        case "aarch64-unix/compatdb.so": break
        case "aarch64-windows/xtajit64.dll", "aarch64-windows/libarm64ecfex.dll",
             "aarch64-unix/libarm64ecfex.so": translator = .fex
        case "dxgi/dxmt/aarch64-windows/d3d11.dll": backends.insert(.dxmt)
        case "d3d12/mullion/aarch64-windows/d3d12core.dll": backends.insert(.mullion)
        case "dxgi/dxmt/aarch64-windows/d3d12core.dll": backends.insert(.vkd3d)
        default: return false
        }
        return true
    }

    init?(mappedFiles: [String]) {
        var names = Set<String>()
        var backends = Set<GraphicsBackend>()
        var mach9 = Set<GraphicsBackend>()
        for file in mappedFiles {
            let path = file.lowercased()
            let name = URL(filePath: path).lastPathComponent
            if path.hasPrefix(Mach9Runtime.library.lowercased()) {
                if observeMach9(String(path.dropFirst(Mach9Runtime.library.count)), backends: &mach9) {
                    names.insert(name)
                }
                continue
            }
            switch name {
            case "libarm64ecfex.dll", "libwow64fex.dll": translator = .fex
            case "crossarchitecture": translator = .crossArchitecture
            case "d3dmetal": backends.insert(.d3dmetal)
            case "winemetal.so" where path == "lib/mullion/aarch64-unix/winemetal.so": break
            case "d3d12.dll", "d3d12core.dll", "d3d11.dll", "d3d9.dll":
                if path.hasPrefix("lib/mullion/") { backends.insert(.mullion) }
                if path.hasPrefix("lib/dxvk/") { backends.insert(.dxvk) }
                if path.hasPrefix("lib/vkd3d-proton/") { backends.insert(.vkd3d) }
            case "dxgi.dll", "libmoltenvk.dylib", "winevulkan.dll": break
            default: continue
            }
            names.insert(name)
        }
        guard !names.isEmpty else { return nil }
        if mach9.count > 1 { mach9.remove(.dxmt) }
        backends.formUnion(mach9)
        mappedBackends = backends.sorted { $0.rawValue < $1.rawValue }
        graphics = backends.count == 1 ? backends.first : nil
        modules = names.sorted()
    }

    func merging(_ other: Self?) -> Self {
        guard let other else { return self }
        var combined = self
        let detected = graphics ?? other.graphics
        if let previous = other.mappedBackends {
            combined.mappedBackends = Set((mappedBackends ?? []) + previous).sorted { $0.rawValue < $1.rawValue }
        }
        combined.graphics = combined.ambiguousMapping ? nil : detected
        combined.translator = translator ?? other.translator
        combined.modules = Array(Set(modules + other.modules)).sorted()
        combined.cacheMessages = cacheMessages ?? other.cacheMessages
        combined.mullionMode = mullionMode ?? other.mullionMode
        combined.poolIdleLimit = poolIdleLimit ?? other.poolIdleLimit
        combined.poolLiveLimit = poolLiveLimit ?? other.poolLiveLimit
        combined.poolPinnedPeak = [poolPinnedPeak, other.poolPinnedPeak].compactMap { $0 }.max()
        if (other.poolActivePeak ?? 0) > (poolActivePeak ?? 0) {
            combined.poolActivePeak = other.poolActivePeak
            combined.poolActiveBlocks = other.poolActiveBlocks
        }
        combined.poolLivePeak = [poolLivePeak, other.poolLivePeak].compactMap { $0 }.max()
        combined.poolIdlePeak = [poolIdlePeak, other.poolIdlePeak].compactMap { $0 }.max()
        combined.metalSamplePeak = [metalSamplePeak, other.metalSamplePeak].compactMap { $0 }.max()
        combined.processFootprintPeak = [processFootprintPeak, other.processFootprintPeak].compactMap { $0 }.max()
        combined.poolHits = poolHits ?? other.poolHits
        combined.poolPaused = poolPaused ?? other.poolPaused
        combined.poolTrimming = poolTrimming ?? other.poolTrimming
        combined.recoveredPipelines = recoveredPipelines ?? other.recoveredPipelines
        combined.deviceFailure = deviceFailure ?? other.deviceFailure
        if other.presentationFailed == true { combined.presentationFailed = true }
        return combined
    }

    static func observe(_ process: Process, app: URL) async -> Self? {
        let root = app.resolvingSymlinksInPath().appending(path: "Contents").path + "/"
        var evidence: Self?
        var previous: GraphicsBackend?
        for delay in [1, 3, 11, 25, 35, 45] {
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
            guard process.isRunning else { break }
            let urls = await mappedPaths(process.processIdentifier)
            guard process.isRunning else { break }
            let paths = urls.compactMap { file -> String? in
                let path = file.resolvingSymlinksInPath().path
                guard path.hasPrefix(root) else { return nil }
                return String(path.dropFirst(root.count))
            }
            if let mapped = Self(mappedFiles: paths) { evidence = mapped.merging(evidence) }
            evidence?.sampledPID = process.processIdentifier
            if evidence?.ambiguousMapping == true { break }
            if let current = evidence?.graphics, current == previous, evidence?.translator != nil,
               current != .mullion || evidence?.modules.contains("winemetal.so") == true
                || evidence?.modules.contains("compatdb.so") == true { break }
            previous = evidence?.graphics
        }
        return evidence
    }

    static func read(_ capture: ProgramRunCapture, outputHandler: ((String) -> Void)? = nil) -> Self? {
        guard let file = try? FileHandle(forReadingFrom: capture.fileURL) else { return nil }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: capture.outputStartOffset)) != nil,
              let data = try? file.read(upToCount: 512 * 1024),
              let marker = data.range(of: Data(ProgramRunCapture.outputMarker.utf8)) else { return nil }
        var bytes = Data(data[marker.upperBound...])
        if data.count == 512 * 1024, let end = try? file.seekToEnd(),
           end > capture.outputStartOffset + UInt64(data.count) {
            let offset = max(capture.outputStartOffset + UInt64(data.count), end - 256 * 1024)
            if (try? file.seek(toOffset: offset)) != nil, let tail = try? file.read(upToCount: 256 * 1024) {
                if offset > capture.outputStartOffset + UInt64(data.count) { bytes.append(10) }
                bytes.append(tail)
            }
        }
        let output = String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
        let header = String(bytes: data[..<marker.lowerBound], encoding: .utf8) ?? ""
        let prefix = "MacBottle D3DMetal readAheadRequestedBytes="
        let request = header.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) }
        let requested = request.flatMap { Int($0.dropFirst(prefix.count)) }
        outputHandler?(output)
        return Self(output, requestedBytes: requested)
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
    var hasEngineEvidence: Bool {
        if let observation, let expected = runtime?.snapshot?.route.graphics {
            if observation.ambiguousMapping || observation.environmentDifferences?.isEmpty == false { return false }
            if expected != .engineDefault, observation.stableGameWindow == true || observation.graphics != nil,
               observation.graphics != expected { return false }
        }
        guard let selection = runtime?.metalSharp else { return true }
        guard let route = runtime?.snapshot?.route else { return false }
        return observation?.confirms(selection, route: route) == true
    }

    var verificationScope: VerificationScope {
        guard let runtime, runtime.snapshot?.kosmicKrispRequested != true,
              !RuntimeSnapshot.ChunkBuild.allCases.contains(where: { runtime.snapshot?.components[$0.receipt] != nil }),
              runtime.snapshot?.gameBuild != nil, runtime.hasKnownBuild,
              runtime.snapshot?.components.isEmpty == false, status != .running else { return .unverified }
        if status == .finished, exitCode == nil { return .unverified }
        if status == .finished, exitCode == 0,
           !hasEngineEvidence || runtimeConfirmed != true, visualIssue != true { return .unverified }
        guard status == .finished, exitCode == 0, runtimeConfirmed == true, visualIssue != true else {
            return .failed
        }
        if let layer = metalFrameTrace, layer.stats.sampleCount >= 100 { return .displayFrames }
        if let stats = frameStats, stats.sampleCount >= 100 { return .programFrames }
        return .launched
    }

    var isBenchmark: Bool {
        runtime?.recipe?.compatibility == .benchmark ||
            ["b1_benchmark.exe", "gravitymark.exe"].contains(programName.lowercased())
    }

    func differentRuntime(from other: ProgramRunRecord) -> Bool {
        runtime?.engineID != other.runtime?.engineID || runtime?.buildID != other.runtime?.buildID
            || runtime?.snapshot?.route.graphics != other.runtime?.snapshot?.route.graphics
    }

    private func comparableRuntime(with other: ProgramRunRecord, display: Bool) -> Bool {
        guard let lhs = runtime?.snapshot, let rhs = other.runtime?.snapshot else { return false }
        if !differentRuntime(from: other) { return lhs.components == rhs.components && lhs.route == rhs.route }
        guard lhs.workload?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              lhs.settingsDigest == rhs.settingsDigest, lhs.route.program == rhs.route.program,
              lhs.route.api == rhs.route.api, lhs.route.mac == rhs.route.mac,
              cachePhase == other.cachePhase, requestedReadAhead == other.requestedReadAhead,
              !lhs.diagnostics, !rhs.diagnostics else { return false }
        return [self, other].allSatisfy { run in
            guard let graphics = run.runtime?.snapshot?.route.graphics,
                  graphics == .engineDefault || run.observation?.graphics == graphics else { return false }
            if display {
                guard let pid = run.observation?.sampledPID ?? run.hostProcessID,
                      pid == run.metalFrameTrace?.processID else { return false }
            }
            return true
        }
    }

    func comparableFrames(with other: ProgramRunRecord, display: Bool) -> [FrameTimeParser.Stats]? {
        guard id != other.id, programKey == other.programKey, bottleKey == other.bottleKey,
              isBenchmark == other.isBenchmark, comparableRuntime(with: other, display: display),
              let lhs = runtime?.snapshot, let rhs = other.runtime?.snapshot,
              lhs.gameBuild == rhs.gameBuild, lhs.recipeRevision == rhs.recipeRevision, lhs.system == rhs.system,
              lhs.gpu == rhs.gpu, lhs.chip == rhs.chip,
              lhs.diagnostics == rhs.diagnostics, lhs.frameLimit == rhs.frameLimit, lhs.workload == rhs.workload,
              display == false || metalFrameTrace?.processName == other.metalFrameTrace?.processName else {
            return nil
        }
        let samples = [self, other].compactMap { run -> FrameTimeParser.Stats? in
            guard run.crashDetected != true, run.visualIssue != true, run.observation?.presentationFailed != true,
                  [.programFrames, .displayFrames].contains(run.verificationScope),
                  let stats = display ? run.metalFrameTrace?.stats : run.frameStats,
                  stats.sampleCount >= 100, stats.source == (display ? "metalTrace" : "program"),
                  stats.p99Milliseconds != nil, stats.longFramesPerMinute != nil else { return nil }
            return stats
        }
        guard samples.count == 2, samples[0].targetFPS == samples[1].targetFPS,
              samples.allSatisfy({ stats in
                  stats.onePercentLowFPS > 0 && stats.onePercentLowFPS.isFinite && stats.p95Milliseconds > 0
                      && (stats.p99Milliseconds ?? 0) >= stats.p95Milliseconds
              }) else { return nil }
        return samples
    }

    func verification(url: URL, bottle: BottleSettings, settings: ProgramSettings,
                      recipe: Recipe?, recommendation: CompatibilityOption? = nil) -> VerificationScope {
        guard let runtime, let snapshot = runtime.snapshot, verificationScope != .unverified else { return .unverified }
        let command = settings.launchMode == .command ? settings.launchCommand : settings.arguments
        let parsed = ShellArgumentParser.parse(command)
        let args = parsed.isEmpty ? snapshot.recoveredArguments(for: url, settings: settings, bottle: bottle) : parsed
        if let selection = runtime.metalSharp {
            guard settings.metalSharp == selection, let version = selection.version else { return .changed }
            let current = RuntimeSnapshot(url: url, selection: selection, recipe: recipe, route: snapshot.route,
                                          settings: settings, bottle: bottle, args: args)
            guard current == snapshot, runtime.buildID == selection.runtimeID + "-" + version else { return .changed }
            return verificationScope
        }
        if settings.metalSharp != nil { return .changed }
        let pin = settings.engineID ?? bottle.engineID
        if let recommendation, LaunchEnginePolicy.autoSelectEnabled,
           pin == nil || pin == "" || pin == LaunchEnginePolicy.autoEngineToken {
            guard let engine = WineEngineCatalog.engine(id: runtime.engineID), engine.isInstalled(),
                  runtime.matches(engine: engine), snapshot.matchesFiles(url: url, engine: engine, recipe: recipe),
                  snapshot.matchesSettings(settings, url: url, bottle: bottle, arguments: args) else { return .changed }
            if verificationScope == .failed { return .failed }
            return recommendation.matches(runtime) ? verificationScope : .changed
        }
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

public enum LaunchFailureHint: String, Sendable {
    case dependency, graphics, indirectCommands, icbBudget, icbReuse, steam, architecture, interrupted, checkLog
    case serverMismatch

    fileprivate static func icbFailure(_ log: String) -> Self? {
        if log.contains("macbottle icb budget denied ") || log.contains("macbottle icb budget stopped ")
            || log.contains("macbottle icb unsupported split ") { return .icbBudget }
        if log.contains("macbottle icb stream lost ordered reuse") || log.contains("macbottle icb lost ordered reuse")
            || log.contains("macbottle icb unsafe reuse rejected") { return .icbReuse }
        if log.contains("macbottle icb submission discarded") { return .graphics }
        return nil
    }

    public static func diagnose(output: String, code: Int32?) -> Self {
        let log = output.lowercased()
        if log.contains("wine client error:"), log.contains("version mismatch") { return .serverMismatch }
        if let hint = icbFailure(log) { return hint }
        if log.contains("steam appid "), !log.contains("game pid ") { return .steam }
        if log.contains("fragment shader cannot be used with indirect command buffers")
            || log.contains("compute function cannot be used with indirect command buffers") {
            return .indirectCommands
        }
        if code == 143 || code == 137 { return .interrupted }
        if log.contains("bad cpu type") || log.contains("unsupported cpu") || log.contains("c000007b") {
            return .architecture
        }
        let lines = log.split(whereSeparator: \.isNewline)
        if log.contains("d3d12window::present(): can't close")
            || lines.contains(where: { GraphicsDeviceFailure.detect(String($0)) != nil })
            || (log.contains("failed to create") && log.contains("pso of shader")) {
            return .graphics
        }
        if log.contains("c0000135") || log.contains("err:module:import_dll") { return .dependency }
        let errors = ["vk_error_", "dxgi_error_", "failed to create d3d", "failed to create vulkan",
                      "failed to create metal device", "no suitable graphics device", "d3d11createdevice failed",
                      "d3d12createdevice failed", "failed to initialize direct3d", "failed to initialize graphics",
                      "failed to create graphics device", "directx 12 is not supported", "d3d12 is not supported",
                      "direct3d 12 is not supported", "failed to initialize d3d12", "failed to create direct3d"]
        return errors.contains(where: log.contains) ? .graphics : .checkLog
    }
}

final class GameLaunchAttempt: Sendable {
    @TaskLocal static var current: GameLaunchAttempt?

    struct Failure: Equatable, Sendable {
        let hint: LaunchFailureHint
        let libraries: [String]
        let retryable: Bool
        let graphicsAPI: DXVersion?
    }

    let actions: [String]
    private let diagnosis = LockedBox<Failure?>(nil)
    var failure: Failure? { diagnosis.withLock { $0 } }

    init(actions: [String]) {
        self.actions = actions
    }

    func writeActions(to handle: FileHandle) {
        if !actions.isEmpty {
            handle.write(line: "Automatic compatibility: \(actions.joined(separator: ", "))\n")
        }
    }

    func finish(output: String, code: Int32, seconds: TimeInterval, signal: Int32?,
                presentationFailed: Bool, startup: GameStartupEvidence? = nil) {
        guard code != 0 || presentationFailed || startup?.noWindow == true else { return }
        let interrupted = signal == SIGINT || signal == SIGTERM || signal == SIGKILL || [130, 137, 143].contains(code)
        var hint = interrupted ? LaunchFailureHint.interrupted : LaunchFailureHint.diagnose(output: output, code: code)
        let libraries = Self.missingLibraries(output: output)
        if hint == .checkLog {
            if presentationFailed { hint = .graphics } else if !libraries.isEmpty { hint = .dependency }
        }
        if code == 0, !presentationFailed, hint != .serverMismatch,
           !(hint == .dependency && !libraries.isEmpty), !(hint == .graphics && Self.failedAPI(in: output) != nil) {
            return
        }
        let eligible = startup?.canRetry(after: seconds, hint: hint) ?? (0...30).contains(seconds)
        let retryable = !interrupted && eligible
        let api = hint == .graphics ? Self.failedAPI(in: output) : nil
        diagnosis.withLock { $0 = Failure(hint: hint, libraries: libraries, retryable: retryable, graphicsAPI: api) }
    }

    private static func failedAPI(in output: String) -> DXVersion? {
        var found = Set<DXVersion>()
        for line in output.lowercased().split(whereSeparator: \.isNewline) where line.contains("failed")
            || line.contains("is not supported") || line.contains("device removed") || line.contains("dxgi_error_") {
            for api: DXVersion in [.d3d9, .d3d10, .d3d11, .d3d12] {
                let version = api.rawValue.dropFirst(3)
                if line.contains(api.rawValue) || line.contains("direct3d \(version)")
                    || line.contains("direct3d\(version)") || line.contains("directx \(version)") {
                    found.insert(api)
                }
            }
        }
        return found.count == 1 ? found.first : nil
    }

    static func missingLibraries(output: String) -> [String] {
        var files = Set<String>()
        let pattern = #"(?:import_dll\s+library\s+|(?:failed to|could not) load (?:library )?|"#
            + #"missing (?:dll )?)["']?([a-z0-9_+-]+\.dll)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        for line in output.lowercased().split(whereSeparator: \.isNewline) where line.contains(".dll") {
            guard !line.contains("import_dll") || line.contains("not found") else { continue }
            let text = String(line.prefix(2048))
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            files.insert(String(text[range]))
            if files.count == 12 { break }
        }
        return files.sorted()
    }
}
