//
//  Wine.swift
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

import Foundation
import Darwin
import os.log

public class Wine {
    @TaskLocal static var selection: LaunchEnginePolicy.AppliedLaunch?
    /// URL to the installed `DXVK` folder
    static let dxvkFolder: URL = EngineInstaller.libraryFolder.appending(path: "DXVK")
    public static var wineBinary: URL {
        let wine64 = EngineInstaller.binFolder.appending(path: "wine64")
        if FileManager.default.fileExists(atPath: wine64.path(percentEncoded: false)) {
            return wine64
        }
        return EngineInstaller.binFolder.appending(path: "wine")
    }
    private static var wineserverBinary: URL {
        EngineInstaller.binFolder.appending(path: "wineserver")
    }

    /// Run a process on a executable file given by the `executableURL`
    private static func runProcess(
        name: String? = nil, args: [String], environment: [String: String], executableURL: URL, directory: URL? = nil,
        fileHandle: FileHandle?,
        qualityOfService: QualityOfService = .userInitiated,
        quiet: Bool = false,
        systemLog: Bool = true,
        fileCaptureOnly: Bool = false,
        frameRecorder: FrameTimeRecorder? = nil
    ) throws -> AsyncStream<ProcessOutput> {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = args
        process.currentDirectoryURL = directory ?? executableURL.deletingLastPathComponent()
        process.environment = environment
        process.qualityOfService = qualityOfService

        return try process.runStream(
            name: name ?? args.joined(separator: " "),
            fileHandle: fileHandle,
            quiet: quiet,
            systemLog: systemLog,
            fileCaptureOnly: fileCaptureOnly, frameRecorder: frameRecorder
        )
    }

    /// Run a `wine` process with the given arguments and environment variables returning a stream of output
    static func runWineProcess(
        name: String? = nil, args: [String], environment: [String: String] = [:],
        fileHandle: FileHandle?,
        qualityOfService: QualityOfService = .userInitiated,
        quiet: Bool = false,
        systemLog: Bool = true,
        fileCaptureOnly: Bool = false,
        frameRecorder: FrameTimeRecorder? = nil,
        workingDirectory: URL? = nil,
        engine: (any WineEngine)? = nil
    ) throws -> AsyncStream<ProcessOutput> {
        return try runProcess(
            name: name, args: args, environment: environment,
            executableURL: engine?.wineBinary ?? wineBinary, directory: workingDirectory,
            fileHandle: fileHandle,
            qualityOfService: qualityOfService,
            quiet: quiet,
            systemLog: systemLog,
            fileCaptureOnly: fileCaptureOnly, frameRecorder: frameRecorder
        )
    }

    /// Run a `wineserver` process with the given arguments and environment variables returning a stream of output
    private static func runWineserverProcess(
        name: String? = nil, args: [String], environment: [String: String] = [:],
        fileHandle: FileHandle?,
        engine: (any WineEngine)? = nil
    ) throws -> AsyncStream<ProcessOutput> {
        return try runProcess(
            name: name, args: args, environment: environment,
            executableURL: engine?.wineserverBinary ?? wineserverBinary,
            fileHandle: fileHandle
        )
    }

