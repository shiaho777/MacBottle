//
//  Program+Extensions.swift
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
import AppKit
import os.log

extension Program {
    public func run() {
        markLaunched()
        if NSEvent.modifierFlags.contains(.shift) {
            self.runInTerminal()
        } else {
            self.runInWine()
        }
    }

    public func prepareOffline() async throws {
        let url = url
        let bottle = bottle
        let options = settings
        let recipe = options.recipeID.flatMap { RecipeStore.shared.recipe(id: $0) }
        guard options.launchMode == .file, !options.useNativeJava, options.metalSharp == nil else {
            throw CocoaError(.featureUnsupported)
        }
        try await Task.detached(priority: .userInitiated) {
            let args = ShellArgumentParser.parse(options.arguments)
            let engine = try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: recipe,
                                                        engineID: options.engineID, replay: nil, arguments: args)
            try await Wine.$selection.withValue(engine) {
                if let recipe, !RecipeProvisioningPlan(recipe: recipe).isEmpty {
                    try await RecipeProvisioner.shared.provisionIfNeeded(recipe: recipe, bottle: bottle) { _ in }
                }
                if let launch = AutomaticGameLaunch.make(url: url, bottle: bottle, settings: options,
                                                         recipe: recipe, engine: engine, arguments: args,
                                                         preparing: true) {
                    _ = try await launch.prepareDependencies(engine, progress: false)
                } else if !Wine.prefixBootComplete(bottle: bottle) {
                    try await Wine.bootGamePrefix(bottle, engine: engine.engine,
                                                  version: bottle.settingsSnapshot.windowsVersion)
                }
            }
        }.value
    }

    public func run(using runtime: LaunchRuntime) {
        markLaunched()
        runInWine(replay: runtime)
    }

    public func runWithNativeJava() {
        markLaunched()
        runInWine(forceNativeJava: true)
    }

    func runInWine(replay: LaunchRuntime? = nil, forceNativeJava: Bool = false) {
        Task {
            do {
                try await launchWithProgress(replay: replay, forceNativeJava: forceNativeJava)
            } catch {
                showRunError(message: error.localizedDescription)
            }
        }
    }

    @discardableResult
    public func launchWithProgress(recipe: Recipe? = nil, replay: LaunchRuntime? = nil,
                                   forceNativeJava: Bool = false,
                                   metalSharp: MetalSharpSelection? = nil,
                                   alternative: CompatibilityOption? = nil) async throws -> Int32 {
        let coordinator = ProgramLaunchCoordinator.shared
        let attached = recipe ?? settings.recipeID.flatMap { RecipeStore.shared.recipe(id: $0) }
        let usesSteam = (replay?.recipe ?? attached)?.installer == .steam && SteamLibraryMarker.isMarked(bottle)
        let isolated = (replay.map { $0.metalSharp } ?? (metalSharp ?? settings.metalSharp)) != nil
        let automatic = settings.automaticCompatibility && !settings.captureWindowsOutput
            && url.pathExtension.lowercased() == "exe" && replay == nil && alternative == nil
        let wait = settings.launchMode == .file && !forceNativeJava && !settings.useNativeJava
            && ((isolated && alternative == nil) || usesSteam || automatic)
        guard coordinator.beginLaunch(programURL: url, programName: name, bottle: bottle,
                                      waitForProcess: wait) else {
            coordinator.noteAlreadyLaunching(programName: name)
            return -1
        }
        do {
            let status = try await launchAndWait(replay: replay, reportProgress: true,
                                                 forceNativeJava: forceNativeJava, recipe: recipe,
                                                 metalSharp: metalSharp, alternative: alternative)
            coordinator.completeLaunch(programURL: url, programName: name, exitCode: status)
            return status
        } catch {
            coordinator.finishLaunchFailure(programURL: url, programName: name, message: error.localizedDescription)
            throw error
        }
    }

    public func launchAndWait(extraArguments: [String] = [], replay: LaunchRuntime? = nil,
                              reportProgress: Bool = false, forceNativeJava: Bool = false,
                              recipe explicitRecipe: Recipe? = nil,
                              metalSharp requested: MetalSharpSelection? = nil,
                              alternative: CompatibilityOption? = nil) async throws -> Int32 {
        let mode = settings.launchMode
        let raw = mode == .command ? settings.launchCommand : settings.arguments
        let parsed = ShellArgumentParser.parse(raw)
        guard mode != .command || parsed.first?.isEmpty == false else { throw CocoaError(.fileNoSuchFile) }
        let args = parsed + extraArguments
        let engineID = settings.engineID
        let recipe = replay.map { $0.recipe } ?? (explicitRecipe ?? settings.recipeID.flatMap {
            RecipeStore.shared.recipe(id: $0)
        })
        let url = self.url
        if let recipe, (recipe.id == "steam.3132990" && url.lastPathComponent.lowercased() != "b1_benchmark.exe")
            || (recipe.id == "steam.2358720" && url.lastPathComponent.lowercased() == "b1_benchmark.exe") {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let environment = generateEnvironment(recipe: recipe)
        let bottle = bottle
        let name = name
        let bottleName = bottle.settings.name
        if let alternative {
            guard mode == .file, !settings.useNativeJava, replay == nil, requested == nil,
                  !forceNativeJava, !alternative.engineID.isEmpty else {
                throw CocoaError(.featureUnsupported)
            }
        }
        if alternative == nil, let selection = replay.map({ $0.metalSharp }) ?? (requested ?? settings.metalSharp),
           !forceNativeJava, mode == .file, requested != nil || !settings.useNativeJava || replay != nil {
            var options = settings
            options.metalSharp = selection
            let request = MetalSharpRequest(settings: options, recipe: recipe, environment: environment, replay: replay)
            return try await Task.detached(priority: .userInitiated) {
                try await selection.launch(target: url, arguments: args, bottle: bottle, request: request)
            }.value
        }
        if mode == .file, settings.useNativeJava || forceNativeJava, replay == nil {
            return try await launchNativeJava(arguments: args, environment: environment)
        }
        let provision: @Sendable () async throws -> Void = {
            guard let recipe, !RecipeProvisioningPlan(recipe: recipe).isEmpty else { return }
            if reportProgress {
                await ProgramLaunchCoordinator.shared.beginProvisioning(
                    programName: name, bottleName: bottleName, detail: String(localized: "game.install.applyingRecipe")
                )
            }
            try await RecipeProvisioner.shared.provisionIfNeeded(recipe: recipe, bottle: bottle) { detail in
                if reportProgress {
                    Task { @MainActor in ProgramLaunchCoordinator.shared.updateProvisioning(detail: detail) }
                }
            }
            if reportProgress {
                await ProgramLaunchCoordinator.shared.endProvisioning(programName: name, bottleName: bottleName)
            }
        }
        let settings = self.settings
        let task = Task.detached(priority: .userInitiated) {
            let engine: LaunchEnginePolicy.AppliedLaunch
            let restored = replay?.snapshot?.recoveredArguments(for: url, settings: settings,
                                                                bottle: bottle.settingsSnapshot) ?? []
            let launchArgs = args.isEmpty ? restored : args
            do {
                engine = try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: recipe,
                                                        engineID: engineID, replay: replay,
                                                        arguments: launchArgs, override: alternative)
            } catch {
                await ProgramRunLogStore.recordPreparationFailure(url: url, bottle: bottle,
                                                                  message: error.localizedDescription)
                throw error
            }
            if replay == nil, alternative == nil,
               let game = AutomaticGameLaunch.make(url: url, bottle: bottle, settings: settings,
                                                   recipe: recipe, engine: engine, arguments: args) {
                return try await game.run(engine: engine, environment: environment, progress: reportProgress,
                                          prepare: provision)
            }
            if reportProgress, settings.automaticCompatibility, mode == .file, !settings.captureWindowsOutput,
               replay == nil, alternative == nil, url.pathExtension.lowercased() == "exe",
               !(recipe?.installer == .steam && SteamLibraryMarker.isMarked(bottle)) {
                await ProgramLaunchCoordinator.shared.watchStandardProgram(url: url)
            }
            return try await Wine.$selection.withValue(engine) {
                try await Wine.runProgram(at: url, args: launchArgs, bottle: bottle, environment: environment,
                                          recipe: recipe, replay: replay, directCommand: mode == .command,
                                          prepare: provision) ?? -1
            }
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func launchNativeJava(arguments: [String], environment: [String: String]) async throws -> Int32 {
        let home = settings.nativeJavaHome
        let reclaimIdleHeap = settings.reclaimIdleJavaHeap
        let limitGCWorkers = settings.limitJavaGCWorkers
        let recordGCPauses = settings.recordJavaGCPauses
        let cacheStartup = settings.cacheJavaStartup
        let url = url
        let bottle = bottle
        return try await Task.detached(priority: .userInitiated) {
            let jar = try NativeJavaLauncher.prepareJar(from: url)
            let report = JavaGameCompatibility.inspect(jar: jar, original: url)
            let selected: MacJavaRuntime?
            if let home {
                selected = MacJavaRuntimeLocator.runtime(at: URL(fileURLWithPath: home, isDirectory: true))
            } else {
                selected = report.preferred(in: MacJavaRuntimeLocator.runtimes())
            }
            guard let runtime = selected else {
                let reason = String(localized: "nativeJava.unavailable",
                                    defaultValue: "The selected JDK is unavailable.")
                let detail = home == nil && report.minimumJava != nil ? report.versionRequirement : reason
                throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: detail])
            }
            let capture = try ProgramRunLogStore.prepareRunCapture(programURL: url, bottle: bottle, nativeJava: true)
            await ProgramRunLogStore.shared.adoptPreparedCapture(capture)
            do {
                let launch = try NativeJavaLauncher.launch(jar: jar, runtime: runtime,
                                                           workingDirectory: url.deletingLastPathComponent(),
                                                           arguments: arguments, environment: environment,
                                                           original: url, compatibility: report, capture: capture,
                                                           reclaimIdleHeap: reclaimIdleHeap,
                                                           limitGCWorkers: limitGCWorkers,
                                                           recordGCPauses: recordGCPauses,
                                                           cacheStartup: cacheStartup)
                BottleProcessRegistry.shared.register(launch.process, bottle: bottle)
                await ProgramRunLogStore.shared.attachHostProcess(runID: capture.record.id,
                                                                  processID: launch.process.processIdentifier)
                if let events = launch.events { for await _ in events {} }
                BottleProcessRegistry.shared.unregisterFinished(for: bottle)
                let status = launch.process.terminationStatus
                let stats = capture.frames.finish()
                await ProgramRunLogStore.shared.finishRun(runID: capture.record.id, exitCode: status, frameStats: stats,
                                                          javaGCPauses: capture.frames.javaGCPauses)
                return status
            } catch {
                try? capture.fileHandle.write(contentsOf: Data((error.localizedDescription + "\n").utf8))
                try? capture.fileHandle.close()
                await ProgramRunLogStore.shared.finishRun(runID: capture.record.id, exitCode: -1)
                throw error
            }
        }.value
    }

    public func generateTerminalCommand() -> String {
        if let cli = Bundle.main.url(forResource: "MacBottleCmd", withExtension: nil) {
            return [cli.path, "run", "--by-path", bottle.url.path, url.path].map(\.posixQuoted).joined(separator: " ")
        }
        return Wine.generateRunCommand(
            at: self.url, bottle: bottle, args: settings.arguments, environment: generateEnvironment()
        )
    }

    public func runInTerminal() {
        let wineCmd = generateTerminalCommand()
        Task.detached(priority: .userInitiated) {
            do {
                try await TerminalLauncher.run(command: wineCmd)
            } catch {
                Logger.wineKit.error("Failed to run terminal command: \(error.localizedDescription)")
                await self.showRunError(message: error.localizedDescription)
            }
        }
    }

    @MainActor private func showRunError(message: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "alert.message")
        alert.informativeText = String(localized: "alert.info")
        + " \(self.url.lastPathComponent): "
        + message
        alert.alertStyle = .critical
        alert.addButton(withTitle: String(localized: "button.ok"))
        alert.runModal()
    }
}

