//
//  FileManagerDLLTests.swift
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

final class FileManagerDLLTests: XCTestCase {
    private var workDir: URL!

    override func setUp() {
        super.setUp()
        workDir = FileManager.default.temporaryDirectory
            .appending(path: "dll-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: workDir)
        super.tearDown()
    }

    private func makeDirectory(_ name: String) throws -> URL {
        let url = workDir.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    func testOriginalSnapshotSurvivesEngineUpgradeAndRestores() throws {
        let system32 = try makeDirectory("system32")
        let dxvk1 = try makeDirectory("dxvk1")
        let dxvk2 = try makeDirectory("dxvk2")
        let active = system32.appending(path: "d3d11.dll")
        let backup = active.appendingPathExtension("orig")

        try write("wine-original", to: active)
        try write("dxvk-v1", to: dxvk1.appending(path: "d3d11.dll"))
        try write("dxvk-v2", to: dxvk2.appending(path: "d3d11.dll"))

        try FileManager.default.replaceDLLs(in: system32, withContentsIn: dxvk1, makeOriginalCopy: true)
        XCTAssertEqual(try read(active), "dxvk-v1")
        XCTAssertEqual(try read(backup), "wine-original")

        // Installing a newer DXVK must not overwrite the pristine Wine
        // DLL with the previous DXVK version.
        try FileManager.default.replaceDLLs(in: system32, withContentsIn: dxvk2, makeOriginalCopy: true)
        XCTAssertEqual(try read(active), "dxvk-v2")
        XCTAssertEqual(try read(backup), "wine-original")

        let restored = try FileManager.default.restoreDLLs(in: system32)
        XCTAssertEqual(restored, 1)
        XCTAssertEqual(try read(active), "wine-original")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testRestoreIsNoOpWithoutSnapshots() throws {
        let system32 = try makeDirectory("system32")
        XCTAssertEqual(try FileManager.default.restoreDLLs(in: system32), 0)
    }
}

final class RuntimeRecoveryTests: XCTestCase {
    private let files = FileManager.default
    private var root: URL!
    private var prefix: URL!
    private var engine: LocalPathEngine!

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appending(path: UUID().uuidString)
        prefix = root.appending(path: "prefix")
        engine = LocalPathEngine(identifier: "fixture", displayName: "Fixture",
                                 libraryRoot: root.appending(path: "engine"))
        let system = prefix.appending(path: "drive_c/windows/system32")
        try files.createDirectory(at: system, withIntermediateDirectories: true)
        try files.createDirectory(at: engine.dxvkFolder.appending(path: "x64"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: root)
    }

    private func writeDLL(_ label: String, at url: URL, arch: String = "x64") throws {
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: arch == "x32" ? 0x10b : 0x20b,
                                                   to: url, dll: true)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(label.utf8))
    }

    func testD3D12NeverUsesDXVKAloneAndSharesCompatibleDXGI() throws {
        let folder = engine.vkd3dFolder.appending(path: "x64")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let deployment = RendererDeployment(prefix: prefix)
        func select(_ requested: RecipeRenderer?, _ dxvk: Bool) -> RecipeRenderer? {
            LaunchRuntime.renderer(requested: requested, engine: engine, dxvkDefault: dxvk,
                                   detected: .d3dmetal, api: .d3d12)
        }
        for requested: RecipeRenderer? in [nil, .d3dmetal, .vkd3d] {
            XCTAssertNil(select(requested, true))
        }
        for name in ["d3d12.dll", "d3d12core.dll"] {
            try writeDLL(name, at: folder.appending(path: name))
        }
        XCTAssertThrowsError(try deployment.activate(renderer: .vkd3d, engine: engine))
        let dxgi = engine.dxvkFolder.appending(path: "x64/dxgi.dll")
        try writeDLL("provider", at: dxgi)
        for dxvk in [true, false] {
            for requested: RecipeRenderer? in [nil, .d3dmetal, .vkd3d] {
                XCTAssertEqual(select(requested, dxvk), .vkd3d)
            }
        }
        for cpu: Architecture in [.x32, .arm64, .arm64EC, .arm64X] {
            XCTAssertNil(LaunchRuntime.renderer(requested: nil, engine: engine, dxvkDefault: true,
                                                 detected: .d3dmetal, api: .d3d12, architecture: cpu))
            XCTAssertThrowsError(try deployment.activate(renderer: .vkd3d, engine: engine, architecture: cpu))
        }
        try deployment.activate(renderer: .vkd3d, engine: engine).close()
        let staged = prefix.appending(path: "drive_c/windows/system32/dxgi.dll")
        XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: dxgi))
        try writeDLL("wrong CPU", at: folder.appending(path: "d3d12core.dll"), arch: "x32")
        XCTAssertFalse(engine.supportsVKD3D)
        XCTAssertThrowsError(try deployment.activate(renderer: .vkd3d, engine: engine))
        XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: dxgi))
    }

    func testFixedEngineSelectionMatrix() throws {
        for kind in ["vkd3d", "empty", "builtin", "metal"] {
            let base = root.appending(path: kind)
            let engine = LocalPathEngine(identifier: kind, displayName: kind, libraryRoot: base)
            func fixture(_ relative: String) throws {
                let file = base.appending(path: relative)
                try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try writeDLL(kind, at: file)
            }
            if kind != "empty" {
                try fixture("DXVK/x64/d3d11.dll")
                try fixture("DXVK/x64/dxgi.dll")
            }
            switch kind {
            case "vkd3d":
                try fixture("VKD3D/x64/d3d12.dll")
                try fixture("VKD3D/x64/d3d12core.dll")
            case "builtin":
                try fixture("Wine/lib/wine/x86_64-windows/d3d12.dll")
                try fixture("Wine/lib/wine/x86_64-windows/dxgi.dll")
            case "metal":
                try fixture("Wine/lib/external/D3DMetal.framework/D3DMetal")
                try fixture("Wine/lib/wine/x86_64-unix/d3d11.so")
                try fixture("Wine/lib/wine/x86_64-unix/d3d12.so")
            default: break
            }
            for api: GraphicsAPI in [.d3d11, .d3d12, .unknown] {
                let dll = api.rawValue + ".dll"
                let profile = PEImportProfile(architecture: .x64, importedDLLs: [dll], delayLoadedDLLs: [],
                                              graphicsAPIs: api == .unknown ? [] : [api], origins: [dll: .importTable])
                for dxvk in [false, true] {
                    for withRecipe in [false, true] where api != .unknown || !withRecipe {
                        let recipe = withRecipe ? Recipe(id: "test", title: "Test",
                            dxVersion: api == .d3d11 ? .d3d11 : .d3d12, minMacOS: "14.0",
                            renderer: .d3dmetal, compatibility: .gold) : nil
                        let mode = LaunchEnginePolicy.graphicsAPI(profile: profile, recipe: recipe, arguments: [])
                        func select(allow: Bool = false) throws -> RecipeRenderer? {
                            try LaunchRuntime.plannedRenderer(requested: recipe?.renderer, engine: engine,
                                                              dxvkDefault: dxvk, graphics: (profile, mode),
                                                              allowEngineDefault: allow)
                        }
                        if api == .d3d12 && kind == "empty" {
                            XCTAssertThrowsError(try select()) { XCTAssertEqual(($0 as NSError).code, 3) }
                            XCTAssertNil(try select(allow: true))
                        } else if api != .unknown && kind == "metal" {
                            XCTAssertEqual(try select(), .d3dmetal)
                        } else if api == .d3d12 {
                            XCTAssertEqual(try select(), kind == "vkd3d" ? .vkd3d : nil)
                        } else {
                            XCTAssertEqual(try select(), kind != "empty" && (withRecipe || dxvk) ? .dxvk : nil)
                        }
                    }
                }
            }
        }
    }

    func testArchitectureRoutesDoNotConflateMullionWithDXMT() {
        let fex = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: false, api: .d3d12)
        XCTAssertEqual(fex.api, .d3d12)
        XCTAssertEqual(fex.translator, .fex)
        XCTAssertEqual(fex.wine, .aarch64)
        XCTAssertEqual(fex.graphics, .mullion)
        XCTAssertTrue(fex.graphics.supportedAPIs.contains(.d3d12))
        XCTAssertFalse(GraphicsBackend.dxmt.supportedAPIs.contains(.d3d12))
        for major in [16, 17] {
            let d3d9 = RuntimeRoute.trial(program: .x32, backend: .dxmt, crossArchitecture: false,
                                         api: .d3d9, metalSharpMajor: major)
            XCTAssertEqual(d3d9.fallback == nil, major >= 17)
        }
        let cross = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: true)
        XCTAssertEqual(cross.graphics, fex.graphics)
        XCTAssertEqual(cross.translator, .crossArchitecture)
        let arm = RuntimeRoute.trial(program: .arm64, backend: .dxvk, crossArchitecture: false)
        XCTAssertEqual(arm.translator, .native)
        XCTAssertTrue(RuntimeRoute.architectures(of: URL(fileURLWithPath: "/usr/bin/true")).contains(RuntimeRoute.host))
    }

    func testRuntimeSnapshotTracksGameRecipeComponentsAndSettings() throws {
        let url = prefix.appending(path: "game.exe")
        let dll = engine.dxvkFolder.appending(path: "x64/d3d11.dll")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        try writeDLL("DXVK_SHADER_CACHE_PATH", at: dll)
        let recipe = Recipe(id: "demo", title: "Game", dxVersion: .d3d11, minMacOS: "14.0",
                            renderer: .dxvk, compatibility: .gold)
        let updated = Recipe(id: "demo", title: "Game", dxVersion: .d3d11, minMacOS: "14.0",
                             renderer: .dxvk, env: ["CHANGED": "1"], compatibility: .gold)
        let decision = LaunchEnginePolicy.decide(executable: url, recipe: recipe, bottleDXVKEnabled: true)
        let route = RuntimeRoute.resolve(engine: engine, decision: decision, renderer: .dxvk, api: .d3d11)
        var options = ProgramSettings()
        let bottle = BottleSettings()
        func make() -> RuntimeSnapshot {
            RuntimeSnapshot(url: url, engine: engine, recipe: recipe, route: route, settings: options,
                            bottle: bottle, args: [], frameLimit: nil, frameQueue: 0)
        }
        let original = make()
        XCTAssertTrue(original.shaderCache)
        XCTAssertTrue(original.matchesFiles(url: url, engine: engine, recipe: recipe))
        XCTAssertFalse(original.matchesFiles(url: url, engine: engine, recipe: updated))
        XCTAssertEqual(make().cacheID, original.cacheID)
        options.lastLaunchedAt = Date()
        XCTAssertTrue(original.matchesSettings(options, url: url, bottle: bottle, arguments: []))
        options.dxvkFrameQueueLimit = 2
        XCTAssertFalse(original.matchesSettings(options, url: url, bottle: bottle, arguments: []))
        try writeDLL("DXVK_SHADER_CACHE_PATH", at: url)
        XCTAssertFalse(original.matchesFiles(url: url, engine: engine, recipe: recipe))
        let changed = make()
        XCTAssertNotEqual(original.cacheID, changed.cacheID)
        try writeDLL("changed component", at: dll)
        XCTAssertFalse(changed.matchesFiles(url: url, engine: engine, recipe: recipe))
        XCTAssertNotEqual(changed.cacheID, make().cacheID)
        XCTAssertFalse(make().shaderCache)
    }

    @MainActor
    func testVerificationSeparatesExitAndFrameSourcesAcrossSavedRecords() throws {
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let url = prefix.appending(path: "game.exe")
        let store = ProgramRunLogStore.shared
        defer { store.clearBottle(bottle) }
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let version = engine.libraryRoot.appending(path: "WhiskyWineVersion.plist")
        try PropertyListEncoder().encode(EngineVersionInfo()).write(to: version)
        try writeDLL("dxvk", at: engine.dxvkFolder.appending(path: "x64/d3d11.dll"))
        let route = RuntimeRoute.resolve(engine: engine, decision: nil, renderer: .dxvk, api: .d3d11)
        let snapshot = RuntimeSnapshot(url: url, engine: engine, recipe: nil, route: route, settings: nil,
                                       bottle: bottle.settingsSnapshot, args: [], frameLimit: 30, frameQueue: 0)
        let runtime = LaunchRuntime(engine: engine, renderer: .dxvk, recipe: nil, snapshot: snapshot)
        let capture = try ProgramRunLogStore.prepareRunCapture(programURL: url, bottle: bottle, runtime: runtime)
        defer { try? capture.fileHandle.close() }
        var record = capture.record
        XCTAssertEqual(record.verificationScope, .unverified)
        record.status = .finished
        record.exitCode = 0
        record.runtimeConfirmed = true
        XCTAssertEqual(record.verificationScope, .launched)
        let stats = try XCTUnwrap(FrameTimeParser.stats(Array(repeating: 15, count: 100)))
        record.frameStats = stats
        XCTAssertEqual(record.verificationScope, .programFrames)
        record.metalFrameTrace = .init(traceRun: 1, processID: 88, processName: "Wine", layerID: 1, stats: stats)
        let saved = try JSONDecoder().decode(ProgramRunRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(saved.verificationScope, .displayFrames)
        XCTAssertEqual(saved.runtime?.snapshot, snapshot)
        var measured = stats
        measured.source = "program"
        measured.p99Milliseconds = 18
        measured.measuredSeconds = 1.5
        measured.targetFPS = 60
        measured.overBudgetCount = 0
        record.frameStats = measured
        var other = record
        other.id = UUID()
        XCTAssertEqual(record.comparableFrames(with: other, display: false)?.count, 2)
        XCTAssertNil(record.comparableFrames(with: other, display: true))
        other.frameStats?.targetFPS = 30
        XCTAssertNil(record.comparableFrames(with: other, display: false))
        other.frameStats = measured
        other.exitCode = 1
        XCTAssertNil(record.comparableFrames(with: other, display: false))
        record.exitCode = 5
        XCTAssertEqual(record.verificationScope, .failed)
        record.runtime = LaunchRuntime(engine: engine, renderer: .dxvk, recipe: nil)
        XCTAssertEqual(record.verificationScope, .unverified)
    }

    func testObservedModulesRequireOutputEvidence() {
        XCTAssertNil(RuntimeObservation("Configured renderer: dxvk\nFEX requested\n"))
        let output = "module=libarm64ecfex.dll path=C:\\windows\\libarm64ecfex.dll\ninfo:  DXVK: v2.7"
        XCTAssertEqual(RuntimeObservation(output)?.translator, .fex)
        XCTAssertEqual(RuntimeObservation(output)?.graphics, .dxvk)
        let dll = RuntimeObservation("module=d3d11.dll path=C:\\windows\\system32\\d3d11.dll")
        XCTAssertEqual(dll?.modules, ["d3d11.dll"])
        XCTAssertNil(dll?.graphics)
        let mixed = "info:  vkd3d-proton: v3.0\ninfo:  DXVK: v2.7"
        XCTAssertEqual(RuntimeObservation(mixed)?.graphics, .vkd3d)
    }

    func testArmEngineRequiresATranslatorForIntelGuests() throws {
        let modules = engine.libraryRoot.appending(path: "Wine/lib/wine")
        try files.createDirectory(at: modules.appending(path: "aarch64-unix"), withIntermediateDirectories: true)
        XCTAssertFalse(engine.requiresRosetta)
        XCTAssertTrue(engine.supportsProgram(.arm64))
        XCTAssertFalse(engine.supportsProgram(.x64))
        let guest = modules.appending(path: "aarch64-windows")
        try files.createDirectory(at: guest, withIntermediateDirectories: true)
        try writeDLL("fex", at: guest.appending(path: "libarm64ecfex.dll"))
        XCTAssertTrue(engine.supportsProgram(.x64))
        XCTAssertFalse(engine.supportsProgram(.x32))
    }

    func testRendererValidationRetryRepairAndRemoval() throws {
        let deploy = RendererDeployment(prefix: prefix)
        let source = engine.dxvkFolder.appending(path: "x64")
        let target = prefix.appending(path: "drive_c/windows/system32")
        try Data("wine".utf8).write(to: target.appending(path: "dxgi.dll"))
        try writeDLL("dxgi", at: source.appending(path: "dxgi.dll"))
        XCTAssertThrowsError(try deploy.activate(renderer: .dxvk, engine: engine))
        XCTAssertFalse(files.fileExists(atPath: prefix.appending(path: ".macbottle-renderer.json").path))
        try writeDLL("d3d11", at: source.appending(path: "d3d11.dll"))
        let first = try deploy.activate(renderer: .dxvk, engine: engine)
        let second = try deploy.activate(renderer: .dxvk, engine: engine)
        XCTAssertThrowsError(try deploy.activate(renderer: .wined3d, engine: engine))
        try first.close()
        try second.close()
        try files.removeItem(at: target.appending(path: "d3d11.dll"))
        try deploy.activate(renderer: .dxvk, engine: engine).close()
        let expected = try Data(contentsOf: source.appending(path: "d3d11.dll"))
        XCTAssertEqual(try Data(contentsOf: target.appending(path: "d3d11.dll")), expected)
        try deploy.activate(renderer: .wined3d, engine: engine).close()
        XCTAssertEqual(try Data(contentsOf: target.appending(path: "dxgi.dll")), Data("wine".utf8))
        XCTAssertFalse(files.fileExists(atPath: target.appending(path: "d3d11.dll").path))
    }

    func testFailedArchitectureSwitchPreservesWorkingPayload() throws {
        let deploy = RendererDeployment(prefix: prefix)
        for dll in ["dxgi.dll", "d3d11.dll"] {
            try writeDLL("old", at: engine.dxvkFolder.appending(path: "x64/" + dll))
        }
        try deploy.activate(renderer: .dxvk, engine: engine).close()
        for arch in ["x32", "x64"] {
            let folder = engine.dxmtFolder.appending(path: arch)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            for dll in ["dxgi.dll", "d3d11.dll"] {
                try writeDLL("new", at: folder.appending(path: dll), arch: arch)
            }
        }
        XCTAssertThrowsError(try deploy.activate(renderer: .dxmt, engine: engine, architecture: .x32))
        let active = prefix.appending(path: "drive_c/windows/system32/d3d11.dll")
        let expected = try Data(contentsOf: engine.dxvkFolder.appending(path: "x64/d3d11.dll"))
        XCTAssertEqual(try Data(contentsOf: active), expected)
        try deploy.activate(renderer: .dxvk, engine: engine).close()
    }

    func testBuiltinDXGIAndCorruptPayload() throws {
        let deploy = RendererDeployment(prefix: prefix)
        let source = engine.dxvkFolder.appending(path: "x64/d3d11.dll")
        let builtin = engine.libraryRoot.appending(path: "Wine/lib/wine/x86_64-windows/dxgi.dll")
        try files.createDirectory(at: builtin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeDLL("builtin DXGI", at: builtin)
        try Data("truncated".utf8).write(to: source)
        XCTAssertThrowsError(try deploy.activate(renderer: .dxvk, engine: engine))
        try writeDLL("wrong bitness", at: source, arch: "x32")
        XCTAssertThrowsError(try deploy.activate(renderer: .dxvk, engine: engine))
        try writeDLL("legacy DXVK", at: source)
        try deploy.activate(renderer: .dxvk, engine: engine).close()
        XCTAssertFalse(files.fileExists(atPath: prefix.appending(path: "drive_c/windows/system32/dxgi.dll").path))
    }

    func testInterruptedDeploymentRecoversBeforeAnotherLaunch() throws {
        let journal = prefix.appending(path: ".macbottle-renderer-pending")
        try files.createDirectory(at: journal, withIntermediateDirectories: false)
        let path = "drive_c/windows/system32/dxgi.dll"
        try JSONEncoder().encode([path]).write(to: journal.appending(path: "paths.json"))
        try Data("original".utf8).write(to: journal.appending(path: "0"))
        try Data("partial".utf8).write(to: prefix.appending(path: path))
        try RendererDeployment(prefix: prefix).activate(renderer: nil, engine: engine).close()
        XCTAssertEqual(try Data(contentsOf: prefix.appending(path: path)), Data("original".utf8))
        XCTAssertFalse(files.fileExists(atPath: journal.path))
    }

    @MainActor
    func testSameFilenameSeparatesGameSettingsAndMigratesLegacy() throws {
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let folder = prefix.appending(path: "Program Settings")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var legacy = ProgramSettings()
        legacy.arguments = "--from-old-version"
        try legacy.encode(to: folder.appending(path: "game.exe.plist"))
        let first = Program(url: prefix.appending(path: "drive_c/A/game.exe"), bottle: bottle)
        let second = Program(url: prefix.appending(path: "drive_c/B/game.exe"), bottle: bottle)
        first.settings.engineID = "engine-a"
        XCTAssertNotEqual(first.settingsURL, second.settingsURL)
        XCTAssertNil(second.settings.engineID)
        XCTAssertEqual(second.settings.arguments, "--from-old-version")
        XCTAssertEqual(Program(url: first.url, bottle: bottle).settings.engineID, "engine-a")
    }

    @MainActor
    func testOnlyConfirmedSuccessfulBuildCanBeReplayed() throws {
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let program = Program(url: prefix.appending(path: "game.exe"), bottle: bottle)
        let store = ProgramRunLogStore.shared
        defer { store.clearBottle(bottle) }
        try files.createDirectory(at: engine.libraryRoot, withIntermediateDirectories: true)
        let versionFile = engine.libraryRoot.appending(path: "WhiskyWineVersion.plist")
        try PropertyListEncoder().encode(EngineVersionInfo()).write(to: versionFile)
        let runtime = LaunchRuntime(engine: engine, renderer: .wined3d, recipe: nil)
        XCTAssertTrue(runtime.matches(engine: engine))
        for (exit, confirmed) in [(0, false), (21, true), (0, true), (19, true)] {
            let capture = try ProgramRunLogStore.prepareRunCapture(programURL: program.url, bottle: bottle,
                                                                   runtime: runtime)
            try capture.fileHandle.close()
            store.adoptPreparedCapture(capture)
            store.finishRun(runID: capture.record.id, exitCode: Int32(exit), confirmed: confirmed)
            if exit == 21 { XCTAssertNil(store.lastSuccessfulRuntime(for: program)) }
        }
        XCTAssertEqual(store.lastSuccessfulRuntime(for: program), runtime)
        try files.removeItem(at: versionFile)
        XCTAssertFalse(runtime.matches(engine: engine))
    }

    @MainActor
    func testLibraryLaunchCombinesProgramSettingsAndRecipeOnce() async throws {
        let bin = engine.wineBinary.deletingLastPathComponent()
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        if [ "$1" = start ] || [ "$1" = custom.exe ]; then
            echo "$*|$PROGRAM_ARG|$SHARED_ARG" >> "$WINEPREFIX/received"
        fi
        exit 0
        """
        for binary in [engine.wineBinary, engine.wineserverBinary] {
            try Data(script.utf8).write(to: binary)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        }
        let old = WineEngineRegistry.shared.current
        let local = LocalPathEngine(identifier: WineEngineCatalog.modernIdentifier, displayName: "Test",
                                    libraryRoot: engine.libraryRoot)
        WineEngineRegistry.shared.setCurrent(local, persist: false)
        defer { WineEngineRegistry.shared.setCurrent(old, persist: false) }
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }
        let program = Program(url: prefix.appending(path: "game.exe"), bottle: bottle)
        program.settings.arguments = "--test-mode"
        program.settings.environment = ["PROGRAM_ARG": "ok", "SHARED_ARG": "program"]
        let recipe = Recipe(id: "generic.launch", title: "Launch", dxVersion: .d3d9, minMacOS: "14.0",
                            renderer: .wined3d, env: ["SHARED_ARG": "recipe"], compatibility: .gold)
        try await program.launchWithProgress(recipe: recipe)
        let output = try String(contentsOf: prefix.appending(path: "received"), encoding: .utf8)
        XCTAssertTrue(output.contains("--test-mode|ok|recipe"))
        XCTAssertEqual(output.split(separator: "\n").count, 1)
        XCTAssertEqual(ProgramRunLogStore.shared.allRuns(for: bottle).first?.runtime?.recipe, recipe)
        XCTAssertNil(program.settings.recipeID)
        program.settings.launchMode = .command
        program.settings.launchCommand = "custom.exe --with-command"
        let status = try await program.launchAndWait(extraArguments: ["--forwarded"], recipe: recipe)
        XCTAssertEqual(status, 0)
        let lines = try String(contentsOf: prefix.appending(path: "received"), encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.last, "custom.exe --with-command --forwarded|ok|recipe")
    }

    @MainActor
    func testTargetExecutesOnceOnColdSuccessAndFailure() async throws {
        let bin = engine.wineBinary.deletingLastPathComponent()
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        if [ "$1" = start ]; then
            echo run >> "$WINEPREFIX/count"
            exit "$RESULT"
        fi
        exit 0
        """
        for executable in [engine.wineBinary, engine.wineserverBinary] {
            try Data(script.utf8).write(to: executable)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        let old = WineEngineRegistry.shared.current
        WineEngineRegistry.shared.setCurrent(engine, persist: false)
        defer { WineEngineRegistry.shared.setCurrent(old, persist: false) }
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let store = ProgramRunLogStore.shared
        defer { store.clearBottle(bottle) }
        for code in [0, 23] {
            let exit = try await Wine.runProgram(at: prefix.appending(path: "setup.exe"), bottle: bottle,
                                      environment: ["RESULT": String(code)], applyDXVK: false,
                                      autoSelectEngine: false)
            XCTAssertEqual(exit, Int32(code))
            let runs = store.allRuns(for: bottle)
            XCTAssertEqual(runs.first?.runtimeConfirmed, false)
            XCTAssertEqual(runs.first?.exitCode, Int32(code))
            let counter = prefix.appending(path: "count")
            XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "run\n")
            try files.removeItem(at: counter)
        }
    }
}
