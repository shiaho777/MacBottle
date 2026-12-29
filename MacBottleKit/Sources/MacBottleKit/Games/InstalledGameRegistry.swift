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

public struct InstalledGame: Codable, Sendable, Equatable, Identifiable, Hashable {
    private enum CodingKeys: String, CodingKey {
        case id = "recipeID"
        case bottleURL, mainExe, installedAt, installerURL, sourceFolder, title, packageDigest, version, favorite
    }

    public let id: String
    public let bottleURL: URL
    public private(set) var mainExe: String?
    public let installedAt: Date
    public let installerURL: URL?
    public fileprivate(set) var sourceFolder: URL?

    public fileprivate(set) var title: String?
    fileprivate var favorite: Bool?
    public var isFavorite: Bool { favorite == true }
    public let packageDigest: String?
    public let version: String?

    public init(id: String, bottleURL: URL, mainExe: String?, installedAt: Date = Date(),
                installerURL: URL? = nil, sourceFolder: URL? = nil,
                title: String? = nil, packageDigest: String? = nil, version: String? = nil) {
        self.title = title
        self.packageDigest = packageDigest
        self.version = version
        self.installerURL = installerURL
        self.sourceFolder = sourceFolder
        self.id = id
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

    static func local(entry: GameEntry, bottle: URL, folder: URL?, installing: Bool,
                      title: String? = nil, packageDigest: String? = nil, game: CatalogGame? = nil) -> Self {
        let path = entry.url.resolvingSymlinksInPath().path
        let source = installing ? "installer" : "game"
        let key = ProgramRunLogStore.stableKey(for: bottle.resolvingSymlinksInPath().path + "/" + source + path)
        return Self(id: game?.libraryID ?? ("local." + key), bottleURL: bottle,
                    mainExe: installing ? nil : WinePath.windowsPath(for: entry.url, inBottle: bottle),
                    installerURL: installing ? entry.url : nil, sourceFolder: folder,
                    title: title ?? game?.title, packageDigest: packageDigest, version: game?.version)
    }

    func selecting(_ executable: URL) -> Self {
        var copy = self
        copy.mainExe = WinePath.windowsPath(for: executable, inBottle: bottleURL)
        if mainExe != nil, let folder = sourceFolder, !executable.path.hasPrefix(folder.path + "/") {
            copy.sourceFolder = nil
        }
        return copy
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

public struct LibraryGame: Identifiable, Sendable {
    public enum Order: String, Sendable {
        case recent, added, title
    }

    public let game: InstalledGame
    public let title: String
    public let lastLaunch: Date?
    public let playableFile: URL?
    public var id: String { game.id }

    public init(_ game: InstalledGame, bottleName: String? = nil) {
        self.game = game
        title = game.title ?? game.executableURL?.deletingPathExtension().lastPathComponent
            ?? bottleName ?? game.installerURL?.deletingPathExtension().lastPathComponent ?? game.id
        if let url = game.executableURL, FileManager.default.isReadableFile(atPath: url.path) {
            playableFile = url
            lastLaunch = try? ProgramSettings.saved(for: url, bottle: game.bottleURL)?.lastLaunchedAt
        } else {
            playableFile = nil
            lastLaunch = nil
        }
    }

    public func belongsBefore(_ other: Self, order: Order) -> Bool {
        switch order {
        case .recent:
            let left = lastLaunch ?? .distantPast
            let right = other.lastLaunch ?? .distantPast
            if left != right { return left > right }
        case .title:
            let comparison = title.localizedStandardCompare(other.title)
            if comparison != .orderedSame { return comparison == .orderedAscending }
        case .added:
            break
        }
        if game.installedAt != other.game.installedAt { return game.installedAt > other.game.installedAt }
        return id < other.id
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

    public func game(id: String) -> InstalledGame? {
        all().first(where: { $0.id == id })
    }

    // MARK: - Write

    public func record(_ game: InstalledGame) throws {
        lock.lock(); defer { lock.unlock() }
        try withFileLock {
            var games = loadLocked()
            games.removeAll(where: { $0.id == game.id })
            if let folder = game.sourceFolder {
                for index in games.indices where games[index].sourceFolder?.path == folder.path {
                    games[index].sourceFolder = nil
                }
            }
            games.append(game)
            try saveLocked(games)
        }
    }

    public func remove(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        try withFileLock {
            var games = loadLocked()
            let before = games.count
            games.removeAll(where: { $0.id == id })
            guard games.count != before else { return }
            try saveLocked(games)
        }
    }

    public func update(id: String, title: String? = nil, favorite: Bool? = nil, entry: GameEntry? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        try withFileLock {
            var games = loadLocked()
            guard let index = games.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
            var game = games[index]
            if let title {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= 120 else { throw CocoaError(.fileWriteInvalidFileName) }
                game.title = name
            }
            if let favorite { game.favorite = favorite }
            if let entry {
                guard entry.kind == .game || entry.kind == .launcher, entry.url != game.installerURL,
                      !games.contains(where: {
                          $0.id != id && $0.bottleURL == game.bottleURL && $0.matches(entry.url)
                      }) else { throw GameEntry.DiscoveryError.invalidFile }
                game = game.selecting(entry.url)
            }
            games[index] = game
            try saveLocked(games)
        }
    }

    /// Drop records whose bottle directory no longer exists. Callers run
    /// this when the Library refreshes so a deleted bottle does not keep
    /// showing its game as installed forever.
    @discardableResult
    public func reconcileExistingBottles(keeping registered: Set<URL> = []) -> Int {
        lock.lock(); defer { lock.unlock() }
        return (try? withFileLock { () -> Int in
            let games = loadLocked()
            let live = games.filter {
                registered.contains($0.bottleURL) || FileManager.default.fileExists(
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
            if let index = games.firstIndex(where: { $0.id == RecipeStore.witcherLegacy }),
               !games.contains(where: { $0.id == RecipeStore.witcherTwo }) {
                let old = games[index]
                let id = RecipeStore.migratedID(old.id, executable: old.mainExe)
                if id != old.id {
                    games[index] = InstalledGame(id: id, bottleURL: old.bottleURL,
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
