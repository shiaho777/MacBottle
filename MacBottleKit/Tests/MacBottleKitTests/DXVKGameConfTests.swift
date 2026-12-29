//
//  DXVKGameConfTests.swift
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

final class DXVKGameConfTests: XCTestCase {
    func testMullionP4IsSeparateAndRequiresMatchingCoreAndBridge() throws {
        let regular = MetalSharpSelection(app: MullionV8.app, backend: "dxmt", mullionMode: .version8)
        let candidate = MetalSharpSelection(app: MullionV8.p4App, backend: "dxmt", mullionMode: .version8)
        XCTAssertNotEqual(regular.app, candidate.app)
        XCTAssertNotEqual(regular.runtimeID, candidate.runtimeID)
        XCTAssertTrue(candidate.isMullionP4)
        XCTAssertFalse(regular.isMullionP4)
        let saved = try JSONEncoder().encode(candidate)
        XCTAssertEqual(try JSONDecoder().decode(MetalSharpSelection.self, from: saved), candidate)
        var files = [RuntimeSnapshot.ChunkBuild.fused.receipt: "pair"]
        XCTAssertThrowsError(try MullionV8.validateP4(files))
        files[MullionV8.p4Receipt] = "other"
        XCTAssertThrowsError(try MullionV8.validateP4(files))
        files[MullionV8.p4Receipt] = "pair"
        XCTAssertNoThrow(try MullionV8.validateP4(files))
    }

    private var workDir: URL!
    private var confRoot: URL!
    private var exeURL: URL!

    override func setUp() {
        super.setUp()
        workDir = FileManager.default.temporaryDirectory
            .appending(component: "dxvk-conf-tests-\(UUID().uuidString)")
        confRoot = workDir.appending(path: "conf")
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        exeURL = workDir.appending(component: "game.exe")
        try? Data().write(to: exeURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: workDir)
        super.tearDown()
    }

    private var confURL: URL {
        DXVKGameConf.configurationURL(for: exeURL, root: confRoot)
    }

    func testTrialWaitsForPipelinesAndReusesOnlyTheCurrentGameBuild() throws {
        func config(_ async: Bool = false, disabled: Bool = false) throws -> [String: String] {
            var env: [String: String] = [:]
            try DXVKGameConf.configureTrial(prefix: workDir, executable: exeURL, asynchronous: async,
                                            queue: 2, frameLimit: 60, disableCache: disabled, environment: &env)
            return env
        }
        try Data([1]).write(to: exeURL)
        let first = try config()
        XCTAssertEqual(first["DXVK_ASYNC"], "0")
        XCTAssertEqual(first["DXVK_FRAME_RATE"], "60")
        let options = "dxvk.enableAsync = False; dxgi.maxFrameLatency = 2; d3d9.maxFrameLatency = 2"
        XCTAssertEqual(first["DXVK_CONFIG"], options)
        let cache = try XCTUnwrap(first["DXVK_SHADER_CACHE_PATH"])
        XCTAssertTrue(cache.hasPrefix("C:\\"))
        XCTAssertEqual(try config()["DXVK_SHADER_CACHE_PATH"], cache)
        XCTAssertEqual(try config(true)["DXVK_ASYNC"], "1")
        let noCache = try config(disabled: true)
        XCTAssertNil(noCache["DXVK_SHADER_CACHE_PATH"])
        XCTAssertEqual(noCache["DXVK_PIPELINE_REPLAY"], "0")
        XCTAssertEqual(noCache["DXVK_SHADER_CACHE"], "0")
        try Data([1, 2]).write(to: exeURL)
        XCTAssertNotEqual(try config()["DXVK_SHADER_CACHE_PATH"], cache)
    }

