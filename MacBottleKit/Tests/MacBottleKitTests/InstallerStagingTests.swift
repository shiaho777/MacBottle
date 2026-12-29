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
        XCTAssertNil(InstalledGame(recipeID: "bad", bottleURL: path, mainExe: "C:/../bad.exe").executableURL)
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

    func testGOGUsesOnlyOneValidatedRelativeFileTask() throws {
        let game = try writeEXE("Store/bin/Game.exe")
        _ = try writeEXE("Store/Editor.exe")
        let folder = game.deletingLastPathComponent().deletingLastPathComponent()
        let entries = try GameEntry.discover(folder)
        let metadata = folder.appending(path: "goggame-123.info")
        func choose(_ path: String, args: String = "") throws -> URL? {
            let task: [String: Any] = ["isPrimary": true, "type": "FileTask", "path": path, "arguments": args]
            try JSONSerialization.data(withJSONObject: ["gameId": "123", "playTasks": [task]]).write(to: metadata)
            return GameEntry.preferred(in: entries, folder: folder, records: [])?.url
        }
        XCTAssertEqual(try choose("bin\\game.exe"), game)
        XCTAssertNil(try choose("bin/../Editor.exe"))
        XCTAssertNil(try choose("bin/game.exe", args: "/install"))
        XCTAssertNil(try choose("/Editor.exe"))
    }
}
