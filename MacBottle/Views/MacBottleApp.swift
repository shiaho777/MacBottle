//
//  MacBottleApp.swift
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

import SwiftUI
import MacBottleKit
import os.log

@main
struct MacBottleApp: App {
    @State var showSetup: Bool = false
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openURL) var openURL
    @AppStorage("checkAppUpdates") var checkAppUpdates = true

    var body: some Scene {
        WindowGroup {
            ContentView(showSetup: $showSetup)
                .frame(minWidth: 860, idealWidth: 1200, minHeight: 560, idealHeight: 788)
                .environment(BottleVM.shared)
                .onAppear {
                    NSWindow.allowsAutomaticWindowTabbing = false

                    Task.detached {
                        await MacBottleApp.deleteOldLogs()
                    }

                    if checkAppUpdates {
                        Task {
                            await MacBottleApp.checkForAppUpdates(userInitiated: false)
                        }
                    }
                }
        }
        .defaultSize(width: 1200, height: 788)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(after: .appInfo) {
                Button("check.updates") {
                    Task {
                        await MacBottleApp.checkForAppUpdates(userInitiated: true)
                    }
                }
            }
            CommandGroup(before: .systemServices) {
                Divider()
                Button("open.setup") {
                    showSetup = true
                }
                Button("install.cli") {
                    Task {
                        await MacBottleCmd.install()
                    }
                }
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("open.add") { GameOpener.shared.pick(review: true) }
                    .keyboardShortcut("o", modifiers: .command)
                Button("button.createBottle") {
                    NotificationCenter.default.post(name: .macbottleNewBottle, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
                Button("open.bottle") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.canCreateDirectories = false
                    panel.begin { result in
                        if result == .OK {
                            if let url = panel.urls.first {
                                BottleVM.shared.bottlesList.paths.append(url)
                                BottleVM.shared.loadBottles()
                            }
                        }
                    }
                }
                .keyboardShortcut("I", modifiers: [.command])
            }
            CommandGroup(after: .importExport) {
                Button("open.logs") {
                    MacBottleApp.openLogsFolder()
                }
                .keyboardShortcut("L", modifiers: [.command])
                Button("kill.bottles") {
                    MacBottleApp.killBottles()
                }
                .keyboardShortcut("K", modifiers: [.command, .shift])
                Button("wine.clearShaderCaches") {
                    MacBottleApp.killBottles() // Better not make things more complicated for ourselves
                    Task.detached(priority: .utility) {
                        await MacBottleApp.wipeShaderCaches()
                    }
                }
            }
            CommandGroup(replacing: .help) {
                Button("help.website") {
                    if let url = URL(string: "https://github.com/shiaho777/MacBottle") {
                        openURL(url)
                    }
                }
                Button("help.reportIssue") {
                    if let url = URL(string: "https://github.com/shiaho777/MacBottle/issues/new/choose") {
                        openURL(url)
                    }
                }
                Button("help.contribute") {
                    if let url = URL(string: "https://github.com/shiaho777/MacBottle/blob/main/CONTRIBUTING.md") {
                        openURL(url)
                    }
                }
            }
        }
        Settings {
            SettingsView()
        }
    }

    static func killBottles(force: Bool = true, waitForWineserver: Bool = false) {
        let bottles = BottleVM.shared.bottles
        if force {
            BottleForceStop.forceStopAllBottles(
                bottles: bottles,
                waitForWineserver: waitForWineserver
            )
            return
        }
        Task {
            await withTaskGroup(of: Void.self) { group in
                for bottle in bottles {
                    group.addTask {
                        do {
                            try await Wine.killBottle(bottle: bottle)
                        } catch {
                            Logger.app.error("Failed to kill bottle: \(error.localizedDescription)")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    static func checkForAppUpdates(userInitiated: Bool) async {
        guard let current = AppUpdateChecker.currentVersion() else { return }
        let currentText = "\(current.major).\(current.minor).\(current.patch)"
        let alert = NSAlert()
        do {
            let status = try await AppUpdateChecker().check(currentVersion: current)
            switch status {
            case .available(let release):
                alert.messageText = String(localized: "update.app.available.title")
                alert.informativeText = String(
                    localized: "update.app.available.message \(release.tagName) \(currentText)"
                )
                alert.addButton(withTitle: String(localized: "update.app.download"))
                alert.addButton(withTitle: String(localized: "button.removeAlert.cancel"))
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(release.pageURL)
                }
                return
            case .upToDate:
                guard userInitiated else { return }
                alert.messageText = String(localized: "update.app.upToDate.title")
                alert.informativeText = String(localized: "update.app.upToDate.message \(currentText)")
            case .noPublishedRelease:
                guard userInitiated else { return }
                alert.messageText = String(localized: "update.app.noRelease.title")
                alert.informativeText = String(localized: "update.app.noRelease.message")
            }
        } catch {
            Logger.app.info("App update check failed: \(error.localizedDescription)")
            guard userInitiated else { return }
            alert.messageText = String(localized: "update.app.failed.title")
            alert.informativeText = error.localizedDescription
        }
        alert.addButton(withTitle: String(localized: "button.ok"))
        alert.runModal()
    }

    static func openLogsFolder() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: Wine.logsFolder.path)
    }

    static func deleteOldLogs() {
        let pastDate = Date().addingTimeInterval(-7 * 24 * 60 * 60)

        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: Wine.logsFolder,
            includingPropertiesForKeys: [.creationDateKey]) else {
            return
        }

        let logs = urls.filter { url in
            url.pathExtension == "log"
        }

        let oldLogs = logs.filter { url in
            do {
                let resourceValues = try url.resourceValues(forKeys: [.creationDateKey])

                return resourceValues.creationDate ?? Date() < pastDate
            } catch {
                return false
            }
        }

        for log in oldLogs {
            do {
                try FileManager.default.removeItem(at: log)
            } catch {
                Logger.app.error("Failed to delete log: \(error.localizedDescription)")
            }
        }
    }

    static func wipeShaderCaches() async {
        let directory = await Task.detached(priority: .utility) { () -> String? in
            guard let result = try? ProcessRunner.runSync(
                executable: URL(fileURLWithPath: "/usr/bin/getconf"),
                arguments: ["DARWIN_USER_CACHE_DIR"],
                timeout: .seconds(10)
            ) else {
                return nil
            }
            let path = result.standardOutputString.trimmingCharacters(in: .whitespacesAndNewlines)
            return path.isEmpty ? nil : path
        }.value
        guard let directory else { return }
        let d3dmPath = URL(fileURLWithPath: directory).appending(path: "d3dm")
        try? FileManager.default.removeItem(at: d3dmPath)
    }
}
