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
    let files = FileManager.default
    private var root: URL!
    var prefix: URL!
    var engine: LocalPathEngine!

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

    func writeDLL(_ label: String, at url: URL, arch: String = "x64") throws {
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

    @MainActor
    func testWarmServerMatchesClientSynchronization() {
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        for mode in [EnhancedSync.none, .esync, .msync] {
            bottle.settings.enhancedSync = mode
            let server = Wine.constructWineServerEnvironment(for: bottle, engine: engine)
            let client = Wine.constructWineEnvironment(for: bottle, engine: engine)
            for key in ["WINEMSYNC", "WINEESYNC"] {
                XCTAssertEqual(server[key], client[key])
            }
        }
        let server = Wine.constructWineServerEnvironment(for: bottle, environment: ["WINEMSYNC": "0"])
        XCTAssertEqual(server["WINEMSYNC"], "0")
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
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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
        XCTAssertEqual(record.verificationScope, .unverified)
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

    func testMappedModulesDistinguishMetalSharpBackends() {
        let fex = "lib/wine/aarch64-windows/libarm64ecfex.dll"
        let dxgi = "lib/dxvk/x86_64-windows/dxgi.dll"
        XCTAssertNil(RuntimeObservation(mappedFiles: [dxgi])?.graphics)
        let observed = RuntimeObservation(mappedFiles: [fex, "lib/mullion/aarch64-windows/d3d11.dll"])
        XCTAssertEqual(observed?.translator, .fex)
        XCTAssertEqual(observed?.graphics, .mullion)
        let vkd3d = RuntimeObservation(mappedFiles: [dxgi, "lib/vkd3d-proton/x86_64-windows/d3d12.dll"])
        XCTAssertEqual(vkd3d?.graphics, .vkd3d)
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
        let cache = RuntimeObservation("""
        info:  Cache: 265 shaders
        info:  Pipeline replay: built 11 of 12 dispatched from 13 recorded
        metalsharp: pipeline cache: /example/private
        """)
        let combined = RuntimeObservation(mappedFiles: ["lib/arm/libarm64ecfex.dll"])?.merging(cache)
        XCTAssertEqual(combined?.cacheMessages, ["cache: 265 shaders",
            "pipeline replay: built 11 of 12 dispatched from 13 recorded", "metalsharp: pipeline cache: …"])
    }

    func testRuntimeCacheObservationsShowRequestsAndLastPoolMilestone() {
        let log = """
        MacBottle ICB pool hits=64 commands=966656
        MacBottle ICB pool hits=128 commands=966656
        MacBottle ICB pool hits=bad
        """
        XCTAssertEqual(RuntimeObservation(log)?.cacheMessages, ["Mullion ICB pool hits ≥ 128"])
        XCTAssertEqual(RuntimeObservation("", requestedBytes: 4096)?.cacheMessages,
                       ["D3DMetal read-ahead requested = 4096 B"])
    }

    func testArmEngineRequiresATranslatorForIntelGuests() throws {
        let modules = engine.libraryRoot.appending(path: "Wine/lib/wine")
        try files.createDirectory(at: modules.appending(path: "aarch64-unix"), withIntermediateDirectories: true)
        let canRunEngine = RuntimeRoute.host == .aarch64
        XCTAssertEqual(engine.hostArchitecture, .aarch64)
        XCTAssertFalse(engine.requiresRosetta)
        XCTAssertEqual(engine.supportsProgram(.arm64), canRunEngine)
        XCTAssertFalse(engine.supportsProgram(.x64))
        XCTAssertFalse(engine.supportsProgram(.x32))
        let guest = modules.appending(path: "aarch64-windows")
        try files.createDirectory(at: guest, withIntermediateDirectories: true)
        try writeDLL("fex", at: guest.appending(path: "libarm64ecfex.dll"))
        XCTAssertEqual(engine.supportsProgram(.x64), canRunEngine)
        XCTAssertFalse(engine.supportsProgram(.x32))
        try writeDLL("wow64", at: guest.appending(path: "libwow64fex.dll"))
        XCTAssertEqual(engine.supportsProgram(.x32), canRunEngine)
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
        let version = engine.libraryRoot.appending(path: "WhiskyWineVersion.plist")
        try PropertyListEncoder().encode(EngineVersionInfo()).write(to: version)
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
        let run = try XCTUnwrap(ProgramRunLogStore.shared.allRuns(for: bottle).first)
        XCTAssertEqual(run.runtime?.recipe, recipe)
        XCTAssertEqual(run.choiceSource, .recipe)
        XCTAssertEqual(run.runtime?.renderer, .wined3d)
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

extension RuntimeRecoveryTests {
    @MainActor
    func testGraphicsCapabilitiesAndMinimumOSAreHardFilters() throws {
        try installFixture()
        let url = prefix.appending(path: "game.exe")
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let settings = ProgramSettings()
        func candidates(_ api: DXVersion, _ minimum: String = "14.0") -> [CompatibilityOption] {
            let recipe = Recipe(id: "generic.fixture", title: "Fixture", dxVersion: api, minMacOS: minimum,
                                renderer: .d3dmetal, compatibility: .gold)
            let planner = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: settings,
                                                    recipe: recipe, arguments: [])
            return planner.ranked(engines: [engine], history: [])
        }
        XCTAssertTrue(candidates(.d3d12).isEmpty)
        XCTAssertTrue(candidates(.d3d11, "999.0").isEmpty)
        XCTAssertEqual(candidates(.d3d11).first?.renderer, .dxvk)
        XCTAssertEqual(candidates(.d3d11).first?.source, .detected)
        let planner = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: settings,
                                                recipe: nil, arguments: [])
        XCTAssertEqual(planner.ranked(engines: [engine], history: []).first?.source, .standard)
    }

    @MainActor
    func testPresentationFailureInvalidatesZeroExit() async throws {
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let url = prefix.appending(path: "graphics.exe")
        let runtime = LaunchRuntime(engine: engine, renderer: .dxmt, recipe: nil)
        let store = ProgramRunLogStore.shared
        defer { store.clearBottle(bottle) }
        let capture = try ProgramRunLogStore.prepareRunCapture(programURL: url, bottle: bottle, runtime: runtime)
        store.adoptPreparedCapture(capture)
        let output = """
        err: Failed to create PSO of shaders: Fragment shader cannot be used with indirect command buffers
        E: D3D12Window::present(): can't close command list
        """
        try capture.fileHandle.write(contentsOf: Data((ProgramRunCapture.outputMarker + output).utf8))
        try capture.fileHandle.close()
        let mapped = RuntimeObservation(mappedFiles: ["lib/mullion/d3d12.dll"])
        let success = await ProgramRunFinalizer.finalize(runID: capture.record.id, capture: capture, programURL: url,
                                                         bottle: bottle, exitCode: 0, mapped: mapped)
        XCTAssertFalse(success)
        let run = try XCTUnwrap(store.allRuns(for: bottle).first)
        XCTAssertEqual(run.exitCode, 0)
        XCTAssertEqual(run.status, .failed)
        XCTAssertEqual(run.runtimeConfirmed, false)
        XCTAssertEqual(run.observation?.presentationFailed, true)
        XCTAssertEqual(run.crashDetected, false)
    }

    func testFailureHintsRequireSpecificLogEvidence() {
        XCTAssertEqual(LaunchFailureHint.diagnose(output: "Steam AppID 220, client pid 14", code: -1), .steam)
        XCTAssertEqual(LaunchFailureHint.diagnose(output: "err:module:import_dll", code: 53), .dependency)
        XCTAssertEqual(LaunchFailureHint.diagnose(output: "VK_ERROR_DEVICE_LOST", code: 1), .graphics)
        let failure = "err: Failed to create PSO of shaders"
        let icb = failure + ": Fragment shader cannot be used with indirect command buffers"
        XCTAssertEqual(LaunchFailureHint.diagnose(output: icb, code: 0), .indirectCommands)
        XCTAssertEqual(LaunchFailureHint.diagnose(output: failure, code: 1), .graphics)
        XCTAssertNil(RuntimeObservation(failure)?.presentationFailed)
        let compute = "Failed to create compute PSO of shader abc: "
            + "Compute function cannot be used with indirect command buffers"
        XCTAssertEqual(LaunchFailureHint.diagnose(output: compute, code: 1), .indirectCommands)
        for error in [compute, "Failed to create geometry PSO of shaders abc"] {
            let log = error + "\nD3D12Window::present(): can't close command list"
            XCTAssertEqual(RuntimeObservation(log)?.presentationFailed, true)
        }
        XCTAssertEqual(RuntimeObservation("D3D12::error(): device removed")?.presentationFailed, true)
        XCTAssertNil(RuntimeObservation("MacBottle Mullion ICB recovered compute")?.presentationFailed)
        XCTAssertEqual(LaunchFailureHint.diagnose(output: "Bad CPU type in executable", code: -1), .architecture)
        XCTAssertEqual(LaunchFailureHint.diagnose(output: "D3D11", code: 143), .interrupted)
        XCTAssertEqual(LaunchFailureHint.diagnose(output: "Configured renderer: DXVK", code: 1), .checkLog)
    }

    func installFixture() throws {
        let version = engine.libraryRoot.appending(path: "WhiskyWineVersion.plist")
        try PropertyListEncoder().encode(EngineVersionInfo()).write(to: version)
        try files.createDirectory(at: engine.wineBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("wine".utf8).write(to: engine.wineBinary)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.wineBinary.path)
        for name in ["d3d11.dll", "dxgi.dll"] {
            try writeDLL(name, at: engine.dxvkFolder.appending(path: "x64/" + name))
        }
    }

    @MainActor
    func testExactVerifiedChoiceVisualExclusionAndFailedRun() throws {
        try installFixture()
        let url = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let store = ProgramRunLogStore.shared
        defer { store.clearBottle(bottle) }
        let recipe = Recipe(id: "generic.fixture", title: "Fixture", dxVersion: .d3d11, minMacOS: "14.0",
                            renderer: .wined3d, compatibility: .gold)
        let settings = ProgramSettings()
        let planner = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: settings,
                                                recipe: recipe, arguments: [])
        let route = RuntimeRoute.resolve(engine: engine, decision: planner.decision, renderer: .dxvk, api: .d3d11)
        let snapshot = RuntimeSnapshot(url: url, engine: engine, recipe: recipe, route: route, settings: settings,
                                       bottle: bottle.settings, args: [], frameLimit: nil, frameQueue: 0)
        let runtime = LaunchRuntime(engine: engine, renderer: .dxvk, recipe: recipe, snapshot: snapshot)
        let capture = try ProgramRunLogStore.prepareRunCapture(programURL: url, bottle: bottle, runtime: runtime)
        try capture.fileHandle.close()
        store.adoptPreparedCapture(capture)
        store.finishRun(runID: capture.record.id, exitCode: 0, confirmed: true)
        func choices() -> [CompatibilityOption] {
            let runs = ProgramRunLogStore.history(url: url, bottle: bottle)
            return planner.ranked(engines: [engine, engine], history: runs)
        }
        let success = try XCTUnwrap(ProgramRunLogStore.history(url: url, bottle: bottle).first)
        XCTAssertEqual(choices().first?.source, .verified)
        XCTAssertEqual(choices().first?.renderer, .dxvk)
        XCTAssertEqual(choices().filter { $0.renderer == .dxvk }.count, 1)
        var failed = success
        failed.startedAt.addTimeInterval(1)
        failed.status = .failed
        failed.exitCode = 1
        XCTAssertEqual(planner.ranked(engines: [engine], history: [success, failed]).first?.source, .recipe)
        failed.exitCode = 143
        XCTAssertEqual(planner.ranked(engines: [engine], history: [success, failed]).first?.source, .verified)
        try store.setVisualIssue(true, for: success)
        XCTAssertFalse(choices().contains { $0.renderer == .dxvk })
        XCTAssertEqual(choices().first?.source, .recipe)
        try store.setVisualIssue(false, for: success)
        XCTAssertEqual(choices().first?.source, .verified)
        let changed = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: settings,
                                                recipe: recipe, arguments: ["-windowed"])
        XCTAssertEqual(changed.ranked(engines: [engine], history: [success]).first?.source, .recipe)
        try writeDLL("changed", at: engine.dxvkFolder.appending(path: "x64/d3d11.dll"))
        XCTAssertEqual(choices().first?.source, .recipe)
        try files.removeItem(at: engine.wineBinary)
        XCTAssertTrue(choices().isEmpty)
    }

    @MainActor
    func testMeasurementRequiresExactSystemChipBuildAndGameVersion() throws {
        try installFixture()
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let root = prefix.appending(path: "steamapps")
        let url = root.appending(path: "common/Example/game.exe")
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let manifest = #""AppState" { "appid" "1234" "installdir" "Example" "buildid" "123" }"#
        try Data(manifest.utf8).write(to: root.appending(path: "appmanifest_1234.acf"))
        let version = "Steam 123"
        let build = Wine.buildID(for: engine)
        let row = Recipe.Measurement(gameVersion: version, chip: RuntimeSnapshot.chipName,
                                     system: RuntimeSnapshot.systemVersion, engineBuild: build, renderer: .dxvk)
        let recipe = Recipe(id: "steam.1234", title: "Example", dxVersion: .d3d11, minMacOS: "14.0",
                            renderer: .wined3d, compatibility: .gold, measurements: [row])
        let data = try JSONEncoder().encode(recipe)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for field in ["", "chip", "system", "engineBuild", "gameVersion"] {
            var object = dict
            var rows = try XCTUnwrap(object["measurements"] as? [[String: String]])
            if !field.isEmpty { rows[0][field] = "other" }
            object["measurements"] = rows
            let decoded = try JSONDecoder().decode(Recipe.self, from: JSONSerialization.data(withJSONObject: object))
            let planner = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: ProgramSettings(),
                                                    recipe: decoded, arguments: [])
            let first = planner.ranked(engines: [engine], history: []).first
            XCTAssertEqual(first?.source, field.isEmpty ? .measured : .recipe)
            XCTAssertEqual(first?.renderer, field.isEmpty ? .dxvk : .wined3d)
        }
    }

    @MainActor
    func testExplicitEngineWinsAndStaleOverrideDoesNotExecute() throws {
        try installFixture()
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let old = WineEngineRegistry.shared.current
        WineEngineRegistry.shared.setCurrent(engine, persist: false)
        defer { WineEngineRegistry.shared.setCurrent(old, persist: false) }
        let url = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        bottle.settings.engineID = "unavailable"
        let pinned = try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: nil,
                                                    engineID: engine.identifier, replay: nil)
        XCTAssertEqual(pinned.decision.option?.source, .manual)
        XCTAssertThrowsError(try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: nil,
                                                            engineID: nil, replay: nil))
        let choices = CompatibilityOption.alternatives(url: url, bottle: bottle, recipe: nil,
                                                       settings: ProgramSettings())
        let option = try XCTUnwrap(choices.first { $0.engineID == engine.identifier && $0.renderer == .wined3d })
        let once = try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: nil,
                                                  engineID: nil, replay: nil, override: option)
        XCTAssertEqual(once.decision.option?.renderer, .wined3d)
        XCTAssertEqual(bottle.settings.engineID, "unavailable")
        try files.removeItem(at: engine.wineBinary)
        XCTAssertThrowsError(try LaunchEnginePolicy.resolve(program: url, bottle: bottle, recipe: nil,
                                                            engineID: nil, replay: nil, override: option))
    }
}

