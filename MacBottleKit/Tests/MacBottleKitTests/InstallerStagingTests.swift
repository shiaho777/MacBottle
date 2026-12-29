//
//  InstallerStagingTests.swift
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
import ZIPFoundation
@testable import MacBottleKit

final class InstallerStagingTests: XCTestCase {
    private var workDir: URL!
    private var bottleURL: URL!

    override func setUp() {
        super.setUp()
        workDir = FileManager.default.temporaryDirectory
            .appending(path: "installer-staging-\(UUID().uuidString)")
        bottleURL = workDir.appending(path: "bottle")
        try? FileManager.default.createDirectory(at: bottleURL, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: workDir)
        super.tearDown()
    }

    private func makeInstaller(named name: String) throws -> URL {
        let url = workDir.appending(path: name)
        try Data("installer".utf8).write(to: url)
        return url
    }

    func testCopiesOutsideInstallerIntoTheBottle() throws {
        let installer = try makeInstaller(named: "setup.exe")
        let staged = try InstallerStaging.stage(installer, inBottle: bottleURL)

        XCTAssertEqual(staged.lastPathComponent, "setup.exe")
        XCTAssertEqual(staged.deletingLastPathComponent().lastPathComponent, InstallerStaging.stagingFolderName)
        XCTAssertTrue(staged.path.hasPrefix(bottleURL.appending(path: "drive_c").path))
        XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: installer))
        XCTAssertTrue(FileManager.default.fileExists(atPath: installer.path), "source must stay in place")
    }

    func testInstallerAlreadyInsideBottleIsReturnedUnchanged() throws {
        let inside = bottleURL.appending(path: "drive_c/Games/setup.exe")
        try FileManager.default.createDirectory(
            at: inside.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("installer".utf8).write(to: inside)

        let staged = try InstallerStaging.stage(inside, inBottle: bottleURL)
        XCTAssertEqual(staged, inside)
    }

    func testNonASCIIInstallerNameIsReplaced() throws {
        let installer = try makeInstaller(named: "安装程序.exe")
        let staged = try InstallerStaging.stage(installer, inBottle: bottleURL)

        let name = staged.lastPathComponent
        XCTAssertTrue(name.hasPrefix("installer_"))
        XCTAssertEqual(staged.pathExtension, "exe")
        XCTAssertTrue(name.unicodeScalars.allSatisfy(\.isASCII))
    }

    func testRestagingReplacesThePreviousCopy() throws {
        let installer = try makeInstaller(named: "setup.exe")
        let first = try InstallerStaging.stage(installer, inBottle: bottleURL)

        try Data("new-build".utf8).write(to: installer)
        let second = try InstallerStaging.stage(installer, inBottle: bottleURL)

        XCTAssertEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: second), Data("new-build".utf8))
    }
}