struct AutomaticGameLaunch: Sendable {
    let requirements: GameRequirements
    let bottle: Bottle
    let settings: ProgramSettings
    let recipe: Recipe?
    let arguments: [String]

    var url: URL { requirements.executable }

    static func make(url: URL, bottle: Bottle, settings: ProgramSettings, recipe: Recipe?,
                     engine: LaunchEnginePolicy.AppliedLaunch, arguments: [String] = [],
                     preparing: Bool = false) -> Self? {
        guard settings.automaticCompatibility, settings.launchMode == .file, !settings.useNativeJava,
              settings.metalSharp == nil, !settings.captureWindowsOutput,
              recipe?.installer != .steam, !SteamLibraryMarker.isMarked(bottle),
              recipe?.compatibility != .benchmark, url.pathExtension.lowercased() == "exe",
              let profile = engine.decision.importProfile, [.x32, .x64].contains(profile.architecture),
              !["b1_benchmark.exe", "gravitymark.exe"].contains(url.lastPathComponent.lowercased()) else {
            return nil
        }
        let records = InstalledGameRegistry.shared.all().filter { $0.bottleURL == bottle.url && $0.matches(url) }
        let path = url.resolvingSymlinksInPath().path
        guard !records.contains(where: { $0.installerURL?.resolvingSymlinksInPath().path == path }),
              preparing || recipe != nil || !records.isEmpty || !profile.graphicsAPIs.isEmpty,
              let entry = try? GameEntry.discover(url).first, entry.kind == .game || entry.kind == .launcher else {
            return nil
        }
        return Self(requirements: GameRequirements(executable: url, profile: profile), bottle: bottle,
                    settings: settings, recipe: recipe, arguments: arguments)
    }