extension RuntimeRecoveryTests {
    func measuredRun(bottle: Bottle, url: URL, renderer: RecipeRenderer, milliseconds: Double,
                     target: Int = 60) throws -> ProgramRunRecord {
        let route = RuntimeRoute.resolve(engine: engine, decision: nil, renderer: renderer, api: nil)
        let snapshot = RuntimeSnapshot(url: url, engine: engine, recipe: nil, route: route, settings: ProgramSettings(),
                                       bottle: bottle.settingsSnapshot, args: [], frameLimit: nil, frameQueue: nil)
        let runtime = LaunchRuntime(engine: engine, renderer: renderer, recipe: nil, snapshot: snapshot)
        let capture = try ProgramRunLogStore.prepareRunCapture(programURL: url, bottle: bottle, runtime: runtime)
        try capture.fileHandle.close()
        var record = capture.record
        record.status = .finished
        record.exitCode = 0
        record.runtimeConfirmed = true
        let recorder = FrameTimeRecorder(targetFPS: target)
        let sample = "frame time: \(milliseconds) ms\n"
        recorder.append(Data(String(repeating: sample, count: 1_500).utf8), standardError: false)
        record.frameStats = try XCTUnwrap(recorder.finish())
        return record
    }

    @MainActor
    func testPerformanceSelectionRequiresRepeatedMatchingSamplesAndPrefersStability() throws {
        try installFixture()
        let url = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }
        let planner = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: ProgramSettings(),
                                                recipe: nil, arguments: [])
        func best(_ runs: [ProgramRunRecord]) throws -> CompatibilityOption {
            try XCTUnwrap(planner.ranked(engines: [engine], history: runs).first)
        }
        let fast = try measuredRun(bottle: bottle, url: url, renderer: .dxvk, milliseconds: 10)
        var second = fast
        second.id = UUID()
        let slow = try measuredRun(bottle: bottle, url: url, renderer: .wined3d, milliseconds: 25)
        var slower = slow
        slower.id = UUID()
        var third = slow
        third.id = UUID()
        let history = [slow, slower, third, fast]
        XCTAssertEqual(try best(history).renderer, .wined3d)
        let different = try measuredRun(bottle: bottle, url: url, renderer: .dxvk, milliseconds: 8, target: 30)
        XCTAssertFalse(try XCTUnwrap(best(history + [different]).performance).compared)
        let winner = try best(history + [second])
        XCTAssertEqual(winner.renderer, .dxvk)
        let summary = try XCTUnwrap(winner.performance)
        XCTAssertTrue(summary.compared)
        XCTAssertEqual(summary.frames?.p95, 10)
        XCTAssertEqual(summary.frames?.p99, 10)
        XCTAssertEqual(summary.frames?.onePercentLowFPS, 100)
        var failure = fast
        failure.id = UUID()
        failure.startedAt.addTimeInterval(-10)
        failure.status = .failed
        failure.exitCode = 139
        failure.crashDetected = true
        XCTAssertEqual(try best(history + [second, failure]).renderer, .wined3d)
        let recent = try XCTUnwrap(best([fast, failure]).performance)
        XCTAssertEqual(recent.crashRate, 0.5)
        XCTAssertEqual(recent.startupRate, 1)
        failure.frameStats = nil
        failure.crashDetected = false
        let early = try XCTUnwrap(best([fast, failure]).performance)
        XCTAssertEqual(early.crashRate, 0)
        XCTAssertEqual(early.startupRate, 0.5)
        XCTAssertEqual(try best(history + [second, failure]).renderer, .wined3d)
        failure.exitCode = 143
        XCTAssertEqual(try best(history + [second, failure]).renderer, .dxvk)
    }

    @MainActor
    func testPerformanceWindowMedianAndFrameSources() throws {
        try installFixture()
        let url = prefix.appending(path: "game.exe")
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }
        let run = try measuredRun(bottle: bottle, url: url, renderer: .dxvk, milliseconds: 12)
        let spike = try measuredRun(bottle: bottle, url: url, renderer: .dxvk, milliseconds: 120)
        var program = PerformanceHistory()
        var display = PerformanceHistory()
        var layer = run
        var stats = try XCTUnwrap(run.frameStats)
        stats.source = "metalTrace"
        layer.frameStats = nil
        layer.metalFrameTrace = .init(traceRun: 1, processID: 1, processName: "game", layerID: 1, stats: stats)
        for _ in 0..<2 {
            program.record(run, success: true)
            display.record(layer, success: true)
        }
        program.record(spike, success: true)
        XCTAssertNil(PerformanceHistory.commonSeries([program, display]))
        XCTAssertEqual(program.summary(comparing: nil).frames?.costMilliseconds ?? 0, 12, accuracy: 0.001)
        var worse = PerformanceHistory()
        for sample in [spike, run, spike, run, run, run, run] { worse.record(sample, success: true) }
        let recent = try XCTUnwrap(worse.summary(comparing: nil).frames)
        XCTAssertEqual(recent.medianCostMilliseconds, 12, accuracy: 0.001)
        XCTAssertEqual(recent.costMilliseconds, 120, accuracy: 0.001)
        var old = run
        old.crashDetected = true
        for _ in 0..<9 { program.record(run, success: true) }
        program.record(old, success: false)
        XCTAssertEqual(program.summary(comparing: nil).frames?.costMilliseconds ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(program.summary(comparing: nil).attempts, 12)
        XCTAssertEqual(program.summary(comparing: nil).crashes, 0)
    }

    func testCrashDetectionRequiresSpecificEvidence() {
        XCTAssertTrue(ProgramRunFinalizer.detectedCrash(code: 139, signal: SIGSEGV, capture: nil))
        XCTAssertTrue(ProgramRunFinalizer.detectedCrash(code: Int32(bitPattern: 0xc0000005), signal: nil, capture: nil))
        XCTAssertFalse(ProgramRunFinalizer.detectedCrash(code: 143, signal: SIGTERM, capture: nil))
        XCTAssertFalse(ProgramRunFinalizer.detectedCrash(code: 255, signal: nil, capture: nil))
        XCTAssertFalse(ProgramRunFinalizer.detectedCrash(code: 1, signal: nil, capture: nil))
    }
}

