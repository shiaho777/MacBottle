//
//  InstalledGameRegistry.swift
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

import Darwin
import Foundation
import os.log

/// Persistent record of a game the user has installed via MacBottle.
///
/// Bridges two otherwise-disconnected worlds: a `Recipe` (metadata about
/// how to run a game) and a `Bottle` (a specific wine prefix on disk).
/// Pairing them is what turns "18 cards in the library" into "18 games
/// I can click Play on".
public struct InstalledGame: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let recipeID: String
    /// Bottle directory backing this installation.
    public let bottleURL: URL
    /// Fully-resolved Windows-side path of the main .exe, e.g.
    /// `C:\\Program Files\\Steam\\steam.exe`. Optional because the user
    /// may have completed the installer flow but not yet pointed us at
    /// the main executable.
    public let mainExe: String?
    public let installedAt: Date
    public let installerURL: URL?
    public fileprivate(set) var sourceFolder: URL?

    public var id: String { recipeID }

    public init(recipeID: String, bottleURL: URL, mainExe: String?, installedAt: Date = Date(),
                installerURL: URL? = nil, sourceFolder: URL? = nil) {
        self.installerURL = installerURL
        self.sourceFolder = sourceFolder
        self.recipeID = recipeID
        self.bottleURL = bottleURL
        self.mainExe = mainExe
        self.installedAt = installedAt
    }
}

public extension InstalledGame {
    var executableURL: URL? {
        guard let mainExe, !mainExe.isEmpty else { return nil }
        let path = mainExe.replacingOccurrences(of: "\\", with: "/")
        if path.lowercased().hasPrefix("c:/") {
            let drive = bottleURL.appending(path: "drive_c").standardizedFileURL
            let url = drive.appending(path: String(path.dropFirst(3))).standardizedFileURL
            return url.path.hasPrefix(drive.path + "/") ? url : nil
        }
        guard path.hasPrefix("/") else { return nil }
        return URL(filePath: path)
    }

    static func local(entry: GameEntry, bottle: URL, folder: URL?, installing: Bool) -> Self {
        let path = entry.url.resolvingSymlinksInPath().path
        let source = installing ? "installer" : "game"
        let key = ProgramRunLogStore.stableKey(for: bottle.resolvingSymlinksInPath().path + "/" + source + path)
        return Self(recipeID: "local." + key, bottleURL: bottle,
                    mainExe: installing ? nil : WinePath.windowsPath(for: entry.url, inBottle: bottle),
                    installerURL: installing ? entry.url : nil, sourceFolder: folder)
    }

    func selecting(_ executable: URL) -> Self {
        Self(recipeID: recipeID, bottleURL: bottleURL,
             mainExe: WinePath.windowsPath(for: executable, inBottle: bottleURL), installedAt: installedAt,
             installerURL: installerURL, sourceFolder: sourceFolder)
    }

    func remembering(_ folder: URL) -> Self {
        var copy = self
        copy.sourceFolder = folder
        return copy
    }

    func matches(_ file: URL) -> Bool {
        let path = file.resolvingSymlinksInPath().standardizedFileURL.path
        return [executableURL, installerURL].compactMap { $0 }.contains {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == path
        }
    }
}

public extension GameEntry {
    static func preferred(in entries: [Self], folder: URL?, records: [InstalledGame]) -> Self? {
        if let folder, let saved = records.first(where: { $0.sourceFolder?.path == folder.path }) {
            let main = saved.executableURL?.resolvingSymlinksInPath().path
            return entries.first { $0.url.path == main } ?? entries.first { $0.url.path == saved.installerURL?.path }
        }
        let playable = entries.filter { $0.kind == .game || $0.kind == .launcher }
        if let folder, GameLayout.protectedLauncher(in: folder, entries: playable) { return nil }
        if entries.count == 1 { return entries.first }
        if playable.count == 1 { return playable.first }
        return GameLayout.primary(in: playable, folder: folder)
    }

    @MainActor
    func matchingBottles(in bottles: [Bottle], records: [InstalledGame]) -> [Bottle] {
        let path = url.resolvingSymlinksInPath().path
        let owners = bottles.filter { bottle in
            let root = bottle.url.resolvingSymlinksInPath().standardizedFileURL.path
            return path.hasPrefix(root + "/drive_c/")
        }
        if let owner = owners.max(by: { $0.url.path.count < $1.url.path.count }) { return [owner] }
        let registered = records.filter { $0.matches(url) }.map { $0.bottleURL.resolvingSymlinksInPath().path }
        let matches = bottles.filter { registered.contains($0.url.resolvingSymlinksInPath().path) }
        if !matches.isEmpty { return matches }
        return bottles.filter { bottle in
            bottle.settings.pins.contains { $0.url?.resolvingSymlinksInPath().path == path }
                || FileManager.default.fileExists(
                    atPath: ProgramSettings.settingsURL(for: url, bottle: bottle.url).path
                )
        }
    }
}

