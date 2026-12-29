//
//  ProgramLogsView.swift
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
import AppKit
import MacBottleKit
import UniformTypeIdentifiers

struct ProgramLogsView: View {
    @Bindable var bottle: Bottle
    var programURL: URL?
    @State private var store = ProgramRunLogStore.shared
    @State private var selectedProgramKey: String?
    @State private var selectedRunIDs: Set<UUID> = []
    @State private var sort: ProgramRunLogSort = .newest
    @State private var detailText: String = ""
    @State private var isLoadingDetail = false
    @State private var detailToken = UUID()
    @State private var previewRunID: UUID?
    @State private var autoScroll = true
    @State private var verboseWineDebug = ProgramRunLogStore.verboseWineDebugEnabled
    @State private var programsCache: [ProgramRunProgramSummary] = []
    @State private var runsCache: [ProgramRunRecord] = []
    @State private var removal: LogRemoval?
    @State private var isLoadingMetalTrace = false
    @State private var useMetalFrames = true
    @State private var showingRuntime = false
    @State private var comparingRuns = false
    @State private var metalTraceSelection: MetalTraceSelection?

    private struct MetalTraceSelection: Identifiable {
        let run: ProgramRunRecord
        let layers: [MetalFrameTrace.Layer]

        var id: UUID { run.id }
    }

    private enum LogRemoval {
        case runs([ProgramRunRecord])
        case program(String)
        case bottle

        var title: LocalizedStringKey {
            switch self {
            case .runs: "logs.delete.confirm"
            case .program: "logs.confirm.program"
            case .bottle: "logs.confirm.bottle"
            }
        }
    }

    private var selectedRun: ProgramRunRecord? {
        runsCache.first { selectedRunIDs.contains($0.id) }
    }

    private var hasPreview: Bool {
        selectedRun != nil && previewRunID == selectedRun?.id && !detailText.isEmpty
    }

