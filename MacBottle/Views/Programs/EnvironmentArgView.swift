//
//  EnvironmentArgView.swift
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

private struct EnvironmentRow: Identifiable {
    let id = UUID()
    var name: String
    var value: String
    var savedName: String?
}

private enum EnvironmentField: Hashable {
    case name(UUID)
    case value(UUID)
}

struct EnvironmentArgView: View {
    @Bindable var program: Program
    @Binding var isExpanded: Bool
    @State private var rows: [EnvironmentRow]
    @FocusState private var focus: EnvironmentField?

    init(program: Program, isExpanded: Binding<Bool>) {
        self.program = program
        _isExpanded = isExpanded
        _rows = State(initialValue: program.settings.environment.sorted { $0.key < $1.key }.map {
            EnvironmentRow(name: $0.key, value: $0.value, savedName: $0.key)
        })
    }

    var body: some View {
        Section("program.env", isExpanded: $isExpanded) {
            if !rows.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: AppSpacing.small, verticalSpacing: AppSpacing.small) {
                    GridRow {
                        Text("environment.name")
                        Text("environment.value")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    ForEach($rows) { $row in
                        GridRow {
                            TextField("environment.name", text: $row.name)
                                .focused($focus, equals: .name(row.id))
                                .onSubmit {
                                    save(row)
                                    if validationMessage(for: row) == nil { focus = .value(row.id) }
                                }
                            TextField("environment.value", text: $row.value)
                                .focused($focus, equals: .value(row.id))
                                .onChange(of: row.value) { save(row) }
                            Button {
                                remove(row)
                            } label: {
                                Label("environment.remove", systemImage: "minus.circle")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            .tint(AppColor.ink)
                            .help("environment.remove")
                        }
                        .font(.system(.body, design: .monospaced))
                        if let problem = validationMessage(for: row) {
                            GridRow {
                                Label(problem, systemImage: "exclamationmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .gridCellColumns(3)
                                    .gridCellUnsizedAxes(.horizontal)
                            }
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .multilineTextAlignment(.leading)
            }

            Button("environment.add", systemImage: "plus", action: add)
                .buttonStyle(.borderless)
                .tint(AppColor.ink)
        }
        .onChange(of: focus) { previous, _ in
            if case .name(let id) = previous, let row = rows.first(where: { $0.id == id }) {
                save(row)
            }
        }
        .onDisappear(perform: saveDrafts)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            saveDrafts()
        }
    }

    private func saveDrafts() {
        for row in rows where row.savedName != row.name.trimmingCharacters(in: .whitespacesAndNewlines) {
            save(row)
        }
    }

    private func validationMessage(for row: EnvironmentRow) -> LocalizedStringKey? {
        let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return row.savedName != nil || !row.value.isEmpty ? "environment.missingName" : nil
        }
        if name.contains("=") { return "environment.invalidName" }
        if name != row.savedName && program.settings.environment[name] != nil {
            return "environment.duplicateName"
        }
        return nil
    }

    private func save(_ row: EnvironmentRow) {
        let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, validationMessage(for: row) == nil,
              let index = rows.firstIndex(where: { $0.id == row.id }) else { return }
        var environment = program.settings.environment
        if let previous = rows[index].savedName, previous != name {
            environment.removeValue(forKey: previous)
        }
        environment[name] = row.value
        rows[index].savedName = name
        if environment != program.settings.environment {
            program.settings.environment = environment
        }
    }

    private func add() {
        if let empty = rows.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            focus = .name(empty.id)
        } else {
            let row = EnvironmentRow(name: "", value: "")
            rows.append(row)
            focus = .name(row.id)
        }
    }

    private func remove(_ row: EnvironmentRow) {
        if let savedName = row.savedName {
            program.settings.environment.removeValue(forKey: savedName)
        }
        rows.removeAll { $0.id == row.id }
    }
}