    func testGameRateAndCustomConfigurationTakePrecedence() {
        var environment = ["DXVK_CONFIG_FILE": "C:\\user.conf"]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: 30, environment: &environment,
                               inherited: [:])
        XCTAssertEqual(environment, ["DXVK_CONFIG_FILE": "C:\\user.conf"])
        environment = [:]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: 30, environment: &environment,
                               inherited: ["DXVK_FRAME_RATE": "45"])
        XCTAssertEqual(environment["DXVK_FRAME_RATE"], "45")
        let original = environment["DXVK_CONFIG_FILE"]
        environment = [:]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: 60, environment: &environment,
                               inherited: [:])
        XCTAssertEqual(environment["DXVK_FRAME_RATE"], "60")
        XCTAssertTrue(environment["DXVK_CONFIG_FILE"]?.hasPrefix("C:\\") == true)
        XCTAssertNotEqual(original, environment["DXVK_CONFIG_FILE"])
    }

    func testStateCacheSeedsOnceAndHonorsManualDirectory() throws {
        let old = exeURL.deletingPathExtension().appendingPathExtension("dxvk-cache")
        try Data([1]).write(to: old)
        let base = exeURL.deletingPathExtension().appendingPathExtension("dxvk-cache-base")
        try Data([3]).write(to: base)
        var environment: [String: String] = [:]
        DXVKGameConf.configureStateCache(executable: exeURL, bottle: workDir, engineBuild: "fixture",
                                         environment: &environment, inherited: [:])
        let windowsPath = try XCTUnwrap(environment["DXVK_STATE_CACHE_PATH"])
        let path = windowsPath.dropFirst(3).replacingOccurrences(of: "\\", with: "/")
        let cache = workDir.appending(path: "drive_c/" + path).appending(path: old.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: cache), Data([1]))
        let migrated = cache.deletingLastPathComponent().appending(path: base.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: migrated), Data([3]))
        try Data([2]).write(to: old)
        environment = [:]
        DXVKGameConf.configureStateCache(executable: exeURL, bottle: workDir, engineBuild: "fixture",
                                         environment: &environment, inherited: [:])
        XCTAssertEqual(try Data(contentsOf: cache), Data([1]))
        environment = ["DXVK_STATE_CACHE_PATH": "C:\\manual"]
        DXVKGameConf.configureStateCache(executable: exeURL, bottle: workDir, engineBuild: "other",
                                         environment: &environment, inherited: [:])
        XCTAssertEqual(environment["DXVK_STATE_CACHE_PATH"], "C:\\manual")
    }

    func testShaderCacheUsesSupportedBuildOnlyAndHonorsOverrides() throws {
        let first = String(repeating: "a", count: 64)
        let second = String(repeating: "b", count: 64)
        func configure(_ build: String, supported: Bool, variables: [String: String] = [:]) -> [String: String] {
            var env = variables
            DXVKGameConf.configureStateCache(executable: exeURL, bottle: workDir, engineBuild: "fixture",
                                             environment: &env, cacheID: build, supportsShaderCache: supported,
                                             inherited: [:])
            return env
        }
        XCTAssertNil(configure(first, supported: false)["DXVK_SHADER_CACHE_PATH"])
        let firstEnv = configure(first, supported: true)
        let secondEnv = configure(second, supported: true)
        XCTAssertNotNil(firstEnv["DXVK_SHADER_CACHE_PATH"])
        XCTAssertNotEqual(firstEnv["DXVK_SHADER_CACHE_PATH"], secondEnv["DXVK_SHADER_CACHE_PATH"])
        XCTAssertNotEqual(firstEnv["DXVK_STATE_CACHE_PATH"], secondEnv["DXVK_STATE_CACHE_PATH"])
        XCTAssertEqual(firstEnv, configure(first, supported: true))
        let custom = configure(first, supported: true, variables: ["DXVK_SHADER_CACHE_PATH": "C:\\mine"])
        XCTAssertEqual(custom["DXVK_SHADER_CACHE_PATH"], "C:\\mine")
        let disabled = configure(first, supported: true, variables: ["DXVK_SHADER_CACHE": "0"])
        XCTAssertNil(disabled["DXVK_SHADER_CACHE_PATH"])
        XCTAssertNotNil(disabled["DXVK_STATE_CACHE_PATH"])
    }

    func testManagedShaderModesUseSeparateConfigurationFiles() throws {
        var environment = ["DXVK_ASYNC": "1"]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: 60, environment: &environment,
                               asynchronousCompilation: false, inherited: [:])
        XCTAssertEqual(environment["DXVK_ASYNC"], "0")
        let synchronous = try XCTUnwrap(environment["DXVK_CONFIG_FILE"])
        let path = String(synchronous.dropFirst(3)).replacingOccurrences(of: "\\", with: "/")
        let configuration = try String(contentsOf: workDir.appending(path: "drive_c/" + path), encoding: .utf8)
        XCTAssertTrue(configuration.contains("dxvk.enableAsync = False"))
        XCTAssertTrue(configuration.contains("dxgi.maxFrameRate = 60"))

        environment = [:]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: 60, environment: &environment,
                               asynchronousCompilation: true, inherited: [:])
        XCTAssertEqual(environment["DXVK_ASYNC"], "1")
        XCTAssertNotEqual(environment["DXVK_CONFIG_FILE"], synchronous)

        environment = ["DXVK_CONFIG_FILE": "C:\\custom.conf", "DXVK_ASYNC": "1"]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: nil, environment: &environment,
                               asynchronousCompilation: false, inherited: [:])
        XCTAssertEqual(environment, ["DXVK_CONFIG_FILE": "C:\\custom.conf", "DXVK_ASYNC": "1"])
    }

    func testGameQueueSettingHasNoForcedLatencyAndUsesItsOwnConfig() throws {
        var environment: [String: String] = [:]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: 60, environment: &environment,
                               asynchronousCompilation: false, frameQueueLimit: 2, inherited: [:])
        let queueTwo = try XCTUnwrap(environment["DXVK_CONFIG_FILE"])
        let fixedPath = String(queueTwo.dropFirst(3)).replacingOccurrences(of: "\\", with: "/")
        let fixed = try String(contentsOf: workDir.appending(path: "drive_c/" + fixedPath), encoding: .utf8)
        XCTAssertTrue(fixed.contains("dxgi.maxFrameLatency = 2"))
        XCTAssertTrue(fixed.contains("d3d9.maxFrameLatency = 2"))
        XCTAssertTrue(fixed.contains("dxgi.maxFrameRate = 60"))

        environment = [:]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: 60, environment: &environment,
                               asynchronousCompilation: false, frameQueueLimit: 0, inherited: [:])
        let gameQueue = try XCTUnwrap(environment["DXVK_CONFIG_FILE"])
        XCTAssertNotEqual(gameQueue, queueTwo)
        let gamePath = String(gameQueue.dropFirst(3)).replacingOccurrences(of: "\\", with: "/")
        let game = try String(contentsOf: workDir.appending(path: "drive_c/" + gamePath), encoding: .utf8)
        XCTAssertFalse(game.contains("maxFrameLatency"))
        XCTAssertTrue(game.contains("dxvk.enableAsync = False"))
        XCTAssertTrue(game.contains("dxgi.maxFrameRate = 60"))

        environment = ["DXVK_CONFIG_FILE": "C:\\custom.conf"]
        DXVKGameConf.configure(executable: exeURL, bottle: workDir, frameLimit: nil, environment: &environment,
                               frameQueueLimit: 2, inherited: [:])
        XCTAssertEqual(environment["DXVK_CONFIG_FILE"], "C:\\custom.conf")
    }

    func testQueueSettingsPreserveTheDefaultAndTheExplicitGameChoice() throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(ProgramSettings().dxvkFrameQueueLimit, 0)
        let legacy = try decoder.decode(ProgramSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.dxvkFrameQueueLimit, DXVKGameConf.defaultFrameQueueLimit)
        let game = try decoder.decode(ProgramSettings.self, from: Data(#"{"dxvkFrameQueueLimit":0}"#.utf8))
        XCTAssertEqual(game.dxvkFrameQueueLimit, 0)
    }

    func testLegacyCacheMigratesAndSurvivesMovingBottle() throws {
        let bottle = workDir.appending(path: "original", directoryHint: .isDirectory)
        let moved = workDir.appending(path: "moved", directoryHint: .isDirectory)
        let target = bottle.appending(path: "drive_c/games/game.exe")
        let engineKey = ProgramRunLogStore.stableKey(for: "fixture")
        let legacy = bottle.appending(path: "drive_c/.macbottle/DXVKState/\(engineKey)")
            .appending(path: ProgramRunLogStore.programKey(for: target))
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let contents = Data([1, 2, 3])
        try contents.write(to: legacy.appending(path: "game.dxvk-cache"))

        var environment: [String: String] = [:]
        DXVKGameConf.configureStateCache(executable: target, bottle: bottle, engineBuild: "fixture",
                                         environment: &environment, inherited: [:])
        let original = try XCTUnwrap(environment["DXVK_STATE_CACHE_PATH"])
        try FileManager.default.moveItem(at: bottle, to: moved)
        let movedTarget = moved.appending(path: "drive_c/games/game.exe")
        environment = [:]
        DXVKGameConf.configureStateCache(executable: movedTarget, bottle: moved, engineBuild: "fixture",
                                         environment: &environment, inherited: [:])
        XCTAssertEqual(environment["DXVK_STATE_CACHE_PATH"], original)
        let path = String(original.dropFirst(3)).replacingOccurrences(of: "\\", with: "/")
        XCTAssertEqual(try Data(contentsOf: moved.appending(path: "drive_c/\(path)/game.dxvk-cache")), contents)
    }

    func testResponsivePostureLatencyOne() {
        let posture = DXVKGameConf.Posture.responsive(physicalMemoryBytes: 24_000_000_000)
        XCTAssertEqual(posture.maxFrameLatency, 1)
        let memory = posture.maxDeviceMemoryMegabytes
        XCTAssertTrue(memory >= 8_192 && memory <= 24_000, "budget \(memory) outside clamp")
    }

    func testApplyWritesAllFourLeversOutsideGameDirectory() throws {
        let url = DXVKGameConf.apply(
            posture: .init(maxFrameLatency: 1, maxDeviceMemoryMegabytes: 12_288),
            executable: exeURL,
            root: confRoot
        )
        XCTAssertEqual(url, confURL)
        XCTAssertTrue(url.path.hasPrefix(confRoot.path), "config must live under Application Support")
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: exeURL.appendingPathExtension("conf").path(percentEncoded: false)
            ),
            "the game directory must stay untouched"
        )

        let text = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertTrue(text.contains("dxgi.maxFrameLatency = 1"))
        XCTAssertTrue(text.contains("d3d9.maxFrameLatency = 1"))
        XCTAssertTrue(text.contains("dxgi.maxDeviceMemory = 12288"))
        XCTAssertTrue(text.contains("dxgi.maxSharedMemory = 12288"))
    }

    func testApplyIsIdempotent() throws {
        let posture = DXVKGameConf.Posture(maxFrameLatency: 1, maxDeviceMemoryMegabytes: 12_288)
        _ = DXVKGameConf.apply(posture: posture, executable: exeURL, root: confRoot)
        let first = try Data(contentsOf: confURL)
        _ = DXVKGameConf.apply(posture: posture, executable: exeURL, root: confRoot)
        let second = try Data(contentsOf: confURL)
        XCTAssertEqual(first, second, "second write should not change the file")
    }

    func testApplyRemovesQueueLimitsWhenUsingGameDefault() throws {
        let capped = DXVKGameConf.Posture(maxFrameLatency: 2, maxDeviceMemoryMegabytes: 12_288)
        DXVKGameConf.apply(posture: capped, executable: exeURL, root: confRoot)

        let gameDefault = DXVKGameConf.Posture(maxFrameLatency: 0, maxDeviceMemoryMegabytes: 12_288)
        DXVKGameConf.apply(posture: gameDefault, executable: exeURL, root: confRoot)

        let text = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertFalse(text.contains("maxFrameLatency"))
        XCTAssertTrue(text.contains("dxgi.maxDeviceMemory = 12288"))
    }

    func testDifferentExecutablesDoNotShareConfig() {
        let other = workDir.appending(component: "other/game.exe")
        try? FileManager.default.createDirectory(
            at: other.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let firstConfig = DXVKGameConf.configurationURL(for: exeURL, root: confRoot)
        let secondConfig = DXVKGameConf.configurationURL(for: other, root: confRoot)
        XCTAssertNotEqual(firstConfig, secondConfig)
    }

    func testUpsertReplacesCommentedDefault() {
        let text = """
        # dxgi.maxFrameLatency = 0
        # other comment
        """
        let merged = DXVKGameConf.upsertLine(
            in: text,
            key: "dxgi.maxFrameLatency",
            line: "dxgi.maxFrameLatency = 1"
        )
        XCTAssertTrue(merged.contains("dxgi.maxFrameLatency = 1"))
        XCTAssertFalse(merged.contains("# dxgi.maxFrameLatency = 0"))
        XCTAssertTrue(merged.contains("# other comment"))
    }

    func testRemoveDeletesOnlyGeneratedConfig() throws {
        _ = DXVKGameConf.apply(
            posture: .init(maxFrameLatency: 1, maxDeviceMemoryMegabytes: 8_192),
            executable: exeURL,
            root: confRoot
        )
        let variant = DXVKGameConf.apply(posture: .init(maxFrameLatency: 1, maxDeviceMemoryMegabytes: 8_192),
                                         executable: exeURL, root: confRoot.appending(path: "30fps"))
        let compilation = DXVKGameConf.apply(posture: .init(maxFrameLatency: 1, maxDeviceMemoryMegabytes: 8_192),
                                             executable: exeURL, root: confRoot.appending(path: "30fps/shaders-sync"))
        let queue = DXVKGameConf.apply(posture: .init(maxFrameLatency: 2, maxDeviceMemoryMegabytes: 8_192),
                                       executable: exeURL, root: confRoot.appending(path: "30fps/shaders-sync/queue-2"))
        let userAuthored = exeURL.appendingPathExtension("conf")
        let original = "# user authored conf\ndxgi.syncInterval = -1\n"
        try original.write(to: userAuthored, atomically: true, encoding: .utf8)

        DXVKGameConf.remove(executable: exeURL, root: confRoot)

        XCTAssertFalse(FileManager.default.fileExists(atPath: confURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: variant.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: compilation.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.path))
        XCTAssertEqual(
            try String(contentsOf: userAuthored, encoding: .utf8),
            original,
            "user-authored config must never be touched"
        )
    }
}

