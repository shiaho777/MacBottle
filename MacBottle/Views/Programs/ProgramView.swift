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
    @AppStorage("recipeSectionExpanded") private var recipeSectionExpanded = true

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
                Picker("runtime.programEngine", selection: $program.settings.engineID) {
                    Text("runtime.inherit").tag(String?.none)
                    ForEach(installedEngines.keys.sorted(), id: \.self) { id in
                        Text(verbatim: installedEngines[id] ?? id).tag(Optional(id))
                    }
                    if let id = program.settings.engineID, installedEngines[id] == nil {
                        Text(String(format: String(localized: "runtime.missing %@"), id)).tag(Optional(id))
                    }
                }
                if !program.settings.useNativeJava {
                    LabeledContent("runtime.evidence") {
                        RuntimeVerificationView(url: program.url, bottle: program.bottle, recipe: nil,
                                                settings: program.settings)
                    }
                }
                #if arch(arm64)
                if #available(macOS 15, *), program.settings.launchMode == .file {
                    FEXTrialControl(program: program).id(program.url)
                }
                #endif
                if program.settings.launchMode == .file, let successfulRuntime {
                    LabeledContent {
                        Button("runtime.reuse") { program.run(using: successfulRuntime) }
                            .disabled(launchCoordinator.isLaunching(programURL: program.url))
                    } label: {
                        Text("runtime.lastSuccessful")
                        Text(verbatim: [successfulRuntime.buildID, successfulRuntime.renderer?.rawValue,
                                        successfulRuntime.recipe?.id].compactMap { $0 }.joined(separator: " · "))
                    }
                }
                if program.settings.launchMode == .file, !program.settings.useNativeJava {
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
                            .foregroundStyle(Color.primary)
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
            RecipeSection(program: program, isExpanded: $recipeSectionExpanded)
            EnvironmentArgView(program: program, isExpanded: $envArgsSectionExpanded)
                .id(program.url)
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    program.run()
                } label: {
                    Label("programs.run", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(launchCoordinator.isLaunching(programURL: program.url))
                .keyboardShortcut("r", modifiers: .command)
                .help("programs.run")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(
                        program.pinned ? "program.unpin" : "program.pinToHome",
                        systemImage: program.pinned ? "pin.slash" : "pin"
                    ) {
                        program.pinned.toggle()
                    }
                    Button("button.showInFinder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([program.url])
                    }
                    Button("button.createShortcut", systemImage: "arrow.up.forward.app") {
                        createShortcut()
                    }
                    Divider()
                    Button("program.runLogs", systemImage: "doc.text") {
                        showProgramLogs = true
                    }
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
        .navigationTitle(program.name)
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: configSectionExpanded)
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: envArgsSectionExpanded)
        .animation(AppMotion.standard(reduceMotion: reduceMotion), value: recipeSectionExpanded)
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
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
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
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text(program.name)
                    .font(.title2.weight(.bold))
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
                    if program.pinned {
                        StatusPill(
                            title: String(localized: "program.pinned"),
                            systemImage: "pin.fill"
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
        }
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

private struct FEXTrialControl: View {
    let program: Program
    @State private var running = false
    @State private var result: String?
    @State private var logURL: URL?

    var body: some View {
        LabeledContent {
            HStack {
                if running { ProgressView().controlSize(.small) }
                if let logURL {
                    Button("runtime.trialLog") { NSWorkspace.shared.open(logURL) }
                }
                Menu("runtime.trialStart") {
                    ForEach(backends, id: \.self) { backend in
                        Button(label(backend)) { start(backend: backend) }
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
                .disabled(running)
            }
        } label: {
            Text("runtime.trial")
            if let result { Text(verbatim: result) }
        }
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
        case "dxmt": return "DXMT / Mullion"
        case "d3dmetal": return "D3DMetal"
        default: return backend.uppercased()
        }
    }

    private func start(backend: String, crossArchitecture: Bool = false) {
        let panel = NSOpenPanel()
        panel.prompt = String(localized: "runtime.trialStart")
        panel.message = String(localized: "runtime.trialSelect")
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let app = panel.url,
              let cli = Bundle.main.url(forResource: "MacBottleCmd", withExtension: nil) else { return }
        let root = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "MacBottle")
            .appending(path: "FEXTrials")
        let version = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let appKey = ProgramRunLogStore.programKey(for: app.appending(path: version))
        let bottleKey = ProgramRunLogStore.bottleKey(for: program.bottle)
        let key = bottleKey + "-" + ProgramRunLogStore.programKey(for: program.url)
        let suffix = crossArchitecture ? "-cross" : ""
        let workspace = root.appending(path: [key, appKey, backend].joined(separator: "-") + suffix)
        var options = ["trial", "--engine-app", app.path, "--backend", backend, "--workspace", workspace.path]
        if backend == "dxvk" {
            if program.settings.dxvkAsync == true { options.append("--dxvk-async") }
            if program.settings.disableDXVKCache == true { options.append("--no-dxvk-cache") }
            options += ["--dxvk-queue", String(program.settings.dxvkFrameQueueLimit)]
            if let limit = program.settings.dxvkFrameLimit { options += ["--dxvk-fps", String(limit)] }
        }
        if backend == "dxvk" || backend == "vkd3d", let mode = program.settings.moltenVKMode {
            options += ["--mvk-mode", mode.rawValue]
        }
        let args = options + (crossArchitecture ? ["--cross-architecture"] : []) +
            [program.url.path] + ShellArgumentParser.parse(program.settings.arguments)
        running = true
        result = nil
        let file = root.appending(path: UUID().uuidString + ".log")
        Task {
            do {
                let status = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try Data().write(to: file)
                    let handle = try FileHandle(forWritingTo: file)
                    defer { try? handle.close() }
                    let child = Process()
                    child.executableURL = cli
                    child.arguments = args
                    child.standardOutput = handle
                    child.standardError = handle
                    try child.run()
                    child.waitUntilExit()
                    return child.terminationStatus
                }.value
                result = String(format: String(localized: "runtime.trialExit %lld"), Int(status))
                logURL = file
            } catch {
                result = error.localizedDescription
            }
            running = false
        }
    }
}