extension InstallerStagingTests {
    private func writeEXE(_ path: String, dll: Bool = false) throws -> URL {
        let file = workDir.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: file, dll: dll)
        return file.resolvingSymlinksInPath()
    }

    func testPortableGameStaysWithResourcesAndHelpersAreIgnored() throws {
        let file = try writeEXE("中文 游戏/Win64/Game.EXE")
        let folder = file.deletingLastPathComponent().deletingLastPathComponent()
        let data = file.deletingLastPathComponent().appending(path: "Game_Data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        for helper in ["unins000.exe", "UnityCrashHandler64.exe", "CrashReportClient.exe", "redist/setup.exe",
                       "Win64/Game_Data/helper.exe", "vc_redist.x64.exe"] {
            _ = try writeEXE("中文 游戏/" + helper)
        }
        _ = try writeEXE("中文 游戏/DLL.exe", dll: true)
        let outside = try writeEXE("outside.exe")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "alias.exe"), withDestinationURL: outside)
        XCTAssertEqual(try GameEntry.discover(folder).map(\.url), [file])
        XCTAssertEqual(try GameEntry.discover(file).first?.kind, .game)
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bottleURL.appending(path: "drive_c").path))
    }

    func testInstallerAndLauncherRemainDistinctAndAmbiguityIsPreserved() throws {
        let launcher = try writeEXE("Title/Launcher.exe")
        let game = try writeEXE("Title/Bin/Title.exe")
        let setup = try writeEXE("Title/Title-Setup-3.exe")
        let folder = launcher.deletingLastPathComponent()
        let candidates = try GameEntry.discover(folder)
        XCTAssertEqual(candidates.map(\.url), [game, launcher, setup])
        XCTAssertEqual(candidates.map(\.kind), [.game, .launcher, .installer])
        XCTAssertNil(GameEntry.preferred(in: candidates, folder: folder, records: []))
        let single = candidates.filter { $0.kind != .launcher }
        XCTAssertEqual(GameEntry.preferred(in: single, folder: folder, records: [])?.url, game)
        let msi = folder.appending(path: "Windows.MSI")
        try Data([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]).write(to: msi)
        XCTAssertEqual(try GameEntry.discover(msi).first?.kind, .installer)
        XCTAssertEqual(try GameEntry.discover(try writeEXE("Uninstall.exe")).first?.kind, .utility)
        XCTAssertThrowsError(try GameEntry.discover(try makeInstaller(named: "broken.exe")))
        XCTAssertThrowsError(try GameEntry.discover(bottleURL))
    }

    func testFolderChoiceSurvivesReopenAndDoesNotSilentlySwitchExecutables() throws {
        let file = try writeEXE("Game/First.exe")
        let folder = file.deletingLastPathComponent()
        _ = try writeEXE("Game/Second.exe")
        let entries = try GameEntry.discover(folder)
        let store = InstalledGameRegistry(storeURL: workDir.appending(path: "choices.json"))
        for entry in entries {
            let game = InstalledGame.local(entry: entry, bottle: bottleURL, folder: nil, installing: false)
            try store.record(game.remembering(folder))
            XCTAssertEqual(GameEntry.preferred(in: entries, folder: folder, records: store.all()), entry)
        }
        XCTAssertEqual(store.all().filter { $0.sourceFolder != nil }.count, 1)
        XCTAssertNil(GameEntry.preferred(in: [entries[0]], folder: folder, records: store.all()))
    }

    func testRenamedInstallerSignaturesNeedConfirmation() throws {
        let nsis = Data([0xef, 0xbe, 0xad, 0xde]) + Data("NullsoftInst".utf8)
        for signature in [Data("Inno Setup Setup Data".utf8), nsis] {
            let url = try writeEXE("Download.exe")
            var bytes = try Data(contentsOf: url)
            bytes.append(signature)
            try bytes.write(to: url)
            XCTAssertEqual(try GameEntry.discover(url).first?.kind, .installer)
        }
    }

    @MainActor
    func testOwnerAndExactBindingsWinWithoutReusingUnrelatedBottles() throws {
        let bottle = Bottle(bottleUrl: bottleURL, isAvailable: true)
        let secondURL = workDir.appending(path: "bottle-other")
        try FileManager.default.createDirectory(at: secondURL, withIntermediateDirectories: true)
        let other = Bottle(bottleUrl: secondURL, isAvailable: true)
        let owned = try writeEXE("bottle-other/drive_c/Title/Game.exe")
        let entry = try XCTUnwrap(GameEntry.discover(owned).first)
        XCTAssertEqual(entry.matchingBottles(in: [bottle, other], records: []).map(\.url), [other.url])
        let local = try XCTUnwrap(GameEntry.discover(try writeEXE("one/Game.exe")).first)
        let another = try XCTUnwrap(GameEntry.discover(try writeEXE("two/Game.exe")).first)
        XCTAssertTrue(local.matchingBottles(in: [bottle], records: []).isEmpty)
        let record = InstalledGame.local(entry: local, bottle: bottle.url, folder: nil, installing: false)
        XCTAssertEqual(local.matchingBottles(in: [other, bottle], records: [record]).map(\.url), [bottle.url])
        XCTAssertTrue(another.matchingBottles(in: [bottle], records: [record]).isEmpty)
        XCTAssertNotEqual(record.id, InstalledGame.local(entry: another, bottle: bottle.url,
                                                           folder: nil, installing: false).id)
    }

    func testInstallerResumeAndPortableLibraryRoundTrip() throws {
        let store = InstalledGameRegistry(storeURL: workDir.appending(path: "library.json"))
        let installer = try XCTUnwrap(GameEntry.discover(try writeEXE("中文 安装包/setup.exe")).first)
        let path = bottleURL.resolvingSymlinksInPath()
        let folder = installer.url.deletingLastPathComponent()
        let pending = InstalledGame.local(entry: installer, bottle: path, folder: folder, installing: true)
        try store.record(pending)
        XCTAssertNil(store.all().first?.executableURL)
        let file = try writeEXE("bottle/drive_c/Games/游戏.exe")
        try store.record(pending.selecting(file))
        let saved = try XCTUnwrap(store.all().first)
        XCTAssertEqual(store.all().count, 1)
        XCTAssertEqual(saved.executableURL?.path, file.path)
        XCTAssertEqual(saved.sourceFolder, folder)
        XCTAssertTrue(saved.matches(installer.url))
        XCTAssertTrue(saved.matches(file))
        XCTAssertNil(InstalledGame(id: "bad", bottleURL: path, mainExe: "C:/../bad.exe").executableURL)
    }

    func testInstallerDetectsOnlyOneNewPlayableExecutable() throws {
        _ = try writeEXE("bottle/drive_c/Games/Existing.exe")
        let previous = try GameEntry.installedPrograms(in: bottleURL)
        for file in ["windows/tool.exe", "users/player/AppData/Temp/tmp.exe", "Games/unins000.exe"] {
            _ = try writeEXE("bottle/drive_c/" + file)
        }
        XCTAssertNil(try GameEntry.installedGame(in: bottleURL, since: previous))
        let exe = try writeEXE("bottle/drive_c/Program Files/Title/Title.exe")
        XCTAssertEqual(try GameEntry.installedGame(in: bottleURL, since: previous)?.url, exe)
        _ = try writeEXE("bottle/drive_c/Program Files/Title/Launcher.exe")
        XCTAssertNil(try GameEntry.installedGame(in: bottleURL, since: previous))
    }
}

