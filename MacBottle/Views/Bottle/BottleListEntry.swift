//
//  BottleListEntry.swift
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
import UniformTypeIdentifiers

struct BottleListEntry: View {
    let bottle: Bottle
    @Binding var selection: SidebarSelection?
    @Binding var refresh: Bool

    var protected = false
    @State private var showBottleRename: Bool = false
    @State private var name: String = ""
    @State private var runningCount = 0

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: bottle.isAvailable ? "shippingbox" : "exclamationmark.triangle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(bottle.isAvailable ? Color.secondary : .orange)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name.isEmpty ? bottle.settings.name : name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(verbatim: MacBottleTheme.engineLabel(for: bottle.settings.engineID))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if runningCount > 0 {
                Label(String(runningCount), systemImage: "play.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
            }
        }
        .padding(.vertical, 5)
        .opacity(bottle.isAvailable ? 1.0 : 0.5)
        .task {
            while !Task.isCancelled {
                runningCount = BottleProcessRegistry.shared
                    .registeredProcesses(for: bottle)
                    .count
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .accessibilityLabel(Text(bottle.settings.name))
        .accessibilityValue(Text(MacBottleTheme.engineLabel(for: bottle.settings.engineID)))
        .onChange(of: refresh, initial: true) {
            name = bottle.settings.name
        }
        .sheet(isPresented: $showBottleRename) {
            RenameView("rename.bottle.title", name: name) { newName in
                name = newName
                bottle.rename(newName: newName)
            }
        }
        .contextMenu {
            Button("button.rename", systemImage: "pencil.line") {
                showBottleRename.toggle()
            }
            .disabled(!bottle.isAvailable)
            .labelStyle(.titleAndIcon)
            Button("button.removeAlert", systemImage: "trash") {
                showRemoveAlert(bottle: bottle)
            }
            .disabled(protected || runningCount > 0 || bottle.inFlight)
            .labelStyle(.titleAndIcon)
            Divider()
            Button("button.moveBottle", systemImage: "shippingbox.and.arrow.backward") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = false
                panel.canCreateDirectories = true
                panel.begin { result in
                    if result == .OK {
                        if let url = panel.urls.first {
                            let newBottePath = url
                                .appending(path: bottle.url.lastPathComponent)

                            bottle.move(destination: newBottePath)
                            selection = .bottle(newBottePath)
                        }
                    }
                }
            }
            .disabled(!bottle.isAvailable || protected || runningCount > 0 || bottle.inFlight)
            .labelStyle(.titleAndIcon)
            Button("button.exportBottle", systemImage: "arrowshape.turn.up.right") {
                let panel = NSSavePanel()
                panel.canCreateDirectories = true
                panel.allowedContentTypes = [UTType.gzip]
                panel.allowsOtherFileTypes = false
                panel.isExtensionHidden = false
                panel.nameFieldStringValue = bottle.settings.name + ".tar"
                panel.begin { result in
                    if result == .OK {
                        if let url = panel.url {
                            Task { @MainActor in
                                bottle.exportAsArchive(destination: url)
                            }
                        }
                    }
                }
            }
            .disabled(!bottle.isAvailable)
            .labelStyle(.titleAndIcon)
            Divider()
            Button("button.showInFinder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([bottle.url])
            }
            .disabled(!bottle.isAvailable)
            .labelStyle(.titleAndIcon)
        }
    }

    func showRemoveAlert(bottle: Bottle) {
        let checkbox = NSButton(checkboxWithTitle: String(localized: "button.removeAlert.checkbox"),
                                target: self, action: nil)
        let alert = NSAlert()
        alert.messageText = String(format: String(localized: "button.removeAlert.msg"),
                                   bottle.settings.name)
        alert.informativeText = String(localized: "button.removeAlert.info")
        alert.alertStyle = .warning
        let delete = alert.addButton(withTitle: String(localized: "button.removeAlert.delete"))
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "button.removeAlert.cancel"))
        if bottle.isAvailable, GameStorage.isEnvironment(bottle.url) {
            alert.accessoryView = checkbox
        }

        let response = alert.runModal()

        if response == .alertFirstButtonReturn {
            Task(priority: .userInitiated) {
                if selection == .bottle(bottle.url) {
                    selection = nil
                }

                bottle.remove(delete: checkbox.state == .on)
            }
        }
    }
}

#Preview {
    BottleListEntry(
        bottle: Bottle(bottleUrl: URL(filePath: "")),
        selection: .constant(nil),
        refresh: .constant(false)
    )
}