    func prepareDependencies(_ selected: LaunchEnginePolicy.AppliedLaunch, progress: Bool) async throws -> [String] {
        if !Wine.prefixBootComplete(bottle: bottle) {
            if progress { await showProgress(String(localized: "open.prefix.initialize")) }
            try await Wine.bootGamePrefix(bottle, engine: selected.engine,
                                          version: bottle.settingsSnapshot.windowsVersion)
        }
        let missing = requirements.missing(in: bottle.url, excluding: recipe?.winetricks ?? [])
        return try await install(missing, using: selected, progress: progress)
    }

    func run(engine: LaunchEnginePolicy.AppliedLaunch, environment: [String: String], progress: Bool,
             prepare: @escaping @Sendable () async throws -> Void) async throws -> Int32 {
        let dx11 = dx11Argument(engine)
        let restored = dx11.flatMap { previousDX11Launch(argument: $0) }
        var selected = restored ?? engine
        var launchArgs = restored == nil ? arguments : [dx11].compactMap { $0 }
        var actions = try await prepareDependencies(selected, progress: progress)
        if restored != nil { actions.append("DirectX 11") }
        var waitedForServer = false
        var repairedLibraries = false
        var switchedBackend = false
        while true {
            try Task.checkCancellation()
            let attempt = GameLaunchAttempt(actions: actions)
            if progress { await startAttempt(selected, retry: repairedLibraries || switchedBackend || waitedForServer) }
            let attemptArgs = launchArgs
            let status = try await GameLaunchAttempt.$current.withValue(attempt) {
                try await Wine.$selection.withValue(selected) {
                    try await Wine.runProgram(at: url, args: attemptArgs, bottle: bottle, environment: environment,
                                              recipe: recipe, prepare: prepare) ?? -1
                }
            }
            guard let failure = attempt.failure else { return status }
            try Task.checkCancellation()
            if failure.retryable, GameEntry.classify(url) != .launcher,
               !BottleProcessRegistry.shared.registeredProcesses(for: bottle).contains(where: { $0.isRunning }),
               !BottleForceStop.hasRunningGame(url, in: bottle.url) {
                if failure.hint == .serverMismatch, !waitedForServer {
                    if progress { await showProgress(String(localized: "compat.waitingForServer")) }
                    let engine = selected.engine
                    let env = Wine.constructWineServerEnvironment(for: bottle, engine: engine)
                    let result = try? await ProcessRunner.run(executable: engine.wineserverBinary, arguments: ["-w"],
                                                              environment: env, timeout: .seconds(12))
                    try Task.checkCancellation()
                    if result?.exitCode == 0 {
                        actions.append("Wine server handoff")
                        waitedForServer = true
                        continue
                    }
                } else if failure.hint == .dependency, !repairedLibraries {
                    let dependencies = failure.libraries.compactMap {
                        GameDependency.library($0, architecture: requirements.architecture)
                    }.filter { !actions.contains($0.verb) }
                    let installed = try await install(dependencies, using: selected, progress: progress)
                    if !installed.isEmpty {
                        actions += installed
                        repairedLibraries = true
                        continue
                    }
                } else if failure.hint == .graphics || failure.hint == .indirectCommands, !switchedBackend {
                    if failure.graphicsAPI == .d3d12, launchArgs.isEmpty, let dx11,
                       let next = resolveDX11(argument: dx11) {
                        actions.append("DirectX 12 → DirectX 11 (\(dx11))")
                        launchArgs = [dx11]
                        selected = next
                    } else if let next = fallback(after: selected, detectedAPI: failure.graphicsAPI,
                                                  arguments: launchArgs) {
                        let from = selected.decision.option?.graphics.rawValue ?? selected.engine.identifier
                        let target = next.decision.option?.graphics.rawValue ?? next.engine.identifier
                        actions.append("\(from) → \(target)")
                        selected = next
                    } else {
                        return await finish(failure, status: status, progress: progress)
                    }
                    switchedBackend = true
                    continue
                }
            }
            return await finish(failure, status: status, progress: progress)
        }
    }