    /// Run a `wine` process with the given arguments and environment variables returning a stream of output
    public static func runWineProcess(
        name: String? = nil, args: [String], bottle: Bottle, environment: [String: String] = [:],
        executableURL: URL? = nil,
        qualityOfService: QualityOfService = .userInitiated,
        quiet: Bool = false,
        logFileHandle: FileHandle? = nil,
        systemLog: Bool = true,
        fileCaptureOnly: Bool = false,
        frameRecorder: FrameTimeRecorder? = nil,
        workingDirectory: URL? = nil,
        engine: (any WineEngine)? = nil,
        useBottleDXVK: Bool = true,
        renderer: RecipeRenderer? = nil,
        moltenVK: MoltenVKConfiguration? = nil
    ) throws -> AsyncStream<ProcessOutput> {
        let fileHandle: FileHandle?
        if let logFileHandle {
            fileHandle = logFileHandle
        } else if quiet || fileCaptureOnly {
            fileHandle = nil
        } else {
            fileHandle = try makeFileHandle()
            fileHandle?.writeApplicationInfo()
            if let fileHandle {
                fileHandle.writeInfo(for: bottle)
            }
        }

        do {
            return try runWineProcess(
                name: name, args: args,
                environment: constructWineEnvironment(
                    for: bottle,
                    environment: environment,
                    executableURL: executableURL,
                    engine: engine, useBottleDXVK: useBottleDXVK, renderer: renderer, moltenVK: moltenVK
                ),
                fileHandle: fileHandle,
                qualityOfService: qualityOfService,
                quiet: quiet,
                systemLog: systemLog,
                fileCaptureOnly: fileCaptureOnly && logFileHandle != nil, frameRecorder: frameRecorder,
                workingDirectory: workingDirectory,
                engine: engine
            )
        } catch {
            try? fileHandle?.close()
            throw error
        }
    }

    /// Run a `wineserver` process with the given arguments and environment variables returning a stream of output
    public static func runWineserverProcess(
        name: String? = nil, args: [String], bottle: Bottle, environment: [String: String] = [:],
        engine: (any WineEngine)? = nil
    ) throws -> AsyncStream<ProcessOutput> {
        let fileHandle = try makeFileHandle()
        fileHandle.writeApplicationInfo()
        fileHandle.writeInfo(for: bottle)

        do {
            return try runWineserverProcess(
                name: name, args: args,
                environment: constructWineServerEnvironment(
                    for: bottle,
                    environment: environment,
                    engine: engine
                ),
                fileHandle: fileHandle,
                engine: engine
            )
        } catch {
            try? fileHandle.close()
            throw error
        }
    }

    @discardableResult
    public static func runProgram(
        at url: URL,
        args: [String] = [],
        bottle: Bottle,
        environment: [String: String] = [:],
        wait: Bool = true,
        applyDXVK: Bool = true,
        recipe: Recipe? = nil,
        autoSelectEngine: Bool = true,
        replay: LaunchRuntime? = nil,
        directCommand: Bool = false,
        captureRunLog: Bool = true,
        prepare: (@Sendable () async throws -> Void)? = nil,
        onRunFinished: (@Sendable (Int32?) -> Void)? = nil
    ) async throws -> Int32? {
        let decision: LaunchEnginePolicy.AppliedLaunch?
        if let selection, replay?.matches(engine: selection.engine) != false {
            decision = selection
        } else if autoSelectEngine || replay != nil {
            let saved = try ProgramSettings.saved(for: url, bottle: bottle.url)
            decision = try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: recipe,
                                                      engineID: saved?.engineID, replay: replay, arguments: args)
        } else {
            decision = nil
        }
        let launchEngine = decision?.engine ?? WineEngineRegistry.shared.current
        let launchContext: ZeroPathLaunchContext
        let steam: SteamLaunch?
        let effectiveRecipe = replay.map { $0.recipe } ?? recipe
        do {
            if !directCommand, SteamLibraryMarker.isMarked(bottle), let effectiveRecipe {
                steam = try SteamLaunch(prefix: bottle.url, recipe: effectiveRecipe, game: url)
            } else {
                steam = nil
            }
            launchContext = try await $selection.withValue(decision) {
                try await planLaunch(url: url, bottle: bottle, recipe: effectiveRecipe,
                                     applyDXVK: applyDXVK, engineDecision: decision, launchEngine: launchEngine,
                                     environment: environment, args: args, replay: replay,
                                     directCommand: directCommand, steam: steam != nil, prepare: prepare)
            }
        } catch {
            if captureRunLog {
                await ProgramRunLogStore.recordPreparationFailure(
                    url: url, bottle: bottle, message: error.localizedDescription
                )
            }
            throw error
        }