extension InstallerStagingTests {
    func testGameLayoutsKeepBootstrapsAndSkipHelpers() throws {
        func selected(_ folder: String) throws -> URL? {
            let root = workDir.appending(path: folder).resolvingSymlinksInPath()
            return GameEntry.preferred(in: try GameEntry.discover(root), folder: root, records: [])?.url
        }
        let runner = try writeEXE("Title/Title.exe")
        _ = try writeEXE("Title/Title/Binaries/Win64/Title-Win64-Shipping.exe")
        _ = try writeEXE("Title/Engine/Binaries/Win64/UnrealPak.exe")
        _ = try writeEXE("Title/Engine/Extras/Redist/setup.exe")
        XCTAssertEqual(try selected("Title"), runner)
        let unity = try writeEXE("Unity/星空.exe")
        _ = try writeEXE("Unity/Launcher.exe")
        _ = try writeEXE("Unity/星空_Data/tools.exe")
        let player = try writeEXE("Unity/UnityPlayer.dll", dll: true)
        let handle = try FileHandle(forWritingTo: player)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("D3D11.dll".utf8))
        try handle.write(contentsOf: try XCTUnwrap("d3D12.DLL".data(using: .utf16LittleEndian)))
        try handle.close()
        XCTAssertEqual(try selected("Unity"), unity)
        let profile = try XCTUnwrap(PEImportScanner.gameProfile(at: unity))
        XCTAssertEqual(profile.graphicsAPIs, [.d3d11, .d3d12])
        XCTAssertNil(profile.requiredGraphicsAPI)
        XCTAssertEqual(GameLayout.dx11Argument(for: unity, profile: profile), "-force-d3d11")
        XCTAssertEqual(GameLayout.dx11Argument(for: runner, profile: profile), "-dx11")
        _ = try writeEXE("Unity/OtherGame.exe")
        XCTAssertNil(try selected("Unity"))
        _ = try writeEXE("Title/start_protected_game.exe")
        XCTAssertNil(try selected("Title"))
        XCTAssertNil(GameLayout.dx11Argument(for: runner, profile: profile))
        let rpg = try writeEXE("RPG/Game.exe")
        _ = try writeEXE("RPG/Launcher.exe")
        _ = try writeEXE("RPG/Game.ini")
        XCTAssertEqual(try selected("RPG"), rpg)
        let godot = try writeEXE("Godot/App.exe")
        _ = try writeEXE("Godot/App.console.exe")
        _ = try writeEXE("Godot/App.pck")
        XCTAssertEqual(try selected("Godot"), godot)
        let novel = try writeEXE("Novel/Book.exe")
        _ = try writeEXE("Novel/Book.py")
        _ = try writeEXE("Novel/renpy/script.py")
        _ = try writeEXE("Novel/game/data.rpa")
        _ = try writeEXE("Novel/lib/windows-x86_64/pythonw.exe")
        XCTAssertEqual(try selected("Novel"), novel)
    }

    func testStoreMetadataCannotChooseLaunchFile() throws {
        let game = try writeEXE("Store/bin/Game.exe")
        _ = try writeEXE("Store/Editor.exe")
        let folder = game.deletingLastPathComponent().deletingLastPathComponent()
        let entries = try GameEntry.discover(folder)
        let metadata = folder.appending(path: "goggame-123.info")
        let task: [String: Any] = ["isPrimary": true, "type": "FileTask", "path": "bin/Game.exe"]
        try JSONSerialization.data(withJSONObject: ["gameId": "123", "playTasks": [task]]).write(to: metadata)
        XCTAssertNil(GameEntry.preferred(in: entries, folder: folder, records: []))
        let selected = try XCTUnwrap(entries.first { $0.url == game })
        let saved = InstalledGame.deferred(entry: selected, folder: folder, title: "Selected")
        XCTAssertEqual(GameEntry.preferred(in: entries, folder: folder, records: [saved]), selected)
    }
}

