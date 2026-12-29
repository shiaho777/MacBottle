//
//  RecipeProvisionerTests.swift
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

import XCTest
@testable import MacBottleKit

final class RecipeProvisionerTests: XCTestCase {
    private var workDir: URL!
    private var store: RecipeProvisioningStore!
    private var bottle: Bottle!

    override func setUp() {
        super.setUp()
        workDir = FileManager.default.temporaryDirectory
            .appending(component: "provisioner-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        store = RecipeProvisioningStore(root: workDir.appending(path: "state"))
    }

    @MainActor
    private func prepareBottle() -> Bottle {
        let bottleURL = workDir.appending(path: "bottle")
        try? FileManager.default.createDirectory(at: bottleURL, withIntermediateDirectories: true)
        let bottle = Bottle(bottleUrl: bottleURL, inFlight: true)
        self.bottle = bottle
        return bottle
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: workDir)
        super.tearDown()
    }

    private func makeRecipe(
        id: String = "steam.1",
        verbs: [String] = ["vcrun2022", "dotnet48"],
        registry: [RegistryEntry] = [
            RegistryEntry(
                path: #"HKEY_CURRENT_USER\Software\Test"#,
                key: "Enabled",
                type: .dword,
                value: "1"
            )
        ]
    ) -> Recipe {
        Recipe(
            id: id,
            title: "Test Game",
            dxVersion: .d3d11,
            minMacOS: "14.0",
            renderer: .dxvk,
            winetricks: verbs,
            registry: registry,
            compatibility: .gold
        )
    }

    @MainActor
    func testProvisioningRunsEveryStepOnce() async throws {
        _ = prepareBottle()
        let calls = CallLog()
        let provisioner = RecipeProvisioner(
            store: store,
            runVerb: { verb, _ in await calls.append("verb:\(verb)") },
            runRegistry: { entry, _ in await calls.append("reg:\(entry.key)") }
        )
        let recipe = makeRecipe()

        let first = try await provisioner.provisionIfNeeded(recipe: recipe, bottle: bottle)
        XCTAssertTrue(first)
        let firstCalls = await calls.snapshot()
        XCTAssertEqual(firstCalls, ["verb:vcrun2022", "verb:dotnet48", "reg:Enabled"])

        let second = try await provisioner.provisionIfNeeded(recipe: recipe, bottle: bottle)
        XCTAssertFalse(second, "a complete receipt must short-circuit the second run")
        let secondCalls = await calls.snapshot()
        XCTAssertEqual(secondCalls, firstCalls)
    }

    @MainActor
    func testFailedVerbResumesFromLastCompletedStep() async throws {
        _ = prepareBottle()
        let calls = CallLog()
        let provisioner = RecipeProvisioner(
            store: store,
            runVerb: { verb, _ in
                await calls.append("verb:\(verb)")
                if verb == "dotnet48" {
                    throw RecipeProvisioningError.verbFailed(verb: verb, output: "boom")
                }
            },
            runRegistry: { entry, _ in await calls.append("reg:\(entry.key)") }
        )
        let recipe = makeRecipe()

        do {
            _ = try await provisioner.provisionIfNeeded(recipe: recipe, bottle: bottle)
            XCTFail("expected the failing verb to throw")
        } catch {
            // expected
        }
        let firstAttempt = await calls.snapshot()
        XCTAssertEqual(firstAttempt, ["verb:vcrun2022", "verb:dotnet48"])

        // A second attempt must skip vcrun2022 and retry dotnet48.
        do {
            _ = try await provisioner.provisionIfNeeded(recipe: recipe, bottle: bottle)
            XCTFail("expected the failing verb to throw again")
        } catch {
            // expected
        }
        let secondAttempt = await calls.snapshot()
        XCTAssertEqual(
            secondAttempt,
            ["verb:vcrun2022", "verb:dotnet48", "verb:dotnet48"]
        )
    }

