//
//  SettingsView.swift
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
import SemanticVersion
import SwiftUI
import MacBottleKit

struct SettingsView: View {
    @AppStorage("checkAppUpdates") var appUpdateChecks = true
    @AppStorage("killOnTerminate") var killOnTerminate = true
    @AppStorage("checkWhiskyWineUpdates") var checkEngineUpdates = true
    @AppStorage("defaultBottleLocation") var defaultBottleLocation = BottleData.defaultBottleDir
    @AppStorage("appearanceMode") var appearanceMode = AppAppearance.defaultMode.rawValue

    @State private var selectedEngineID = WineEngineRegistry.shared.current.identifier
    @State private var engineBusy = false
    @State private var engineMessage: String?
    @State private var autoSelectEngine = LaunchEnginePolicy.autoSelectEnabled
    @State private var engineDescriptions: [String: String] = [:]
    @State private var enginePackages: [EnginePackage] = []
    @State private var packageBusyID: String?
    @State private var packageProgress: Double?

    var body: some View {
        TabView {
            generalSettings
                .tabItem { Label("settings.general", systemImage: "gearshape") }
            engineSettings
                .tabItem { Label("settings.engine.section", systemImage: "cpu") }
            Form {
                AboutSection()
                CommunitySection()
            }
            .tabItem { Label("settings.about.section", systemImage: "info.circle") }
        }
        .appGroupedForm()
        .toggleStyle(.switch)
        .frame(minWidth: 560, idealWidth: 660, maxWidth: 800, minHeight: 440, idealHeight: 540)
        .navigationTitle("settings.title")
        .onReceive(NotificationCenter.default.publisher(for: WineEngineRegistry.engineDidChangeNotification)) { _ in
            selectedEngineID = WineEngineRegistry.shared.current.identifier
            refreshEngineDescriptions()
        }
        .onAppear {
            selectedEngineID = WineEngineRegistry.shared.current.identifier
            refreshEngineDescriptions()
        }
        .task {
            let packages = await EnginePackageCatalog.load()
            await MainActor.run {
                enginePackages = packages
                refreshEngineDescriptions()
            }
        }
    }

    private var generalSettings: some View {
        Form {
            Section("settings.appearance.section") {
                HStack(spacing: AppSpacing.medium) {
                    ForEach(AppAppearance.allCases) { mode in
                        appearanceButton(mode)
                    }
                }
                .padding(.vertical, 5)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("settings.appearance")
                .onChange(of: appearanceMode) { _, newValue in
                    AppAppearance.apply(rawValue: newValue)
                }
                Text("settings.appearance.help")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("settings.general") {
                Toggle("settings.toggle.kill.on.terminate", isOn: $killOnTerminate)
                ActionView(
                    text: "settings.path",
                    subtitle: defaultBottleLocation.prettyPath(),
                    actionName: "create.browse"
                ) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.canCreateDirectories = true
                    panel.directoryURL = defaultBottleLocation
                    panel.begin { result in
                        if result == .OK, let url = panel.urls.first {
                            defaultBottleLocation = url
                        }
                    }
                }
            }

            Section("settings.section.update") {
                Toggle("settings.toggle.whisky.updates", isOn: $appUpdateChecks)
                Toggle("settings.toggle.whiskywine.updates", isOn: $checkEngineUpdates)
            }
        }
    }

