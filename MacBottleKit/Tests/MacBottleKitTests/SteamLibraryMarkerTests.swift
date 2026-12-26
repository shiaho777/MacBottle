//
//  SteamLibraryMarkerTests.swift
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

final class SteamLibraryMarkerTests: XCTestCase {
    private var workDir: URL!

    override func setUp() {
        super.setUp()
        workDir = FileManager.default.temporaryDirectory
            .appending(path: "steam-marker-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: workDir)
        super.tearDown()
    }

    @MainActor
    private func makeBottle(_ name: String) throws -> Bottle {
        let url = workDir.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let bottle = Bottle(bottleUrl: url, inFlight: true)
        bottle.isAvailable = true
        return bottle
    }

    func testInstallAndPlayUseDifferentSteamRequests() throws {
        let prefix = try XCTUnwrap(workDir)
        let recipe = try XCTUnwrap(RecipeStore.shared.recipe(id: "steam.220"))
        let root = prefix.appending(path: "drive_c/Program Files (x86)/Steam")
        let library = root.appending(path: "steamapps")
        let game = library.appending(path: "common/Half-Life 2/hl2.exe")
        XCTAssertThrowsError(try SteamLaunch(prefix: prefix, recipe: recipe, game: game))
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data().write(to: root.appending(path: "Steam.exe"))
        let install = try XCTUnwrap(SteamLaunch(prefix: prefix, recipe: recipe))
        XCTAssertEqual(install.arguments(), ["steam://install/220"])
        XCTAssertThrowsError(try SteamLaunch(prefix: prefix, recipe: recipe, game: install.client))
        let play = try XCTUnwrap(SteamLaunch(prefix: prefix, recipe: recipe, game: game))
        XCTAssertEqual(play.arguments(["-windowed"]), ["-applaunch", "220", "-windowed"])
        let manifest = library.appending(path: "appmanifest_220.acf")
        for name in ["../other", "Half-Life 2"] {
            let data = "\"AppState\" { \"appid\" \"220\" \"installdir\" \"\(name)\" }"
            try Data(data.utf8).write(to: manifest)
            XCTAssertEqual(play.installedDirectory?.lastPathComponent, name == "Half-Life 2" ? name : nil)
        }
        let env = ["WINEPREFIX": prefix.path, "SteamAppId": "220"]
        let path = WinePath.windowsPath(for: game, inBottle: prefix)
        XCTAssertTrue(play.matches(["wine", path], environment: env, prefix: prefix))
        XCTAssertFalse(play.matches(["steam.exe", path], environment: env, prefix: prefix))
        XCTAssertFalse(play.matches([path], environment: env, prefix: root))
        let other = ["WINEPREFIX": prefix.path, "SteamAppId": "1"]
        XCTAssertFalse(play.matches([path], environment: other, prefix: prefix))
    }

    func testSteamRecipeRequiresCanonicalAppID() throws {
        for id in ["steam.0", "steam..220", "steam.220.beta", "steam.0220", "steam.4294967296", "steam.-1"] {
            let recipe = Recipe(id: id, title: "Example", dxVersion: .d3d9, minMacOS: "14.0", renderer: .dxvk,
                                installer: .steam, compatibility: .gold)
            XCTAssertNil(SteamAppID.parse(fromRecipeID: id))
            XCTAssertFalse(RecipeValidator.errors(for: recipe).isEmpty)
            XCTAssertThrowsError(try SteamLaunch(prefix: workDir, recipe: recipe))
        }
    }

    func testSteamBuildAndLaunchRequireMatchingManifest() throws {
        let prefix = try XCTUnwrap(workDir)
        let recipe = try XCTUnwrap(RecipeStore.shared.recipe(id: "steam.220"))
        let root = prefix.appending(path: "drive_c/Program Files/Steam")
        let library = root.appending(path: "steamapps")
        let game = library.appending(path: "common/Half-Life 2/bin/hl2.exe")
        let other = library.appending(path: "common/Half-Life 2 Demo/hl2.exe")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data().write(to: root.appending(path: "Steam.exe"))
        let file = library.appending(path: "appmanifest_220.acf")
        let text = #""AppState" { "appid" "220" "installdir" "Half-Life 2" "buildid" "456" }"#
        try Data(text.utf8).write(to: file)
        XCTAssertEqual(RuntimeSnapshot.version(of: game, recipe: recipe), "Steam 456")
        XCTAssertNil(RuntimeSnapshot.version(of: other, recipe: recipe))
        XCTAssertThrowsError(try SteamLaunch(prefix: prefix, recipe: recipe, game: other))
        let play = try XCTUnwrap(SteamLaunch(prefix: prefix, recipe: recipe, game: game))
        let env = ["WINEPREFIX": prefix.path, "SteamAppId": "220"]
        XCTAssertTrue(play.matches(["wine", "\"Z:\(game.path)\""], environment: env, prefix: prefix))
        XCTAssertFalse(play.matches([other.path], environment: env, prefix: prefix))
        let temporary = URL(filePath: "/private/tmp/macbottle-\(UUID().uuidString)/game.exe")
        let temporaryPlay = try XCTUnwrap(SteamLaunch(prefix: prefix, recipe: recipe, game: temporary))
        for path in [temporary.path, temporary.standardizedFileURL.path, "Z:" + temporary.path] {
            XCTAssertTrue(temporaryPlay.matches(["wine64-preloader", path], environment: env, prefix: prefix))
        }
        var conflict = env
        conflict["SteamGameId"] = "221"
        XCTAssertFalse(play.matches([game.path], environment: conflict, prefix: prefix))
        try Data(text.replacingOccurrences(of: "220", with: "221").utf8).write(to: file)
        XCTAssertNil(RuntimeSnapshot.version(of: game, recipe: recipe))
        XCTAssertThrowsError(try SteamLaunch(prefix: prefix, recipe: recipe, game: game))
    }

    func testProcessLookupTracksReplacementAndRejectsAnotherPrefix() throws {
        let prefix = try XCTUnwrap(workDir)
        let recipe = try XCTUnwrap(RecipeStore.shared.recipe(id: "steam.220"))
        let steam = prefix.appending(path: "drive_c/Program Files/Steam")
        try FileManager.default.createDirectory(at: steam, withIntermediateDirectories: true)
        try Data().write(to: steam.appending(path: "Steam.exe"))
        let game = steam.appending(path: "Fixture.exe")
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: game)
        let request = try XCTUnwrap(SteamLaunch(prefix: prefix, recipe: recipe, game: game))
        func spawn(_ folder: URL) throws -> Process {
            let child = Process()
            child.executableURL = game
            child.arguments = ["20"]
            child.environment = ["WINEPREFIX": folder.path, "SteamAppId": "220"]
            try child.run()
            return child
        }
        let wrong = try spawn(prefix.appending(path: "other"))
        defer { if wrong.isRunning { wrong.terminate() } }
        XCTAssertNil(BottleForceStop.gamePID(request, prefix: prefix))
        let first = try spawn(prefix)
        defer { if first.isRunning { first.terminate() } }
        XCTAssertEqual(BottleForceStop.gamePID(request, prefix: prefix), first.processIdentifier)
        let next = try spawn(prefix)
        defer { if next.isRunning { next.terminate() } }
        first.terminate()
        first.waitUntilExit()
        XCTAssertEqual(BottleForceStop.gamePID(request, prefix: prefix, current: first.processIdentifier),
                       next.processIdentifier)
    }

    @MainActor
    func testMarkAndFind() async throws {
        let plain = try makeBottle("plain")
        let shared = try makeBottle("shared")
        XCTAssertFalse(SteamLibraryMarker.isMarked(shared))
        try SteamLibraryMarker.mark(shared)
        XCTAssertTrue(SteamLibraryMarker.isMarked(shared))
        XCTAssertEqual(SteamLibraryMarker.find(in: [plain, shared]), shared)
    }

    @MainActor
    func testFindIgnoresUnavailableBottles() async throws {
        let shared = try makeBottle("shared")
        try SteamLibraryMarker.mark(shared)
        shared.isAvailable = false
        XCTAssertNil(SteamLibraryMarker.find(in: [shared]))
    }
}