    @MainActor
    func testFingerprintChangeReRunsTheWholePlan() async throws {
        _ = prepareBottle()
        let calls = CallLog()
        let provisioner = RecipeProvisioner(
            store: store,
            runVerb: { verb, _ in await calls.append("verb:\(verb)") },
            runRegistry: { entry, _ in await calls.append("reg:\(entry.key)") }
        )

        _ = try await provisioner.provisionIfNeeded(
            recipe: makeRecipe(verbs: ["vcrun2022"]),
            bottle: bottle
        )
        _ = try await provisioner.provisionIfNeeded(
            recipe: makeRecipe(verbs: ["vcrun2022", "corefonts"]),
            bottle: bottle
        )

        let finalCalls = await calls.snapshot()
        XCTAssertEqual(
            finalCalls,
            ["verb:vcrun2022", "reg:Enabled", "verb:vcrun2022", "verb:corefonts", "reg:Enabled"]
        )
    }

    @MainActor
    func testTwoRecipesInSameBottleKeepIndependentReceipts() async throws {
        _ = prepareBottle()
        let calls = CallLog()
        let provisioner = RecipeProvisioner(
            store: store,
            runVerb: { verb, _ in await calls.append("verb:\(verb)") },
            runRegistry: { entry, _ in await calls.append("reg:\(entry.key)") }
        )
        let recipeA = makeRecipe(id: "steam.a", verbs: ["vcrun2022"], registry: [])
        let recipeB = makeRecipe(id: "steam.b", verbs: ["corefonts"], registry: [])

        _ = try await provisioner.provisionIfNeeded(recipe: recipeA, bottle: bottle)
        _ = try await provisioner.provisionIfNeeded(recipe: recipeB, bottle: bottle)
        let firstPass = await calls.snapshot()
        XCTAssertEqual(firstPass, ["verb:vcrun2022", "verb:corefonts"])

        _ = try await provisioner.provisionIfNeeded(recipe: recipeA, bottle: bottle)
        _ = try await provisioner.provisionIfNeeded(recipe: recipeB, bottle: bottle)
        let secondPass = await calls.snapshot()
        XCTAssertEqual(secondPass, firstPass, "one recipe's receipt must not erase another's")
    }

    @MainActor
    func testEmptyPlanDoesNothing() async throws {
        _ = prepareBottle()
        let calls = CallLog()
        let provisioner = RecipeProvisioner(
            store: store,
            runVerb: { verb, _ in await calls.append("verb:\(verb)") },
            runRegistry: { entry, _ in await calls.append("reg:\(entry.key)") }
        )
        let recipe = makeRecipe(verbs: [], registry: [])

        let didWork = try await provisioner.provisionIfNeeded(recipe: recipe, bottle: bottle)
        XCTAssertFalse(didWork)
        let invoked = await calls.snapshot()
        XCTAssertTrue(invoked.isEmpty)
        XCTAssertTrue(store.records(bottleKey: ProgramRunLogStore.bottleKey(for: bottle)).isEmpty)
    }
}

private actor CallLog {
    private var calls: [String] = []

    func append(_ call: String) {
        calls.append(call)
    }

    func snapshot() -> [String] {
        calls
    }
}

extension RecipeProvisionerTests {
    @MainActor
    func testRestoreRoundTripPreservesSavesAndRejectsConcurrentUse() async throws {
        let bottle = prepareBottle()
        let manager = BottleRecovery.shared
        let metadata = bottle.url.appending(path: "Metadata.plist")
        let registry = bottle.url.appending(path: "user.reg")
        let save = bottle.url.appending(path: "game.sav")
        var settings = bottle.settings
        settings.engineID = "original"
        try PropertyListEncoder().encode(settings).write(to: metadata)
        try Data("before".utf8).write(to: registry)
        let target = bottle.url.appending(path: "example.exe")
        let program = ProgramSettings.settingsURL(for: target, bottle: bottle.url)
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var options = ProgramSettings()
        options.learningGoal = .smooth
        try PropertyListEncoder().encode(options).write(to: program)
        let point = try await manager.create(for: bottle, label: "before")
        settings.engineID = "updated"
        try PropertyListEncoder().encode(settings).write(to: metadata)
        try Data("after".utf8).write(to: registry)
        try Data("keep".utf8).write(to: save)
        try FileManager.default.removeItem(at: program)
        let lease = try RendererDeployment(prefix: bottle.url).recoveryLease(exclusive: false)
        do {
            try await manager.restore(point, to: bottle)
            XCTFail("Restore accepted an active session")
        } catch {
            XCTAssertEqual(try Data(contentsOf: registry), Data("after".utf8))
        }
        try lease.close()
        try await manager.restore(point, to: bottle)
        XCTAssertEqual(bottle.settings.engineID, "original")
        XCTAssertEqual(try ProgramSettings.saved(for: target, bottle: bottle.url)?.learningGoal, .smooth)
        XCTAssertEqual(try Data(contentsOf: registry), Data("before".utf8))
        let points = try await manager.points(for: bottle)
        let undo = try XCTUnwrap(points.first { $0.reason == .undo })
        try await manager.restore(undo, to: bottle)
        XCTAssertEqual(bottle.settings.engineID, "updated")
        XCTAssertFalse(FileManager.default.fileExists(atPath: program.path))
        XCTAssertEqual(try Data(contentsOf: registry), Data("after".utf8))
        XCTAssertEqual(try Data(contentsOf: save), Data("keep".utf8))
        for item in try await manager.points(for: bottle) { try await manager.delete(item, from: bottle) }
    }
}