extension InstallerStagingTests {
    private func archive(_ paths: [String], link: Bool = false) throws -> URL {
        let url = workDir.appending(path: UUID().uuidString + ".zip")
        let zip = try Archive(url: url, accessMode: .create, pathEncoding: nil)
        let exe = try writeEXE("Fixture.exe")
        for path in paths {
            try zip.addEntry(with: path, fileURL: exe, compressionMethod: .deflate)
        }
        if link {
            try zip.addEntry(with: "escape", type: .symlink, uncompressedSize: Int64(2)) { _, _ in Data("..".utf8) }
        }
        return url
    }

    func testPortableZIPRemembersChosenEntryAndKeepsFilesAfterOriginalIsRemoved() throws {
        let zip = try archive(["游戏/A.exe", "游戏/B.exe", "游戏/data/sprites.bin", "游戏/uninstall.exe"])
        let root = workDir.appending(path: "Games")
        let result = try GamePackage.unpack(zip, game: nil, root: root)
        XCTAssertNil(result.preferred)
        XCTAssertEqual(result.entries.map(\.name), ["A", "B"])
        let store = InstalledGameRegistry(storeURL: workDir.appending(path: "library.json"))
        let chosen = try XCTUnwrap(result.entries.last)
        let game = InstalledGame.local(entry: chosen, bottle: bottleURL, folder: result.folder, installing: false,
                                       title: "测试", packageDigest: result.digest)
        try store.record(game)
        let reopened = try GamePackage.unpack(zip, game: nil, records: store.all(), root: root)
        XCTAssertEqual(reopened.existing?.id, game.id)
        XCTAssertEqual(reopened.preferred, chosen)
        try FileManager.default.removeItem(at: zip)
        let saved = try XCTUnwrap(store.all().first)
        XCTAssertEqual(saved.title, "测试")
        XCTAssertEqual(try GameEntry.discover(XCTUnwrap(saved.executableURL)), [chosen])
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.folder.appending(path: "游戏/data/sprites.bin").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }

