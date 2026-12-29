//
//  SteamLibraryMarker.swift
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

import Foundation

/// Marks a bottle as the shared Steam library. One bottle can host many
/// Steam titles, their depot cache, and a single Steam client, instead of
/// duplicating that tree per game.
public enum SteamLibraryMarker {
    public static let fileName = ".macbottle_steam_library"

    public static func isMarked(_ bottle: Bottle) -> Bool {
        FileManager.default.fileExists(
            atPath: url(for: bottle).path(percentEncoded: false)
        )
    }

    public static func mark(_ bottle: Bottle) throws {
        try Data().write(to: url(for: bottle), options: .atomic)
    }

    @MainActor
    public static func find(in bottles: [Bottle]) -> Bottle? {
        bottles
            .filter(\.isAvailable)
            .first(where: isMarked)
    }

    private static func url(for bottle: Bottle) -> URL {
        bottle.url.appending(path: fileName)
    }
}

struct SteamManifest {
    let directory: URL
    let build: UInt64?

    static func library(containing game: URL) -> URL? {
        var folder = game.standardizedFileURL.deletingLastPathComponent()
        while folder.path != "/" {
            let parent = folder.deletingLastPathComponent()
            if folder.lastPathComponent.lowercased() == "common",
               parent.lastPathComponent.lowercased() == "steamapps" { return parent }
            guard folder.path != parent.path else { break }
            folder = parent
        }
        return nil
    }

    static func read(in library: URL, appID: Int) throws -> Self? {
        let file = library.appending(path: "appmanifest_\(appID).acf")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let text = try String(contentsOf: file, encoding: .utf8)
        guard let state = (try? VDF.parse(text))?["AppState"],
              state["appid"]?.stringValue == String(appID),
              let name = state["installdir"]?.stringValue, !name.isEmpty,
              !name.contains("/"), !name.contains("\\"), !name.contains(":"),
              name != ".", name != ".." else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
        }
        return Self(directory: library.appending(path: "common").appending(component: name),
                    build: state["buildid"]?.stringValue.flatMap(UInt64.init))
    }

    func contains(_ game: URL) -> Bool {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL.path
        return game.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root + "/")
    }
}

public struct SteamLaunch: Sendable {
    public let client: URL
    public let appID: Int
    let game: URL?

