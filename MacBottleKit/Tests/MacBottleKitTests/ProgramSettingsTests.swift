//
//  ProgramSettingsTests.swift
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

import XCTest
@testable import MacBottleKit

final class ProgramSettingsTests: XCTestCase {
    func testRestoredEngineUsesTheSameCanonicalBundlePath() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let app = folder.appending(path: "Wine.app")
        let alias = folder.appending(path: "Other.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: app)
        let data = try JSONSerialization.data(withJSONObject: [
            "app": alias.absoluteString, "backend": "dxmt", "crossArchitecture": false
        ])
        let restored = try JSONDecoder().decode(MetalSharpSelection.self, from: data)
        XCTAssertEqual(restored, MetalSharpSelection(app: app, backend: "dxmt"))
    }

    func testARMFirstLaunchChecksRpcssOnceAndRejectsFailedBootstrap() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let registry = root.appending(path: "prefix/system.reg")
        let marker = root.appending(path: ".initialized")
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: registry.deletingLastPathComponent(), withIntermediateDirectories: true)
        let initialized = try MetalSharpPrefix.initialize(in: root) { arguments in
            XCTAssertEqual(arguments, ["reg.exe", "query", #"HKLM\System\CurrentControlSet\Services\RpcSs"#,
                                       "/v", "ImagePath"])
            try Data("WINE REGISTRY Version 2".utf8).write(to: registry)
            return 0
        }
        XCTAssertTrue(initialized)
        XCTAssertFalse(try MetalSharpPrefix.initialize(in: root) { _ in
            XCTFail("Unexpected second bootstrap")
            return 1
        })
        try Data().write(to: registry)
        XCTAssertThrowsError(try MetalSharpPrefix.initialize(in: root) { _ in
            try Data("partial".utf8).write(to: registry)
            return 9
        }) { XCTAssertEqual(($0 as? MetalSharpError)?.status, 9) }
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        XCTAssertTrue(try MetalSharpPrefix.initialize(in: root) { _ in 0 })
    }

    func testMetalSharpDefersExplorerOnlyDuringBootstrap() {
        let game = ["WINEDLLOVERRIDES": "winemenubuilder.exe=d", "FEX_DISKCACHE": "1",
                    "MULLION_SHADER_CACHE_PATH": "cache", "MACBOTTLE_MULLION_GPU_TRACE": "1",
                    "GRAPHICS_BACKEND": "dxmt"]
        XCTAssertEqual(MetalSharpPrefix.bootstrapEnvironment(game),
                       ["WINEDLLOVERRIDES": "winemenubuilder.exe=d;explorer.exe=d", "GRAPHICS_BACKEND": "dxmt"])
        let explicit = ["WINEDLLOVERRIDES": "Explorer.exe=b"]
        XCTAssertEqual(MetalSharpPrefix.bootstrapEnvironment(explicit), explicit)
        XCTAssertEqual(MetalSharpPrefix.bootstrapEnvironment([:])["WINEDLLOVERRIDES"], "explorer.exe=d")
    }

    func testARMSelectionPersistsIndependentlyOfWinePin() throws {
        let app = URL(filePath: "/Applications/MetalSharp-Wine.app")
        var settings = ProgramSettings()
        settings.engineID = "previous"
        settings.metalSharp = MetalSharpSelection(app: app, backend: "dxmt")
        let data = try PropertyListEncoder().encode(settings)
        var saved = try PropertyListDecoder().decode(ProgramSettings.self, from: data)
        XCTAssertEqual(saved.metalSharp, settings.metalSharp)
        saved.metalSharp = nil
        XCTAssertEqual(saved.engineID, "previous")
        let invalid = MetalSharpSelection(app: app, backend: "../dxmt")
        XCTAssertThrowsError(try MetalSharpLaunch(selection: invalid, settings: saved))
    }

    @MainActor
    func testSavedARMEngineFailureDoesNotFallBackOrDuplicateRecords() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bottle = Bottle(bottleUrl: root, inFlight: true)
        defer {
            ProgramRunLogStore.shared.clearBottle(bottle)
            try? FileManager.default.removeItem(at: root)
        }
        let url = root.appending(path: "game.exe")
        let program = Program(url: url, bottle: bottle)
        program.settings.metalSharp = MetalSharpSelection(app: root.appending(path: "Missing.app"), backend: "dxvk")
        let reopened = Program(url: url, bottle: bottle)
        do {
            _ = try await reopened.launchAndWait()
            XCTFail("Missing engine should fail before launch")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("MetalSharp"))
        }
        XCTAssertEqual(ProgramRunLogStore.shared.allRuns(for: bottle).count, 1)
        XCTAssertNil(ProgramRunLogStore.shared.lastSuccessfulRuntime(for: reopened))
    }

    func testMullionModesRequireMatchingBridgeAndRoute() throws {
        let route = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: false)
        let digest = String(repeating: "a", count: 64)
        let binaries = [
            "lib/mullion/aarch64-unix/winemetal.so": digest,
            "lib/mullion/aarch64-unix/original.so": "a5b8110a016fc228e874197a8bf40127473e7da7b92b2a816a8a7770fe31737d",
            "lib/mullion/aarch64-windows/d3d12core.dll":
                "fcaf6723b565edd10c36fa3460c0615eb1d903d363ff95670d8597d6f6fb5928"
        ]
        var rebuilt = binaries
        let newCore = String(repeating: "b", count: 64)
        rebuilt["lib/mullion/aarch64-windows/d3d12core.dll"] = newCore
        let pair = "\(digest)\n\(newCore)"
        try MullionMode.pool.validate(route: route, version: "17.0", components: rebuilt, receipt: pair)
        XCTAssertThrowsError(try MullionMode.pool.validate(route: route, version: "17.0",
                                                            components: rebuilt, receipt: digest))
        for mode in [MullionMode.compat, .pool] {
            try mode.validate(route: route, version: "17.0", components: binaries, receipt: digest)
            for receipt in [nil, "other"] {
                XCTAssertThrowsError(try mode.validate(route: route, version: "17.0",
                                                       components: binaries, receipt: receipt))
            }
            XCTAssertThrowsError(try mode.validate(route: route, version: "18", components: binaries, receipt: digest))
            let dxvk = RuntimeRoute.trial(program: .x64, backend: .dxvk, crossArchitecture: false)
            XCTAssertThrowsError(try mode.validate(route: dxvk, version: "17.0", components: binaries, receipt: digest))
        }
        var env = ["FEX_DISKCACHE": "1"]
        MullionMode.pool.apply(to: &env)
        XCTAssertEqual(MullionMode.resolve(nil, environment: env), .pool)
        XCTAssertEqual(MullionMode.resolve(.standard, environment: env), .standard)
        XCTAssertNil(MetalSharpPrefix.bootstrapEnvironment(env)["MACBOTTLE_MULLION_ICB_POOL"])
        MullionMode.compat.apply(to: &env)
        XCTAssertNil(env["MACBOTTLE_MULLION_ICB_POOL"])
        MullionMode.standard.apply(to: &env)
        XCTAssertEqual(env, ["FEX_DISKCACHE": "1"])
    }

    func testSavedARMSelectionRejectsReplacedBridgeAtSameVersion() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: app) }
        let bridge = app.appending(path: "Contents/lib/mullion/aarch64-unix/winemetal.so")
        try FileManager.default.createDirectory(at: bridge.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("first".utf8).write(to: bridge)
        let route = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: false)
        let selection = MetalSharpSelection(app: app, backend: "dxmt")
        let flags = ["MACBOTTLE_MULLION_ICB": "1", "MACBOTTLE_MULLION_ICB_POOL": "1",
                     "MACBOTTLE_MULLION_ICB_CHUNKS": "1"]
        XCTAssertThrowsError(try selection.resolved(route: route, version: "17.0", environment: flags))
        let saved = try selection.resolved(route: route, version: "17.0", environment: [:])
        XCTAssertNotNil(saved.componentID)
        let data = try PropertyListEncoder().encode(saved)
        let restored = try PropertyListDecoder().decode(MetalSharpSelection.self, from: data)
        XCTAssertEqual(try restored.resolved(route: route, version: "17.0", environment: [:]), saved)
        try Data("other".utf8).write(to: bridge, options: .atomic)
        XCTAssertThrowsError(try restored.resolved(route: route, version: "17.0", environment: [:]))
    }

    func testICBModeRequiresMappedModulesAndNativeConfirmation() throws {
        let route = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: false)
        let selection = MetalSharpSelection(app: URL(filePath: "/tmp/engine"), backend: "dxmt", mullionMode: .pool)
        let mapped = try XCTUnwrap(RuntimeObservation(mappedFiles: [
            "lib/wine/aarch64-windows/libarm64ecfex.dll", "lib/mullion/aarch64-unix/winemetal.so",
            "lib/mullion/aarch64-windows/d3d12core.dll"
        ]))
        XCTAssertFalse(mapped.confirms(selection, route: route))
        let native = try XCTUnwrap(RuntimeObservation("""
        MacBottle Mullion ICB v2 mode=pool idleLimit=2147483648
        MacBottle Mullion ICB recovered mesh
        MacBottle ICB pool hits=16 commands=966656
        MacBottle ICB peak footprint=8589934592 metal=6689423360
        MacBottle ICB peak idle=668942336
        MacBottle ICB peak idle=0 metal=1 footprint=-1
        MacBottle ICB pool pressure=trim
        MacBottle ICB pool pressure=paused
        """))
        XCTAssertFalse(native.confirms(selection, route: route))
        let combined = mapped.merging(native)
        XCTAssertTrue(combined.confirms(selection, route: route))
        XCTAssertEqual(combined.poolIdleLimit, 2_147_483_648)
        XCTAssertEqual(combined.poolIdlePeak, 668_942_336)
        XCTAssertEqual(combined.metalSamplePeak, 6_689_423_360)
        XCTAssertEqual(combined.processFootprintPeak, 8_589_934_592)
        XCTAssertEqual(combined.poolHits, 16)
        XCTAssertEqual(combined.recoveredPipelines, 1)
        XCTAssertEqual(combined.poolTrimming, true)
        XCTAssertEqual(combined.poolPaused, true)
        let failed = combined.merging(RuntimeObservation("D3D12::error(): device removed"))
        XCTAssertFalse(failed.confirms(selection, route: route))
    }

    func testICBSubmissionOwnershipAndDiagnostics() throws {
        let log = "MacBottle ICB peak pinned=362807296 limit=536870912"
        let first = try XCTUnwrap(RuntimeObservation(log))
        let peak = first.merging(RuntimeObservation("MacBottle ICB peak pinned=2048 limit=536870912"))
        XCTAssertEqual(peak.poolPinnedPeak, 346 << 20)
        XCTAssertEqual(peak.poolLiveLimit, 512 << 20)
        for cause in ["unsafe reuse rejected", "lost ordered reuse", "stream lost ordered reuse"] {
            let text = "WARN: MacBottle ICB " + cause
            XCTAssertEqual(LaunchFailureHint.diagnose(output: text, code: 0), .icbReuse)
            XCTAssertEqual(peak.merging(RuntimeObservation(text)).presentationFailed, true)
        }
        XCTAssertEqual(RuntimeObservation("MacBottle ICB submission discarded")?.presentationFailed, true)
    }

    func testICBAllocationDenialExcludesSuccessfulRuntime() throws {
        let denied = "MacBottle ICB budget denied commands=966656 headroom=0"
        let observation = try XCTUnwrap(RuntimeObservation("""
        MacBottle Mullion ICB v3 mode=pool idleLimit=1073741824
        MacBottle ICB pool allocations=2 bytes=668942336 live=1337884672 idle=0
        MacBottle ICB peak active=668942336 blocks=2 live=1337884672 idle=668942336
        MacBottle ICB peak active=4096 blocks=1 live=4096 idle=0
        \(denied)
        """))
        XCTAssertEqual(observation.mullionMode, .pool)
        XCTAssertEqual(observation.poolLivePeak, 1_337_884_672)
        XCTAssertEqual(observation.poolActivePeak, 668_942_336)
        XCTAssertEqual(observation.poolActiveBlocks, 2)
        XCTAssertEqual(observation.presentationFailed, true)
        XCTAssertEqual(LaunchFailureHint.diagnose(output: denied, code: 0), .icbBudget)
    }

    func testDefaultLaunchModeIsFile() {
        let settings = ProgramSettings()
        XCTAssertEqual(settings.launchMode, .file)
        XCTAssertEqual(settings.launchCommand, "")
    }

    func testCommandModeRoundTrip() throws {
        var settings = ProgramSettings()
        settings.launchMode = .command
        settings.launchCommand = "winecfg"

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let data = try encoder.encode(settings)
        let decoded = try PropertyListDecoder().decode(ProgramSettings.self, from: data)

        XCTAssertEqual(decoded.launchMode, .command)
        XCTAssertEqual(decoded.launchCommand, "winecfg")
    }

    func testNativeJavaHomeRoundTrip() throws {
        var settings = ProgramSettings()
        settings.nativeJavaHome = "/Library/Java/JavaVirtualMachines/corretto-21.jdk/Contents/Home"

        let data = try PropertyListEncoder().encode(settings)
        let decoded = try PropertyListDecoder().decode(ProgramSettings.self, from: data)

        XCTAssertEqual(
            decoded.nativeJavaHome,
            "/Library/Java/JavaVirtualMachines/corretto-21.jdk/Contents/Home"
        )
    }

    func testLegacyPlistWithoutNativeJavaHomeDecodesAsNil() throws {
        let legacy: [String: Any] = ["arguments": "-window"]
        let data = try PropertyListSerialization.data(
            fromPropertyList: legacy, format: .xml, options: 0
        )
        let decoded = try PropertyListDecoder().decode(ProgramSettings.self, from: data)
        XCTAssertNil(decoded.nativeJavaHome)
    }

    func testLegacyPlistWithoutLaunchModeDefaultsToFile() throws {
        let legacy: [String: Any] = [
            "locale": "",
            "environment": [String: String](),
            "arguments": "-window",
            "recipeID": "steam.123"
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: legacy, format: .xml, options: 0
        )
        let decoded = try PropertyListDecoder().decode(ProgramSettings.self, from: data)

        XCTAssertEqual(decoded.launchMode, .file)
        XCTAssertEqual(decoded.launchCommand, "")
        XCTAssertEqual(decoded.arguments, "-window")
        XCTAssertEqual(decoded.recipeID, "steam.123")
    }
}
