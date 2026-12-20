//
//  FileOpenView.swift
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

struct FileOpenView: View {
    var fileURL: URL
    var currentBottle: URL?
    var bottles: [Bottle]

    private var availableBottles: [Bottle] {
        bottles.filter { $0.isAvailable && !$0.inFlight }
    }

    @State private var selection: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if availableBottles.isEmpty {
                    Label("run.noBottle", systemImage: "shippingbox")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("run.bottle", selection: $selection) {
                        ForEach(availableBottles) { bottle in
                            Text(bottle.settings.name).tag(Optional(bottle.url))
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .formStyle(.grouped)
            .navigationTitle(String(format: String(localized: "run.title"), fileURL.lastPathComponent))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("create.cancel") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("button.run") {
                        run()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: ViewWidth.small)
        .onChange(of: availableBottles.map(\.url), initial: true) { _, urls in
            if let selection, urls.contains(selection) { return }
            selection = urls.first(where: { $0 == currentBottle }) ?? urls.first
            if urls.count == 1 { run() }
        }
    }

    func run() {
        if let bottle = availableBottles.first(where: { $0.url == selection }) {
            Task.detached(priority: .userInitiated) {
                do {
                    if ["bat", "cmd"].contains(fileURL.pathExtension.lowercased()) {
                        try await Wine.runBatchFile(url: fileURL,
                                                    bottle: bottle)
                    } else {
                        await MainActor.run { Program(url: fileURL, bottle: bottle).run() }
                    }
                } catch {
                    await MainActor.run {
                        let alert = NSAlert(error: error)
                        alert.runModal()
                    }
                }
            }
            dismiss()
        }
    }
}