    func testPackagesRejectUnsafePathsLinksCollisionsAndNonGamesWithoutLeavingFiles() throws {
        let root = workDir.appending(path: "Games")
        for path in ["../escape", "folder/../../escape", "..\\escape", "/outside", "C:/outside", "gAmE.exe"] {
            let zip = try archive(["Game.exe", path])
            XCTAssertThrowsError(try GamePackage.unpack(zip, game: nil, root: root), path)
        }
        let link = try archive(["Game.exe"], link: true)
        XCTAssertThrowsError(try GamePackage.unpack(link, game: nil, root: root))
        let noGame = try archive(["setup.exe", "notes.txt"])
        XCTAssertThrowsError(try GamePackage.unpack(noGame, game: nil, root: root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "escape").path))
    }

    func testGameCatalogIsIndependentAndOnlyAcceptsValidatedNewerVersions() throws {
        let bundled = try GameCatalog.bundled()
        let game = try XCTUnwrap(bundled.games.first)
        XCTAssertTrue(bundled.games.allSatisfy { $0.libraryID.hasPrefix("game.") })
        let root = workDir.appending(path: "Games")
        let next = GameCatalog(schema: 1, revision: bundled.revision + 1, games: [game])
        let updated = try JSONEncoder().encode(next)
        XCTAssertEqual(try GameCatalog.apply(updated, in: root), next)
        let duplicate = GameCatalog(schema: 1, revision: next.revision + 1, games: [game, game])
        XCTAssertThrowsError(try GameCatalog.apply(JSONEncoder().encode(duplicate), in: root))
        for (key, value) in [("download", "http://example.org/test.zip"), ("executable", "../wrong.exe"),
                             ("sha256", ""), ("id", "steam.123"), ("homepage", "file:///tmp/")] {
            var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(game)) as? [String: Any])
            row[key] = value
            let bad = try JSONSerialization.data(withJSONObject: ["schema": 1, "revision": 100, "games": [row]])
            XCTAssertThrowsError(try GameCatalog.apply(bad, in: root), key)
        }
        XCTAssertEqual(try GameCatalog.apply(JSONEncoder().encode(bundled), in: root), next)
        XCTAssertEqual(try GameCatalog.current(in: root), next)
        try Data("{}".utf8).write(to: root.appending(path: "catalog.json"))
        XCTAssertEqual(try GameCatalog.current(in: root), bundled)
    }

    func testCatalogArchiveRequiresExactBytesDigestAndExecutable() throws {
        let zip = try archive(["Real.exe", "Other.exe"])
        let root = workDir.appending(path: "Games")
        let size = Int64(try Data(contentsOf: zip).count)
        let digest = ChunkedDownloader.sha256Hex(of: zip)
        let host = try XCTUnwrap(URL(string: "https://example.org/game.zip"))
        func game(_ file: String, bytes: Int64, checksum: String) -> CatalogGame {
            CatalogGame(id: "test", title: "Test", summary: "Game", summaryZH: nil, version: "1",
                        homepage: host, download: host, bytes: bytes, sha256: checksum, executable: file)
        }
        let wrongSize = game("Real.exe", bytes: size + 1, checksum: digest)
        let wrongDigest = game("Real.exe", bytes: size, checksum: String(repeating: "0", count: 64))
        let wrongEntry = game("Missing.exe", bytes: size, checksum: digest)
        for row in [wrongSize, wrongDigest, wrongEntry] {
            XCTAssertThrowsError(try GamePackage.unpack(zip, game: row, root: root))
        }
        let row = game("Real.exe", bytes: size, checksum: digest)
        let package = try GamePackage.unpack(zip, game: row, root: root)
        XCTAssertEqual(package.preferred?.name, "Real")
        let entry = try XCTUnwrap(package.preferred)
        let game = InstalledGame.deferred(entry: entry, folder: package.folder, title: row.title,
                                          archive: package, source: row)
        let store = InstalledGameRegistry(storeURL: workDir.appending(path: "library.json"))
        _ = try store.registerDownload(game)
        let saved = try XCTUnwrap(store.game(id: row.libraryID))
        XCTAssertEqual(saved.version, row.version)
        XCTAssertEqual(saved.managedFolder, package.folder)
        XCTAssertTrue(saved.needsEnvironment)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.bottleURL.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }
}