    var body: some View {
        GeometryReader { proxy in
            if runsCache.isEmpty && (programURL != nil || programsCache.isEmpty) {
                emptyState(title: "logs.empty.programs.title", subtitle: "logs.empty.programs.subtitle")
            } else if proxy.size.width < 620 {
                VSplitView {
                    runList(showsProgramPicker: programURL == nil)
                        .frame(minHeight: 90, idealHeight: 150, maxHeight: 220)
                    logDetail.frame(minHeight: 130)
                }
            } else if programURL != nil || proxy.size.width < 820 {
                compactLayout
            } else {
                regularLayout
            }
        }
        .toolbar { toolbarContent }
        .onAppear {
            store.reconcileStaleRunningRuns(for: bottle)
            reloadCaches()
        }
        .task(id: bottle.url) {
            var lastSeenRevision = store.revision
            let bottleKey = ProgramRunLogStore.bottleKey(for: bottle)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                // Idle ticks must not touch disk: skip when nothing is
                // running and no other component bumped the store.
                let hasLiveSession = store.sessions.values.contains {
                    $0.record.bottleKey == bottleKey && $0.isLive
                }
                if !hasLiveSession, store.revision == lastSeenRevision {
                    continue
                }
                lastSeenRevision = store.revision
                store.reconcileStaleRunningRuns(for: bottle)
                reloadCaches()
                if selectedRun?.status == .running {
                    refreshDetail()
                }
            }
        }
        .confirmationDialog(
            removal?.title ?? "logs.delete.confirm",
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            titleVisibility: .visible,
            presenting: removal
        ) { target in
            Button("logs.delete.confirm.action", role: .destructive) { delete(target) }
            Button("sync.action.cancel", role: .cancel) {}
        } message: { _ in
            Text("logs.delete.confirm.message")
        }
        .onChange(of: store.revision) {
            reloadCaches()
            refreshDetail()
        }
        .onChange(of: selectedRun?.id) { refreshDetail() }
        .onChange(of: sort) { reloadCaches() }
        .sheet(item: $metalTraceSelection, content: chooseMetalLayer)
    }

    private var regularLayout: some View {
        HSplitView {
            programSidebar
                .frame(minWidth: 180, idealWidth: 220, maxWidth: 280)

            runList(showsProgramPicker: false)
                .frame(minWidth: 240, idealWidth: 300, maxWidth: 380)

            logDetail
                .frame(minWidth: 360)
        }
    }

    private var compactLayout: some View {
        HSplitView {
            runList(showsProgramPicker: programURL == nil)
                .frame(minWidth: 230, idealWidth: 260, maxWidth: 300)

            logDetail
                .frame(minWidth: 340)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Picker("logs.sort", selection: $sort) {
                    ForEach(ProgramRunLogSort.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                Divider()
                Button("logs.export", systemImage: "square.and.arrow.down", action: exportSelected)
                    .disabled(selectedRun == nil)
                Button("logs.copy", systemImage: "doc.on.doc", action: copySelected)
                    .disabled(!hasPreview)
                Divider()
                Button("logs.delete", systemImage: "trash", role: .destructive) {
                    removal = .runs(runsCache.filter { selectedRunIDs.contains($0.id) })
                }
                .disabled(selectedRunIDs.isEmpty)

                Button("logs.clean.program", role: .destructive) {
                    if let selectedProgramKey { removal = .program(selectedProgramKey) }
                }
                .disabled(runsCache.isEmpty)
                if programURL == nil {
                    Button("logs.clean.bottle", role: .destructive) { removal = .bottle }
                        .disabled(programsCache.isEmpty)
                }

                Divider()
                Toggle("logs.verbose", isOn: $verboseWineDebug)
                    .help("logs.verbose.cost")
                    .onChange(of: verboseWineDebug) { _, newValue in
                        ProgramRunLogStore.verboseWineDebugEnabled = newValue
                    }
            } label: {
                Label("logs.actions", systemImage: "ellipsis.circle")
            }
            .help("logs.actions")
            .accessibilityLabel(Text("logs.actions"))
        }
    }

    private var programSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("logs.sidebar.programs")
                .font(.headline)
                .padding(12)
            Divider()
            if programsCache.isEmpty {
                emptyState(
                    title: "logs.empty.programs.title",
                    subtitle: "logs.empty.programs.subtitle"
                )
            } else {
                List(programsCache, selection: programSelection) { program in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(program.programName)
                                .lineLimit(1)
                            Text("programs.runCount \(program.runCount)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if program.hasRunning {
                            Circle()
                                .fill(AppColor.symbol)
                                .frame(width: 8, height: 8)
                        }
                    }
                    .tag(program.programKey)
                    .padding(.vertical, 2)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
        .background(AppColor.surface)
    }

    private func runList(showsProgramPicker: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsProgramPicker, !programsCache.isEmpty {
                Picker("logs.sidebar.programs", selection: programSelection) {
                    ForEach(programsCache, id: \.programKey) { program in
                        Text(program.programName).tag(Optional(program.programKey))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
            HStack {
                Text("logs.section.runs")
                    .font(.headline)
                Spacer()
                if selectedRunIDs.count == 2 {
                    Button("runtime.compare") { comparingRuns = true }
                        .popover(isPresented: $comparingRuns) {
                            FrameComparison(runs: runsCache.filter { selectedRunIDs.contains($0.id) }
                                .sorted { $0.startedAt < $1.startedAt })
                        }
                } else if !selectedRunIDs.isEmpty {
                    Text("programs.selected \(selectedRunIDs.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            Divider()
            if runsCache.isEmpty {
                emptyState(title: "logs.empty.runs.title", subtitle: "logs.empty.runs.subtitle")
            } else {
                List(selection: $selectedRunIDs) {
                    ForEach(runsCache) { run in
                        runRow(run)
                            .tag(run.id)
                            .contentShape(Rectangle())
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .background(AppColor.surface)
    }

    private func runRow(_ run: ProgramRunRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(run.startedAt.formatted(date: .abbreviated, time: .standard))
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Spacer()
                StatusPill(title: run.statusLabel, systemImage: statusSymbol(run.status))
            }
            HStack {
                Text(durationText(run))
                if let code = run.exitCode {
                    Text("programs.exitCode \(Int(code))")
                }
                if run.byteCount > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(run.byteCount), countStyle: .file))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var logDetail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let run = selectedRun {
                    VStack(alignment: .leading, spacing: 2) {
                        let layer = useMetalFrames || run.frameStats == nil ? run.metalFrameTrace : nil
                        if let stats = layer?.stats ?? run.frameStats {
                            if let layer {
                                Text(String(format: String(localized: "runtime.metalFramesSource %@ %d"),
                                            layer.processName, layer.processID))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(String(format: String(localized: "runtime.frames %lld %.1f %.1f %.1f"),
                                        stats.sampleCount, stats.p95Milliseconds, stats.onePercentLowFPS,
                                        stats.averageFPS))
                                .font(.caption.monospacedDigit())
                            if let p99 = stats.p99Milliseconds, let slow = stats.slowFrameCount {
                                Text(String(format: String(localized: "runtime.frameTail %.1f %lld"), p99, slow))
                                    .font(.caption.monospacedDigit())
                            }
                            if let rate = stats.longFramesPerMinute, let target = stats.targetFPS {
                                Text(String(format: String(localized: "runtime.longFrames %lld %.2f"), target, rate))
                                    .font(.caption.monospacedDigit())
                            }
                            if let worst = stats.maximumMilliseconds, let offset = stats.worstFrameOffsetSeconds {
                                Text(String(format: String(localized: "runtime.frameWorst %.1f %@"), worst,
                                            Duration.seconds(offset).formatted(.time(pattern: .minuteSecond))))
                                    .font(.caption.monospacedDigit())
                            }
                            if let windows = stats.windows, windows.contains(where: { $0.slowFrameCount > 0 }) {
                                Menu("runtime.frameWindows") {
                                    ForEach(windows.filter { $0.slowFrameCount > 0 }, id: \.startSeconds) { window in
                                        let start = Duration.seconds(window.startSeconds)
                                            .formatted(.time(pattern: .minuteSecond))
                                        Text(String(format: String(localized: "runtime.frameWindow %@ %lld %.1f"),
                                                    start, window.slowFrameCount, window.maximumMilliseconds))
                                    }
                                }
                                .font(.caption)
                                .fixedSize()
                            }
                        } else if run.endedAt != nil {
                            Text("runtime.noFrameSamples")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let pauses = run.javaGCPauses {
                            Text(String(format: String(localized: "runtime.javaGCPauses %lld %.1f %.1f"),
                                        pauses.pauseCount, pauses.totalMilliseconds, pauses.longestMilliseconds))
                                .font(.caption.monospacedDigit())
                            if let slowest = pauses.slowestFrame {
                                let time = Duration.seconds(slowest.offsetSeconds)
                                    .formatted(.time(pattern: .minuteSecond))
                                Text(String(format: String(localized: "runtime.javaGCFrame %.1f %@ %.1f"),
                                            slowest.frameMilliseconds, time, slowest.overlapMilliseconds))
                                    .font(.caption.monospacedDigit())
                                    .help(Text("runtime.javaGCFrame.help"))
                            }
                        }
                        Text(run.programName)
                            .font(.headline)
                        Text(run.startedAt.formatted(date: .complete, time: .standard))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if run.status == .running {
                        Label("logs.liveOutput", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppColor.ink)
                    }
                } else {
                    Text("logs.detail.placeholder")
                        .font(.headline)
                }
                Spacer()
                if isLoadingDetail || isLoadingMetalTrace {
                    ProgressView()
                        .controlSize(.small)
                }
                if let run = selectedRun {
                    if run.runtime?.snapshot != nil {
                        Button("runtime.evidence", systemImage: "info.circle") { showingRuntime = true }
                            .labelStyle(.iconOnly)
                            .popover(isPresented: $showingRuntime) { RuntimeDetails(run: run) }
                    }
                    Menu {
                        Toggle("logs.followTail", isOn: $autoScroll)
                        Button("programs.showInFinder", systemImage: "folder", action: revealSelected)
                        if run.status != .running {
                            Button("runtime.importMetalTrace", systemImage: "waveform.path", action: importMetalTrace)
                                .disabled(isLoadingMetalTrace)
                            if run.runtime?.snapshot != nil {
                                Button("runtime.importOverview") { pickOverview(run) }
                                    .disabled(isLoadingMetalTrace)
                                if MetalOverview.available {
                                    Button("runtime.collectOverview") { loadOverview(nil, run: run) }
                                        .disabled(isLoadingMetalTrace)
                                }
                            }
                        }
                        if run.frameStats != nil && run.metalFrameTrace != nil {
                            Toggle("runtime.showMetalFrames", isOn: $useMetalFrames)
                        }
                        if run.status == .running {
                            Button("logs.forceStop", role: .destructive) {
                                BottleForceStop.forceStop(bottle: bottle, reason: "run-log")
                                store.reconcileStaleRunningRuns(for: bottle)
                                reloadCaches()
                                refreshDetail()
                            }
                        }
                    } label: {
                        Label("logs.actions", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                    .fixedSize()
                }
            }
            .padding(12)
            Divider()

            if selectedRun == nil {
                emptyState(title: "logs.empty.detail.title", subtitle: "logs.empty.detail.subtitle")
            } else if previewRunID != selectedRun?.id {
                emptyState(title: "logs.loading.title", subtitle: "logs.loading.subtitle")
            } else if detailText.isEmpty {
                emptyState(title: "logs.empty.output.title", subtitle: "logs.empty.output.subtitle")
            } else {
                LogTextView(text: detailText, autoScroll: autoScroll)
                    .id(selectedRun?.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func emptyState(title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        ViewThatFits(in: .vertical) {
            EmptyStateCard(systemImage: "doc.text.magnifyingglass", title: title, message: subtitle)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: AppSpacing.tiny) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(AppSpacing.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var programSelection: Binding<String?> {
        Binding(get: { selectedProgramKey }, set: { loadRuns(for: $0) })
    }

    private func reloadCaches() {
        if let programURL {
            loadRuns(for: ProgramRunLogStore.programKey(for: programURL))
            return
        }
        programsCache = store.programs(for: bottle, sort: sort)
        if let selectedProgramKey, programsCache.contains(where: { $0.programKey == selectedProgramKey }) {
            loadRuns(for: selectedProgramKey)
        } else {
            let next = programsCache.first(where: \.hasRunning) ?? programsCache.first
            loadRuns(for: next?.programKey)
        }
    }

    private func loadRuns(for key: String?) {
        let changedProgram = selectedProgramKey != key
        let hadNoRuns = runsCache.isEmpty
        selectedProgramKey = key
        runsCache = key.map { store.runs(for: bottle, programKey: $0, sort: sort) } ?? []
        let surviving = selectedRunIDs.intersection(runsCache.map(\.id))
        if changedProgram || hadNoRuns || (!selectedRunIDs.isEmpty && surviving.isEmpty) {
            let first = runsCache.first(where: { $0.status == .running }) ?? runsCache.first
            selectedRunIDs = first.map { [$0.id] } ?? []
        } else {
            selectedRunIDs = surviving
        }
    }

    private func refreshDetail() {
        guard let run = selectedRun else {
            detailToken = UUID()
            previewRunID = nil
            detailText = ""
            isLoadingDetail = false
            return
        }
        let url = store.logFileURL(for: run)
        let runID = run.id
        let token = UUID()
        detailToken = token
        isLoadingDetail = true

        Task.detached(priority: .utility) {
            let text = ProgramRunLogStore.readPreviewText(
                url: url,
                maxBytes: ProgramRunLogStore.previewMaxBytes
            )
            await MainActor.run {
                guard detailToken == token, selectedRun?.id == runID else { return }
                previewRunID = runID
                detailText = text
                isLoadingDetail = false
            }
        }
    }

    private func copySelected() {
        guard hasPreview else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(detailText, forType: .string)
    }

    private func exportSelected() {
        guard let run = selectedRun else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(run.programName)-\(run.id.uuidString.prefix(8)).log"
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try store.exportRun(run, to: url)
            } catch {
                let alert = NSAlert()
                alert.messageText = String(localized: "logs.export.failed")
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

}

extension ProgramLogsView {
    private func pickOverview(_ run: ProgramRunRecord) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if MetalOverview.available, let type = UTType(filenameExtension: "atrc") {
            panel.allowedContentTypes.append(type)
        }
        panel.begin { result in
            if result == .OK, let file = panel.url { loadOverview(file, run: run) }
        }
    }

    private func loadOverview(_ file: URL?, run: ProgramRunRecord) {
        isLoadingMetalTrace = true
        Task {
            defer { isLoadingMetalTrace = false }
            do {
                let access = file?.startAccessingSecurityScopedResource() == true
                defer { if access { file?.stopAccessingSecurityScopedResource() } }
                let overview = try await MetalOverview.load(file, run: run)
                try store.attachMetalOverview(overview, to: run)
                if selectedRun?.id == run.id { showingRuntime = true }
            } catch {
                showMetalTraceError(error)
            }
        }
    }

    private func importMetalTrace() {
        guard let run = selectedRun, run.status != .running else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml, UTType(filenameExtension: "trace") ?? .package]
        panel.message = String(localized: "runtime.metalTracePicker")
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            isLoadingMetalTrace = true
            Task {
                defer { isLoadingMetalTrace = false }
                do {
                    let layers = try await Task.detached(priority: .userInitiated) {
                        let hasAccess = url.startAccessingSecurityScopedResource()
                        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                        return try await MetalFrameTrace.load(url, targetFPS: run.runtime?.snapshot?.frameLimit ?? 60)
                    }.value
                    let matching = layers.filter { $0.processID == run.hostProcessID }
                    if matching.count == 1, let layer = matching.first {
                        attachMetalLayer(layer, to: run)
                    } else {
                        metalTraceSelection = MetalTraceSelection(run: run, layers: layers)
                    }
                } catch {
                    showMetalTraceError(error)
                }
            }
        }
    }

    private func chooseMetalLayer(_ selection: MetalTraceSelection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("runtime.chooseMetalLayer").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(selection.layers) { layer in
                        Button {
                            metalTraceSelection = nil
                            attachMetalLayer(layer, to: selection.run)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(layer.processName) (\(layer.processID))")
                                Text(String(format: String(localized: "runtime.metalLayerDetails %lld %@ %lld"),
                                            layer.traceRun, String(layer.layerID, radix: 16), layer.stats.sampleCount))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            Button("sync.action.cancel") { metalTraceSelection = nil }
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(width: 440, height: 300)
    }

    private func attachMetalLayer(_ layer: MetalFrameTrace.Layer, to run: ProgramRunRecord) {
        do {
            try store.attachMetalFrameTrace(layer, to: run)
            useMetalFrames = true
        } catch {
            showMetalTraceError(error)
        }
    }

    private func showMetalTraceError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "runtime.metalTraceImportError")
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func delete(_ target: LogRemoval) {
        switch target {
        case .runs(let records): store.deleteRuns(records)
        case .program(let key): store.clearProgram(bottle: bottle, programKey: key)
        case .bottle: store.clearBottle(bottle)
        }
        reloadCaches()
    }

    private func revealSelected() {
        guard let run = selectedRun else { return }
        let url = store.logFileURL(for: run)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func statusSymbol(_ status: ProgramRunStatus) -> String {
        switch status {
        case .running: return "play.fill"
        case .finished: return "checkmark"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private func durationText(_ run: ProgramRunRecord) -> String {
        let seconds = Int(run.duration.rounded())
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }
}

private extension VerificationScope {
    var label: LocalizedStringKey {
        switch self {
        case .unverified: return "runtime.unverified"
        case .changed: return "runtime.retest"
        case .failed: return "runtime.failed"
        case .launched: return "runtime.launchOnly"
        case .programFrames: return "runtime.programFrames"
        case .displayFrames: return "runtime.displayFrames"
        }
    }
}

struct RuntimeVerificationView: View {
    let url: URL
    let bottle: Bottle
    let recipe: Recipe?
    var settings: ProgramSettings?
    @State private var record: ProgramRunRecord?
    @State private var scope: VerificationScope = .unverified
    @State private var choices: [CompatibilityOption] = []
    @State private var hint = LaunchFailureHint.checkLog
    @State private var canChoose = false
    @State private var isolated = false
    @State private var showingOptions = false
    @State private var errorText: String?
    @State private var showing = false

    private struct Input: Equatable {
        let url: URL
        let bottle: BottleSettings
        let recipe: Recipe?
        let settings: ProgramSettings?
        let revision: Int
    }

    var body: some View {
        let input = Input(url: url, bottle: bottle.settings, recipe: recipe, settings: settings,
                          revision: ProgramRunLogStore.shared.revision)
        HStack {
            if let record, record.runtime?.snapshot != nil {
                Button { showing = true } label: {
                    Label(scope.label, systemImage: scope == .changed ? "arrow.clockwise" : "info.circle")
                }
                .buttonStyle(.link)
                .popover(isPresented: $showing) { RuntimeDetails(run: record) }
            } else {
                Text(LocalizedStringKey(record?.status == .failed ? "runtime.failed" : "runtime.unverified"))
                    .foregroundStyle(.secondary)
            }
            if canChoose {
                Button { showingOptions = true } label: {
                    Text(LocalizedStringKey(needsHelp ? "compat.fallback" : "compat.options"))
                }
                .popover(isPresented: $showingOptions) { alternatives }
            }
        }
        .alert("compat.error", isPresented: Binding(get: { errorText != nil }, set: { _ in errorText = nil })) {
            Button("button.ok", role: .cancel) {}
        } message: { Text(verbatim: errorText ?? "") }
        .task(id: input) {
            let key = ProgramRunLogStore.programKey(for: input.url)
            let history = ProgramRunLogStore.shared.runs(for: bottle, programKey: key)
            let bottle = bottle
            let next = await Task.detached(priority: .utility) {
                let options = input.settings ?? (try? ProgramSettings.saved(for: input.url, bottle: bottle.url))
                    ?? ProgramSettings()
                let recipe = input.recipe ?? options.recipeID.flatMap { RecipeStore.shared.recipe(id: $0) }
                let latest = history.first {
                    $0.status != .running && ($0.runtime?.recipe?.id == recipe?.id
                        || ($0.runtime == nil && $0.status == .failed && $0.javaGCPauses == nil))
                }
                let choices = CompatibilityOption.alternatives(url: input.url, bottle: bottle,
                                                               recipe: recipe, settings: options)
                let scope = latest?.verification(url: input.url, bottle: input.bottle, settings: options,
                                                 recipe: recipe, recommendation: choices.first)
                return (latest, scope, choices, options)
            }.value
            guard !Task.isCancelled else { return }
            record = next.0
            scope = next.1 ?? .unverified
            choices = next.2
            canChoose = next.3.launchMode == .file && !next.3.useNativeJava
            isolated = next.3.metalSharp != nil
        }
    }

    private var needsHelp: Bool {
        record?.status == .failed || record?.visualIssue == true || scope == .failed
    }

    private var alternatives: some View {
        let available = choices.filter { !needsHelp || !$0.matches(record?.runtime) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("compat.options").font(.headline)
            if let record, needsHelp {
                if record.visualIssue == true {
                    Text("compat.reported")
                } else if let code = record.exitCode, code != -1, code != 0 {
                    Text("launch.exitCode \(Int64(code))")
                }
                if record.visualIssue != true { Text(LocalizedStringKey("compat." + hint.rawValue)) }
            }
            Text(LocalizedStringKey(isolated ? "compat.original" : "compat.once")).foregroundStyle(.secondary)
            if available.isEmpty { Text("compat.unavailable") }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(available, id: \.self) { choice in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: choice.build + " · " + choice.graphics.rawValue)
                                Text(choice.source.label).font(.caption).foregroundStyle(.secondary)
                                if let metrics = choice.performance { PerformanceSummary(metrics: metrics) }
                            }
                            Spacer()
                            Button("compat.try") { launch(choice) }
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(available.count) * 148, 360))
            .disabled(ProgramLaunchCoordinator.shared.isLaunching(programURL: url))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 465, alignment: .leading)
        .padding(16)
        .task(id: record?.id) {
            guard needsHelp, let record else { return }
            let file = ProgramRunLogStore.shared.logFileURL(for: record)
            let result = await Task.detached(priority: .utility) {
                let text = ProgramRunLogStore.readTailText(url: file, maxBytes: 65536) ?? ""
                return LaunchFailureHint.diagnose(output: text, code: record.exitCode)
            }.value
            if !Task.isCancelled { hint = result }
        }
    }

    private func launch(_ choice: CompatibilityOption) {
        showingOptions = false
        let program = bottle.programs.first { $0.url == url } ?? Program(url: url, bottle: bottle)
        program.markLaunched()
        Task {
            do {
                try await program.launchWithProgress(recipe: recipe, alternative: choice)
            } catch { errorText = error.localizedDescription }
        }
    }
}

private extension CompatibilityOption.Source {
    var label: LocalizedStringKey { LocalizedStringKey("compat." + rawValue) }
}

private struct RuntimeDetails: View {
    let run: ProgramRunRecord
    @Environment(\.dismiss) private var dismiss
    @State private var errorText: String?

    var body: some View {
        if let runtime = run.runtime, let snapshot = runtime.snapshot {
            ScrollView {
                evidence(runtime, snapshot: snapshot)
            }
            .frame(width: 490, height: 540)
        }
    }

    private func evidence(_ runtime: LaunchRuntime, snapshot: RuntimeSnapshot) -> some View {
        let route = snapshot.route
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("runtime.evidence").font(.headline)
                Spacer()
                Text(run.startedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            }
            HStack {
                Text(run.verificationScope.label).font(.callout.weight(.medium))
                Spacer()
                if run.status != .running {
                    Button {
                        do {
                            try ProgramRunLogStore.shared.setVisualIssue(run.visualIssue != true, for: run)
                            dismiss()
                        } catch { errorText = error.localizedDescription }
                    } label: {
                        Text(LocalizedStringKey(run.visualIssue == true ? "compat.undo" : "compat.report"))
                    }
                }
            }
            if let errorText { Text(verbatim: errorText).foregroundStyle(.red) }
            if let observation = run.observation, let pid = observation.sampledPID {
                ProcessEvidenceView(observation: observation, pid: pid, expected: route.graphics,
                                    unknownExit: run.exitCode == nil && run.status != .running)
            }
            if let source = run.choiceSource { Text(source.label).foregroundStyle(.secondary) }
            if let metrics = run.decisionMetrics { PerformanceSummary(metrics: metrics) }
            LearningRecordRow(run: run).id(run.id)
            if let fault = run.observation?.deviceFailure { Text(verbatim: fault.reason).foregroundStyle(.red) }
            if run.crashDetected == true { Text("compat.crash").foregroundStyle(.red) }
            if run.visualIssue == true { Text("compat.reported") }
            Divider()
            LabeledContent("runtime.gameVersion", value: snapshot.gameVersion ?? short(snapshot.gameBuild))
            if let id = runtime.recipe?.id {
                let rule = snapshot.variantID.map { " · " + $0 } ?? ""
                LabeledContent("runtime.recipeVersion", value: id + rule + " · " + short(snapshot.recipeRevision))
            }
            LabeledContent("runtime.programEngine", value: runtime.buildID)
            LabeledContent("runtime.machine", value: snapshot.chip + " · " + snapshot.system)
            LabeledContent("runtime.architectures", value: [
                route.mac.rawValue, route.wine?.rawValue ?? "—", route.program.rawValue
            ].joined(separator: " → "))
            LabeledContent("runtime.configured",
                           value: route.translator.rawValue + " · " + route.graphics.rawValue)
            LabeledContent("runtime.detected", value: [run.observation?.translator?.rawValue ?? "—",
                           run.observation?.graphics?.rawValue ?? "—"].joined(separator: " · "))
            if let selection = runtime.metalSharp {
                ARMRuntimeDetails(selection: selection, run: run)
            }
            if let fallback = route.fallback {
                LabeledContent("runtime.fallback", value: fallback)
            }
            if snapshot.kosmicKrispRequested == true {
                LabeledContent("runtime.requestedDriver", value: "KosmicKrisp")
            }
            if let tuning = snapshot.moltenVK {
                LabeledContent("MoltenVK · Fast Math", value: parameter(tuning.fastMath))
                LabeledContent("runtime.mvkQueue", value: parameter(tuning.synchronousQueue))
            }
            if let queue = snapshot.frameQueue {
                LabeledContent("runtime.dxvkFrameQueue") {
                    if queue == 0 { Text("runtime.dxvkQueueGameDefault") } else { Text(verbatim: "\(queue)") }
                }
            }
            if let stats = run.frameStats {
                LabeledContent("runtime.programFrames", value: metric(stats))
            }
            if let stats = run.metalFrameTrace?.stats {
                LabeledContent("runtime.displayFrames", value: metric(stats))
            }
            if let seconds = run.spawnSeconds {
                LabeledContent("runtime.spawnDelay", value: String(format: "%.0f ms", seconds * 1000))
            }
            GameStartupDetails(run: run)
            if let caches = run.caches {
                DisclosureGroup("runtime.caches") {
                    ForEach(caches, id: \.name) { cache in
                        LabeledContent {
                            if let before = cache.beforeBytes, let after = cache.afterBytes {
                                Text(verbatim: "\(before) → \(after) B")
                            } else {
                                Text(LocalizedStringKey("runtime.cache." + cache.mode.rawValue))
                            }
                        } label: {
                            Text(verbatim: cache.name)
                        }
                    }
                    if let messages = run.observation?.cacheMessages {
                        Text(verbatim: messages.joined(separator: "\n")).font(.caption.monospaced())
                    }
                    Text("runtime.cacheHint").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let overview = run.metalOverview {
                DisclosureGroup("metalperftrace") {
                    if let pid = overview.processID { Text(verbatim: "PID \(pid)") } else {
                        Text("runtime.overviewUnscoped").foregroundStyle(.secondary)
                    }
                    ForEach(overview.signals, id: \.self) { signal in
                        Text(LocalizedStringKey("runtime.metalSignal." + signal.rawValue))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        Text(verbatim: overview.fields.joined(separator: "\n")).font(.caption.monospaced())
                    }.frame(maxHeight: 140)
                }
            }
            DisclosureGroup("runtime.components") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        if let names = run.observation?.modules, !names.isEmpty {
                            Text(verbatim: names.joined(separator: ", "))
                        }
                        ForEach(snapshot.components.keys.sorted(), id: \.self) { path in
                            LabeledContent {
                                Text(verbatim: short(snapshot.components[path]))
                            } label: {
                                Text(verbatim: path)
                            }
                        }
                    }.font(.caption.monospaced())
                }.frame(maxHeight: 150)
            }
            Text("runtime.evidenceHint").foregroundStyle(.secondary).font(.caption)
        }
        .textSelection(.enabled)
        .font(.callout)
        .padding(18)
    }

    private func short(_ digest: String?) -> String {
        digest.map { String($0.prefix(12)) } ?? "—"
    }

    private func parameter(_ setting: MoltenVKConfiguration.Parameter) -> String {
        "\(setting.value ?? "—") · \(setting.source)"
    }

    private func metric(_ stats: FrameTimeParser.Stats) -> String {
        let value = String(format: "%d · P95 %.2f ms", stats.sampleCount, stats.p95Milliseconds)
        return value + (stats.p99Milliseconds.map { String(format: " · P99 %.2f ms", $0) } ?? "")
            + String(format: " · 1%% Low %.1f FPS", stats.onePercentLowFPS)
    }
}
