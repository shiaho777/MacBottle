//
//  InstalledGameRegistryTests.swift
//  MacBottleKitTests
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

final class InstalledGameRegistryTests: XCTestCase {

    private func makeTempStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "macbottle-registry-\(UUID().uuidString)")
            .appending(path: "installed-games.json")
    }

    private func makeGame(id: String) -> InstalledGame {
        InstalledGame(
            id: id,
            bottleURL: URL(fileURLWithPath: "/tmp/bottles/\(id)"),
            mainExe: "C:\\game.exe"
        )
    }

    func testWitcherMigrationNeedsGameEvidence() throws {
        let file = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let registry = InstalledGameRegistry(storeURL: file)
        let old = RecipeStore.witcherLegacy
        let new = RecipeStore.witcherTwo
        let game = InstalledGame(id: old, bottleURL: file.deletingLastPathComponent(),
                                 mainExe: "C:\\Games\\The Witcher 2\\bin\\witcher2.exe")
        try registry.record(game)
        XCTAssertEqual(registry.game(id: new)?.mainExe, game.mainExe)
        XCTAssertNil(registry.game(id: old))
        try registry.record(makeGame(id: old))
        XCTAssertEqual(registry.all().count, 2)
        XCTAssertEqual(RecipeStore.migratedID(old, executable: "C:\\Witcher\\witcher.exe"), old)
        XCTAssertEqual(RecipeStore.shared.recipe(id: new)?.title, "The Witcher 2: Assassins of Kings")
    }

    func testExistingLibraryIsReadableWithoutACatalogOrNewFields() throws {
        let file = makeTempStoreURL()
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = ["recipeID": "local.test", "bottleURL": folder.absoluteString,
                      "mainExe": "C:/game.exe", "installedAt": "2026-12-26T15:00:00Z"]
        try JSONSerialization.data(withJSONObject: [record]).write(to: file)
        let saved = try XCTUnwrap(InstalledGameRegistry(storeURL: file).game(id: "local.test"))
        XCTAssertNil(saved.packageDigest)
        XCTAssertEqual(saved.executableURL?.path, folder.appending(path: "drive_c/game.exe").path)
    }

    func testRecordRoundTripAndRemove() throws {
        let storeURL = makeTempStoreURL()
        let registry = InstalledGameRegistry(storeURL: storeURL)

        try registry.record(makeGame(id: "steam.1"))
        try registry.record(makeGame(id: "steam.2"))
        XCTAssertEqual(registry.all().map(\.id).sorted(), ["steam.1", "steam.2"])

        try registry.remove(id: "steam.1")
        XCTAssertEqual(registry.all().map(\.id), ["steam.2"])
    }

    func testCorruptStoreIsQuarantinedNotOverwritten() throws {
        let storeURL = makeTempStoreURL()
        let registry = InstalledGameRegistry(storeURL: storeURL)
        try registry.record(makeGame(id: "steam.1"))

        let garbage = "{ this is not json"
        try garbage.write(to: storeURL, atomically: true, encoding: .utf8)

        XCTAssertTrue(registry.all().isEmpty)

        try registry.record(makeGame(id: "steam.2"))

        XCTAssertEqual(registry.all().map(\.id), ["steam.2"])
        let backup = storeURL.appendingPathExtension("corrupt")
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), garbage)
    }

    func testReconcileDropsRecordsForMissingBottles() throws {
        let storeURL = makeTempStoreURL()
        let registry = InstalledGameRegistry(storeURL: storeURL)
        let liveBottle = FileManager.default.temporaryDirectory
            .appending(path: "macbottle-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: liveBottle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: liveBottle) }

        try registry.record(InstalledGame(
            id: "steam.live",
            bottleURL: liveBottle,
            mainExe: "C:\\game.exe"
        ))
        try registry.record(InstalledGame(
            id: "steam.gone",
            bottleURL: URL(fileURLWithPath: "/tmp/does-not-exist-\(UUID().uuidString)"),
            mainExe: "C:\\game.exe"
        ))

        let unmounted = try XCTUnwrap(registry.game(id: "steam.gone")?.bottleURL)
        XCTAssertEqual(registry.reconcileExistingBottles(keeping: [unmounted]), 0)
        XCTAssertNotNil(registry.game(id: "steam.gone"))
        XCTAssertEqual(registry.reconcileExistingBottles(), 1)
        XCTAssertEqual(registry.all().map(\.id), ["steam.live"])
    }
}