        if let steam {
            return try await steam.run(context: launchContext, bottle: bottle, args: args)
        }

        return try await executeLaunch(
            url: url,
            bottle: bottle,
            environment: launchContext.resolvedEnvironment,
            wait: wait,
            captureRunLog: captureRunLog,
            onRunFinished: onRunFinished,
            context: launchContext
        )
    }

    struct ZeroPathLaunchContext {
        var lease: FileHandle
        var runtime: LaunchRuntime
        var choice: CompatibilityOption?
        var moltenVK: MoltenVKConfiguration?
        var launchEngine: any WineEngine
        var profile: RuntimeProfile
        var plan: DoubleLaunchPlan
        var bottleKey: String
        var engineBuildID: String
        var launchStart: Date
        var displayIntents: [WineIntentEnvelope]
        var resolvedEnvironment: [String: String]
        var programArguments: [String]
        var workingDirectory: URL?
    }

    // swiftlint:disable:next function_parameter_count
    private static func planLaunch(
        url: URL,
        bottle: Bottle,
        recipe: Recipe?,
        applyDXVK: Bool,
        engineDecision: LaunchEnginePolicy.AppliedLaunch?,
        launchEngine: any WineEngine,
        environment: [String: String],
        args: [String],
        replay: LaunchRuntime?,
        directCommand: Bool,
        steam: Bool,
        prepare: (@Sendable () async throws -> Void)?
    ) async throws -> ZeroPathLaunchContext {
        let profile = RuntimeLaunchOptimizer.profile(forExecutableAt: url)
        let settings = try ProgramSettings.saved(for: url, bottle: bottle.url)

        let imports = engineDecision?.decision.importProfile
        let api = engineDecision?.decision.graphicsAPI ?? recipe?.dxVersion
        let dxvkDefault = applyDXVK && RuntimeLaunchOptimizer.effectiveDXVKEnabled(
            profile: profile, bottleDXVKEnabled: bottle.settingsSnapshot.dxvk
        )
        let option = applyDXVK ? engineDecision?.decision.option : nil
        let renderer = try option.map { $0.renderer } ?? replay.map { $0.renderer }
            ?? LaunchRuntime.plannedRenderer(
                requested: recipe?.renderer, engine: launchEngine, dxvkDefault: dxvkDefault,
                graphics: (imports, api), allowEngineDefault: settings?.allowEngineDefault == true
            )
        let driver = try KosmicKrispDriver.resolve(
            settings?.environment[KosmicKrispDriver.key],
            supported: RuntimeRoute.host == .aarch64 &&
                (renderer == .dxvk || renderer == .vkd3d || renderer == .moltenvk),
            environment: environment, inherited: ProcessInfo.processInfo.environment
        )
        if let recipe, prepare != nil {
            try await BottleRecovery.shared.beforeProvisioning(recipe, bottle: bottle)
        }
        let lease = try RendererDeployment(prefix: bottle.url).activate(
            renderer: renderer, engine: launchEngine, architecture: imports?.architecture
        )
        try await prepare?()
        if GameLaunchAttempt.current == nil {
            let sync = environment.filter { ["WINEMSYNC", "WINEESYNC", "WINEFSYNC"].contains($0.key) }
            await ensureBottleReady(bottle, engine: launchEngine, sync: sync)
        }
        var environment = environment
        let inherited = ProcessInfo.processInfo.environment
        let queueLimit = settings?.dxvkFrameQueueLimit ?? 0
        let localConfig = url.deletingLastPathComponent().appending(path: "dxvk.conf")
        let managed = renderer == .dxvk && environment["DXVK_CONFIG_FILE"] == nil
            && inherited["DXVK_CONFIG_FILE"] == nil && !FileManager.default.fileExists(atPath: localConfig.path)
        let externalRate = environment["DXVK_FRAME_RATE"] ?? inherited["DXVK_FRAME_RATE"]
        let rate = externalRate.map { Int($0) } ?? (managed ? settings?.dxvkFrameLimit : nil)
        let usesVulkan = renderer == .dxvk || renderer == .moltenvk || renderer == .vkd3d
            || (api == .d3d12 && renderer == nil && launchEngine.hasBuiltinD3D12(for: imports?.architecture))
        let moltenVK = usesVulkan && driver == nil ? MoltenVKConfiguration(
            mode: settings?.moltenVKMode, environment: environment, recipe: recipe, inherited: inherited
        ) : nil
        let requestedAsync = environment["DXVK_ASYNC"] ?? inherited["DXVK_ASYNC"]
        let asynchronous = settings?.dxvkAsync ?? requestedAsync.map { $0 == "1" }
            ?? bottle.settingsSnapshot.dxvkAsync
        let snapshot = engineDecision.map {
            let route = RuntimeRoute.resolve(engine: launchEngine, decision: $0.decision, renderer: renderer, api: api)
            return RuntimeSnapshot(url: url, engine: launchEngine, recipe: recipe, route: route, settings: settings,
                                   bottle: bottle.settingsSnapshot, args: args,
                                   frameLimit: renderer == .dxvk ? rate : nil,
                                   frameQueue: managed ? queueLimit : nil, moltenVK: moltenVK,
                                   dxvkAsync: managed ? asynchronous : nil)
        }
        let runtime = LaunchRuntime(engine: launchEngine, renderer: renderer, recipe: recipe, snapshot: snapshot)
        switch renderer {
        case .dxvk:
            DXVKGameConf.configureStateCache(executable: url, bottle: bottle.url,
                                             engineBuild: runtime.buildID, environment: &environment,
                                             cacheID: snapshot?.cacheID,
                                             supportsShaderCache: snapshot?.shaderCache == true,
                                             disabled: settings?.disableDXVKCache == true)
            if !steam || !managed || snapshot == nil {
                DXVKGameConf.configure(executable: url, bottle: bottle.url, frameLimit: settings?.dxvkFrameLimit,
                                       environment: &environment, asynchronousCompilation: asynchronous,
                                       frameQueueLimit: queueLimit)
            }
            let arch = imports?.architecture == .x32 ? "x32" : "x64"
            for dll in ["dxgi", "d3d11", "d3d10core", "d3d9"] {
                let path = launchEngine.dxvkFolder.appending(path: arch + "/" + dll + ".dll")
                let order = FileManager.default.fileExists(atPath: path.path) ? "n,b" : "b"
                environment["WINEDLLOVERRIDES"] = RendererEnvironment.mergingOverride(
                    "\(dll)=\(order)", into: environment["WINEDLLOVERRIDES"]
                )
            }
        case .dxmt:
            RendererEnvironment.applyDXMT(to: &environment)
            DXVKGameConf.configureDXMT(prefix: bottle.url, executable: url, snapshot: snapshot,
                                        environment: &environment, inherited: inherited)
        case .vkd3d: RendererEnvironment.applyVKD3D(to: &environment)
        case .moltenvk:
            if driver == nil {
                RendererEnvironment.applyMoltenVK(to: &environment, engine: launchEngine)
            } else {
                environment["WINEDLLOVERRIDES"] = RendererEnvironment.mergingOverride(
                    "vulkan-1=b", into: environment["WINEDLLOVERRIDES"]
                )
            }
        case .wined3d: RendererEnvironment.applyWineD3D(to: &environment)
        case .d3dmetal, nil: break
        }
        if environment["WINEDLLOVERRIDES"]?.isEmpty == true {
            environment.removeValue(forKey: "WINEDLLOVERRIDES")
        }

        // ---- ZeroPath: predict prefix readiness, skip boot-check ----
        let launchStart = Date()
        let engineBuildID = buildID(for: launchEngine)
        let bottleKey = ProgramRunLogStore.bottleKey(for: bottle)
        let plan = DoubleLaunchExecutor.plan(
            bottle: bottle,
            fingerprintSaved: PrefixReadinessOracle.loadBaseline(bottleKey: bottleKey),
            engineBuildID: engineBuildID
        )
        var displayIntents: [WineIntentEnvelope] = []
        if plan.readinessSkipped {
            if profile == .classic32 {
                displayIntents = LaunchPathPreflight.applyClassic32(bottle: bottle)
            }
            Logger.wineKit.info("ZeroPath: readiness proven, launching directly")
        } else {
            await DisplayPolicy.apply(for: profile, bottle: bottle)
        }
        // ---- Game Boost: per-program performance posture ----
        let programKey = ProgramRunLogStore.programKey(for: url)
        if let boost = GameBoostRegistry.profile(for: programKey) {
            // Overlay merges only keys the user did not set explicitly:
            // a hand-tuned variable on the program or bottle always wins.
            for (key, value) in boost.environmentOverlay() where environment[key] == nil {
                environment[key] = value
            }
            Logger.wineKit.info("GameBoost: \(boost.posture.rawValue) posture applied to \(url.lastPathComponent)")
        }
        driver?.apply(to: &environment)
        // ---- end Game Boost ----

        let captureOutput = !directCommand && settings?.captureWindowsOutput == true
            && url.pathExtension.lowercased() == "exe"
        let launchArgs: [String]
        if directCommand, let executable = args.first {
            launchArgs = [executable] + JavaGameTuner.arguments(for: executable, arguments: Array(args.dropFirst()),
                                                                environment: environment)
        } else {
            let tuned = JavaGameTuner.arguments(for: url.lastPathComponent, arguments: args, environment: environment)
            launchArgs = captureOutput ? [url.path(percentEncoded: false)] + tuned
                : RuntimeLaunchOptimizer.startArguments(profile: profile, executable: url, extraArgs: tuned,
                                                        inheritConsole: GameLaunchAttempt.current != nil)
        }

        let context = ZeroPathLaunchContext(
            lease: lease,
            runtime: runtime,
            choice: option,
            moltenVK: moltenVK,
            launchEngine: launchEngine,
            profile: profile,
            plan: plan,
            bottleKey: bottleKey,
            engineBuildID: engineBuildID,
            launchStart: launchStart,
            displayIntents: displayIntents,
            resolvedEnvironment: environment,
            programArguments: launchArgs,
            workingDirectory: directCommand ? nil : url.deletingLastPathComponent()
        )
        return context
    }

    // swiftlint:disable:next function_parameter_count
    private static func executeLaunch(
        url: URL,
        bottle: Bottle,
        environment: [String: String],
        wait: Bool,
        captureRunLog: Bool,
        onRunFinished: (@Sendable (Int32?) -> Void)?,
        context: ZeroPathLaunchContext
    ) async throws -> Int32? {
        let profile = context.profile
        var environment = environment
        let plan = context.plan

        let capture: ProgramRunCapture?
        if captureRunLog {
            let prepared = try ProgramRunLogStore.prepareRunCapture(
                programURL: url, bottle: bottle, runtime: context.runtime, choice: context.choice
            )
            GameLaunchAttempt.current?.writeActions(to: prepared.fileHandle)
            capture = prepared
            await MainActor.run {
                ProgramRunLogStore.shared.adoptPreparedCapture(prepared)
            }
            if environment["WINEDEBUG"] == nil {
                environment["WINEDEBUG"] = ProgramRunLogStore.verboseWineDebugEnabled
                    ? ProgramRunLogStore.verboseWineDebugChannels : ProgramRunLogStore.performanceWineDebugChannels
            }
        } else {
            capture = nil
        }

        let verboseCapture = capture != nil && ProgramRunLogStore.verboseWineDebugEnabled
        let fileCaptureOnly = verboseCapture
        let quiet = !fileCaptureOnly && (
            capture != nil || RuntimeLaunchOptimizer.shouldQuietProcessOutput(for: profile)
        )
        let runtime = context.runtime
        let cache = runtime.engineID == WineEngineCatalog.d3dMetalIdentifier
            ? RuntimeCacheAudit.d3dMetalCache(for: url) : nil
        if environment.removeValue(forKey: "MACBOTTLE_D3DM_PREFETCH") == "1", let cache,
           let graphics = runtime.snapshot?.route.graphics, graphics == .d3dmetal || graphics == .engineDefault {
            let bytes = RuntimeCacheAudit.prefetchD3DMetal(cache)
            capture?.fileHandle.write(line: "MacBottle D3DMetal readAheadRequestedBytes=\(bytes)\n")
        }
        let audit = capture.map { _ in
            let merged = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            return RuntimeCacheAudit(prefix: bottle.url, runtime: runtime, environment: merged,
                                     d3dMetalCache: cache, bottle: bottle)
        }
        let game = GameLaunchAttempt.current.flatMap { _ in capture.map { GameWindowTracker($0.record) } }
        let stream = try await Self.spawnRunProgramStream(
            url: url,
            context: context,
            bottle: bottle,
            environment: environment,
            quiet: quiet,
            fileCaptureOnly: fileCaptureOnly,
            capture: capture
        )

        let runID = capture?.record.id
        let readyViaZeroPath = plan.readinessSkipped
        let dispatchSeconds = Date().timeIntervalSince(context.launchStart)
        let consume: () async -> Int32? = {
            defer {
                try? context.lease.close()
                RuntimeCacheManager.schedule(for: bottle)
            }
            var exitCode: Int32?
            var signal: Int32?
            var heartbeatTask: Task<Void, Never>?
            var observation: Task<RuntimeObservation?, Never>?
            defer { observation?.cancel() }
            var sawProcessStart = false

            for await output in stream {
                switch output {
                case .started(let process):
                    sawProcessStart = true
                    BottleProcessRegistry.shared.register(process, bottle: bottle)
                    if let runID {
                        let pid = process.processIdentifier
                        await MainActor.run {
                            ProgramRunLogStore.shared.attachHostProcess(
                                runID: runID,
                                processID: pid
                            )
                        }
                        if let snapshot = context.runtime.snapshot {
                            let root = context.launchEngine.libraryRoot
                            observation = Task {
                                await RuntimeObservation.observeWine(process, snapshot: snapshot,
                                                                     root: root, prefix: bottle.url, game: game)
                            }
                        }
                        let trackedPID = pid
                        let trackedRunID = runID
                        heartbeatTask = Task.detached {
                            var tick = 0
                            while !Task.isCancelled {
                                try? await Task.sleep(for: .seconds(10))
                                guard !Task.isCancelled else { return }
                                if kill(trackedPID, 0) != 0 {
                                    return
                                }
                                tick += 1
                                if tick == 1 || tick % 3 == 0 {
                                    await MainActor.run {
                                        ProgramRunLogStore.shared.noteHeartbeat(
                                            runID: trackedRunID,
                                            tick: tick,
                                            processID: trackedPID
                                        )
                                    }
                                }
                            }
                        }
                    }
                case .message, .error:
                    break
                case .terminated(let process):
                    if process.terminationReason == .uncaughtSignal { signal = process.terminationStatus }
                    exitCode = signal.map { 128 + $0 } ?? process.terminationStatus
                }
            }
            heartbeatTask?.cancel()
            observation?.cancel()
            let mapped = await observation?.value
            let successful = await ProgramRunFinalizer.finalize(
                runID: runID,
                capture: capture,
                programURL: url,
                bottle: bottle,
                exitCode: exitCode,
                cacheAudit: audit,
                mapped: mapped,
                signal: signal
            )
            if sawProcessStart, successful {
                DoubleLaunchExecutor.armBaseline(bottle: bottle, engineBuildID: context.engineBuildID)
            }
            LaunchLatencyTelemetry.record(LaunchLatencyEvent(
                bottleKey: context.bottleKey,
                startedAt: context.launchStart,
                readinessSeconds: readyViaZeroPath ? 0 : dispatchSeconds,
                dispatchSeconds: dispatchSeconds
            ))
            LaunchLatencyTelemetry.logSummary()
            if !context.displayIntents.isEmpty {
                _ = LaunchPathPreflight.confirmIntent(bottle: bottle, intents: context.displayIntents)
            }
            onRunFinished?(exitCode)
            return exitCode
        }

        if wait {
            return await consume()
        }

        Task(priority: .userInitiated) {
            await consume()
        }
        return nil
    }

    /// Spawn the wine process for a program launch, finalizing the run
    /// record when the binary cannot be spawned at all so the run does
    /// not stay "running" forever.
    private static func spawnRunProgramStream(
        url: URL,
        context: ZeroPathLaunchContext,
        bottle: Bottle,
        environment: [String: String],
        quiet: Bool = false,
        fileCaptureOnly: Bool = false,
        capture: ProgramRunCapture?
    ) async throws -> AsyncStream<ProcessOutput> {
        do {
            return try Self.runWineProcess(
                name: url.lastPathComponent,
                args: context.programArguments,
                bottle: bottle,
                environment: environment,
                executableURL: url,
                qualityOfService: RuntimeLaunchOptimizer.processQualityOfService(for: context.profile),
                quiet: quiet,
                logFileHandle: capture?.fileHandle,
                systemLog: false,
                fileCaptureOnly: fileCaptureOnly, frameRecorder: capture?.frames,
                workingDirectory: context.workingDirectory,
                engine: context.launchEngine, useBottleDXVK: false, renderer: context.runtime.renderer,
                moltenVK: context.moltenVK
            )
        } catch {
            if let capture {
                try? capture.fileHandle.close()
                let runID = capture.record.id
                await MainActor.run {
                    ProgramRunLogStore.shared.finishRun(runID: runID, exitCode: -1)
                }
            }
            throw error
        }
    }

}