extension InstallerStagingTests {
    func testLibraryEditsRetainSettingsAndRejectInvalidEntries() throws {
        let first = try writeEXE("Portable/First.exe")
        let root = first.deletingLastPathComponent()
        let second = try writeEXE("Portable/Second.exe")
        let setup = try writeEXE("Portable/setup.exe")
        let registry = InstalledGameRegistry(storeURL: workDir.appending(path: "games.json"))
        let initial = InstalledGame(id: "test", bottleURL: bottleURL, mainExe: first.path, sourceFolder: root,
                                    title: "Original", packageDigest: "digest", version: "1.0")
        try registry.record(initial)
        try registry.update(id: initial.id, favorite: true)
        let replacement = try XCTUnwrap(GameEntry.discover(second).first)
        try registry.update(id: initial.id, title: "  新名字  ", entry: replacement)
        let saved = try XCTUnwrap(registry.game(id: initial.id))
        XCTAssertEqual(saved.title, "新名字")
        XCTAssertTrue(saved.isFavorite)
        XCTAssertEqual(saved.sourceFolder?.path, root.path)
        XCTAssertEqual(saved.packageDigest, initial.packageDigest)
        XCTAssertEqual(saved.bottleURL, initial.bottleURL)
        XCTAssertEqual(saved.version, initial.version)
        XCTAssertEqual(saved.executableURL?.path, second.path)
        let installer = try XCTUnwrap(GameEntry.discover(setup).first)
        XCTAssertThrowsError(try registry.update(id: initial.id, entry: installer))
        XCTAssertThrowsError(try registry.update(id: initial.id, title: "  "))
        let other = InstalledGame(id: "other", bottleURL: bottleURL, mainExe: first.path)
        try registry.record(other)
        XCTAssertThrowsError(try registry.update(id: other.id, entry: replacement))
        XCTAssertEqual(registry.game(id: initial.id), saved)
        try registry.remove(id: initial.id)
        XCTAssertThrowsError(try registry.update(id: initial.id, favorite: false))
        XCTAssertNil(registry.game(id: initial.id))
    }

    func testLibraryOrderingReadsLaunchDateWithoutCreatingSettings() throws {
        let first = try writeEXE("Old.exe")
        let second = try writeEXE("New.exe")
        let older = InstalledGame(id: "old", bottleURL: bottleURL, mainExe: first.path, installedAt: .distantPast,
                                  title: "Game 10")
        let newer = InstalledGame(id: "new", bottleURL: bottleURL, mainExe: second.path, title: "Game 2")
        let file = ProgramSettings.settingsURL(for: first, bottle: bottleURL)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var settings = ProgramSettings()
        settings.lastLaunchedAt = Date(timeIntervalSince1970: 1234)
        try settings.encode(to: file)
        let items = [LibraryGame(newer), LibraryGame(older)]
        XCTAssertTrue(items[1].belongsBefore(items[0], order: .recent))
        XCTAssertTrue(items[0].belongsBefore(items[1], order: .title))
        XCTAssertTrue(items[0].belongsBefore(items[1], order: .added))
        XCTAssertNil(try ProgramSettings.saved(for: second, bottle: bottleURL))
    }

    func testCatalogSearchUsesEveryTermAndSupportsLegacyEntries() throws {
        let source = try XCTUnwrap(GameCatalog.bundled().games.first)
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
        func decode() throws -> CatalogGame {
            let data = try JSONSerialization.data(withJSONObject: ["schema": 1, "revision": 1, "games": [row]])
            let parsed = try GameCatalog.parse(data)
            return try XCTUnwrap(parsed.games.first)
        }
        row["genre"] = "puzzle"
        row["keywords"] = ["迷宫", "Labyrinth"]
        let game = try decode()
        XCTAssertTrue(game.matches("  PUZZLE 迷宫  "))
        XCTAssertTrue(game.matches("labYRinth 新名字", including: ["我的新名字"]))
        XCTAssertFalse(game.matches("迷宫 unmatchedword"))
        row["keywords"] = ["  "]
        XCTAssertThrowsError(try decode())
        row["genre"] = nil
        row["keywords"] = nil
        row["cover"] = nil
        XCTAssertTrue(try decode().matches(source.title))
    }

    func testCatalogCoversAreBundledAndMatchThePublishedFiles() throws {
        let catalog = try GameCatalog.bundled()
        for game in catalog.games {
            let cover = try XCTUnwrap(game.cover, game.id)
            let url = try XCTUnwrap(cover.bundledURL, game.id)
            let data = try Data(contentsOf: url)
            XCTAssertTrue(cover.accepts(data), game.id)
            XCTAssertTrue(cover.valid(for: game.id))
            XCTAssertFalse(cover.valid(for: "../" + game.id))
        }
    }