extension RuntimeRecoveryTests {
    @MainActor
    func testAutomaticPreferenceRequiresLikeForLikeHistoryAndKeepsCloseWinner() throws {
        try installFixture()
        let url = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }
        var settings = ProgramSettings()
        let first = try measuredRun(bottle: bottle, url: url, renderer: .dxvk, milliseconds: 10)
        var second = try measuredRun(bottle: bottle, url: url, renderer: .wined3d, milliseconds: 10.4)
        second.choiceSource = .verified
        func pair(_ run: ProgramRunRecord) -> [ProgramRunRecord] {
            var next = run
            next.id = UUID()
            next.startedAt.addTimeInterval(1)
            return [run, next]
        }
        func options(_ runs: [ProgramRunRecord]) -> [CompatibilityOption] {
            let policy = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: settings,
                                                   recipe: nil, arguments: [])
            return policy.ranked(engines: [engine], history: runs)
        }
        let history = pair(first) + pair(second)
        let winner = try XCTUnwrap(options(history).first)
        XCTAssertEqual(winner.renderer, .wined3d)
        XCTAssertEqual(winner.performance?.heldPrevious, true)
        XCTAssertEqual(winner.performance?.comparisonCount, 2)
        XCTAssertFalse(options([first, first] + pair(second)).contains { $0.performance?.compared == true })
        var changed = second
        changed.excludedFromLearning = true
        XCTAssertEqual(options(pair(first) + pair(changed)).first?.renderer, .dxvk)
        changed = second
        changed.caches = [.init(name: "DXVK", mode: .managed, beforeBytes: 10, afterBytes: 10)]
        XCTAssertFalse(options(pair(first) + pair(changed)).contains { $0.performance?.compared == true })
        changed.caches = nil
        changed.observation = RuntimeObservation(processID: 42, differences: ["DXVK_CONFIG"], scope: nil)
        XCTAssertEqual(options(pair(first) + pair(changed)).first?.renderer, .dxvk)
        settings.learningGoal = .stability
        XCTAssertEqual(options(history).first?.performance?.compared, false)
        for goal in [LearningGoal.smooth, .throughput, .balanced] {
            settings.learningGoal = goal
            XCTAssertEqual(options(history).first?.performance?.goal, goal)
        }
        settings.learningGoal = .disabled
        XCTAssertFalse(options(history).contains { $0.source == .verified })
        settings.learningGoal = nil
        settings.learningSince = Date.distantFuture
        XCTAssertFalse(options(history).contains { $0.source == .verified })
        settings.learningSince = nil
        settings.workload = "different scene"
        XCTAssertFalse(options(history).contains { $0.source == .verified })
    }
}