extension RecipeProvisionerTests {
    private func requirements(for file: URL, imports: [String], cpu: Architecture = .x64) -> GameRequirements {
        let profile = PEImportProfile(architecture: cpu, importedDLLs: imports,
                                      delayLoadedDLLs: ["d3dcompiler_43.dll"], graphicsAPIs: [], origins: [:])
        return GameRequirements(executable: file, profile: profile)
    }

    func testOnlyKnownHardImportsBecomeRuntimeDependencies() throws {
        let program = workDir.appending(path: "Game.exe")
        let imports = ["D3DX9_43.dll", "msvcp140.dll", "vcruntime140_1.dll", "d3dx9_23.dll",
                       "xinput1_3.dll", "steam_api64.dll", "VCRUNTIME140D.dll", "../msvcp140.dll", "bad;cmd.dll"]
        let game = requirements(for: program, imports: imports)
        XCTAssertEqual(game.dependencies.map(\.verb), ["d3dx9_43", "vcrun2022", "vcrun2022", "xinput"])
        let missing = game.missing(in: workDir, excluding: ["d3dx9", "vcrun2019"])
        XCTAssertEqual(missing.map(\.verb), ["xinput"])
        XCTAssertNil(GameDependency.library("xaudio2_7.dll", architecture: .x64))
        XCTAssertEqual(GameDependency.library("xaudio2_7.dll", architecture: .x32)?.verb, "xact")
    }

