//
//  Program.swift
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
import Observation
import SwiftUI
import os.log

@MainActor
@Observable
public final class Program: Equatable, Hashable, Identifiable {
    public let bottle: Bottle
    nonisolated public let url: URL
    nonisolated public let settingsURL: URL

    public var name: String {
        url.lastPathComponent
    }

    @ObservationIgnored private var reloading = false
    public var settings: ProgramSettings {
        didSet { if !reloading { saveSettings() } }
    }

    func reloadAfterRestore() {
        reloading = true
        settings = (try? ProgramSettings.saved(for: url, bottle: bottle.url)) ?? ProgramSettings()
        pinned = bottle.settings.pins.contains { $0.url == url }
        reloading = false
    }

    public var pinned: Bool {
        didSet {
            guard !reloading else { return }
            if pinned {
                bottle.settings.pins.append(PinnedProgram(
                    name: name.replacingOccurrences(of: ".exe", with: ""),
                    url: url
                ))
            } else {
                bottle.settings.pins.removeAll(where: { $0.url == url })
            }
        }
    }

    private var cachedPEFile: PEFile?
    private var didLoadPEFile = false
    private var cachedModificationDate: Date?
    private var cachedFileSize: UInt64?
    private let peFileLock = NSLock()

    public var peFile: PEFile? {
        peFileLock.lock()
        defer { peFileLock.unlock() }
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path(percentEncoded: false)
        )
        let modificationDate = attributes?[.modificationDate] as? Date
        let fileSize = (attributes?[.size] as? NSNumber)?.uint64Value
        if didLoadPEFile,
           cachedModificationDate == modificationDate,
           cachedFileSize == fileSize {
            return cachedPEFile
        }
        didLoadPEFile = true
        cachedModificationDate = modificationDate
        cachedFileSize = fileSize
        do {
            cachedPEFile = try PEFile(url: url)
        } catch {
            cachedPEFile = nil
        }
        return cachedPEFile
    }

    public init(url: URL, bottle: Bottle) {
        let name = url.lastPathComponent
        self.bottle = bottle
        self.url = url
        self.pinned = bottle.settings.pins.contains(where: { $0.url == url })

        let settingsUrl = ProgramSettings.settingsURL(for: url, bottle: bottle.url)
        let settingsFolder = settingsUrl.deletingLastPathComponent()
        self.settingsURL = settingsUrl

        do {
            if !FileManager.default.fileExists(atPath: settingsFolder.path(percentEncoded: false)) {
                try FileManager.default.createDirectory(at: settingsFolder, withIntermediateDirectories: true)
            }

            if !FileManager.default.fileExists(atPath: settingsUrl.path),
               let legacy = try ProgramSettings.saved(for: url, bottle: bottle.url) {
                try legacy.encode(to: settingsUrl)
            }
            var loaded = try ProgramSettings.decode(from: settingsUrl)
            if let id = loaded.recipeID {
                let migrated = RecipeStore.migratedID(id, executable: url.path)
                if migrated != id {
                    loaded.recipeID = migrated
                    try? loaded.encode(to: settingsUrl)
                }
            }
            self.settings = loaded
        } catch {
            Logger.wineKit.error("Failed to load settings for `\(name)`: \(error)")
            self.settings = ProgramSettings()
        }
    }

    public func markLaunched(at date: Date = Date()) {
        settings.lastLaunchedAt = date
    }

    public func generateEnvironment() -> [String: String] {
        generateEnvironment(recipe: settings.recipeID.flatMap { RecipeStore.shared.recipe(id: $0) })
    }

    func generateEnvironment(recipe: Recipe?) -> [String: String] {
        var environment = settings.environment
        if settings.locale != .auto {
            environment["LC_ALL"] = settings.locale.rawValue
        }
        // MacBottle: if a recipe is attached to this program, merge its env
        // overrides on top. Recipe wins on conflict by design — see
        // docs/ARCHITECTURE.md for the rationale.
        if let recipe {
            let explicitSync = environment["WINEESYNC"]
            environment = RecipeApplier.apply(recipe, to: environment)
            if recipe.env["WINEESYNC"] == "1", bottle.settings.enhancedSync == .none {
                environment["WINEESYNC"] = explicitSync
            }
            if recipe.renderer != .dxvk {
                environment["DXVK_ASYNC"] = settings.environment["DXVK_ASYNC"]
            }
        }
        return environment
    }

    /// Save the settings to file
    private func saveSettings() {
        do {
            try settings.encode(to: settingsURL)
        } catch {
            Logger.wineKit.error("Failed to save settings for `\(self.name)`: \(error)")
        }
    }

    // MARK: - Equatable

    nonisolated public static func == (lhs: Program, rhs: Program) -> Bool {
        return lhs.url == rhs.url
    }

    // MARK: - Hashable

    nonisolated public func hash(into hasher: inout Hasher) {
        return hasher.combine(url)
    }

    // MARK: - Identifiable

    nonisolated public var id: URL {
        self.url
    }
}