extension RuntimeRecoveryTests {
    func testD3DMetalReadAheadIsBoundedAndSkipsUnrelatedFilesAndLinks() throws {
        let folder = prefix.appending(path: "shaders.cache").resolvingSymlinksInPath()
        XCTAssertEqual(RuntimeCacheAudit.prefetchD3DMetal(folder), 0)
        let device = folder.appending(path: "gpu")
        try files.createDirectory(at: device, withIntermediateDirectories: true)
        let file = device.appending(path: "pipeline_cache.bin")
        try Data(repeating: 5, count: 4096).write(to: file)
        try Data(repeating: 4, count: 4096).write(to: device.appending(path: "backup_pipeline_cache.bin"))
        try files.createSymbolicLink(at: device.appending(path: "stage_cache.bin"), withDestinationURL: file)
        XCTAssertEqual(RuntimeCacheAudit.prefetchD3DMetal(folder, limit: 1024), 1024)
        XCTAssertEqual(RuntimeCacheAudit.prefetchD3DMetal(folder), 4096)
        XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 5, count: 4096))
    }

    func testD3DMetalCountsSharedPipelineAndBytecodeFilesSeparately() throws {
        let target = prefix.appending(path: "GravityMark.exe")
        let cache = try XCTUnwrap(RuntimeCacheAudit.d3dMetalCache(for: target))
        XCTAssertTrue(cache.path.hasSuffix("/d3dm/GravityMark.exe/shaders.cache"))
        let bridge = LocalPathEngine(identifier: WineEngineCatalog.d3dMetalIdentifier,
                                     displayName: "test", libraryRoot: prefix)
        let route = RuntimeRoute.resolve(engine: bridge, decision: nil, renderer: nil, api: nil)
        let snapshot = RuntimeSnapshot(url: target, engine: bridge, recipe: nil, route: route, settings: nil,
                                       bottle: BottleSettings(), args: [], frameLimit: nil, frameQueue: nil)
        let runtime = LaunchRuntime(engine: bridge, renderer: nil, recipe: nil, snapshot: snapshot)
        let folder = prefix.appending(path: "shaders.cache")
        let audit = RuntimeCacheAudit(prefix: prefix, runtime: runtime, environment: [:], d3dMetalCache: folder)
        XCTAssertNil(audit.finish())
        let device = folder.appending(path: "GPU")
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        for (kind, size) in [("pipeline", 3), ("bytecode", 5), ("stage", 7), ("backup_pipeline", 8)] {
            try Data(repeating: 1, count: size).write(to: device.appending(path: kind + "_cache.bin"))
        }
        let reports = try XCTUnwrap(audit.finish())
        XCTAssertEqual(reports.map(\.mode), [.engine, .engine])
        XCTAssertEqual(reports.map(\.beforeBytes), [0, 0])
        XCTAssertEqual(reports.map(\.afterBytes), [3, 5])
        let reuse = RuntimeCacheAudit(prefix: prefix, runtime: runtime, environment: [:], d3dMetalCache: folder)
        XCTAssertEqual(reuse.finish()?.map(\.beforeBytes), [3, 5])
    }

    func testCacheAuditSeparatesShadersAndReplayAndPreservesOverrides() throws {
        let target = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: target)
        try writeDLL("DXVK_SHADER_CACHE_PATH", at: engine.dxvkFolder.appending(path: "x64/d3d11.dll"))
        let route = RuntimeRoute.resolve(engine: engine, decision: nil, renderer: .dxvk, api: .d3d11)
        let snapshot = RuntimeSnapshot(url: target, engine: engine, recipe: nil, route: route, settings: nil,
                                       bottle: BottleSettings(), args: [], frameLimit: nil, frameQueue: 0)
        let runtime = LaunchRuntime(engine: engine, renderer: .dxvk, recipe: nil, snapshot: snapshot)
        var env = ["DXVK_STATE_CACHE": "0"]
        try DXVKGameConf.configureTrial(prefix: prefix, executable: target, asynchronous: false, environment: &env)
        let audit = RuntimeCacheAudit(prefix: prefix, runtime: runtime, environment: env)
        let folder = prefix.appending(path: "drive_c/.macbottle/DXVKShaders")
            .appending(path: RuntimeSnapshot.trialCacheID(target))
        try Data([1, 2]).write(to: folder.appending(path: "abc.dxvk.bin"))
        try Data([1, 2, 3]).write(to: folder.appending(path: "abc.dxvk.replay"))
        let caches = try XCTUnwrap(audit.finish())
        XCTAssertEqual(caches.map(\.beforeBytes), [nil, 0, 0])
        XCTAssertEqual(caches.map(\.afterBytes), [nil, 2, 3])
        env["DXVK_SHADER_CACHE_PATH"] = "D:\\other"
        env["DXVK_PIPELINE_REPLAY"] = "0"
        try DXVKGameConf.configureTrial(prefix: prefix, executable: target, asynchronous: false, environment: &env)
        XCTAssertEqual(env["DXVK_SHADER_CACHE_PATH"], "D:\\other")
        let custom = RuntimeCacheAudit(prefix: prefix, runtime: runtime, environment: env)
        XCTAssertEqual(custom.finish()?.map(\.mode), [.disabled, .external, .disabled])
    }

    func testChunkSchedulingRequiresCompatibleBuildAndExclusiveModes() {
        for build in RuntimeSnapshot.ChunkBuild.allCases {
            XCTAssertEqual(build.supports(stream: true, compact: true, plan: false, adaptive: true),
                           build == .adaptive || build == .fused)
            XCTAssertEqual(build.supports(stream: true, compact: true, plan: true, adaptive: false),
                           build == .planned || build == .adaptive || build == .fused)
            XCTAssertEqual(build.supports(stream: true, compact: true, plan: true, adaptive: false, fuse: true),
                           build == .fused)
            XCTAssertFalse(build.supports(stream: true, compact: true, plan: false, adaptive: false, fuse: true))
            XCTAssertFalse(build.supports(stream: true, compact: true, plan: true, adaptive: true, fuse: true))
            XCTAssertEqual(build.supports(stream: true, compact: true, plan: false, adaptive: false), build != .fixed)
            XCTAssertFalse(build.supports(stream: true, compact: true, plan: true, adaptive: true))
            XCTAssertFalse(build.supports(stream: false, compact: true, plan: false, adaptive: true))
            XCTAssertFalse(build.supports(stream: true, compact: false, plan: false, adaptive: true))
        }
    }

    func testTrialCachePathsUseTheCorrectPlatformAndAreOptInForFEX() throws {
        let target = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: target)
        let route = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: false)
        var env = [String: String]()
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target, environment: &env)
        XCTAssertNil(env["FEX_DISKCACHEPATH"])
        let root = prefix.appending(path: "drive_c/.macbottle")
        let key = RuntimeSnapshot.trialCacheID(target)
        let mullion = root.appending(path: "Mullion/\(key)")
        XCTAssertEqual(env["MULLION_SHADER_CACHE_PATH"], mullion.path)
        var icb = ["MACBOTTLE_MULLION_ICB": "1"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target, environment: &icb)
        let variant = RuntimeSnapshot.trialCacheID(target, variant: "icb-v1")
        XCTAssertNotEqual(key, variant)
        XCTAssertEqual(icb["MULLION_SHADER_CACHE_PATH"], root.appending(path: "Mullion/\(variant)").path)
        XCTAssertNil(MetalSharpPrefix.bootstrapEnvironment(icb)["MACBOTTLE_MULLION_ICB"])
        var stream = ["MACBOTTLE_MULLION_ICB_STREAM": "1"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target,
                                         chunkBuild: .stream, environment: &stream)
        let streamKey = RuntimeSnapshot.trialCacheID(target, variant: "icb-chunks-v3")
        XCTAssertEqual(stream["MULLION_SHADER_CACHE_PATH"], root.appending(path: "Mullion/\(streamKey)").path)
        XCTAssertNil(MetalSharpPrefix.bootstrapEnvironment(stream)["MACBOTTLE_MULLION_ICB_STREAM"])
        var grid = ["MACBOTTLE_MULLION_ICB_STREAM": "1"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target,
                                         chunkBuild: .indirectGrid, environment: &grid)
        let gridKey = RuntimeSnapshot.trialCacheID(target, variant: "icb-chunks-v4")
        XCTAssertNotEqual(streamKey, gridKey)
        XCTAssertEqual(grid["MULLION_SHADER_CACHE_PATH"], root.appending(path: "Mullion/\(gridKey)").path)
        var cooperative = ["MACBOTTLE_MULLION_ICB_STREAM": "1"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target,
                                         chunkBuild: .cooperative, environment: &cooperative)
        let cooperativeKey = RuntimeSnapshot.trialCacheID(target, variant: "icb-chunks-v5")
        XCTAssertNotEqual(gridKey, cooperativeKey)
        XCTAssertEqual(cooperative["MULLION_SHADER_CACHE_PATH"], root.appending(path: "Mullion/\(cooperativeKey)").path)
        var plan = ["MACBOTTLE_MULLION_ICB_PLAN": "1"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target,
                                         chunkBuild: .planned, environment: &plan)
        let planKey = RuntimeSnapshot.trialCacheID(target, variant: "icb-chunks-v6")
        XCTAssertNotEqual(cooperativeKey, planKey)
        XCTAssertEqual(plan["MULLION_SHADER_CACHE_PATH"], root.appending(path: "Mullion/\(planKey)").path)
        XCTAssertNil(MetalSharpPrefix.bootstrapEnvironment(plan)["MACBOTTLE_MULLION_ICB_PLAN"])
        var adaptive = ["MACBOTTLE_MULLION_ICB_ADAPTIVE": "1"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target,
                                         chunkBuild: .adaptive, environment: &adaptive)
        let adaptiveKey = RuntimeSnapshot.trialCacheID(target, variant: "icb-chunks-v7")
        XCTAssertNotEqual(planKey, adaptiveKey)
        XCTAssertEqual(adaptive["MULLION_SHADER_CACHE_PATH"], root.appending(path: "Mullion/\(adaptiveKey)").path)
        XCTAssertNil(MetalSharpPrefix.bootstrapEnvironment(adaptive)["MACBOTTLE_MULLION_ICB_ADAPTIVE"])
        var fused = ["MACBOTTLE_MULLION_ICB_FUSE": "1"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target,
                                         chunkBuild: .fused, environment: &fused)
        let fusedKey = RuntimeSnapshot.trialCacheID(target, variant: "icb-chunks-v8")
        XCTAssertNotEqual(adaptiveKey, fusedKey)
        XCTAssertEqual(fused["MULLION_SHADER_CACHE_PATH"], root.appending(path: "Mullion/\(fusedKey)").path)
        XCTAssertNil(MetalSharpPrefix.bootstrapEnvironment(fused)["MACBOTTLE_MULLION_ICB_FUSE"])
        env["FEX_DISKCACHE"] = "1"
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target, environment: &env)
        XCTAssertEqual(env["FEX_DISKCACHEPATH"], "C:\\.macbottle\\FEX\\\(key)\\")
        let selection = MetalSharpSelection(app: root, backend: "dxmt")
        let snapshot = RuntimeSnapshot(url: target, selection: selection, recipe: nil, route: route,
                                       settings: ProgramSettings(), bottle: BottleSettings(), args: [])
        let runtime = LaunchRuntime(metalSharp: selection, version: "17", snapshot: snapshot, recipe: nil)
        let audit = RuntimeCacheAudit(prefix: prefix, runtime: runtime, environment: env)
        let version = root.appending(path: "FEX/\(key)/version")
        try files.createDirectory(at: version, withIntermediateDirectories: true)
        try Data([1, 2]).write(to: version.appending(path: "code.foz"))
        try Data([3]).write(to: mullion.appending(path: "shader.bin"))
        XCTAssertEqual(audit.finish()?.map(\.afterBytes), [2, 1])
        env = ["FEX_DISKCACHEPATH": "D:\\custom", "FEX_DISKCACHE": "1", "MULLION_SHADER_CACHE": "0"]
        MetalSharpLaunch.configureCaches(route: route, prefix: prefix, target: target, environment: &env)
        XCTAssertEqual(env["FEX_DISKCACHEPATH"], "D:\\custom")
        XCTAssertNil(env["MULLION_SHADER_CACHE_PATH"])
    }
}