    func testAppLocalAndPrefixChecksRespectArchitecture() throws {
        let program = workDir.appending(path: "Game.exe")
        let name = "msvcp120.dll"
        let game = requirements(for: program, imports: [name], cpu: .x32)
        let folder = workDir.appending(path: "drive_c/windows/syswow64")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: workDir.appending(path: name),
                                                   dll: true)
        XCTAssertEqual(game.missing(in: workDir, excluding: []).count, 1)
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x10b, to: folder.appending(path: name),
                                                   dll: true)
        XCTAssertTrue(game.missing(in: workDir, excluding: []).isEmpty)
        let modern = requirements(for: program, imports: [name])
        XCTAssertTrue(modern.missing(in: workDir, excluding: []).isEmpty)
    }

    func testDesktopRuntimeConfigAndAppLocalRuntime() throws {
        let url = workDir.appending(path: "Game.exe")
        let config = workDir.appending(path: "Game.runtimeconfig.json")
        let data = """
        {"runtimeOptions":{"frameworks":[{"name":"Microsoft.NETCore.App","version":"8.0.0"},
        {"name":"Microsoft.WindowsDesktop.App","version":"8.0.1"},
        {"name":"Microsoft.NETCore.App","version":"100.0.0"}]}}
        """
        try Data(data.utf8).write(to: config)
        let game = requirements(for: url, imports: [])
        XCTAssertEqual(game.dependencies.map(\.verb), ["dotnetdesktop8"])
        try Data().write(to: workDir.appending(path: "coreclr.dll"))
        XCTAssertFalse(game.missing(in: workDir, excluding: []).isEmpty)
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b,
                                                   to: workDir.appending(path: "coreclr.dll"), dll: true)
        XCTAssertTrue(game.missing(in: workDir, excluding: []).isEmpty)
    }

    func testLegacyVisualCPlusPlusRecognizesSideBySideAssembly() throws {
        let folder = workDir.appending(path: "drive_c/windows/winsxs/x86_Microsoft.VC90.CRT_9.0.30729.6161")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x10b,
                                                   to: folder.appending(path: "msvcp90.dll"), dll: true)
        let game = workDir.appending(path: "Game.exe")
        let classic = requirements(for: game, imports: ["msvcp90.dll", "mfc90.dll"], cpu: .x32)
        let modern = requirements(for: game, imports: ["msvcp90.dll"])
        XCTAssertEqual(classic.missing(in: workDir, excluding: []).map(\.file), ["mfc90.dll"])
        XCTAssertEqual(modern.missing(in: workDir, excluding: []).map(\.verb), ["vcrun2008"])
    }

    @MainActor
    func testAutoProvisionChecksInstalledFilesAndReplacesStaleReceipt() async throws {
        let prefix = prepareBottle()
        let game = requirements(for: workDir.appending(path: "Game.exe"),
                                imports: ["msvcp140.dll", "vcruntime140.dll"])
        let calls = CallLog()
        let provisioner = RecipeProvisioner(store: store, runVerb: { verb, bottle in
            await calls.append(verb)
            let system = bottle.url.appending(path: "drive_c/windows/system32")
            try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
            for file in game.dependencies {
                try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b,
                                                           to: system.appending(path: file.file), dll: true)
            }
        })
        func apply() async throws -> [String] {
            try await provisioner.install(game.dependencies, for: game, bottle: prefix) { _ in }
        }
        let first = try await apply()
        let second = try await apply()
        XCTAssertEqual(first, ["vcrun2022"])
        XCTAssertTrue(second.isEmpty)
        try FileManager.default.removeItem(at: prefix.url.appending(path: "drive_c/windows/system32/msvcp140.dll"))
        let third = try await apply()
        XCTAssertEqual(third, ["vcrun2022"])
        let installed = await calls.snapshot()
        XCTAssertEqual(installed, ["vcrun2022", "vcrun2022"])
    }

    @MainActor
    func testMissingFileAfterZeroExitDoesNotWriteReceipt() async throws {
        let prefix = prepareBottle()
        let game = requirements(for: workDir.appending(path: "Game.exe"), imports: ["openal32.dll"])
        let provisioner = RecipeProvisioner(store: store, runVerb: { _, _ in })
        do {
            try await provisioner.install(game.dependencies, for: game, bottle: prefix) { _ in }
            XCTFail("Expected missing component")
        } catch RecipeProvisioningError.verbFailed(let verb, _) {
            XCTAssertEqual(verb, "openal")
        }
        XCTAssertTrue(store.records(bottleKey: ProgramRunLogStore.bottleKey(for: prefix)).isEmpty)
    }
}