    func testCoverCacheRequiresMatchingImageAndKeepsLocalCopy() throws {
        let game = try XCTUnwrap(GameCatalog.bundled().games.first)
        let cover = try XCTUnwrap(game.cover)
        let data = try Data(contentsOf: XCTUnwrap(cover.bundledURL))
        try cover.cache(data, in: workDir)
        XCTAssertThrowsError(try cover.cache(Data("not a cover".utf8), in: workDir))
        XCTAssertEqual(try Data(contentsOf: cover.cachedURL(in: workDir)), data)
        XCTAssertFalse(GameCover(file: "../sample.jpg", sha256: cover.sha256).valid(for: game.id))
        XCTAssertFalse(GameCover(file: cover.file, sha256: "bad").valid(for: game.id))
        let text = Data("text".utf8)
        let file = workDir.appending(path: "fake.jpg")
        try text.write(to: file)
        let fake = GameCover(file: "fake.jpg", sha256: ChunkedDownloader.sha256Hex(of: file))
        XCTAssertFalse(fake.accepts(text))
    }

    func testDownloadedCatalogPackages() throws {
        guard let path = ProcessInfo.processInfo.environment["MACBOTTLE_GAME_ARCHIVES"] else {
            throw XCTSkip("Set MACBOTTLE_GAME_ARCHIVES to validate downloaded games.")
        }
        let catalog = try GameCatalog.bundled()
        let requested = ProcessInfo.processInfo.environment["MACBOTTLE_GAME_IDS"] ?? ""
        let ids = Set(requested.split(separator: ",").map(String.init))
        let games = catalog.games.filter { ids.isEmpty || ids.contains($0.id) }
        XCTAssertFalse(games.isEmpty)
        if !ids.isEmpty { XCTAssertEqual(Set(games.map(\.id)), ids) }
        for game in games {
            let file = URL(filePath: path).appending(path: game.id + ".zip")
            let result = try GamePackage.unpack(file, game: game, root: workDir)
            defer { try? FileManager.default.removeItem(at: result.folder) }
            let entry = try XCTUnwrap(result.preferred)
            XCTAssertEqual(entry.url.path, result.folder.appending(path: game.executable).path)
            let saved = InstalledGame.local(entry: entry, bottle: bottleURL, folder: result.folder, installing: false,
                                            packageDigest: result.digest, game: game)
            XCTAssertEqual(saved.id, game.libraryID)
            XCTAssertEqual(saved.executableURL?.path, entry.url.path)
            XCTAssertEqual(try GameEntry.discover(XCTUnwrap(saved.executableURL)).first, entry)
        }
    }
}

extension InstallerStagingTests {
    func testFirstPlayBindsExistingRecordWithoutMovingFilesOrLosingEdits() throws {
        let file = try writeEXE("Local/Game.exe")
        let entry = try XCTUnwrap(GameEntry.discover(file).first)
        let game = InstalledGame.deferred(entry: entry, folder: file.deletingLastPathComponent(),
                                          title: "Portable", automaticRepair: false)
        let index = workDir.appending(path: "installed.json")
        let store = InstalledGameRegistry(storeURL: index)
        try store.record(game)
        XCTAssertFalse(FileManager.default.fileExists(atPath: game.bottleURL.path))
        XCTAssertEqual(store.reconcileExistingBottles(), 0)
        let loaded = try XCTUnwrap(InstalledGameRegistry(storeURL: index).game(id: game.id))
        XCTAssertTrue(loaded.needsEnvironment)
        XCTAssertTrue(loaded.canSwitchEnvironment)
        XCTAssertEqual(loaded.automaticRepair, false)
        XCTAssertEqual(LibraryGame(loaded).playableFile?.path, file.path)
        XCTAssertNil(GameStorage.removableFolder(for: loaded, among: [loaded], root: workDir))
        XCTAssertThrowsError(try store.uninstall(loaded, root: workDir))
        try store.update(id: game.id, title: "My game", favorite: true)
        let bound = try store.bind(loaded, to: bottleURL)
        XCTAssertTrue(bound.isFavorite)
        XCTAssertEqual(bound.title, "My game")
        XCTAssertEqual(bound.id, game.id)
        XCTAssertFalse(bound.needsEnvironment)
        XCTAssertNil(bound.previousEnvironment)
        XCTAssertThrowsError(try store.bind(loaded, to: workDir))
        XCTAssertEqual(bound.executableURL?.path, file.path)
        let other = workDir.appending(path: "NewEnvironment")
        let fresh = try store.bind(bound, to: other)
        XCTAssertEqual(fresh.previousEnvironment, bottleURL)
        XCTAssertEqual(GameStorage.references(bottleURL, among: store.all()).map(\.id), [game.id])
        XCTAssertEqual(GameStorage.references(other, among: store.all()).map(\.id), [game.id])
        let restored = try store.bind(fresh, to: bottleURL)
        XCTAssertEqual(restored.previousEnvironment, other)
        XCTAssertEqual(restored.executableURL?.path, file.path)
        XCTAssertEqual(store.all().count, 1)
    }