extension RuntimeRecoveryTests {
    @MainActor
    func testCompareEnginesRequiresSameSceneAndMatchesActualGameProcess() throws {
        try installFixture()
        let url = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }
        var run = try measuredRun(bottle: bottle, url: url, renderer: .dxvk, milliseconds: 15)
        let tracker = GameWindowTracker(run)
        let target = url.resolvingSymlinksInPath()
        let module = prefix.resolvingSymlinksInPath().appending(path: "drive_c/windows/system32/d3d11.dll")
        XCTAssertFalse(tracker.matches([target], prefix: prefix))
        XCTAssertFalse(tracker.matches([module], prefix: prefix))
        XCTAssertTrue(tracker.matches([module, target], prefix: prefix))
        let second = LocalPathEngine(identifier: "second", displayName: "Second", libraryRoot: engine.libraryRoot)
        func runtime(_ engine: any WineEngine, scene: String?, args: [String] = []) -> LaunchRuntime {
            var settings = ProgramSettings()
            settings.workload = scene
            let route = RuntimeRoute.resolve(engine: engine, decision: nil, renderer: .dxvk, api: .d3d11)
            let snapshot = RuntimeSnapshot(url: url, engine: engine, recipe: nil, route: route, settings: settings,
                                           bottle: bottle.settingsSnapshot, args: args, frameLimit: nil,
                                           frameQueue: nil)
            return LaunchRuntime(engine: engine, renderer: .dxvk, recipe: nil, snapshot: snapshot)
        }
        run.observation = RuntimeObservation(processID: 88, differences: nil, scope: nil)
        run.observation?.graphics = .dxvk
        var other = run
        other.id = UUID()
        other.runtime = runtime(second, scene: nil)
        run.runtime = runtime(engine, scene: nil)
        XCTAssertNil(run.comparableFrames(with: other, display: false))
        run.runtime = runtime(engine, scene: "race")
        other.runtime = runtime(second, scene: "race", args: ["-low"])
        XCTAssertNil(run.comparableFrames(with: other, display: false))
        other.runtime = runtime(second, scene: "race")
        XCTAssertEqual(run.comparableFrames(with: other, display: false)?.count, 2)
        other.observation = nil
        XCTAssertNil(run.comparableFrames(with: other, display: false))
        other.observation = run.observation
        other.crashDetected = true
        XCTAssertNil(run.comparableFrames(with: other, display: false))
    }
}