    public init?(prefix: URL, recipe: Recipe, game: URL? = nil) throws {
        guard recipe.installer == .steam else { return nil }
        guard let id = SteamAppID.parse(fromRecipeID: recipe.id) else { throw CocoaError(.fileReadCorruptFile) }
        let candidates = ["Program Files (x86)", "Program Files"].flatMap { folder in
            ["Steam.exe", "steam.exe"].map { prefix.appending(path: "drive_c/\(folder)/Steam/\($0)") }
        }
        guard let client = candidates.first(where: {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: candidates[0].path])
        }
        if let game, game.resolvingSymlinksInPath().lastPathComponent.lowercased() == "steam.exe" {
            throw NSError(domain: "MacBottle.Steam", code: 3, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "steam.selectGame",
                                                   defaultValue: "Select the game's executable instead of Steam.exe.")
            ])
        }
        if let game, let library = SteamManifest.library(containing: game),
           let manifest = try SteamManifest.read(in: library, appID: id), !manifest.contains(game) {
            throw NSError(domain: "MacBottle.Steam", code: 4, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "steam.wrongGame",
                    defaultValue: "Select an executable in the Steam installation folder for this game.")
            ])
        }
        self.client = client
        appID = id
        self.game = game
    }

    public func arguments(_ extra: [String] = []) -> [String] {
        game == nil ? ["steam://install/\(appID)"] : ["-applaunch", String(appID)] + extra
    }

    public func requestInstall(in bottle: Bottle) throws {
        let process = Process()
        let engine = WineEngineRegistry.shared.current
        process.executableURL = engine.wineBinary
        process.arguments = [client.path] + arguments()
        process.currentDirectoryURL = client.deletingLastPathComponent()
        process.environment = Wine.constructWineEnvironment(for: bottle, executableURL: client, engine: engine)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    public var installedDirectory: URL? {
        let root = client.deletingLastPathComponent().appending(path: "steamapps")
        return try? SteamManifest.read(in: root, appID: appID)?.directory
    }

    func matches(_ arguments: [String], environment: [String: String], prefix: URL) -> Bool {
        guard let game, let actual = environment["WINEPREFIX"], actual.hasPrefix("/"),
              URL(filePath: actual).resolvingSymlinksInPath().path == prefix.resolvingSymlinksInPath().path else {
            return false
        }
        for key in ["SteamAppId", "SteamGameId"] {
            if let value = environment[key], value != String(appID) { return false }
        }
        let hostPaths = [game.path, game.standardizedFileURL.path, game.resolvingSymlinksInPath().path]
        let paths = hostPaths + hostPaths.map { "Z:" + $0 } + [WinePath.windowsPath(for: game, inBottle: prefix)]
        func normalized(_ path: String) -> String {
            path.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .replacingOccurrences(of: "\\", with: "/").lowercased()
        }
        guard let executable = arguments.lazy.map(normalized).first(where: { $0.hasSuffix(".exe") }) else {
            return false
        }
        return paths.contains { normalized($0) == executable }
    }

    func run(context: Wine.ZeroPathLaunchContext, bottle: Bottle, args: [String]) async throws -> Int32 {
        defer {
            try? context.lease.close()
            RuntimeCacheManager.schedule(for: bottle)
        }
        guard let game else { throw CocoaError(.fileNoSuchFile) }
        let capture = try ProgramRunLogStore.prepareRunCapture(
            programURL: game, bottle: bottle, runtime: context.runtime, choice: context.choice
        )
        let id = capture.record.id
        let store = await ProgramRunLogStore.shared
        await store.adoptPreparedCapture(capture)
        defer { try? capture.fileHandle.close() }
        var sampling: Task<RuntimeObservation?, Never>?
        defer { sampling?.cancel() }
        do {
            guard BottleForceStop.gamePID(self, prefix: bottle.url) == nil else {
                throw NSError(domain: "MacBottle.Steam", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "steam.alreadyRunning",
                                                       defaultValue: "Game is already running.")
                ])
            }
            let process = Process()
            process.executableURL = context.launchEngine.wineBinary
            process.arguments = [client.path] + arguments(args)
            process.currentDirectoryURL = client.deletingLastPathComponent()
            var environment = Wine.constructWineEnvironment(
                for: bottle, environment: context.resolvedEnvironment, executableURL: game,
                engine: context.launchEngine, useBottleDXVK: false, renderer: context.runtime.renderer,
                moltenVK: context.moltenVK
            )
            let rule = try DXVKGameConf.scopeSteam(game: game, prefix: bottle.url, runtime: context.runtime,
                                                     environment: &environment)
            defer { rule?.release() }
            if rule != nil {
                environment["DXVK_ASYNC"] = context.resolvedEnvironment["DXVK_ASYNC"]
                    ?? ProcessInfo.processInfo.environment["DXVK_ASYNC"]
            }
            let scope = rule?.name
            process.environment = environment
            let audit = RuntimeCacheAudit(prefix: bottle.url, runtime: context.runtime,
                                          environment: environment, bottle: bottle)
            let requested = environment.filter { Self.watchedKeys.contains($0.key) }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            capture.fileHandle.write(line: "Steam AppID \(appID), client pid \(process.processIdentifier)\n")
            let deadline = ContinuousClock.now + .seconds(90)
            var current: Int32?
            var missingSince: ContinuousClock.Instant?
            while current != nil || ContinuousClock.now < deadline {
                if let pid = BottleForceStop.gamePID(self, prefix: bottle.url, current: current) {
                    missingSince = nil
                    if pid != current {
                        capture.fileHandle.write(line: "Game pid \(pid)\n")
                        await store.attachHostProcess(runID: id, processID: pid)
                        if current == nil { await ProgramLaunchCoordinator.shared.observedProcess(programURL: game) }
                        sampling?.cancel()
                        let root = context.launchEngine.libraryRoot
                        let snapshot = context.runtime.snapshot
                        sampling = Task {
                            await sample(pid: pid, prefix: bottle.url, root: root, snapshot: snapshot,
                                         rule: (requested, scope))
                        }
                        current = pid
                    }
                } else if current != nil {
                    let firstMiss = missingSince ?? ContinuousClock.now
                    missingSince = firstMiss
                    if ContinuousClock.now >= firstMiss + .seconds(2) {
                        capture.fileHandle.write(line: "Steam game ended. Exit code unavailable.\n")
                        sampling?.cancel()
                        let observed = await sampling?.value
                        let caches = observed?.environmentDifferences?.isEmpty == true ? audit.finish() : nil
                        await store.finishRun(runID: id, exitCode: nil, observation: observed, caches: caches)
                        return 0
                    }
                } else if !process.isRunning && process.terminationStatus != 0 {
                    break
                }
                try await Task.sleep(for: .milliseconds(500))
            }
            throw NSError(domain: "MacBottle.Steam", code: 2, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "steam.unconfirmed",
                defaultValue: "Sent to Steam. Could not confirm the game process. Check Steam and the selected EXE.")
            ])
        } catch {
            capture.fileHandle.write(line: error.localizedDescription + "\n")
            await store.finishRun(runID: id, exitCode: -1)
            throw error
        }
    }
}

private extension SteamLaunch {
    static let watchedKeys = ["DXVK_CONFIG_FILE", "DXVK_CONFIG", "DXVK_ASYNC", "DXVK_FRAME_RATE",
                              "DXVK_SHADER_CACHE_PATH", "DXVK_STATE_CACHE_PATH", "DXMT_SHADER_CACHE_PATH",
                              "DXVK_SHADER_CACHE", "DXVK_STATE_CACHE", "DXVK_PIPELINE_REPLAY", "DXMT_SHADER_CACHE",
                              "WINEDLLOVERRIDES", "WINEESYNC", "WINEMSYNC", "VKD3D_CONFIG", "WINE_COMPATDB_FILE"]

    func sample(pid: Int32, prefix: URL, root: URL, snapshot: RuntimeSnapshot?,
                rule: (environment: [String: String], name: String?)) async -> RuntimeObservation? {
        guard let actual = BottleForceStop.gameEnvironment(self, prefix: prefix, pid: pid) else { return nil }
        let differences = Self.watchedKeys.filter { rule.environment[$0] != actual[$0] }
        var evidence = RuntimeObservation(processID: pid, differences: differences, scope: rule.name)
        guard let snapshot else { return evidence }
        for delay in [1, 3, 8, 18, 35] {
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
            guard BottleForceStop.gameEnvironment(self, prefix: prefix, pid: pid) != nil else { break }
            let paths = await RuntimeObservation.mappedPaths(pid)
            guard BottleForceStop.gameEnvironment(self, prefix: prefix, pid: pid) != nil else { break }
            evidence.inspect(paths, snapshot: snapshot, root: root, prefix: prefix)
            if evidence.graphics != nil || evidence.ambiguousMapping { break }
        }
        return evidence
    }
}

public enum SteamAppID {
    public static func parse(fromRecipeID recipeID: String) -> Int? {
        guard recipeID.hasPrefix("steam."), let id = UInt32(recipeID.dropFirst(6)),
              id > 0, recipeID == "steam.\(id)" else { return nil }
        return Int(id)
    }
}
