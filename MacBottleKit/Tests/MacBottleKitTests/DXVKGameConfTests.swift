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