enum WineInterfaceError: Error {
    case invalidResponse
}

enum RegistryType: String {
    case binary = "REG_BINARY"
    case dword = "REG_DWORD"
    case qword = "REG_QWORD"
    case string = "REG_SZ"
}

extension Wine {
    public static let logsFolder = FileManager.default.urls(
        for: .libraryDirectory, in: .userDomainMask
    )[0].appending(path: "Logs").appending(path: Bundle.macBottleBundleIdentifier)

    public static func makeFileHandle() throws -> FileHandle {
        if !FileManager.default.fileExists(atPath: Self.logsFolder.path) {
            try FileManager.default.createDirectory(at: Self.logsFolder, withIntermediateDirectories: true)
        }
        purgeOldLogsIfNeeded()

        let dateString = Date.now.ISO8601Format()
        let fileURL = Self.logsFolder.appending(path: dateString).appendingPathExtension("log")
        try "".write(to: fileURL, atomically: true, encoding: .utf8)
        return try FileHandle(forWritingTo: fileURL)
    }

    /// The sweep used to run on every single wine invocation, which is an
    /// O(files) directory walk on the launch hot path. Once an hour is
    /// plenty for a 7-day retention policy.
    private static func purgeOldLogsIfNeeded() {
        let marker = Self.logsFolder.appending(path: ".last-purge")
        let fileManager = FileManager.default
        if let attrs = try? fileManager.attributesOfItem(atPath: marker.path(percentEncoded: false)),
           let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < 3600 {
            return
        }
        purgeOldLogs()
        try? Data().write(to: marker, options: .atomic)
    }

    /// Every wine invocation creates a timestamped log; without a sweep
    /// they accumulate forever. Match the run-log store's 7-day
    /// retention.
    private static func purgeOldLogs(maxAgeDays: Int = 7) {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(
            at: Self.logsFolder,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let cutoff = Date().addingTimeInterval(Double(-maxAgeDays) * 24 * 60 * 60)
        for file in files where file.pathExtension == "log" {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            try? fileManager.removeItem(at: file)
        }
    }
}