extension RuntimeRecoveryTests {
    @MainActor
    func testManagedCacheLifecycleGuardsOwnershipPinningAndActiveSessions() async throws {
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let manager = RuntimeCacheManager.shared
        let game = prefix.appending(path: "game.exe")
        let base = prefix.appending(path: "drive_c/.macbottle/DXMT")
        let external = base.appending(path: String(repeating: "c", count: 64))
        let owned = base.appending(path: String(repeating: "b", count: 64))
        let link = base.appending(path: String(repeating: "d", count: 64))
        try files.createDirectory(at: external, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: external)
        XCTAssertThrowsError(try RuntimeCacheManager.prepare(link, prefix: prefix, executable: game))
        try RuntimeCacheManager.prepare(external, prefix: prefix, executable: game)
        try RuntimeCacheManager.prepare(owned, prefix: prefix, executable: game)
        try Data([1, 2, 3]).write(to: owned.appending(path: "cache.bin"))
        var rows = await manager.inventory(for: bottle)
        XCTAssertEqual(rows.map(\.bytes), [3])
        let entry = try XCTUnwrap(rows.first)
        XCTAssertEqual(entry.kind, "DXMT")
        let lease = try RendererDeployment(prefix: prefix).recoveryLease(exclusive: false)
        do {
            try await manager.remove(entry, for: bottle)
            XCTFail("Removed a running game's cache")
        } catch {
            XCTAssertTrue(files.fileExists(atPath: owned.path))
        }
        try lease.close()
        try await manager.setPinned(true, entry: entry, for: bottle)
        rows = await manager.inventory(for: bottle)
        let pinned = try XCTUnwrap(rows.first)
        XCTAssertTrue(pinned.pinned)
        do {
            try await manager.remove(pinned, for: bottle)
            XCTFail("Removed a protected cache")
        } catch {
            XCTAssertTrue(files.fileExists(atPath: owned.path))
        }
        try await manager.setPinned(false, entry: pinned, for: bottle)
        rows = await manager.inventory(for: bottle)
        let refreshed = try XCTUnwrap(rows.first)
        try files.createSymbolicLink(at: owned.appending(path: "redirect"), withDestinationURL: external)
        let rejected = await manager.inventory(for: bottle)
        XCTAssertTrue(rejected.isEmpty)
        try files.removeItem(at: owned.appending(path: "redirect"))
        try await manager.remove(refreshed, for: bottle)
        XCTAssertFalse(files.fileExists(atPath: owned.path))
        XCTAssertTrue(files.fileExists(atPath: external.path))
    }

