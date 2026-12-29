//
//  RunningProcessView.swift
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

struct BottleProcess: Identifiable {
    let pid: Int
    let procName: String

    var id: Int { pid }
}

struct RunningProcessesView: View {
    @Bindable var bottle: Bottle

    @State private var processes = [BottleProcess]()
    @State private var processSortOrder = [KeyPathComparator(\BottleProcess.pid)]
    @State private var selectedProcess: BottleProcess.ID?
    @State private var hasLoaded = false
    @State private var refreshing = false
    @State private var failure: String?

    var body: some View {
        ZStack {
            if !hasLoaded {
                ProgressView("process.table.loading")
            } else if let failure {
                ContentUnavailableView {
                    Label("process.table.error", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: failure).textSelection(.enabled)
                } actions: {
                    Button("process.table.refresh", action: refreshProcesses)
                        .disabled(refreshing)
                }
            } else if processes.isEmpty {
                EmptyStateCard(
                    systemImage: "waveform.path.ecg",
                    title: "process.table.empty.title",
                    message: "process.table.empty.message",
                    actionTitle: "process.table.refresh"
                ) {
                    refreshProcesses()
                }
            } else {
                VStack {
                    Table(
                        processes.sorted(using: processSortOrder),
                        selection: $selectedProcess,
                        sortOrder: $processSortOrder
                    ) {
                        TableColumn("process.table.pid", value: \.pid) { process in
                            Text(verbatim: String(process.pid))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 72, ideal: 88, max: 114)
                        TableColumn("process.table.executable", value: \.procName)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .alternatingRowBackgrounds(.enabled)

                    HStack {
                        Button("process.table.refresh", systemImage: "arrow.clockwise") {
                            refreshProcesses()
                        }
                        .disabled(refreshing)
                        Spacer()
                        Button("process.table.kill", role: .destructive) {
                            Task.detached(priority: .userInitiated) {
                                await killProcess()
                            }
                        }
                        .disabled(selectedProcess == nil)
                        Button("processes.forceStop", role: .destructive) {
                            BottleForceStop.forceStop(bottle: bottle, reason: "processes-view")
                            Task.detached(priority: .userInitiated) {
                                try? await Task.sleep(for: .milliseconds(300))
                                await fetchProcesses()
                            }
                        }
                    }
                    .padding()
                }
            }
        }
        .task { await fetchProcesses() }
    }

    private func refreshProcesses() {
        Task { await fetchProcesses() }
    }

    @MainActor
    func fetchProcesses() async {
        guard !refreshing else { return }
        refreshing = true
        defer {
            refreshing = false
            hasLoaded = true
        }
        var newProcessList = [BottleProcess]()
        let output: String?

        do {
            output = try await Wine.runWine(["tasklist.exe", "/fo", "csv", "/nh"], bottle: bottle)
        } catch {
            Logger.uiLogger.error("Error running tasklist.exe: \(error.localizedDescription)")
            failure = error.localizedDescription
            return
        }

        let quotes = CharacterSet(charactersIn: "\"")
        let lines = output?.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
        for line in lines ?? [] {
            let lineParts = line.split(separator: ",", omittingEmptySubsequences: true)
            if lineParts.count > 1 {
                let procName = String(lineParts[0]).trimmingCharacters(in: quotes)
                guard let pid = Int(String(lineParts[1]).trimmingCharacters(in: quotes)) else { continue }
                newProcessList.append(BottleProcess(pid: pid, procName: procName))
            }
        }
        failure = nil
        processes = newProcessList
        if !processes.contains(where: { $0.id == selectedProcess }) {
            selectedProcess = nil
        }
    }

    @MainActor
    func killProcess() async {
        if let thisProcess = processes.first(where: { $0.id == selectedProcess }) {
            do {
                try await Wine.runWine(["taskkill.exe", "/PID", String(thisProcess.pid), "/F"], bottle: bottle)
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                failure = error.localizedDescription
                return
            }
            await fetchProcesses()
        }
    }
}