extension RuntimeRecoveryTests {
    @MainActor
    func testAutomaticGraphicsRetryRunsOnDifferentBackendExactlyOnce() async throws {
        let testEngine = LocalPathEngine(identifier: WineEngineCatalog.modernIdentifier, displayName: "Test",
                                         libraryRoot: engine.libraryRoot)
        let version = testEngine.libraryRoot.appending(path: "WhiskyWineVersion.plist")
        try PropertyListEncoder().encode(EngineVersionInfo()).write(to: version)
        try files.createDirectory(at: testEngine.wineBinary.deletingLastPathComponent(),
                                  withIntermediateDirectories: true)
        for dll in ["d3d11.dll", "dxgi.dll"] {
            try writeDLL(dll, at: engine.dxvkFolder.appending(path: "x64/" + dll))
        }
        let script = """
        #!/bin/sh
        if [ "$1" = winecfg ]; then
            mkdir -p "$WINEPREFIX/drive_c/windows"
            touch "$WINEPREFIX/.update-timestamp" "$WINEPREFIX/initializing"
        fi
        if [ "$1" = -w ]; then
            rm -f "$WINEPREFIX/initializing"
        fi
        if [ "$1" = start ]; then
            if [ -f "$WINEPREFIX/initializing" ]; then exit 34; fi
            case "$WINEDLLOVERRIDES" in *winemac.drv=d*) exit 33 ;; esac
            echo "$*" >> "$WINEPREFIX/attempts"
            if [ -f "$WINEPREFIX/drive_c/windows/system32/d3d11.dll" ]; then
                echo 'graphics initialized'
                exit 0
            fi
            echo 'Failed to create D3D11 device' >&2
            exit 25
        fi
        exit 0
        """
        for executable in [testEngine.wineBinary, testEngine.wineserverBinary] {
            try Data(script.utf8).write(to: executable)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        let previous = WineEngineRegistry.shared.current
        WineEngineRegistry.shared.setCurrent(testEngine, persist: false)
        defer { WineEngineRegistry.shared.setCurrent(previous, persist: false) }
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let url = prefix.appending(path: "AutoTest.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let program = Program(url: url, bottle: bottle)
        let recipe = Recipe(id: "test.auto", title: "Test", dxVersion: .d3d11, minMacOS: "14.0",
                            renderer: .wined3d, compatibility: .gold)
        let store = ProgramRunLogStore.shared
        defer { store.clearBottle(bottle) }
        let result = try await program.launchWithProgress(recipe: recipe)
        XCTAssertEqual(result, 0)
        let runs = store.allRuns(for: bottle)
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(Set(runs.compactMap(\.exitCode)), [0, 25])
        XCTAssertEqual(Set(runs.compactMap { $0.runtime?.renderer }), [.dxvk, .wined3d])
        let success = try XCTUnwrap(runs.first { $0.exitCode == 0 })
        XCTAssertNotEqual(success.choiceSource, .manual)
        XCTAssertEqual(success.verificationScope, .unverified)
        XCTAssertEqual(ProgramLaunchCoordinator.shared.phase, .idle)
        XCTAssertTrue(store.readLogText(for: success).contains("WineD3D → DXVK"))
        XCTAssertNil(program.settings.engineID)
        XCTAssertNil(program.settings.recipeID)
        XCTAssertFalse(ProgramLaunchCoordinator.shared.isLaunching(programURL: url))
        let another = prefix.appending(path: "Manual.exe")
        try files.copyItem(at: url, to: another)
        let manual = Program(url: another, bottle: bottle)
        manual.settings.automaticCompatibility = false
        let disabled = try await manual.launchAndWait(recipe: recipe)
        XCTAssertEqual(store.allRuns(for: bottle).count, 3)
        XCTAssertEqual(disabled, 25)
        let attempts = try String(contentsOf: prefix.appending(path: "attempts"), encoding: .utf8)
        XCTAssertEqual(attempts.split(separator: "\n").map { $0.contains(" /b /unix ") }, [true, true, false])
    }
}

extension RuntimeRecoveryTests {
    @MainActor
    func testDX12FailureRecoversOnlyForAutomaticDualModeGames() throws {
        let attempt = GameLaunchAttempt(actions: [])
        attempt.finish(output: "DirectX 12 is not supported on your system. Try running without the -dx12 argument.",
                       code: 1, seconds: 4, signal: nil, presentationFailed: false)
        XCTAssertEqual(attempt.failure?.graphicsAPI, .d3d12)
        XCTAssertEqual(attempt.failure?.hint, .graphics)
        let url = prefix.appending(path: "Title.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        try files.createDirectory(at: prefix.appending(path: "Title_Data"), withIntermediateDirectories: true)
        try writeDLL("d3d12.dll d3d11.dll", at: prefix.appending(path: "UnityPlayer.dll"))
        let profile = try XCTUnwrap(PEImportScanner.gameProfile(at: url))
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let options = ProgramSettings()
        let program = AutomaticGameLaunch(requirements: GameRequirements(executable: url, profile: profile),
                                          bottle: bottle, settings: options, recipe: nil, arguments: [])
        func selection(_ pinned: Bool) -> LaunchEnginePolicy.AppliedLaunch {
            let choice = LaunchEnginePolicy.Decision(engineID: engine.identifier, reason: "", importProfile: profile,
                                                      recipeRenderer: nil, bottlePinned: pinned)
            return .init(decision: choice, engine: engine)
        }
        XCTAssertNil(program.dx11Argument(selection(true)))
        let flag = try XCTUnwrap(program.dx11Argument(selection(false)))
        let route = RuntimeRoute.resolve(engine: engine, decision: nil, renderer: .dxvk, api: .d3d11)
        let snapshot = RuntimeSnapshot(url: url, engine: engine, recipe: nil, route: route, settings: options,
                                       bottle: bottle.settingsSnapshot, args: [flag], frameLimit: nil, frameQueue: nil)
        func recovered(_ options: ProgramSettings) -> [String] {
            snapshot.recoveredArguments(for: url, settings: options, bottle: bottle.settingsSnapshot)
        }
        XCTAssertEqual(recovered(options), ["-force-d3d11"])
        var custom = options
        custom.arguments = "-force-d3d12"
        XCTAssertEqual(recovered(custom), [])
        custom = options
        custom.automaticCompatibility = false
        XCTAssertEqual(recovered(custom), [])
        try writeDLL("d3d12.dll", at: prefix.appending(path: "UnityPlayer.dll"))
        XCTAssertEqual(recovered(options), [])
    }
}

extension RuntimeRecoveryTests {
    @MainActor
    func testDynamicDX11ImportExposesAcceleratedFallbackWithoutForcingMixedAPIs() throws {
        let version = engine.libraryRoot.appending(path: "WhiskyWineVersion.plist")
        try PropertyListEncoder().encode(EngineVersionInfo()).write(to: version)
        try files.createDirectory(at: engine.wineBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("wine".utf8).write(to: engine.wineBinary)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.wineBinary.path)
        for name in ["d3d11.dll", "dxgi.dll"] {
            try writeDLL(name, at: engine.dxvkFolder.appending(path: "x64/" + name))
        }
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let url = prefix.appending(path: "Game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let settings = ProgramSettings()
        func choices(_ apis: Set<GraphicsAPI>) -> [CompatibilityOption] {
            let profile = PEImportProfile(architecture: .x64, importedDLLs: [], delayLoadedDLLs: [],
                                          graphicsAPIs: apis, origins: ["d3d11.dll": .stringFallback])
            XCTAssertNil(profile.requiredGraphicsAPI)
            let decision = LaunchEnginePolicy.Decision(engineID: engine.identifier, reason: "test",
                                                      importProfile: profile, recipeRenderer: nil, bottlePinned: false)
            let planner = CompatibilityPlanner(url: url, bottle: bottle.settings, settings: settings,
                                               recipe: nil, arguments: [], decision: decision)
            return planner.ranked(engines: [engine], history: [])
        }
        XCTAssertEqual(choices([.d3d11]).first?.renderer, .dxvk)
        XCTAssertFalse(choices([.d3d11, .d3d12]).contains { $0.renderer == .dxvk })
        let route = RuntimeRoute.resolve(engine: engine, decision: nil, renderer: .d3dmetal, api: nil)
        let snapshot = RuntimeSnapshot(url: url, engine: engine, recipe: nil, route: route, settings: settings,
                                       bottle: bottle.settings, args: [], frameLimit: nil, frameQueue: nil)
        let runtime = LaunchRuntime(engine: engine, renderer: .d3dmetal, recipe: nil, snapshot: snapshot)
        let capture = try ProgramRunLogStore.prepareRunCapture(programURL: url, bottle: bottle, runtime: runtime)
        try capture.fileHandle.close()
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }
        var record = capture.record
        record.status = .finished
        record.exitCode = 0
        record.choiceSource = .detected
        record.runtimeConfirmed = true
        record.observation = RuntimeObservation()
        record.observation?.stableGameWindow = true
        XCTAssertFalse(record.hasComparableBackend)
        XCTAssertEqual(record.verificationScope, .unverified)
        record.observation?.graphics = .d3dmetal
        XCTAssertTrue(record.hasComparableBackend)
        XCTAssertEqual(record.verificationScope, .launched)
        record.status = .failed
        record.runtimeConfirmed = false
        record.observation = RuntimeObservation("LogD3D12RHI: Error: Present failed DXGI_ERROR_DEVICE_REMOVED")
        record.observation?.graphics = .d3dmetal
        XCTAssertFalse(record.requiresDX11Recovery)
        record.observation?.stableGameWindow = true
        XCTAssertTrue(record.requiresDX11Recovery)
        record.choiceSource = .manual
        XCTAssertFalse(record.requiresDX11Recovery)
        record.choiceSource = .detected
        record.observation?.mappedBackends = [.dxvk, .d3dmetal]
        XCTAssertFalse(record.requiresDX11Recovery)
        record.observation?.mappedBackends = [.d3dmetal]
        record.exitCode = 137
        XCTAssertFalse(record.requiresDX11Recovery)
    }
}
