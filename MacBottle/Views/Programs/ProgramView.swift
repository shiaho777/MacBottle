//
//  ProgramView.swift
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

import AppKit
import SwiftUI
import MacBottleKit
import UniformTypeIdentifiers

struct ProgramView: View {
    @Bindable var program: Program
    var gameTitle: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var launchCoordinator = ProgramLaunchCoordinator.shared
    @State private var cachedIconImage: Image?
    @State private var hasEmbeddedJar = false
    @State private var nativeJavaExpanded = true
    @State private var javaRuntimes: [MacJavaRuntime] = []
    @State private var compatibility: JavaGameCompatibility?
    @State private var inspectEmbeddedJava = false
    @State private var successfulRuntime: LaunchRuntime?
    @State private var installedEngines: [String: String] = [:]
    @State private var showProgramLogs = false
    @AppStorage("configSectionExapnded") private var configSectionExpanded = true
    @AppStorage("envArgsSectionExpanded") private var envArgsSectionExpanded = true
    @AppStorage("recipeSectionExpanded") private var gameSettingsExpanded = true

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.locale = .autoupdatingCurrent
        return formatter
    }()

    var body: some View {
        Form {
            Section {
                programHeader
            }
            Section("program.config", isExpanded: $configSectionExpanded) {
                ProgramEnginePicker(program: program, installed: installedEngines).id(program.url)
                if !program.settings.useNativeJava {
                    LabeledContent("runtime.evidence") {
                        RuntimeVerificationView(url: program.url, bottle: program.bottle, recipe: nil,
                                                settings: program.settings)
                    }
                }
                #if arch(arm64)
                if #available(macOS 15, *), program.settings.launchMode == .file, !program.settings.useNativeJava,
                   !SteamLibraryMarker.isMarked(program.bottle) || program.settings.metalSharp != nil {
                    FEXTrialControl(program: program).id(program.url)
                }
                #endif
                if program.settings.launchMode == .file, let successfulRuntime {
                    LabeledContent {
                        Button("runtime.reuse") { program.run(using: successfulRuntime) }
                            .disabled(launchCoordinator.isLaunching(programURL: program.url))
                    } label: {
                        Text("runtime.lastSuccessful")
                        Text(verbatim: [successfulRuntime.buildID, successfulRuntime.snapshot?.route.graphics.rawValue,
                                        successfulRuntime.recipe?.id].compactMap { $0 }.joined(separator: " · "))
                    }
                }
                if program.settings.launchMode == .file, !program.settings.useNativeJava {
                    if program.settings.metalSharp == nil {
                        LearningControls(program: program)
                    }
                    Picker("runtime.dxvkFrameLimit", selection: $program.settings.dxvkFrameLimit) {
                        Text("runtime.gameFrameRate").tag(Int?.none)
                        ForEach([30, 40, 60, 90, 120], id: \.self) { limit in
                            Text(verbatim: "\(limit) FPS").tag(Optional(limit))
                        }
                    }
                    .help(Text("runtime.dxvkFrameLimit.help"))
                    Picker("runtime.dxvkFrameQueue", selection: $program.settings.dxvkFrameQueueLimit) {
                        Text("runtime.dxvkQueueGameDefault").tag(0)
                        ForEach(1...3, id: \.self) { depth in
                            Text("runtime.dxvkQueueFrames \(depth)").tag(depth)
                        }
                    }
                    .help(Text("runtime.dxvkFrameQueue.help"))
                    Picker("runtime.dxvkShaderCompilation", selection: $program.settings.dxvkAsync) {
                        Text("runtime.dxvkShaderCompilation.default").tag(Bool?.none)
                        Text("runtime.dxvkShaderCompilation.sync").tag(Optional(false))
                        Text("runtime.dxvkShaderCompilation.async").tag(Optional(true))
                    }
                    .help(Text("runtime.dxvkShaderCompilation.help"))
                    Toggle("runtime.dxvkCache", isOn: Binding(
                        get: { program.settings.disableDXVKCache != true },
                        set: { program.settings.disableDXVKCache = $0 ? nil : true }
                    ))
                    Picker("runtime.mvkMode", selection: $program.settings.moltenVKMode) {
                        Text("runtime.mvkMode.default").tag(MoltenVKMode?.none)
                        Text("runtime.mvkMode.driver").tag(Optional(MoltenVKMode.driver))
                        Text("runtime.mvkMode.controlled").tag(Optional(MoltenVKMode.shaderControlled))
                        Text("runtime.mvkMode.sync").tag(Optional(MoltenVKMode.synchronous))
                    }
                    .help(Text("runtime.mvkMode.help"))
                    if program.url.pathExtension.lowercased() == "exe" {
                        Toggle("compat.autoRepair", isOn: $program.settings.automaticCompatibility)
                            .help(Text("compat.autoRepair.help"))
                        Toggle("runtime.allowEngineDefault", isOn: $program.settings.allowEngineDefault)
                        Toggle("runtime.captureWindowsOutput", isOn: $program.settings.captureWindowsOutput)
                            .help(Text("runtime.captureWindowsOutput.help"))
                    }
                }
                Picker("locale.title", selection: $program.settings.locale) {
                    ForEach(Locales.allCases, id: \.self) { locale in
                        Text(locale.pretty()).tag(locale)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(program.settings.launchMode == .command ? "workspace.launchMode.command" : "program.args")
                    Group {
                        if program.settings.launchMode == .command {
                            TextField("workspace.launchCommand.placeholder", text: $program.settings.launchCommand)
                        } else {
                            TextField("program.args", text: $program.settings.arguments)
                        }
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                }
            }
            if program.settings.launchMode == .file, hasEmbeddedJar || program.settings.useNativeJava {
                Section("nativeJava.section", isExpanded: $nativeJavaExpanded) {
                    Text("nativeJava.description")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let compatibility {
                        javaCompatibilityDetails(compatibility)
                    } else if hasEmbeddedJar && !inspectEmbeddedJava {
                        Button("nativeJava.check") { inspectEmbeddedJava = true }
                    }
                    Toggle("nativeJava.useByDefault", isOn: $program.settings.useNativeJava)
                        .disabled(javaRuntimes.isEmpty && !program.settings.useNativeJava)
                    if javaRuntimes.isEmpty {
                        Text("nativeJava.noRuntime")
                            .font(.caption)
                            .foregroundStyle(AppColor.ink)
                    } else {
                        Picker("nativeJava.jdk", selection: nativeJavaSelection) {
                            Text("nativeJava.auto").tag("")
                            if let home = selectedJavaHome,
                               !javaRuntimes.contains(where: { $0.id == home }) {
                                Text("nativeJava.unavailable").tag(home)
                            }
                            ForEach(javaRuntimes) { runtime in
                                Text(String(
                                    format: String(localized: "nativeJava.runtime %@"),
                                    [runtime.version, runtime.architecture].compactMap { $0 }.joined(separator: " · ")
                                ))
                                .tag(runtime.id)
                            }
                        }
                        Toggle("nativeJava.reclaimIdleHeap", isOn: $program.settings.reclaimIdleJavaHeap)
                            .disabled(
                                !program.settings.reclaimIdleJavaHeap
                                    && activeJavaRuntime?.supportsIdleHeapReclaim != true
                            )
                            .help(Text("nativeJava.reclaimIdleHeap.help"))
                        Toggle("nativeJava.limitGCWorkers", isOn: $program.settings.limitJavaGCWorkers)
                            .disabled(
                                !program.settings.limitJavaGCWorkers && activeJavaRuntime?.supportsGCWorkerLimit != true
                            )
                            .help(Text("nativeJava.limitGCWorkers.help"))
                        Toggle("nativeJava.recordGCPauses", isOn: $program.settings.recordJavaGCPauses)
                            .disabled(
                                !program.settings.recordJavaGCPauses
                                    && activeJavaRuntime?.supportsGCPauseRecording != true
                            )
                            .help(Text("nativeJava.recordGCPauses.help"))
                        Toggle("nativeJava.cacheStartup", isOn: $program.settings.cacheJavaStartup)
                            .disabled(
                                !program.settings.cacheJavaStartup && activeJavaRuntime?.supportsStartupCache != true
                            )
                            .help(Text("nativeJava.cacheStartup.help"))
                        HStack {
                            Button("nativeJava.run") { program.runWithNativeJava() }
                                .disabled(launchCoordinator.isLaunching(programURL: program.url))
                            Spacer()
                            Button("nativeJava.openLogs") {
                                openNativeJavaLogs()
                            }
                        }
                    }

                }
            }
            SavedGameSettings(program: program, isExpanded: $gameSettingsExpanded)
            EnvironmentArgView(program: program, isExpanded: $envArgsSectionExpanded)
                .id(program.url)
        }
        .appGroupedForm()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if gameTitle == nil {
                    Button { program.run() } label: {
                        Label("programs.run", systemImage: "play.fill")
                    }
                    .appPrimaryButton()
                    .disabled(launchCoordinator.isLaunching(programURL: program.url))
                    .keyboardShortcut("r", modifiers: .command)
                    .help("programs.run")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("button.showInFinder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([program.url])
                    }
                    Button("button.createShortcut", systemImage: "arrow.up.forward.app") {
                        createShortcut()
                    }
                    Divider()
                    Button("program.runLogs", systemImage: "doc.text") { showProgramLogs = true }
                } label: {
                    Label("bottle.more", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showProgramLogs) {
            NavigationStack {
                ProgramLogsView(bottle: program.bottle, programURL: program.url)
                    .navigationTitle(program.name)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("sync.action.close") { showProgramLogs = false }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
            }
            .frame(minWidth: 500, idealWidth: 760, minHeight: 380, idealHeight: 500)
        }
        .navigationTitle(gameTitle ?? program.name)
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: configSectionExpanded)
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: envArgsSectionExpanded)
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: gameSettingsExpanded)
        .task {
            if let fetchedImage = program.peFile?.bestIcon() {
                cachedIconImage = Image(nsImage: fetchedImage)
            }
        }
        .onChange(of: ProgramRunLogStore.shared.revision) { _, _ in
            successfulRuntime = ProgramRunLogStore.shared.lastSuccessfulRuntime(for: program)
        }
        .task(id: program.url) {
            successfulRuntime = ProgramRunLogStore.shared.lastSuccessfulRuntime(for: program)
            installedEngines = WineEngineCatalog.allEngines().filter { $0.isInstalled() }.reduce(into: [:]) {
                $0[$1.identifier] = $1.displayName
            }
            let url = program.url
            let pinnedHome = program.settings.nativeJavaHome.map { URL(fileURLWithPath: $0, isDirectory: true) }
            let discovered = await Task.detached(priority: .utility) {
                let embedded = url.pathExtension.lowercased() == "jar" || EmbeddedJarExtractor.hasEmbeddedJar(at: url)
                return (embedded, embedded ? MacJavaRuntimeLocator.runtimes(pinnedHome: pinnedHome) : [])
            }.value
            guard !Task.isCancelled else { return }
            inspectEmbeddedJava = false
            hasEmbeddedJar = discovered.0
            javaRuntimes = discovered.1
        }
        .task(id: [program.url.path, String(inspectEmbeddedJava)]) {
            compatibility = nil
            let url = program.url
            guard url.pathExtension.lowercased() == "jar" || inspectEmbeddedJava else { return }
            let report = await Task.detached(priority: .utility) {
                guard let jar = try? NativeJavaLauncher.prepareJar(from: url) else {
                    return nil as JavaGameCompatibility?
                }
                return JavaGameCompatibility.inspect(jar: jar, original: url)
            }.value
            if !Task.isCancelled { compatibility = report }
        }
    }

    @ViewBuilder private func javaCompatibilityDetails(_ report: JavaGameCompatibility) -> some View {
        if report.hasMainClass == false {
            Text(report.missingMainMessage).font(.caption)
        }
        if !report.windowsLibraries.isEmpty {
            Text(String(format: String(localized: "nativeJava.windowsLibraries %@"),
                        report.windowsLibraries.joined(separator: ", "))).font(.caption)
        }
        if report.minimumJava != nil {
            Text(report.versionRequirement).font(.caption)
        }
        if report.usesGLFW {
            Text("nativeJava.glfwThread").font(.caption)
            if let runtime = activeJavaRuntime {
                let missing = report.missingLibraries(for: runtime)
                if !missing.isEmpty {
                    Text(String(format: String(localized: "nativeJava.missingLibraries %@"),
                                missing.joined(separator: ", "))).font(.caption)
                }
            }
        }
    }

    private var activeJavaRuntime: MacJavaRuntime? {
        if let home = selectedJavaHome { return javaRuntimes.first { $0.id == home } }
        if let compatibility { return compatibility.preferred(in: javaRuntimes) }
        return javaRuntimes.first
    }

    private var selectedJavaHome: String? {
        program.settings.nativeJavaHome.map { URL(fileURLWithPath: $0, isDirectory: true).path(percentEncoded: false) }
    }

    private var nativeJavaSelection: Binding<String> {
        Binding(
            get: { selectedJavaHome ?? "" },
            set: { program.settings.nativeJavaHome = $0.isEmpty ? nil : $0 }
        )
    }

    private func openNativeJavaLogs() {
        let directory = NativeJavaLauncher.logDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    private var programHeader: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                    .fill(AppColor.tint)
                if let cachedIconImage {
                    cachedIconImage
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(10)
                } else {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text(program.name)
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(2)
                Text(program.url.prettyPath(program.bottle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(program.url.path(percentEncoded: false))
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    if let arch = program.peFile?.architecture.toString() {
                        StatusPill(
                            title: arch,
                            systemImage: "cpu"
                        )
                    }
                    if let last = program.settings.lastLaunchedAt {
                        StatusPill(
                            title: Self.relativeFormatter.localizedString(for: last, relativeTo: Date()),
                            systemImage: "clock"
                        )
                    }
                    if program.settings.recipeID != nil {
                        StatusPill(
                            title: String(localized: "program.pill.recipe"),
                            systemImage: "list.bullet.rectangle"
                        )
                    }
                }
            }
            Spacer(minLength: 0)
            Button {
                program.pinned.toggle()
            } label: {
                Label(program.pinned ? "program.unpin" : "program.pinToHome",
                      systemImage: program.pinned ? "pin.fill" : "pin")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(program.pinned ? AppColor.ink : Color.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(BounceButtonStyle())
            .appControlBar()
            .help(program.pinned ? "program.unpin" : "program.pinToHome")
        }
        .padding(.vertical, AppSpacing.small)
    }

    private func createShortcut() {
        let panel = NSSavePanel()
        let applicationDir = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)[0]
        let name = program.name.replacingOccurrences(of: ".exe", with: "")
        panel.directoryURL = applicationDir
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType.applicationBundle]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = true
        panel.nameFieldStringValue = name + ".app"
        panel.begin { result in
            if result == .OK, let url = panel.url {
                let name = url.deletingPathExtension().lastPathComponent
                let terminalCommand = program.generateTerminalCommand()
                Task(priority: .userInitiated) {
                    await ProgramShortcut.createShortcut(
                        program,
                        app: url,
                        name: name,
                        terminalCommand: terminalCommand
                    )
                }
            }
        }
    }
}

