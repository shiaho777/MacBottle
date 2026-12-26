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
        let wait = settings.launchMode == .file && !forceNativeJava && !settings.useNativeJava
            && ((isolated && alternative == nil) || usesSteam)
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
        return try await Task.detached(priority: .userInitiated) {
            let engine: LaunchEnginePolicy.AppliedLaunch
            do {
                engine = try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: recipe,
                                                        engineID: engineID, replay: replay,
                                                        arguments: args, override: alternative)
            } catch {
                await ProgramRunLogStore.recordPreparationFailure(url: url, bottle: bottle,
                                                                  message: error.localizedDescription)
                throw error
            }
            return try await Wine.$selection.withValue(engine) {
                try await Wine.runProgram(at: url, args: args, bottle: bottle, environment: environment,
                                          recipe: recipe, replay: replay, directCommand: mode == .command,
                                          prepare: provision) ?? -1
            }
        }.value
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