    @MainActor
    func testCleanupHonorsAgeAndReusesTheLatestGeneration() async throws {
        let manager = RuntimeCacheManager.shared
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let key = RuntimeCacheManager.limitKey(for: bottle)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let game = prefix.appending(path: "demo.exe")
        let base = prefix.appending(path: "drive_c/.macbottle/DXVKShaders")
        let folders = ["a", "b"].map { base.appending(path: String(repeating: $0, count: 64)) }
        for folder in folders {
            try RuntimeCacheManager.prepare(folder, prefix: prefix, executable: game)
            let url = folder.appending(path: "demo.dxvk.bin")
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 600 * 1_024 * 1_024)
            try handle.close()
        }
        let future = Date().addingTimeInterval(172_800)
        try await manager.trim(bottle, key: key, now: future)
        UserDefaults.standard.set(1, forKey: key)
        try await manager.trim(bottle, key: key)
        let before = await manager.inventory(for: bottle)
        XCTAssertEqual(before.count, 2)
        try RuntimeCacheManager.prepare(folders[0], prefix: prefix, executable: game)
        try await manager.trim(bottle, key: key, now: future)
        let after = await manager.inventory(for: bottle)
        XCTAssertEqual(after.map(\.generation), ["aaaaaaaaaa"])
        try await manager.remove(XCTUnwrap(after.first), for: bottle)
    }

    @MainActor
    func testReadAheadIsOptInAndCacheReportsDistinguishReuse() throws {
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        let key = RuntimeCacheManager.readAheadKey(for: bottle)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let target = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: target)
        try writeDLL("DXVK_SHADER_CACHE_PATH", at: engine.dxvkFolder.appending(path: "x64/d3d11.dll"))
        let route = RuntimeRoute.resolve(engine: engine, decision: nil, renderer: .dxvk, api: .d3d11)
        let snapshot = RuntimeSnapshot(url: target, engine: engine, recipe: nil, route: route, settings: nil,
                                       bottle: bottle.settings, args: [], frameLimit: nil, frameQueue: 0)
        let runtime = LaunchRuntime(engine: engine, renderer: .dxvk, recipe: nil, snapshot: snapshot)
        var env = ["DXVK_STATE_CACHE": "0"]
        try DXVKGameConf.configureTrial(prefix: prefix, executable: target, asynchronous: false, environment: &env)
        let folder = prefix.appending(path: "drive_c/.macbottle/DXVKShaders")
            .appending(path: RuntimeSnapshot.trialCacheID(target))
        try Data(repeating: 1, count: 8_192).write(to: folder.appending(path: "game.dxvk.bin"))
        func report() throws -> RuntimeCacheReport {
            let audit = RuntimeCacheAudit(prefix: prefix, runtime: runtime, environment: env, bottle: bottle)
            return try XCTUnwrap(audit.finish()?.first { $0.name == "DXVK Shaders" })
        }
        XCTAssertNil(try report().readAheadBytes)
        UserDefaults.standard.set(true, forKey: key)
        let warm = try report()
        XCTAssertEqual(warm.beforeBytes, 8_192)
        XCTAssertEqual(warm.afterBytes, warm.beforeBytes)
        XCTAssertEqual(warm.readAheadBytes, 8_192)
    }
}