/// Process-wide registry keeping `InstalledGame` records in
/// `Application Support/<bundleID>/installed-games.json`.
///
/// Designed as a simple NSLock-guarded file store: the data volume is
/// always tiny (one record per installed game), lookups are rare (only
/// when the Library view refreshes), and consistency matters more than
/// throughput. No ceremony needed.
public final class InstalledGameRegistry: @unchecked Sendable {
    public static let shared = InstalledGameRegistry()

    private let storeURL: URL
    private let lock = NSLock()

    public init(storeURL: URL? = nil) {
        if let storeURL {
            self.storeURL = storeURL
        } else {
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: Bundle.macBottleBundleIdentifier)
            self.storeURL = base.appending(path: "installed-games.json")
        }
    }

    // MARK: - Read

    public func all() -> [InstalledGame] {
        lock.lock(); defer { lock.unlock() }
        return withFileLock { loadLocked() }
    }

    public func game(forRecipe id: String) -> InstalledGame? {
        all().first(where: { $0.recipeID == id })
    }

    // MARK: - Write

    public func record(_ game: InstalledGame) throws {
        lock.lock(); defer { lock.unlock() }
        try withFileLock {
            var games = loadLocked()
            games.removeAll(where: { $0.recipeID == game.recipeID })
            if let folder = game.sourceFolder {
                for index in games.indices where games[index].sourceFolder?.path == folder.path {
                    games[index].sourceFolder = nil
                }
            }
            games.append(game)
            try saveLocked(games)
        }
    }

    public func remove(recipeID: String) throws {
        lock.lock(); defer { lock.unlock() }
        try withFileLock {
            var games = loadLocked()
            let before = games.count
            games.removeAll(where: { $0.recipeID == recipeID })
            guard games.count != before else { return }
            try saveLocked(games)
        }
    }

    /// Drop records whose bottle directory no longer exists. Callers run
    /// this when the Library refreshes so a deleted bottle does not keep
    /// showing its game as installed forever.
    @discardableResult
    public func reconcileExistingBottles() -> Int {
        lock.lock(); defer { lock.unlock() }
        return (try? withFileLock { () -> Int in
            let games = loadLocked()
            let live = games.filter {
                FileManager.default.fileExists(
                    atPath: $0.bottleURL.path(percentEncoded: false)
                )
            }
            guard live.count != games.count else { return 0 }
            try saveLocked(live)
            return games.count - live.count
        }) ?? 0
    }

    /// Cross-process exclusion. Two app instances (or the CLI and the
    /// app) previously read-modify-wrote the same JSON with only an
    /// in-process lock, silently dropping one side's update.
    private func withFileLock<T>(_ body: () throws -> T) rethrows -> T {
        let fileManager = FileManager.default
        let parent = storeURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let lockURL = storeURL.appendingPathExtension("lock")
        let descriptor = open(lockURL.path(percentEncoded: false), O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return try body() }
        defer { close(descriptor) }
        _ = flock(descriptor, LOCK_EX)
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    // MARK: - Locked helpers

    private func loadLocked() -> [InstalledGame] {
        guard let data = try? Data(contentsOf: storeURL) else { return [] }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var games = try decoder.decode([InstalledGame].self, from: data)
            if let index = games.firstIndex(where: { $0.recipeID == RecipeStore.witcherLegacy }),
               !games.contains(where: { $0.recipeID == RecipeStore.witcherTwo }) {
                let old = games[index]
                let id = RecipeStore.migratedID(old.recipeID, executable: old.mainExe)
                if id != old.recipeID {
                    games[index] = InstalledGame(recipeID: id, bottleURL: old.bottleURL,
                                                 mainExe: old.mainExe, installedAt: old.installedAt)
                    try? saveLocked(games)
                }
            }
            return games
        } catch {
            Logger.wineKit.error(
                "InstalledGameRegistry: decode failed, quarantining store: \(error.localizedDescription)"
            )
            quarantineCorruptStoreLocked()
            return []
        }
    }

    private func quarantineCorruptStoreLocked() {
        let backup = storeURL.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: storeURL, to: backup)
    }

    private func saveLocked(_ games: [InstalledGame]) throws {
        let parent = storeURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(games)
        try data.write(to: storeURL, options: .atomic)
    }
}