    private func appearanceButton(_ mode: AppAppearance) -> some View {
        let selected = appearanceMode == mode.rawValue
        return Button {
            appearanceMode = mode.rawValue
        } label: {
            HStack(spacing: 8) {
                Image(systemName: mode.systemImage)
                    .font(.title3)
                    .foregroundStyle(selected ? AppColor.ink : Color.secondary)
                Text(mode.title)
                    .fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppColor.ink)
                }
            }
            .padding(.horizontal, AppSpacing.medium)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(selected ? AppColor.tint : AppColor.canvas,
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(BounceButtonStyle(.card))
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var engineSettings: some View {
        Form {
            Section("settings.engine.section") {
                Toggle("settings.engine.autoSelect", isOn: $autoSelectEngine)
                    .onChange(of: autoSelectEngine) { _, newValue in
                        LaunchEnginePolicy.autoSelectEnabled = newValue
                    }
                Text("settings.engine.autoSelect.help")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("settings.engine.current", selection: Binding(
                    get: { selectedEngineID },
                    set: { switchEngine(to: $0, installIfNeeded: false) }
                )) {
                    ForEach(WineEngineCatalog.allEngines().map(\.identifier), id: \.self) { id in
                        Text(engineDescriptions[id] ?? id).tag(id)
                    }
                }
                .disabled(engineBusy || packageBusyID != nil)

                Text("settings.engine.help")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if MullionV8.available {
                    LabeledContent("runtime.v8Title") {
                        Button("button.showInFinder") {
                            NSWorkspace.shared.activateFileViewerSelecting([MullionV8.app])
                        }
                    }
                    Text("runtime.v8Scope").font(.caption).foregroundStyle(.secondary)
                }

                if !enginePackages.isEmpty {
                    Text("settings.engine.available")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(enginePackages) { package in
                        HStack(spacing: AppSpacing.medium) {
                            AppIconTile(systemImage: package.isInstalled ? "checkmark.circle" : "cpu",
                                        size: 34, tint: package.isInstalled ? .green : AppColor.symbol)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: package.displayName).fontWeight(.medium)
                                Text(verbatim: package.capabilities.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if packageBusyID == package.id {
                                ProgressView(value: packageProgress)
                                    .progressViewStyle(.linear)
                                    .frame(width: 100)
                                    .accessibilityLabel(Text("settings.engine.busy"))
                            } else if package.isInstalled {
                                Text("engineCatalog.installed")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Button("settings.engine.package.install") {
                                    installEnginePackage(package)
                                }
                                .disabled(packageBusyID != nil || engineBusy)
                            }
                        }
                    }
                }

                if let engineMessage {
                    Text(engineMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button(
                        engineBusy
                            ? String(localized: "settings.engine.busy")
                            : String(localized: "settings.engine.installD3DMetal")
                    ) {
                        installD3DMetalEngine()
                    }
                    .disabled(engineBusy || packageBusyID != nil)

                    Button(
                        engineBusy
                            ? String(localized: "settings.engine.busy")
                            : String(localized: "settings.engine.importArm64")
                    ) {
                        importArm64Engine()
                    }
                    .disabled(engineBusy || packageBusyID != nil)

                    Button("settings.engine.refresh") {
                        refreshEngineDescriptions()
                    }
                    .disabled(engineBusy || packageBusyID != nil)
                }
            }
        }
    }

    private func refreshEngineDescriptions() {
        var map: [String: String] = [:]
        for engine in WineEngineCatalog.allEngines() {
            map[engine.identifier] = WineEngineCatalog.describe(engine)
        }
        for package in enginePackages where package.isInstalled {
            var parts = [package.displayName]
            if let version = package.installedVersion {
                parts.append("v\(version.major).\(version.minor).\(version.patch)")
            }
            parts.append(String(localized: "engineCatalog.installed"))
            map[package.id] = parts.joined(separator: " · ")
        }
        engineDescriptions = map
    }

    private func installEnginePackage(_ package: EnginePackage) {
        guard packageBusyID == nil, !engineBusy else { return }
        packageProgress = nil
        packageBusyID = package.id
        engineMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let engine = try await EnginePackageInstaller.install(package) { progress in
                    Task { @MainActor in
                        guard packageBusyID == package.id else { return }
                        packageProgress = progress.totalBytes > 0 ? min(1, max(0, progress.fraction)) : nil
                    }
                }
                _ = try WineEngineRegistry.shared.select(
                    identifier: engine.identifier,
                    installIfNeeded: false
                )
                await MainActor.run {
                    MacBottleApp.killBottles()
                    ProgramLaunchCoordinator.shared.invalidateEngineBoundState()
                    selectedEngineID = engine.identifier
                    packageBusyID = nil
                    let format = String(localized: "settings.engine.package.installed %@")
                    engineMessage = String(format: format, engine.displayName)
                    refreshEngineDescriptions()
                }
            } catch {
                await MainActor.run {
                    packageBusyID = nil
                    engineMessage = error.localizedDescription
                    refreshEngineDescriptions()
                }
            }
        }
    }

