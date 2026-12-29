//
//  Bottle+Extensions.swift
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
import AppKit
import MacBottleKit
import os.log

extension Bottle {
    func openCDrive() {
        NSWorkspace.shared.open(url.appending(path: "drive_c"))
    }

    func workspaceProjects() -> [URL] {
        let imports = url.appending(path: "drive_c").appending(path: "MacBottleImports")
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: imports,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return contents.sorted {
            $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    func executables(inProject projectURL: URL) -> [URL] {
        var isDir: ObjCBool = false
        let path = projectURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            if projectURL.pathExtension.lowercased() == "exe" { return [projectURL] }
            return []
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: projectURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return contents
            .filter { $0.pathExtension.lowercased() == "exe" }
            .sorted {
                $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
            }
    }

    func openTerminal() {
        guard let macBottleCmdURL = Bundle.main.url(forResource: "MacBottleCmd", withExtension: nil) else {
            return
        }
        let macBottleCmd = macBottleCmdURL.path(percentEncoded: false)
        let cmd = "eval \"$(\"\(macBottleCmd)\" shellenv \"\(settings.name)\")\""

        Task.detached(priority: .userInitiated) {
            do {
                try await TerminalLauncher.run(command: cmd)
            } catch {
                Logger.wineKit.error("Failed to open bottle terminal: \(error.localizedDescription)")
                await self.showRunError(message: error.localizedDescription)
            }
        }
    }

    @discardableResult
    func getStartMenuPrograms() -> [Program] {
        let globalStartMenu = url
            .appending(path: "drive_c")
            .appending(path: "ProgramData")
            .appending(path: "Microsoft")
            .appending(path: "Windows")
            .appending(path: "Start Menu")

        let userStartMenu = url
            .appending(path: "drive_c")
            .appending(path: "users")
            .appending(path: "crossover")
            .appending(path: "AppData")
            .appending(path: "Roaming")
            .appending(path: "Microsoft")
            .appending(path: "Windows")
            .appending(path: "Start Menu")

        var startMenuPrograms: [Program] = []
        var linkURLs: [URL] = []
        let globalEnumerator = FileManager.default.enumerator(at: globalStartMenu,
                                                              includingPropertiesForKeys: [.isRegularFileKey],
                                                              options: [.skipsHiddenFiles])
        while let url = globalEnumerator?.nextObject() as? URL {
            if url.pathExtension == "lnk" {
                linkURLs.append(url)
            }
        }

        let userEnumerator = FileManager.default.enumerator(at: userStartMenu,
                                                            includingPropertiesForKeys: [.isRegularFileKey],
                                                            options: [.skipsHiddenFiles])
        while let url = userEnumerator?.nextObject() as? URL {
            if url.pathExtension == "lnk" {
                linkURLs.append(url)
            }
        }

        linkURLs.sort(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() })

        for link in linkURLs {
            do {
                if let program = ShellLinkHeader.getProgram(url: link,
                                                            handle: try FileHandle(forReadingFrom: link),
                                                            bottle: self) {
                    if !startMenuPrograms.contains(where: { $0.url == program.url }) {
                        startMenuPrograms.append(program)
                        try FileManager.default.removeItem(at: link)
                    }
                }
            } catch {
                Logger.wineKit.error("Bottle operation error: \(error.localizedDescription)")
            }
        }

        return startMenuPrograms
    }

    func updateInstalledPrograms() {
        Task { await refreshInstalledPrograms() }
    }

    /// Scans the prefix on a background queue and applies the result on
    /// the main actor. Await this when the refreshed list must be
    /// visible immediately afterwards (e.g. Start Menu pin matching).
    @MainActor
    func refreshInstalledPrograms() async {
        let bottleURL = url
        let settings = settings
        let scannedURLs = await Task.detached(priority: .userInitiated) {
            Self.scannedProgramURLs(bottleURL: bottleURL, settings: settings)
        }.value
        self.programs = scannedURLs
            .map { Program(url: $0, bottle: self) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        noteProgramsScanned()
    }

    nonisolated private static func scannedProgramURLs(bottleURL: URL, settings: BottleSettings) -> [URL] {
        let driveC = bottleURL.appending(path: "drive_c")
        var programURLs: [URL] = []
        var foundURLs: Set<URL> = []
        let fileManager = FileManager.default

        var roots: [URL] = [
            driveC.appending(path: "Program Files"),
            driveC.appending(path: "Program Files (x86)")
        ]

        let usersRoot = driveC.appending(path: "users")
        if let users = try? fileManager.contentsOfDirectory(
            at: usersRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for user in users {
                roots.append(user.appending(path: "Desktop"))
                roots.append(user.appending(path: "Downloads"))
                roots.append(user.appending(path: "Documents"))
            }
        }

        for root in roots {
            guard fileManager.fileExists(atPath: root.path(percentEncoded: false)) else { continue }
            let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension.lowercased() == "exe" else { continue }
                guard !fileURL.hasDirectoryPath else { continue }
                let path = fileURL.path(percentEncoded: false).lowercased()
                if path.contains("/windows/") { continue }
                if path.contains("/internet explorer/") { continue }
                guard !settings.blocklist.contains(fileURL) else { continue }
                guard !foundURLs.contains(fileURL) else { continue }
                foundURLs.insert(fileURL)
                programURLs.append(fileURL)
            }
        }

        for pin in settings.pins {
            guard let pinURL = pin.url else { continue }
            guard !foundURLs.contains(pinURL) else { continue }
            guard fileManager.fileExists(atPath: pinURL.path(percentEncoded: false)) else { continue }
            foundURLs.insert(pinURL)
            programURLs.append(pinURL)
        }

        return programURLs
    }

    @MainActor
    var canDetach: Bool {
        BottleVM.shared.preparingGames.isEmpty
            && GameStorage.canDetach(self, registered: BottleVM.shared.bottlesList.paths)
    }

    @MainActor
    func move(destination: URL) {
        guard canDetach, GameStorage.isEnvironment(url) else {
            showRunError(message: String(localized: "env.protected"))
            return
        }
        guard let bottle = BottleVM.shared.bottles.first(where: { $0.url == url }) else { return }
        bottle.inFlight = true
        let previousPins = bottle.settings.pins
        let previousBlocklist = bottle.settings.blocklist
        do {
            for index in 0..<bottle.settings.pins.count {
                let pin = bottle.settings.pins[index]
                if let url = pin.url {
                    bottle.settings.pins[index].url = url.updateParentBottle(old: url,
                                                                             new: destination)
                }
            }

            for index in 0..<bottle.settings.blocklist.count {
                let blockedUrl = bottle.settings.blocklist[index]
                bottle.settings.blocklist[index] = blockedUrl.updateParentBottle(old: url,
                                                                                 new: destination)
            }
            try FileManager.default.moveItem(at: url, to: destination)
            if let path = BottleVM.shared.bottlesList.paths.firstIndex(of: url) {
                BottleVM.shared.bottlesList.paths[path] = destination
            }
            BottleVM.shared.loadBottles()
        } catch {
            // The directory never moved; undo the reference rewrites so
            // pins and the blocklist do not point at a destination that
            // was never reached.
            bottle.settings.pins = previousPins
            bottle.settings.blocklist = previousBlocklist
            bottle.inFlight = false
            Logger.wineKit.error("Failed to move bottle: \(error.localizedDescription)")
            showRunError(message: String(
                format: String(localized: "bottle.error.move %@"),
                error.localizedDescription
            ))
        }
    }

    func exportAsArchive(destination: URL) {
        let source = url
        Task.detached(priority: .userInitiated) {
            do {
                try Tar.tar(folder: source, toURL: destination)
            } catch {
                Logger.wineKit.error("Failed to export bottle: \(error.localizedDescription)")
                await MainActor.run {
                    self.showRunError(message: String(
                        format: String(localized: "bottle.error.export %@"),
                        error.localizedDescription
                    ))
                }
            }
        }
    }

    @MainActor
    func remove(delete: Bool) {
        guard canDetach, !delete || GameStorage.isEnvironment(url) else {
            showRunError(message: String(localized: "env.protected"))
            return
        }
        guard let bottle = BottleVM.shared.bottles.first(where: { $0.url == url }) else { return }
        bottle.inFlight = true
        do {
            if delete {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }

            if let path = BottleVM.shared.bottlesList.paths.firstIndex(of: url) {
                BottleVM.shared.bottlesList.paths.remove(at: path)
            }
            BottleVM.shared.loadBottles()
        } catch {
            bottle.inFlight = false
            Logger.wineKit.error("Failed to remove bottle: \(error.localizedDescription)")
            showRunError(message: String(
                format: String(localized: "bottle.error.remove %@"),
                error.localizedDescription
            ))
        }
    }

    @MainActor
    func rename(newName: String) {
        settings.name = newName
    }

    @MainActor private func showRunError(message: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "alert.message")
        alert.informativeText = String(localized: "alert.info")
        + " \(self.url.lastPathComponent): "
        + message
        alert.alertStyle = .critical
        alert.addButton(withTitle: String(localized: "button.ok"))
        alert.runModal()
    }
}