    private func finish(_ failure: GameLaunchAttempt.Failure, status: Int32, progress: Bool) async -> Int32 {
        if progress {
            let detail = NSLocalizedString("compat." + failure.hint.rawValue, comment: "")
            let names = failure.libraries.prefix(3).joined(separator: ", ")
            await ProgramLaunchCoordinator.shared.finishLaunchFailure(
                programURL: url, programName: url.lastPathComponent,
                message: names.isEmpty ? detail : names + " · " + detail
            )
        }
        return status == 0 ? -1 : status
    }

    func dx11Argument(_ current: LaunchEnginePolicy.AppliedLaunch) -> String? {
        guard LaunchEnginePolicy.autoSelectEnabled, !current.decision.bottlePinned, recipe == nil,
              arguments.isEmpty, settings.arguments.isEmpty, settings.environment.isEmpty,
              !settings.allowEngineDefault, settings.workload?.isEmpty != false,
              GameEntry.classify(url) == .game else { return nil }
        return GameLayout.dx11Argument(for: url, profile: current.decision.importProfile)
    }

    private func resolveDX11(argument: String) -> LaunchEnginePolicy.AppliedLaunch? {
        guard let next = try? LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: nil, engineID: nil,
                                                         replay: nil, arguments: [argument]),
              !next.decision.bottlePinned, next.decision.graphicsAPI == .d3d11,
              next.decision.option?.graphics.supportedAPIs.contains(.d3d11) == true else { return nil }
        return next
    }

    private func previousDX11Launch(argument: String) -> LaunchEnginePolicy.AppliedLaunch? {
        guard settings.learningGoal != .disabled else { return nil }
        let history = ProgramRunLogStore.history(url: url, bottle: bottle)
        guard let last = history.filter({
            $0.choiceSource != .manual && $0.excludedFromLearning != true && $0.status != .running
                && $0.startedAt >= (settings.learningSince ?? .distantPast)
        }).max(by: { $0.startedAt < $1.startedAt }),
            let runtime = last.runtime, let snapshot = runtime.snapshot, !snapshot.diagnostics else { return nil }
        if last.requiresDX11Recovery,
           snapshot.matchesSettings(settings, url: url, bottle: bottle.settingsSnapshot, arguments: []),
           let engine = ([WineEngineRegistry.shared.current] + WineEngineCatalog.allEngines()).first(where: {
               $0.isInstalled() && runtime.matches(engine: $0)
           }), snapshot.matchesFiles(url: url, engine: engine, recipe: nil) {
            return resolveDX11(argument: argument)
        }
        guard last.observation?.firstWindowSeconds != nil, last.crashDetected != true,
            last.observation?.presentationFailed != true, last.visualIssue != true,
            [.launched, .programFrames, .displayFrames].contains(last.verificationScope),
            snapshot.route.api == .d3d11,
            snapshot.matchesSettings(settings, url: url, bottle: bottle.settingsSnapshot, arguments: [argument]),
            let next = resolveDX11(argument: argument), runtime.matches(engine: next.engine),
            next.decision.option?.matches(runtime) == true,
            snapshot.matchesFiles(url: url, engine: next.engine, recipe: nil) else { return nil }
        return next
    }

    private func fallback(after current: LaunchEnginePolicy.AppliedLaunch,
                          detectedAPI: DXVersion?, arguments: [String]) -> LaunchEnginePolicy.AppliedLaunch? {
        guard LaunchEnginePolicy.autoSelectEnabled, !current.decision.bottlePinned,
              settings.environment["WINEDLLOVERRIDES"] == nil, !settings.allowEngineDefault,
              settings.environment[KosmicKrispDriver.key] == nil else { return nil }
        var decision = current.decision
        if decision.graphicsAPI == nil { decision.graphicsAPI = detectedAPI }
        let planner = CompatibilityPlanner(url: url, bottle: bottle.settingsSnapshot, settings: settings,
                                           recipe: recipe, arguments: arguments, decision: decision)
        return planner.fallback(from: current, history: ProgramRunLogStore.history(url: url, bottle: bottle))
    }

    private func install(_ dependencies: [GameDependency], using engine: LaunchEnginePolicy.AppliedLaunch,
                         progress: Bool) async throws -> [String] {
        guard !dependencies.isEmpty else { return [] }
        if progress { await showProgress(String(localized: "compat.preparing")) }
        do {
            return try await Wine.$selection.withValue(engine) {
                try await RecipeProvisioner.shared.install(dependencies, for: requirements, bottle: bottle) { verb in
                    if progress {
                        await showProgress(String(format: String(localized: "compat.installing %@"), verb))
                    }
                }
            }
        } catch {
            await ProgramRunLogStore.recordPreparationFailure(url: url, bottle: bottle,
                                                              message: error.localizedDescription)
            let message: String
            switch error {
            case RecipeProvisioningError.winetricksUnavailable:
                message = String(localized: "compat.toolMissing")
            case RecipeProvisioningError.verbFailed(let verb, _):
                message = String(format: String(localized: "compat.installFailed %@"), verb)
            default:
                throw error
            }
            throw NSError(domain: "MacBottle.Runtime", code: 7, userInfo: [
                NSLocalizedDescriptionKey: message, NSUnderlyingErrorKey: error
            ])
        }
    }

    @MainActor private func showProgress(_ detail: String) {
        ProgramLaunchCoordinator.shared.beginProvisioning(
            programName: url.lastPathComponent, bottleName: bottle.settings.name, detail: detail
        )
    }

    @MainActor private func startAttempt(_ launch: LaunchEnginePolicy.AppliedLaunch, retry: Bool) {
        let coordinator = ProgramLaunchCoordinator.shared
        let backend = launch.decision.option?.graphics
        let label = backend == .engineDefault ? launch.engine.displayName : (backend?.rawValue ?? "")
        let key = retry ? String(localized: "compat.retrying %@") : String(localized: "compat.starting %@")
        coordinator.showGameLaunch(url: url, bottle: bottle, detail: String(format: key, label))
    }
}