    private func confirmEngineSwitch() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "settings.engine.switch.confirm.title")
        alert.informativeText = String(localized: "settings.engine.switch.confirm.message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "settings.engine.switch.confirm.action"))
        alert.addButton(withTitle: String(localized: "button.removeAlert.cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func switchEngine(to identifier: String, installIfNeeded: Bool) {
        guard identifier != selectedEngineID, !engineBusy, packageBusyID == nil, confirmEngineSwitch() else { return }
        engineBusy = true
        engineMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                await MainActor.run {
                    MacBottleApp.killBottles()
                }
                let engine = try WineEngineRegistry.shared.select(
                    identifier: identifier,
                    installIfNeeded: installIfNeeded
                )
                await MainActor.run {
                    ProgramLaunchCoordinator.shared.invalidateEngineBoundState()
                    selectedEngineID = engine.identifier
                    engineMessage = String(format: String(localized: "settings.engine.switched %@"), engine.displayName)
                    engineBusy = false
                    refreshEngineDescriptions()
                }
            } catch {
                await MainActor.run {
                    selectedEngineID = WineEngineRegistry.shared.current.identifier
                    engineMessage = error.localizedDescription
                    engineBusy = false
                    refreshEngineDescriptions()
                }
            }
        }
    }

    private func installD3DMetalEngine() {
        engineBusy = true
        engineMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let engine = try WineEngineCatalog.ensureD3DMetalEngine(force: false)
                _ = try WineEngineRegistry.shared.select(
                    identifier: engine.identifier,
                    installIfNeeded: false
                )
                await MainActor.run {
                    ProgramLaunchCoordinator.shared.invalidateEngineBoundState()
                    selectedEngineID = engine.identifier
                    let format = String(localized: "settings.engine.d3dmetalReady %@")
                    engineMessage = String(format: format, engine.libraryRoot.path)
                    engineBusy = false
                    refreshEngineDescriptions()
                }
            } catch {
                await MainActor.run {
                    engineMessage = error.localizedDescription
                    engineBusy = false
                    refreshEngineDescriptions()
                }
            }
        }
    }

    private func importArm64Engine() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.gzip, .archive, .folder, .data]
        panel.message = String(localized: "settings.engine.importArm64.panel")
        panel.prompt = String(localized: "settings.engine.importArm64.prompt")
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            engineBusy = true
            engineMessage = nil
            Task.detached(priority: .userInitiated) {
                do {
                    let engine = WineEngineCatalog.arm64Engine()
                    var isDirectory: ObjCBool = false
                    let isDir = FileManager.default.fileExists(
                        atPath: url.path(percentEncoded: false),
                        isDirectory: &isDirectory
                    ) && isDirectory.boolValue
                    if isDir {
                        try await EngineImportService.importFolder(
                            at: url,
                            into: engine.libraryRoot,
                            fallbackVersion: SemanticVersion(0, 0, 0)
                        )
                    } else {
                        try await EngineImportService.importTarball(
                            at: url,
                            engine: engine,
                            fallbackVersion: SemanticVersion(0, 0, 0)
                        )
                    }
                    _ = try WineEngineRegistry.shared.select(
                        identifier: engine.identifier,
                        installIfNeeded: false
                    )
                    await MainActor.run {
                        MacBottleApp.killBottles()
                        ProgramLaunchCoordinator.shared.invalidateEngineBoundState()
                        selectedEngineID = engine.identifier
                        let format = String(localized: "settings.engine.imported %@")
                        engineMessage = String(format: format, engine.libraryRoot.path)
                        engineBusy = false
                        refreshEngineDescriptions()
                    }
                } catch {
                    await MainActor.run {
                        engineMessage = error.localizedDescription
                        engineBusy = false
                        refreshEngineDescriptions()
                    }
                }
            }
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let defaultMode = AppAppearance.system

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: return "settings.appearance.system"
        case .light: return "settings.appearance.light"
        case .dark: return "settings.appearance.dark"
        }
    }

    @MainActor
    static func applyStored() {
        let rawValue = UserDefaults.standard.string(forKey: "appearanceMode")
            ?? AppAppearance.defaultMode.rawValue
        apply(rawValue: rawValue)
    }

    @MainActor
    static func apply(rawValue: String) {
        switch AppAppearance(rawValue: rawValue) ?? defaultMode {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

#Preview {
    SettingsView()
}
