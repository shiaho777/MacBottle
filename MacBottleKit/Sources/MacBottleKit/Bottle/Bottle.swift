//
//  Bottle.swift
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
public final class Bottle: Equatable, Hashable, Identifiable {
    nonisolated public let url: URL
    private let metadataURL: URL
    nonisolated private let settingsStore: LockedBox<BottleSettings>
    @ObservationIgnored private var reloading = false
    public var settings: BottleSettings {
        didSet {
            settingsStore.withLock { [settings] in $0 = settings }
            if !reloading { saveSettings() }
        }
    }

    func reloadAfterRestore(_ restored: BottleSettings) {
        reloading = true
        settings = restored
        reloading = false
        for program in programs { program.reloadAfterRestore() }
        programsScannedAt = nil
    }

    nonisolated public var settingsSnapshot: BottleSettings {
        settingsStore.withLock { $0 }
    }
    public var programs: [Program] = []
    public var inFlight: Bool = false
    public var isAvailable: Bool = false

    /// When the installed-program scan last completed. Navigating back
    /// into a bottle reuses the scan instead of walking the whole prefix
    /// again; the Refresh button still forces a new one.
    public private(set) var programsScannedAt: Date?

    public func noteProgramsScanned(at date: Date = Date()) {
        programsScannedAt = date
    }

    public func needsProgramScan(maxAge: TimeInterval = 300) -> Bool {
        guard let programsScannedAt else { return true }
        return Date().timeIntervalSince(programsScannedAt) > maxAge
    }

    /// All pins with their associated programs. The program list already
    /// only contains files that exist, so this does no filesystem work:
    /// SwiftUI reads it several times per render and each read used to
    /// stat every pin.
    public var pinnedPrograms: [(pin: PinnedProgram, program: Program,
                                 id: String)] {
        let programsByURL = Dictionary(
            programs.map { ($0.url, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return settings.pins.compactMap { pin in
            guard let pinURL = pin.url, let program = programsByURL[pinURL] else { return nil }
            return (pin, program, "\(pin.name)//\(program.url)")
        }
    }

    private func pinIndex(for url: URL) -> Int? {
        let target = url.standardizedFileURL.path(percentEncoded: false)
        return settings.pins.firstIndex {
            guard let pinURL = $0.url else { return false }
            return pinURL.standardizedFileURL.path(percentEncoded: false) == target
        }
    }

    public func reorderPin(from sourceURL: URL, to destinationURL: URL) {
        guard sourceURL.standardizedFileURL != destinationURL.standardizedFileURL,
              let fromIndex = pinIndex(for: sourceURL),
              let toIndex = pinIndex(for: destinationURL) else {
            return
        }
        var pins = settings.pins
        let item = pins.remove(at: fromIndex)
        let insertIndex = fromIndex < toIndex ? toIndex - 1 : toIndex
        pins.insert(item, at: max(0, min(insertIndex, pins.count)))
        settings.pins = pins
    }

    public func movePin(_ url: URL, by delta: Int) {
        guard let fromIndex = pinIndex(for: url) else { return }
        let target = fromIndex + delta
        guard settings.pins.indices.contains(target) else { return }
        var pins = settings.pins
        pins.swapAt(fromIndex, target)
        settings.pins = pins
    }

    public func movePinToStart(_ url: URL) {
        guard let fromIndex = pinIndex(for: url), fromIndex > 0 else { return }
        var pins = settings.pins
        let item = pins.remove(at: fromIndex)
        pins.insert(item, at: 0)
        settings.pins = pins
    }

    public func movePinToEnd(_ url: URL) {
        guard let fromIndex = pinIndex(for: url) else { return }
        guard fromIndex < settings.pins.count - 1 else { return }
        var pins = settings.pins
        let item = pins.remove(at: fromIndex)
        pins.append(item)
        settings.pins = pins
    }

    public init(bottleUrl: URL, inFlight: Bool = false, isAvailable: Bool = false) {
        let metadataURL = bottleUrl.appending(path: "Metadata").appendingPathExtension("plist")
        self.url = bottleUrl
        self.inFlight = inFlight
        self.isAvailable = isAvailable
        self.metadataURL = metadataURL

        var loaded: BottleSettings
        var settingsLoaded = false
        do {
            loaded = try BottleSettings.decode(from: metadataURL)
            settingsLoaded = true
        } catch {
            Logger.wineKit.error(
              "Failed to load settings for bottle `\(metadataURL.path(percentEncoded: false))`: \(error)"
            )
            loaded = BottleSettings()
        }

        // Get rid of duplicates and pins that reference removed files
        var found: Set<URL> = []
        let originalPinCount = loaded.pins.count
        loaded.pins = loaded.pins.filter { pin in
            guard let url = pin.url else { return false }
            guard !found.contains(url) else { return false }
            found.insert(url)
            let urlPath = url.path(percentEncoded: false)
            let volume: URL?
            do {
                volume = try url.resourceValues(forKeys: [.volumeURLKey]).volume ?? nil
            } catch {
                volume = nil
            }
            let legallyRemoved = pin.removable && volume == nil
            return FileManager.default.fileExists(atPath: urlPath) || legallyRemoved
        }
        self.settingsStore = LockedBox(loaded)
        self.settings = loaded
        // Persist the cleanup, but only when the original settings decoded
        // successfully. A corrupt metadata file was quarantined by
        // `BottleSettings.decode`; overwriting it with defaults here would
        // destroy the evidence before the user can recover it.
        if settingsLoaded, self.settings.pins.count != originalPinCount {
            saveSettings()
        }
    }

    /// Encode and save the bottle settings
    private func saveSettings() {
        do {
            try settings.encode(to: self.metadataURL)
        } catch {
            Logger.wineKit.error(
                "Failed to encode settings for bottle `\(self.metadataURL.path(percentEncoded: false))`: \(error)"
            )
        }
    }

    // MARK: - Equatable

    nonisolated public static func == (lhs: Bottle, rhs: Bottle) -> Bool {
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

    public static func nameOrder(_ lhs: Bottle, _ rhs: Bottle) -> Bool {
        lhs.settings.name.lowercased() < rhs.settings.name.lowercased()
    }
}

@MainActor
public extension Sequence where Iterator.Element == Program {
    /// Filter all pinned programs
    var pinned: [Program] {
        return self.filter({ $0.pinned })
    }

    /// Filter all unpinned programs
    var unpinned: [Program] {
        return self.filter({ !$0.pinned })
    }
}
