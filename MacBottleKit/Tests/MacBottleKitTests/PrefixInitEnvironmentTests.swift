//
//  PrefixInitEnvironmentTests.swift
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

@MainActor
final class PrefixInitEnvironmentTests: XCTestCase {
    private func makeBottle() throws -> (Bottle, URL) {
        let url = URL(fileURLWithPath: "/tmp/macbottle-init-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let bottle = Bottle(bottleUrl: url, inFlight: true)
        bottle.settings.name = "InitTest"
        return (bottle, url)
    }

    func testUnbootedPrefixDisablesMacDriver() throws {
        let (bottle, url) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertFalse(Wine.prefixBootComplete(bottle: bottle))
        let env = Wine.constructWineEnvironment(for: bottle)
        let overrides = env["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(overrides.contains("winemac.drv=d"))
    }

    func testBootCompletePrefixKeepsMacDriver() throws {
        let (bottle, url) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: url) }

        try Data().write(to: url.appending(path: ".update-timestamp"))
        XCTAssertTrue(Wine.prefixBootComplete(bottle: bottle))
        let env = Wine.constructWineEnvironment(for: bottle)
        let overrides = env["WINEDLLOVERRIDES"] ?? ""
        XCTAssertFalse(overrides.contains("winemac.drv=d"))
    }

    func testMacDriverOverrideMergesWithExistingOverrides() throws {
        let (bottle, url) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: url) }

        let env = Wine.constructWineEnvironment(
            for: bottle,
            environment: ["WINEDLLOVERRIDES": "dxgi,d3d11=n,b"]
        )
        let overrides = env["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(overrides.contains("winemac.drv=d"))
        XCTAssertTrue(overrides.contains("dxgi,d3d11=n,b"))
    }
}

extension PrefixInitEnvironmentTests {
    private func sealedPrefix(_ root: URL) throws -> GamePrefixImage {
        let manager = FileManager.default
        let clean = root.appending(path: "clean")
        let cache = root.appending(path: "cache")
        let users = clean.appending(path: "drive_c/users/player")
        try manager.createDirectory(at: users, withIntermediateDirectories: true)
        try manager.createDirectory(at: clean.appending(path: "drive_c/windows"), withIntermediateDirectories: true)
        try manager.createDirectory(at: cache, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: users.appending(path: "Documents"), withDestinationURL: root)
        for name in ["drive_c/windows/explorer.exe", ".update-timestamp", "user.reg", "userdef.reg", "Metadata.plist"] {
            try Data("clean".utf8).write(to: clean.appending(path: name))
        }
        let registry = "WINE REGISTRY Version 2\n\"MachineGuid\"=\"\(UUID().uuidString)\"\n"
        try Data(registry.utf8).write(to: clean.appending(path: "system.reg"))
        let image = GamePrefixImage(directory: cache, identity: "v1")
        try image.seal(cleanPrefix: clean)
        return image
    }

    func testTemplateResetsIdentityAndIsolatesFilesWithoutReplacingMetadata() throws {
        let (_, root) = try makeBottle()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        let image = try sealedPrefix(root)
        var registries = Set<Data>()
        for name in ["First", "Second"] {
            let game = root.appending(path: name)
            try manager.createDirectory(at: game, withIntermediateDirectories: false)
            let metadata = game.appending(path: "Metadata.plist")
            try Data(name.utf8).write(to: metadata)
            try image.install(into: game)
            XCTAssertEqual(try Data(contentsOf: metadata), Data(name.utf8))
            let docs = game.appending(path: "drive_c/users/player/Documents")
            XCTAssertTrue(GameLayout.directory(docs.deletingLastPathComponent(), "Documents"))
            XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: game.path + "/dosdevices/c:"), "../drive_c")
            registries.insert(try Data(contentsOf: game.appending(path: "system.reg")))
            let binary = game.appending(path: "drive_c/windows/explorer.exe")
            XCTAssertEqual(try Data(contentsOf: binary), Data("clean".utf8))
            try Data("changed".utf8).write(to: binary)
            XCTAssertThrowsError(try image.install(into: game))
            XCTAssertEqual(try Data(contentsOf: binary), Data("changed".utf8))
        }
        XCTAssertEqual(registries.count, 2)
    }

    func testTemplateRejectsStaleBuildUnexpectedLinksAndPartialUpdates() throws {
        let (_, root) = try makeBottle()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        let image = try sealedPrefix(root)
        let game = root.appending(path: "game")
        try manager.createDirectory(at: game, withIntermediateDirectories: false)
        XCTAssertFalse(GamePrefixImage(directory: image.directory, identity: "v2").exists)
        let prefix = image.directory.appending(path: "prefix")
        let outside = root.appending(path: "private.txt")
        try Data("private".utf8).write(to: outside)
        let link = prefix.appending(path: "drive_c/link")
        try manager.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try image.install(into: game))
        try manager.removeItem(at: link)
        try Data("modified".utf8).write(to: prefix.appending(path: "user.reg"))
        XCTAssertThrowsError(try image.install(into: game))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: game.path), [])
        XCTAssertEqual(try Data(contentsOf: outside), Data("private".utf8))
    }
}

extension PrefixInitEnvironmentTests {
    func testOfflineGameFontsPreserveOtherSettingsAndEscapeChineseNames() throws {
        let (bottle, root) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = WineRegistryFile.userRegistryURL(for: bottle)
        try Data("WINE REGISTRY Version 2\n[Other] 123\n\"Unrelated\"=\"kept\"\n".utf8).write(to: registry)
        let names = [("SimSun", "STHeiti"), ("宋体", "STHeiti"), ("新宋体", "STHeiti")]
        try WineRegistryFile.installGameFonts(bottle: bottle, substitutions: names)
        let first = try Data(contentsOf: registry)
        try WineRegistryFile.installGameFonts(bottle: bottle, substitutions: names)
        XCTAssertEqual(try Data(contentsOf: registry), first)
        let key = #"Software\\Wine\\Fonts\\Replacements"#
        XCTAssertEqual(WineRegistryFile.stringValue(bottle: bottle, keyPath: key, name: #"\x5b8b\x4f53"#), "STHeiti")
        XCTAssertEqual(WineRegistryFile.stringValue(bottle: bottle, keyPath: "Other", name: "Unrelated"), "kept")
    }
}
