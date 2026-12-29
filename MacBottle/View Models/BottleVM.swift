//
//  BottleVM.swift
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
import AppKit
import SemanticVersion
import MacBottleKit
import os.log

@MainActor
@Observable
final class BottleVM {
    static let shared = BottleVM()

    var bottlesList = BottleData()
    var bottles: [Bottle] = []
    @ObservationIgnored var preparingGames = Set<String>()

    func loadBottles() {
        bottles = bottlesList.loadBottles()
    }

    func countActive() -> Int {
        return bottles.filter { $0.isAvailable == true }.count
    }

    func steamLibraryBottle() -> Bottle? {
        SteamLibraryMarker.find(in: bottles)
    }

    func markSteamLibrary(_ bottle: Bottle) {
        try? SteamLibraryMarker.mark(bottle)
    }

    func createNewBottle(bottleName: String, winVersion: WinVersion, bottleURL: URL) -> URL {
        let url = bottleURL.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        Task {
            do {
                _ = try await createBottle(named: bottleName, version: winVersion, at: url)
            } catch {
                Self.presentCreationError(error)
            }
        }
        return url
    }

    func createBottle(named name: String, version: WinVersion = .win10,
                      at location: URL? = nil, game: URL? = nil, recipe: Recipe? = nil,
                      preparation: (@MainActor @Sendable (String) -> Void)? = nil) async throws -> Bottle {
        guard EngineInstaller.isEngineInstalled() else { throw BottleCreationError.wineNotInstalled }
        guard FileManager.default.isExecutableFile(atPath: Wine.wineBinary.path) else {
            throw BottleCreationError.wineBinaryMissing(Wine.wineBinary.path)
        }
        let parent = UserDefaults.standard.url(forKey: "defaultBottleLocation") ?? BottleData.defaultBottleDir
        let url = location ?? parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        let bottle = Bottle(bottleUrl: url, inFlight: true)
        bottle.settings.windowsVersion = version
        bottle.settings.name = name
        bottles.append(bottle)
        do {
            try await Wine.withInitialGameEngine(for: game, bottle: bottle, recipe: recipe) {
                var cloned = false
                if let preparation {
                    cloned = try await Wine.prepareGamePrefix(bottle, version: version, progress: preparation)
                } else {
                    try await Wine.initializePrefix(bottle, version: version)
                }
                preparation?(String(localized: "open.prefix.fonts"))
                let wineVersion = try await Wine.wineVersion()
                bottle.settings.wineVersion = SemanticVersion(wineVersion) ?? SemanticVersion(0, 0, 0)
                if game != nil { await GameInstaller.installCJKFontSubstitutions(bottle: bottle, offline: cloned) }
            }
            guard files.fileExists(atPath: url.appending(path: "Metadata.plist").path) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try bottlesList.register(url)
            bottle.inFlight = false
            bottle.isAvailable = true
            if !bottles.contains(where: { $0.url == url }) { bottles.append(bottle) }
            return bottle
        } catch {
            bottles.removeAll { $0.url == url }
            try? files.removeItem(at: url)
            throw error
        }
    }

    @MainActor
    private static func presentCreationError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "alert.createBottle.failed")
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .critical
        alert.addButton(withTitle: String(localized: "button.ok"))
        alert.runModal()
    }
}

enum BottleCreationError: LocalizedError {
    case wineNotInstalled
    case wineBinaryMissing(String)

    var errorDescription: String? {
        switch self {
        case .wineNotInstalled:
            return String(localized: "bottle.error.wineNotInstalled")
        case .wineBinaryMissing(let path):
            return String(format: String(localized: "bottle.error.wineBinaryMissing %@"), path)
        }
    }
}