    func testInstallerAndSharedEnvironmentsStayProtected() throws {
        let store = InstalledGameRegistry(storeURL: workDir.appending(path: "installed.json"))
        let first = InstalledGame(id: "installed", bottleURL: bottleURL, mainExe: "C:\\Games\\A.exe")
        let second = InstalledGame(id: "other", bottleURL: bottleURL, mainExe: "C:\\Games\\B.exe")
        try store.record(first)
        try store.record(second)
        XCTAssertFalse(first.canSwitchEnvironment)
        XCTAssertThrowsError(try store.bind(first, to: workDir))
        XCTAssertEqual(GameStorage.references(bottleURL, among: store.all()).count, 2)
        try store.remove(id: first.id)
        XCTAssertEqual(GameStorage.references(bottleURL, among: store.all()).map(\.id), [second.id])
        XCTAssertFalse(GameStorage.isEnvironment(workDir))
    }

    func testArchiveOwnershipDeduplicationAndSharedPaths() throws {
        let root = workDir.appending(path: "Games")
        let store = InstalledGameRegistry(storeURL: workDir.appending(path: "installed.json"))
        let zip = try archive(["MyGame.exe", "Other.exe", "levels/data.bin"])
        let package = try GamePackage.unpack(zip, game: nil, root: root)
        let entry = try XCTUnwrap(package.entries.first)
        let game = InstalledGame.deferred(entry: entry, folder: package.folder, title: "Demo", archive: package)
        let other = InstalledGame.deferred(entry: entry, folder: package.folder, title: "Again", archive: package)
        try store.record(game)
        XCTAssertEqual(try store.registerDownload(other).id, game.id)
        XCTAssertEqual(store.all().count, 1)
        XCTAssertEqual(GameStorage.removableFolder(for: game, among: store.all(), root: root), package.folder)
        XCTAssertNil(GameStorage.removableFolder(for: game, among: store.all(), root: workDir))
        XCTAssertGreaterThan(try GameStorage.size(of: package.folder), 0)
        let extra = try XCTUnwrap(package.entries.last)
        let shared = InstalledGame.local(entry: extra, bottle: bottleURL, folder: nil, installing: false)
        try store.record(shared)
        XCTAssertNil(GameStorage.removableFolder(for: game, among: store.all(), root: root))
        XCTAssertThrowsError(try store.uninstall(game, root: root))
        try store.remove(id: shared.id)
        let moved = workDir.appending(path: "External")
        try FileManager.default.moveItem(at: package.folder, to: moved)
        try FileManager.default.createSymbolicLink(at: package.folder, withDestinationURL: moved)
        XCTAssertThrowsError(try store.uninstall(game, root: root))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appending(path: "MyGame.exe").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
        XCTAssertEqual(store.all().count, 1)
    }

    func testDownloadHistorySeparatesInterruptedJobsWithoutResuming() throws {
        let source = try XCTUnwrap(GameCatalog.bundled().games.first)
        let file = workDir.appending(path: "Games/downloads.json")
        let states: [GameTransfer.Status] = [.active, .waiting, .completed, .failed, .cancelled]
        let jobs = states.map { status in
            var job = GameTransfer(game: source)
            job.status = status
            return job
        }
        try GameTransfer.save(jobs, at: file)
        let restored = GameTransfer.load(at: file)
        XCTAssertEqual(restored.map(\.id), jobs.map(\.id))
        XCTAssertEqual(restored.map(\.status), [.interrupted, .interrupted, .completed, .failed, .cancelled])
        XCTAssertFalse(restored.contains { $0.status.unfinished })
        try GameTransfer.save([], at: file)
        XCTAssertTrue(GameTransfer.load(at: file).isEmpty)
    }
}
