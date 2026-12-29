//
//  GameInstaller.swift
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

import Foundation
import Observation
import MacBottleKit
import os.log

@MainActor
enum GameInstaller {
    static func installCJKFontSubstitutions(bottle: Bottle, offline: Bool = false) async {
        let fontsDir = bottle.url
            .appending(path: "drive_c")
            .appending(path: "windows")
            .appending(path: "Fonts")
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: fontsDir.path(percentEncoded: false)) {
            try? fileManager.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        }

        if let bundledFont = Bundle.main.url(forResource: "wqy-microhei", withExtension: "ttc") {
            let dest = fontsDir.appending(path: "wqy-microhei.ttc")
            if !fileManager.fileExists(atPath: dest.path(percentEncoded: false)) {
                try? fileManager.copyItem(at: bundledFont, to: dest)
            }
        }

        let substitutions: [(String, String)] = [
            ("SimSun", "STHeiti"),
            ("NSimSun", "STHeiti"),
            ("Microsoft YaHei", "STHeiti"),
            ("Microsoft YaHei UI", "STHeiti"),
            ("宋体", "STHeiti"),
            ("新宋体", "STHeiti"),
            ("MS UI Gothic", "STHeiti"),
            ("MS Gothic", "STHeiti"),
            ("Gulim", "STHeiti"),
            ("Batang", "STHeiti")
        ]

        if offline {
            do {
                try WineRegistryFile.installGameFonts(bottle: bottle, substitutions: substitutions)
                return
            } catch {
                Logger.wineKit.debug("GameInstaller: importing fonts through Wine")
            }
        }
        var reg = "Windows Registry Editor Version 5.00\n\n[HKEY_CURRENT_USER\\Software\\Wine\\Fonts\\Replacements]\n"
        for (windows, replacement) in substitutions {
            reg += "\"\(windows)\"=\"\(replacement)\"\n"
        }
        reg += "\n[HKEY_CURRENT_USER\\Software\\Wine\\Fonts]\n"
        reg += "\"WenQuanYi Micro Hei\"=\"wqy-microhei.ttc\"\n"

        let regURL = FileManager.default.temporaryDirectory
            .appending(path: "macbottle-fonts-\(UUID().uuidString).reg")
        do {
            try reg.write(to: regURL, atomically: true, encoding: .utf16)
            defer { try? FileManager.default.removeItem(at: regURL) }
            try await Wine.runWine(
                ["regedit", "/s", regURL.path(percentEncoded: false)],
                bottle: bottle
            )
        } catch {
            Logger.wineKit.debug("GameInstaller: font registration failed: \(error.localizedDescription)")
        }
    }
}

extension Notification.Name {
    static let macbottleInstalledGamesChanged = Notification.Name("app.macbottle.installedGamesChanged")
}

@MainActor
@Observable
final class DownloadCenter {
    static let shared = DownloadCenter()
    private(set) var jobs = GameTransfer.load()
    private(set) var stages: [UUID: GamePackage.Stage] = [:]
    private(set) var historyError: String?
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var playWhenDone = Set<UUID>()

    var count: Int { jobs.filter { $0.status.unfinished }.count }

    func contains(_ game: CatalogGame) -> Bool {
        jobs.contains { $0.status.unfinished && ($0.game.id == game.id || $0.game.sha256 == game.sha256) }
    }

    func enqueue(_ source: CatalogGame, play: Bool) {
        if !contains(source) {
            let job = GameTransfer(game: source)
            if play { playWhenDone.insert(job.id) }
            jobs.insert(job, at: 0)
            schedule()
        }
        NotificationCenter.default.post(name: .showDownloads, object: nil)
    }

    func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id && $0.status.unfinished }) else { return }
        if let task = tasks[id] {
            task.cancel()
        } else {
            jobs[index].status = .cancelled
            playWhenDone.remove(id)
            schedule()
        }
    }

    func clearHistory() {
        jobs.removeAll { !$0.status.unfinished }
        save()
    }

    private func save() {
        do {
            try GameTransfer.save(jobs)
            historyError = nil
        } catch {
            historyError = error.localizedDescription
        }
    }

    private func schedule() {
        while tasks.count < 2, let index = jobs.lastIndex(where: { $0.status == .waiting }) {
            jobs[index].status = .active
            let job = jobs[index]
            stages[job.id] = .downloading(0)
            tasks[job.id] = Task { await run(job) }
        }
        save()
    }

    private func run(_ job: GameTransfer) async {
        let id = job.id
        defer {
            stages[id] = nil
            tasks[id] = nil
            playWhenDone.remove(id)
            schedule()
        }
        do {
            try Task.checkCancellation()
            let result = try await install(job)
            if let index = jobs.firstIndex(where: { $0.id == id }) { jobs[index].status = .completed }
            NotificationCenter.default.post(name: .macbottleInstalledGamesChanged, object: nil)
            if playWhenDone.contains(id), !Task.isCancelled {
                GameOpener.shared.playWhenAvailable(result)
            }
        } catch {
            guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
            jobs[index].status = Task.isCancelled ? .cancelled : .failed
            jobs[index].message = Task.isCancelled ? nil : GameInstaller.message(for: error)
        }
    }

    private func install(_ job: GameTransfer) async throws -> InstalledGame {
        let source = job.game
        let store = InstalledGameRegistry.shared
        let center = self
        let task = Task.detached(priority: .utility) {
            let records = store.all()
            if let existing = records.first(where: { $0.id == source.libraryID || $0.packageDigest == source.sha256 }) {
                guard let file = existing.executableURL, FileManager.default.isReadableFile(atPath: file.path) else {
                    throw GamePackageError.missingEntry
                }
                return existing
            }
            let result = try await GamePackage.prepare(url: source.download, game: source, records: records) { stage in
                Task { @MainActor in
                    guard center.stages[job.id] != nil else { return }
                    center.stages[job.id] = stage
                }
            }
            var kept = false
            defer { if !kept { try? FileManager.default.removeItem(at: result.folder) } }
            try Task.checkCancellation()
            guard let entry = result.preferred else { throw GamePackageError.missingEntry }
            let game = InstalledGame.deferred(entry: entry, folder: result.folder, title: source.title,
                                              archive: result, source: source)
            let saved = try store.registerDownload(game)
            kept = saved.managedFolder == result.folder
            return saved
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }
}

extension Notification.Name {
    static let showDownloads = Notification.Name("app.macbottle.showDownloads")
    static let showEnvironment = Notification.Name("app.macbottle.showEnvironment")
    static let showGameLibrary = Notification.Name("app.macbottle.showGameLibrary")
}