private struct ProgramEnginePicker: View {
    @Bindable var program: Program
    let installed: [String: String]
    @State private var resolving = false
    @State private var failure: String?

    private var engineBinding: Binding<String> {
        Binding(
            get: {
                if selected { return isP4 ? "trial:p4" : "trial:v8" }
                return "wine:" + (program.settings.engineID ?? "")
            },
            set: { value in choose(value) }
        )
    }

    private var selected: Bool {
        program.settings.launchMode == .file && !program.settings.useNativeJava
            && program.settings.metalSharp?.mullionMode == .version8
    }

    private var isP4: Bool { program.settings.metalSharp?.isMullionP4 == true }

    private func eligible(useP4: Bool) -> Bool {
        program.settings.launchMode == .file && !program.settings.useNativeJava
            && program.peFile?.architecture == .x64 && MullionV8.isAvailable(useP4: useP4)
            && !SteamLibraryMarker.isMarked(program.bottle)
    }

    var body: some View {
        Picker("runtime.programEngine", selection: engineBinding) {
            Text("runtime.inherit").tag("wine:")
            ForEach(installed.keys.sorted(), id: \.self) { id in
                Text(verbatim: installed[id] ?? id).tag("wine:" + id)
            }
            if let id = program.settings.engineID, installed[id] == nil {
                Text(String(format: String(localized: "runtime.missing %@"), id)).tag("wine:" + id)
            }
            if selected || eligible(useP4: false) || eligible(useP4: true) { Divider() }
            if (selected && !isP4) || eligible(useP4: false) {
                Text("runtime.v8Title").tag("trial:v8")
            }
            if (selected && isP4) || eligible(useP4: true) {
                Text("runtime.p4Title").tag("trial:p4")
            }
        }
        .disabled(resolving || ProgramLaunchCoordinator.shared.isLaunching(programURL: program.url)
            || (!selected && program.settings.metalSharp != nil && program.settings.launchMode == .file))
        if resolving { ProgressView().controlSize(.small) }
        if let failure {
            Text(verbatim: failure).foregroundStyle(.red)
        } else if selected {
            Text("runtime.v8Scope").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func choose(_ choice: String) {
        let useP4 = choice == "trial:p4"
        let trial = choice == "trial:v8" || useP4
        guard !resolving, choice.hasPrefix("wine:") || (trial && eligible(useP4: useP4)) else { return }
        failure = nil
        resolving = true
        Task {
            defer { resolving = false }
            do {
                let selection = trial ? try await MullionV8.selection(useP4: useP4) : nil
                try await BottleRecovery.shared.create(for: program.bottle, reason: .engine, label: program.name)
                guard !ProgramLaunchCoordinator.shared.isLaunching(programURL: program.url) else { return }
                if let selection {
                    if eligible(useP4: useP4) { program.settings.metalSharp = selection }
                } else {
                    let identifier = String(choice.dropFirst(5))
                    var settings = program.settings
                    if selected { settings.metalSharp = nil }
                    settings.engineID = identifier.isEmpty ? nil : identifier
                    program.settings = settings
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct ARMRuntimeDetails: View {
    let selection: MetalSharpSelection
    let run: ProgramRunRecord

    var body: some View {
        if let fingerprint = selection.componentID {
            LabeledContent("runtime.armFingerprint", value: String(fingerprint.prefix(12)))
        }
        if let mode = selection.mullionMode, mode != .standard {
            let requested = selection.isMullionP4 ? String(localized: "runtime.p4Title") : mode.title
            LabeledContent("runtime.icbRequested", value: requested)
            LabeledContent("runtime.icbLoaded", value: run.observation?.mullionMode?.title ?? "—")
            if let count = run.observation?.recoveredPipelines {
                LabeledContent("runtime.icbRecovered", value: "≥ \(count)")
            }
            if let limit = run.observation?.poolIdleLimit, limit > 0 {
                LabeledContent("runtime.icbBudget", value: "\(limit / 1_048_576) MiB")
            }
            if let peak = run.observation?.processFootprintPeak {
                LabeledContent("runtime.processFootprintPeak", value: "≥ \(peak / 1_048_576) MiB")
            }
            if let peak = run.observation?.metalSamplePeak {
                LabeledContent("runtime.metalSamplePeak", value: "≥ \(peak / 1_048_576) MiB")
            }
            if let peak = run.observation?.poolPinnedPeak {
                LabeledContent("runtime.poolPinnedPeak", value: "\(peak / 1_048_576) MiB")
            }
            if let limit = run.observation?.poolLiveLimit {
                LabeledContent("runtime.poolLiveLimit", value: "\(limit / 1_048_576) MiB")
            }
            if let peak = run.observation?.poolActivePeak {
                let blocks = run.observation?.poolActiveBlocks.map { " · \($0) ICB" } ?? ""
                LabeledContent("runtime.poolActivePeak", value: "\(peak / 1_048_576) MiB" + blocks)
            }
            if let peak = run.observation?.poolLivePeak {
                LabeledContent("runtime.poolLivePeak", value: "≥ \(peak / 1_048_576) MiB")
            }
            if let peak = run.observation?.poolIdlePeak {
                LabeledContent("runtime.poolIdlePeak", value: "≥ \(peak / 1_048_576) MiB")
            }
            if run.observation?.poolTrimming == true { Text("runtime.icbTrim") }
            if run.observation?.poolPaused == true { Text("runtime.icbPressure") }
        }
    }
}

private struct FEXTrialControl: View {
    let program: Program
    @State private var running = false
    @State private var result: String?
    @State private var candidate: ProgramRunRecord?
    @State private var selectedApp: URL?
    @State private var profiles: [Recipe.Variant] = []

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing) {
                if let saved = program.settings.metalSharp {
                    Text(verbatim: (saved.mullionMode?.title ?? label(saved.backend))
                        + (saved.crossArchitecture ? " · CrossArchitecture" : " · FEX"))
                        .help(saved.app.path)
                    Button("runtime.restoreWine") {
                        save(nil)
                    }
                }
                if let candidate, let selection = candidate.runtime?.metalSharp,
                   selection != program.settings.metalSharp {
                    Button("runtime.saveARM") {
                        save(selection)
                    }
                }
                if running { ProgressView().controlSize(.small) }
                Menu("runtime.trialStart") {
                    if !profiles.isEmpty {
                        Section("recipe.trialProfile") {
                            ForEach(profiles) { profile in
                                Button {
                                    start(backend: profile.renderer.rawValue,
                                          crossArchitecture: profile.translator == .crossArchitecture)
                                } label: {
                                    Text(verbatim: profile.id + " · " + profile.graphics.rawValue)
                                    if profile.source == .candidate { Text("recipe.candidate") }
                                }
                            }
                        }
                    }
                    ForEach(backends, id: \.self) { backend in
                        if backend == "dxmt", program.peFile?.architecture == .x64 {
                            Menu("Mullion · FEX") {
                                ForEach(trialModes, id: \.self) { mode in
                                    Button(mode.title) { start(backend: backend, mode: mode) }
                                }
                            }
                        } else {
                            Button(label(backend)) { start(backend: backend) }
                        }
                    }
                    if program.peFile?.architecture == .x64, !SteamLibraryMarker.isMarked(program.bottle) {
                        Menu("Mach9 · FEX") {
                            Button("DXMT · D3D11") { start(backend: "mach9-dxmt") }
                            Button("DXMT + Mullion · D3D12") { start(backend: "mach9-mullion") }
                        }
                    }
                    if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                       program.peFile?.architecture == .x64 {
                        Menu("CrossArchitecture") {
                            ForEach(backends, id: \.self) { backend in
                                Button(label(backend)) { start(backend: backend, crossArchitecture: true) }
                            }
                        }
                    }
                }
            }
            .disabled(running || ProgramLaunchCoordinator.shared.isLaunching(programURL: program.url))
        } label: {
            Text("runtime.trial")
            Text("runtime.armScope").font(.caption).foregroundStyle(.secondary)
            if let result { Text(verbatim: result) }
        }
        .task(id: [program.settings.recipeID ?? "", program.settings.arguments]) {
            profiles = []
            guard let id = program.settings.recipeID, let recipe = RecipeStore.shared.recipe(id: id) else { return }
            let url = program.url
            let arguments = program.settings.arguments
            let matches = await Task.detached { recipe.matchingEntries(for: url, arguments: arguments) }.value
            guard !Task.isCancelled else { return }
            profiles = matches.filter {
                $0.engineID == "metalsharp-arm64" && backends.contains($0.renderer.rawValue)
                    && ($0.translator == .fex || ($0.translator == .crossArchitecture
                        && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27))
            }
        }
    }

    private func save(_ selection: MetalSharpSelection?) {
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            do {
                try await BottleRecovery.shared.create(for: program.bottle, reason: .engine, label: program.name)
                if selection != nil, latest?.id != candidate?.id || latest?.visualIssue == true {
                    result = String(localized: "runtime.armUnconfirmed")
                    return
                }
                program.settings.metalSharp = selection
                candidate = nil
            } catch {
                result = error.localizedDescription
            }
        }
    }

    private var trialModes: [MullionMode] {
        if #available(macOS 26, *) { return MullionMode.allCases }
        return [.standard, .compat, .pool]
    }

    private var backends: [String] {
        var options = ["dxmt", "dxvk", "vkd3d"]
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27, program.peFile?.architecture != .x32 {
            options.append("d3dmetal")
        }
        return options
    }

    private func label(_ backend: String) -> String {
        switch backend {
        case "dxmt": return "MetalSharp · Mullion"
        case "mach9-dxmt": return "Mach9 · DXMT"
        case "mach9-mullion": return "Mach9 · DXMT + Mullion"
        case "d3dmetal": return "D3DMetal"
        default: return backend.uppercased()
        }
    }

    private var latest: ProgramRunRecord? {
        ProgramRunLogStore.shared.runs(for: program.bottle,
                                      programKey: ProgramRunLogStore.programKey(for: program.url)).first
    }

    private func start(backend: String, crossArchitecture: Bool = false, mode: MullionMode? = nil) {
        let panel = NSOpenPanel()
        panel.prompt = String(localized: "runtime.trialStart")
        if backend.hasPrefix("mach9-") {
            panel.message = String(localized: "runtime.mach9Select")
            panel.directoryURL = selectedApp?.deletingLastPathComponent()
        } else if mode == .version8 {
            panel.message = String(localized: "runtime.v8Select")
            panel.directoryURL = MullionV8.app.deletingLastPathComponent()
        } else {
            panel.message = mode == .pool ? String(localized: "runtime.icbWarning")
                : String(localized: "runtime.trialSelect")
            panel.directoryURL = (selectedApp ?? program.settings.metalSharp?.app)?.deletingLastPathComponent()
        }
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let app = panel.url else { return }
        selectedApp = app
        let selection = MetalSharpSelection(app: app, backend: backend, crossArchitecture: crossArchitecture,
                                            mullionMode: mode)
        let previous = latest?.id
        candidate = nil
        result = nil
        running = true
        Task {
            defer { running = false }
            do {
                program.markLaunched()
                let code = try await program.launchWithProgress(metalSharp: selection)
                result = String(format: String(localized: "runtime.trialExit %lld"), Int(code))
                if code == 0, let run = latest, run.id != previous, run.runtimeConfirmed == true,
                   run.hasEngineEvidence, run.visualIssue != true, let actual = run.runtime?.metalSharp,
                   actual.app == selection.app, actual.backend == backend,
                   actual.crossArchitecture == crossArchitecture,
                   mode == nil || mode == actual.mullionMode {
                    candidate = run
                } else if code == 0 {
                    result = String(localized: "runtime.armUnconfirmed")
                }
            } catch {
                result = error.localizedDescription
            }
        }
    }
}

struct PerformanceSummary: View {
    let metrics: RuntimePerformance

    var body: some View {
        if metrics.attempts > 0 {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: String(format: String(localized: "compat.stability %lld %lld %lld"),
                                      Int64(metrics.starts), Int64(metrics.attempts), Int64(metrics.crashes)))
                LearningReason(metrics: metrics)
                if let frames = metrics.frames {
                    Text(verbatim: String(format: "P95 %.2f · P99 %.2f ms · 1%% Low %.1f FPS",
                                          frames.p95, frames.p99, frames.onePercentLowFPS))
                    HStack {
                        Text(LocalizedStringKey(frames.source == "metalTrace"
                            ? "runtime.displayFrames" : "runtime.programFrames"))
                        Text(verbatim: "×\(frames.sessions)")
                        if let phase = frames.cachePhase {
                            Text(LocalizedStringKey("cache.phase." + phase.rawValue))
                        }
                    }
                    if let average = frames.medianAverageMilliseconds, average > 0 {
                        HStack {
                            Text(verbatim: String(format: "Ø %.1f FPS", 1_000 / average))
                            if let target = frames.targetFPS { Text("learning.target \(target)") }
                            if let limit = frames.limit { Text("learning.limit \(limit)") }
                            if frames.readAhead == true { Text("cache.readAhead") }
                        }
                    }
                    if let rate = frames.recentHitchesPerMinute {
                        Text(String(format: String(localized: "runtime.hitchRate %.1f"), rate))
                    }
                    if metrics.compared && (metrics.comparisonCount ?? 2) > 1 {
                        HStack {
                            let key = (metrics.goal ?? .balanced) == .balanced
                                && frames.costMilliseconds > frames.medianCostMilliseconds
                                ? String(localized: "compat.recent %@") : String(localized: "compat.cost %@")
                            let value = String(format: "%.2f", frames.comparisonCost ?? frames.costMilliseconds)
                            Text(verbatim: String(format: key, value))
                                .foregroundStyle(Color.accentColor)
                                .help(Text("learning.costHelp"))
                            if let variation = frames.variation {
                                Text(verbatim: String(format: "MAD %.1f%%", variation * 100))
                            }
                        }
                    }
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

struct FrameComparison: View {
    let runs: [ProgramRunRecord]

    var body: some View {
        if runs.count == 2 {
            let program = runs[0].comparableFrames(with: runs[1], display: false)
            let display = runs[0].comparableFrames(with: runs[1], display: true)
            let cross = runs[0].differentRuntime(from: runs[1])
            VStack(alignment: .leading, spacing: 12) {
                Text("runtime.compare").font(.headline)
                if runs.contains(where: \.isBenchmark) {
                    Label("compatibility.benchmark", systemImage: "gauge.with.dots.needle.50percent")
                }
                if let scene = runs[0].runtime?.snapshot?.workload, scene == runs[1].runtime?.snapshot?.workload {
                    LabeledContent("learning.workload", value: scene)
                }
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("runtime.engineBuild").gridColumnAlignment(.leading)
                        ForEach(runs) { run in Text(verbatim: run.runtime?.buildID ?? "—").lineLimit(2) }
                    }
                    GridRow {
                        Text("runtime.backendUsed")
                        ForEach(runs) { run in Text(verbatim: run.observation?.graphics?.rawValue ?? "—") }
                    }
                    GridRow {
                        Text("runtime.result")
                        ForEach(runs) { run in
                            if run.crashDetected == true {
                                Text("compat.crash").foregroundStyle(.red)
                            } else {
                                Text(verbatim: run.statusLabel)
                            }
                        }
                    }
                    GridRow {
                        Text("runtime.hostStart")
                        ForEach(runs) { run in
                            Text(verbatim: run.spawnSeconds.map { String(format: "%.0f ms", $0 * 1000) } ?? "—")
                        }
                    }
                    GridRow {
                        Text("runtime.firstWindow")
                        ForEach(runs) { run in
                            let duration = run.observation?.firstWindowSeconds
                            Text(verbatim: duration.map { String(format: "%.2f s", $0) } ?? "—")
                        }
                    }
                }
                if program == nil && display == nil {
                    Text(cross ? "runtime.crossHint" : "runtime.compareUnavailable")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow {
                            Text("logs.section.runs").gridColumnAlignment(.leading)
                            ForEach(runs) { run in
                                Text(run.startedAt.formatted(date: .numeric, time: .standard))
                            }
                        }
                        GridRow {
                            Text("runtime.caches")
                            ForEach(runs) { run in
                                Text(LocalizedStringKey("cache.phase." + run.cachePhase.rawValue))
                            }
                        }
                        if runs.contains(where: \.requestedReadAhead) {
                            GridRow {
                                Text("cache.requested")
                                ForEach(runs) { run in
                                    let bytes = run.caches?.reduce(0) { $0 + ($1.readAheadBytes ?? 0) } ?? 0
                                    Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(bytes),
                                                                             countStyle: .binary))
                                }
                            }
                        }
                        if runs.contains(where: { $0.runtime?.snapshot?.frameQueue != nil }) {
                            GridRow {
                                Text("runtime.dxvkFrameQueue")
                                ForEach(runs) { run in
                                    if let depth = run.runtime?.snapshot?.frameQueue {
                                        if depth == 0 { Text("runtime.dxvkQueueGameDefault") } else { Text("\(depth)") }
                                    } else { Text("—") }
                                }
                            }
                            GridRow {
                                Text("runtime.dxvkShaderCompilation")
                                ForEach(runs) { run in
                                    if let async = run.runtime?.snapshot?.dxvkAsync {
                                        Text(async ? "runtime.dxvkShaderCompilation.async" :
                                                "runtime.dxvkShaderCompilation.sync")
                                    } else { Text("—") }
                                }
                            }
                            GridRow {
                                Text("runtime.dxvkCache")
                                ForEach(runs) { run in
                                    if let disabled = run.runtime?.snapshot?.cacheDisabled {
                                        Image(systemName: disabled ? "minus.circle" : "checkmark.circle")
                                    } else { Text("—") }
                                }
                            }
                        }
                        if runs.contains(where: { $0.runtime?.snapshot?.moltenVK != nil }) {
                            GridRow {
                                Text("MoltenVK · Fast Math")
                                ForEach(runs) { run in Text(run.runtime?.snapshot?.moltenVK?.fastMath.value ?? "—") }
                            }
                            GridRow {
                                Text("runtime.mvkQueue")
                                ForEach(runs) { run in
                                    Text(run.runtime?.snapshot?.moltenVK?.synchronousQueue.value ?? "—")
                                }
                            }
                        }
                        if let program { metrics(program, title: "runtime.programFrames") }
                        if let display { metrics(display, title: "runtime.displayFrames") }
                    }
                    Text("runtime.compareHint").foregroundStyle(.secondary)
                }
            }
            .font(.callout.monospacedDigit())
            .padding(18)
            .frame(width: 530)
        }
    }

    @ViewBuilder
    private func metrics(_ stats: [FrameTimeParser.Stats], title: LocalizedStringKey) -> some View {
        Divider()
        GridRow {
            Text(title).fontWeight(.semibold)
            ForEach(stats.indices, id: \.self) { index in Text("\(stats[index].sampleCount)") }
        }
        GridRow {
            Text("P95 / P99 (ms)")
            ForEach(stats.indices, id: \.self) { index in
                Text(String(format: "%.2f / %.2f", stats[index].p95Milliseconds, stats[index].p99Milliseconds ?? 0))
            }
        }
        GridRow {
            Text("1% Low (FPS)")
            ForEach(stats.indices, id: \.self) { index in
                Text(String(format: "%.1f", stats[index].onePercentLowFPS))
            }
        }
        GridRow {
            Text("runtime.longFramesPerMinute")
            ForEach(stats.indices, id: \.self) { index in
                Text(String(format: "%.1f", stats[index].longFramesPerMinute ?? 0))
            }
        }
    }
}

struct ProcessEvidenceView: View {
    let observation: RuntimeObservation
    let pid: Int32
    let expected: GraphicsBackend
    let unknownExit: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent("runtime.gameProcess", value: "PID \(pid)")
            if let name = observation.scopedConfiguration {
                LabeledContent("runtime.processRule", value: name)
            }
            if let backends = observation.mappedBackends, !backends.isEmpty {
                LabeledContent("runtime.mapped", value: backends.map(\.rawValue).joined(separator: ", "))
                if observation.ambiguousMapping || (expected != .engineDefault && !backends.contains(expected)) {
                    Text("runtime.wrongBackend").foregroundStyle(.orange)
                }
            } else {
                Text("runtime.noMapping").foregroundStyle(.secondary)
            }
            if let differences = observation.environmentDifferences, !differences.isEmpty {
                Text("runtime.steamMismatch").foregroundStyle(.orange)
                Text(verbatim: differences.joined(separator: ", ")).font(.caption.monospaced())
            }
            if unknownExit { Text("runtime.exitUnknown").foregroundStyle(.secondary) }
        }
    }
}

struct GameStartupDetails: View {
    let run: ProgramRunRecord

    var body: some View {
        if let observation = run.observation {
            if let seconds = observation.firstWindowSeconds {
                LabeledContent("runtime.firstWindow", value: String(format: "%.2f s", seconds))
            }
            if let seconds = observation.firstFrameSampleSeconds {
                LabeledContent("runtime.firstSample", value: String(format: "%.2f s", seconds))
            }
            if observation.stableGameWindow == false && run.status != .running {
                Text("runtime.unconfirmedWindow").foregroundStyle(.secondary)
            }
        }
    }
}
