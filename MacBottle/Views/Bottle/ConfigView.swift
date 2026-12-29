//
//  ConfigView.swift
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
import Metal
import MacBottleKit
import os.log

enum LoadingState {
    case loading
    case modifying
    case success
    case failed
}

struct ConfigView: View {
    let bottle: Bottle
    @State private var revision = UUID()

    var body: some View {
        BottleConfiguration(bottle: bottle, restored: { revision = UUID() })
            .id(revision)
    }
}

private struct BottleConfiguration: View {
    @Bindable var bottle: Bottle
    let restored: () -> Void
    @State private var changing = false
    @State private var recoveryError: String?
    @State private var points: [BottleRestorePoint] = []

    private var bottleEngineSelection: Binding<String> {
        Binding(
            get: { bottle.settings.engineID ?? LaunchEnginePolicy.autoEngineToken },
            set: { newValue in
                let id = newValue == LaunchEnginePolicy.autoEngineToken ? nil : newValue
                guard id != bottle.settings.engineID, !changing else { return }
                changing = true
                recoveryError = nil
                Task {
                    defer { changing = false }
                    do {
                        try await BottleRecovery.shared.create(for: bottle, reason: .engine)
                        bottle.settings.engineID = id
                        points = try await BottleRecovery.shared.points(for: bottle)
                    } catch {
                        recoveryError = error.localizedDescription
                    }
                }
            }
        )
    }

    @State private var buildVersion: Int = 0
    @State private var retinaMode: Bool = false
    @State private var dpiConfig: Int = 96
    @State private var winVersionLoadingState: LoadingState = .loading
    @State private var buildVersionLoadingState: LoadingState = .loading
    @State private var retinaModeLoadingState: LoadingState = .loading
    @State private var dpiConfigLoadingState: LoadingState = .loading
    @State private var dpiSheetPresented: Bool = false
    @AppStorage("wineSectionExpanded") private var wineSectionExpanded: Bool = true
    @AppStorage("dxvkSectionExpanded") private var dxvkSectionExpanded: Bool = true
    @AppStorage("metalSectionExpanded") private var metalSectionExpanded: Bool = true
    @State private var d3dMetalStatus = D3DMetalCapability.probe()
    @State private var d3dMetalBusy = false

    var body: some View {
        Form {
            RestoreSection(bottle: bottle, points: $points, changing: $changing,
                           failure: $recoveryError, restored: restored)
            RuntimeCacheSection(bottle: bottle).disabled(changing)
            Section("config.title.wine", isExpanded: $wineSectionExpanded) {
                SettingItemView(title: "config.winVersion", loadingState: winVersionLoadingState) {
                    Picker("config.winVersion", selection: $bottle.settings.windowsVersion) {
                        ForEach(WinVersion.allCases.reversed(), id: \.self) {
                            Text($0.pretty())
                        }
                    }
                }
                SettingItemView(title: "config.buildVersion", loadingState: buildVersionLoadingState) {
                    TextField("config.buildVersion", value: $buildVersion, formatter: NumberFormatter())
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(PlainTextFieldStyle())
                        .onSubmit {
                            buildVersionLoadingState = .modifying
                            Task(priority: .userInitiated) {
                                do {
                                    try await Wine.changeBuildVersion(bottle: bottle, version: buildVersion)
                                    buildVersionLoadingState = .success
                                } catch {
                                    Logger.uiLogger.error("Failed to change build version")
                                    buildVersionLoadingState = .failed
                                }
                            }
                        }
                }
                SettingItemView(title: "config.retinaMode", loadingState: retinaModeLoadingState) {
                    Toggle("config.retinaMode", isOn: $retinaMode)
                        .onChange(of: retinaMode, { _, newValue in
                            Task(priority: .userInitiated) {
                                retinaModeLoadingState = .modifying
                                do {
                                    try WineRegistryFile.setStringValue(
                                        bottle: bottle,
                                        keyPath: DisplayPolicy.macDriverKey,
                                        name: "RetinaMode",
                                        value: newValue ? "y" : "n"
                                    )
                                    try await Wine.changeRetinaMode(bottle: bottle, retinaMode: newValue)
                                    retinaModeLoadingState = .success
                                } catch {
                                    Logger.uiLogger.error("Failed to change retina mode")
                                    retinaModeLoadingState = .failed
                                }
                            }
                        })
                }
                Picker("config.enhancedSync", selection: $bottle.settings.enhancedSync) {
                    Text("config.enhancedSync.none").tag(EnhancedSync.none)
                    Text("config.enhancedSync.esync").tag(EnhancedSync.esync)
                    Text("config.enhancedSync.msync").tag(EnhancedSync.msync)
                }
                Picker("config.engineBinding", selection: bottleEngineSelection) {
                    Text("config.engineBinding.auto").tag(LaunchEnginePolicy.autoEngineToken)
                    ForEach(WineEngineCatalog.allEngines(), id: \.identifier) { engine in
                        Text(WineEngineCatalog.describe(engine))
                            .tag(engine.identifier)
                    }
                }
                Text("config.engineBinding.help")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SettingItemView(title: "config.dpi", loadingState: dpiConfigLoadingState) {
                    Button("config.inspect") {
                        dpiSheetPresented = true
                    }
                    .sheet(isPresented: $dpiSheetPresented) {
                        DPIConfigSheetView(
                            dpiConfig: $dpiConfig,
                            isRetinaMode: $retinaMode,
                            presented: $dpiSheetPresented
                        )
                    }
                }
                if #available(macOS 15, *) {
                    Toggle(isOn: $bottle.settings.avxEnabled) {
                        VStack(alignment: .leading) {
                            Text("config.avx")
                            if bottle.settings.avxEnabled {
                                HStack(alignment: .firstTextBaseline) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(AppColor.symbol)
                                        .font(.subheadline)
                                    Text("config.avx.warning")
                                        .fontWeight(.light)
                                        .font(.subheadline)
                                }
                            }
                        }
                    }
                }
            }
            Section("config.title.dxvk", isExpanded: $dxvkSectionExpanded) {
                Toggle(isOn: $bottle.settings.dxvk) {
                    Text("config.dxvk")
                }
                Toggle(isOn: $bottle.settings.dxvkAsync) {
                    Text("config.dxvk.async")
                }
                .help(Text("runtime.dxvkShaderCompilation.help"))
                .disabled(!bottle.settings.dxvk)
                Picker("config.dxvkHud", selection: $bottle.settings.dxvkHud) {
                    Text("config.dxvkHud.full").tag(DXVKHUD.full)
                    Text("config.dxvkHud.partial").tag(DXVKHUD.partial)
                    Text("config.dxvkHud.fps").tag(DXVKHUD.fps)
                    Text("config.dxvkHud.off").tag(DXVKHUD.off)
                }
                .disabled(!bottle.settings.dxvk)
            }
            Section("config.title.metal", isExpanded: $metalSectionExpanded) {
                Toggle(isOn: $bottle.settings.metalHud) {
                    Text("config.metalHud")
                }
                Toggle(isOn: $bottle.settings.metalTrace) {
                    Text("config.metalTrace")
                    Text("config.metalTrace.info")
                }
                if let device = MTLCreateSystemDefaultDevice() {
                    if device.supportsFamily(.apple9) {
                        Toggle(isOn: $bottle.settings.dxrEnabled) {
                            Text("config.dxr")
                            Text("config.dxr.info")
                        }
                    }
                }
            }
            Section("D3DMetal / GPTK") {
                LabeledContent("config.status") {
                    Text(d3dMetalStatus.summary)
                        .foregroundStyle(d3dMetalStatus.available ? AppColor.symbol : .secondary)
                }
                if d3dMetalStatus.linkedUnixModules {
                    Text("config.d3dmetal.bridgeOk")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if d3dMetalStatus.available {
                    Text("config.d3dmetal.foundNoBridge")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("config.d3dmetal.missing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button(
                    d3dMetalBusy
                        ? String(localized: "settings.engine.busy")
                        : String(localized: "config.d3dmetal.probe")
                ) {
                    d3dMetalBusy = true
                    Task.detached(priority: .userInitiated) {
                        _ = try? D3DMetalCapability.restoreBundledIfPossible()
                        let status = D3DMetalCapability.probe()
                        await MainActor.run {
                            d3dMetalStatus = status
                            d3dMetalBusy = false
                        }
                    }
                }
                .disabled(d3dMetalBusy)
            }
            Section("config.title.app") {
                LabeledContent("config.appSettings") {
                    SettingsLink {
                        Text("settings.open")
                    }
                }
            }
            Section("config.title.tools") {
                HStack(spacing: 10) {
                    Button("config.controlPanel") {
                        Task(priority: .userInitiated) {
                            do {
                                try await Wine.control(bottle: bottle)
                            } catch {
                                Logger.uiLogger.error("Failed to launch control")
                            }
                        }
                    }
                    Button("config.regedit") {
                        Task(priority: .userInitiated) {
                            do {
                                try await Wine.regedit(bottle: bottle)
                            } catch {
                                Logger.uiLogger.error("Failed to launch regedit")
                            }
                        }
                    }
                    Button("config.winecfg") {
                        Task(priority: .userInitiated) {
                            do {
                                try await Wine.cfg(bottle: bottle)
                            } catch {
                                Logger.uiLogger.error("Failed to launch winecfg")
                            }
                        }
                    }
                    Spacer()
                }
            }
        }
        .disabled(changing)
        .appGroupedForm()
        .toggleStyle(.switch)
        .animation(.macBottleDefault, value: wineSectionExpanded)
        .animation(.macBottleDefault, value: dxvkSectionExpanded)
        .animation(.macBottleDefault, value: metalSectionExpanded)
        .onAppear {
            winVersionLoadingState = .success

            loadBuildName()

            if DisplayPolicy.isRetinaEnabled(bottle: bottle) {
                retinaMode = true
                retinaModeLoadingState = .success
            } else if WineRegistryFile.stringValue(
                bottle: bottle,
                keyPath: DisplayPolicy.macDriverKey,
                name: "RetinaMode"
            ) == "n" {
                retinaMode = false
                retinaModeLoadingState = .success
            } else {
                Task(priority: .userInitiated) {
                    do {
                        retinaMode = try await Wine.retinaMode(bottle: bottle)
                        retinaModeLoadingState = .success
                    } catch {
                        Logger.uiLogger.error("ConfigView error: \(error.localizedDescription)")
                        retinaModeLoadingState = .failed
                    }
                }
            }
            d3dMetalStatus = D3DMetalCapability.probe()
            Task(priority: .userInitiated) {
                do {
                    dpiConfig = try await Wine.dpiResolution(bottle: bottle) ?? 0
                    dpiConfigLoadingState = .success
                } catch {
                    Logger.uiLogger.error("ConfigView error: \(error.localizedDescription)")
                    // If DPI has not yet been edited, there will be no registry entry
                    dpiConfigLoadingState = .success
                }
            }
        }
        .onChange(of: bottle.settings.windowsVersion) { _, newValue in
            if !changing && winVersionLoadingState == .success {
                winVersionLoadingState = .loading
                buildVersionLoadingState = .loading
                Task(priority: .userInitiated) {
                    do {
                        try await Wine.changeWinVersion(bottle: bottle, win: newValue)
                        winVersionLoadingState = .success
                        bottle.settings.windowsVersion = newValue
                        loadBuildName()
                    } catch {
                        Logger.uiLogger.error("ConfigView error: \(error.localizedDescription)")
                        winVersionLoadingState = .failed
                    }
                }
            }
        }
        .onChange(of: dpiConfig) {
            if dpiConfigLoadingState == .success {
                Task(priority: .userInitiated) {
                    dpiConfigLoadingState = .modifying
                    do {
                        try await Wine.changeDpiResolution(bottle: bottle, dpi: dpiConfig)
                        dpiConfigLoadingState = .success
                    } catch {
                        Logger.uiLogger.error("ConfigView error: \(error.localizedDescription)")
                        dpiConfigLoadingState = .failed
                    }
                }
            }
        }
    }

    func loadBuildName() {
        Task(priority: .userInitiated) {
            do {
                if let buildVersionString = try await Wine.buildVersion(bottle: bottle) {
                    buildVersion = Int(buildVersionString) ?? 0
                } else {
                    buildVersion = 0
                }

                buildVersionLoadingState = .success
            } catch {
                Logger.uiLogger.error("ConfigView error: \(error.localizedDescription)")
                buildVersionLoadingState = .failed
            }
        }
    }
}

struct DPIConfigSheetView: View {
    @Binding var dpiConfig: Int
    @Binding var isRetinaMode: Bool
    @Binding var presented: Bool
    @State var stagedChanges: Float
    @FocusState var textFocused: Bool

    init(dpiConfig: Binding<Int>, isRetinaMode: Binding<Bool>, presented: Binding<Bool>) {
        self._dpiConfig = dpiConfig
        self._isRetinaMode = isRetinaMode
        self._presented = presented
        self.stagedChanges = Float(dpiConfig.wrappedValue)
    }

    var body: some View {
        VStack {
            HStack {
                Text("configDpi.title")
                    .fontWeight(.bold)
                Spacer()
            }
            Divider()
            GroupBox(label: Label("configDpi.preview", systemImage: "text.magnifyingglass")) {
                VStack {
                    HStack {
                        Text("configDpi.previewText")
                            .padding(16)
                            .font(.system(size:
                                (10 * CGFloat(stagedChanges)) / 72 *
                                          (isRetinaMode ? 0.5 : 1)
                            ))
                        Spacer()
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: 80)
            }
            HStack {
                Slider(value: $stagedChanges, in: 96...480, step: 24, onEditingChanged: { _ in
                    textFocused = false
                })
                TextField(String(), value: $stagedChanges, format: .number)
                    .frame(width: 40)
                    .focused($textFocused)
                Text("configDpi.dpi")
            }
            Spacer()
            HStack {
                Spacer()
                Button("create.cancel") {
                    presented = false
                }
                .keyboardShortcut(.cancelAction)
                Button("button.ok") {
                    dpiConfig = Int(stagedChanges)
                    presented = false
                }
                .appPrimaryButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: ViewWidth.medium, height: 240)
    }
}

struct SettingItemView<Content: View>: View {
    let title: String.LocalizationValue
    let loadingState: LoadingState
    @ViewBuilder var content: () -> Content

    @Namespace private var viewId
    @Namespace private var progressViewId

    var body: some View {
        HStack {
            Text(String(localized: title))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                switch loadingState {
                case .loading, .modifying:
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .matchedGeometryEffect(id: progressViewId, in: viewId)
                case .success:
                    content()
                        .labelsHidden()
                        .disabled(loadingState != .success)
                case .failed:
                    Text("config.notAvailable")
                        .font(.caption).foregroundStyle(.primary)
                        .multilineTextAlignment(.trailing)
                }
            }.animation(.default, value: loadingState)
        }
    }
}

private struct RestoreSection: View {
    let bottle: Bottle
    @Binding var points: [BottleRestorePoint]
    @Binding var changing: Bool
    @Binding var failure: String?
    let restored: () -> Void
    @State private var label = ""
    @State private var target: BottleRestorePoint?
    @State private var deleting = false
    @State private var confirming = false

    var body: some View {
        Section("restore.title") {
            HStack {
                TextField("restore.name", text: $label)
                if changing { ProgressView().controlSize(.small) }
                Button("restore.create") { perform(nil) }
            }
            Text("restore.scope").font(.caption).foregroundStyle(.secondary)
            if let failure { Text(verbatim: failure).foregroundStyle(.red) }
            if !points.isEmpty {
                DisclosureGroup("restore.history") {
                    ForEach(points) { point in row(point) }
                }
            }
        }
        .task(id: bottle.url) {
            do {
                points = try await BottleRecovery.shared.points(for: bottle)
            } catch {
                failure = error.localizedDescription
            }
        }
        .alert(deleting ? Text("restore.delete") : Text("restore.apply"), isPresented: $confirming,
               presenting: target) { point in
            Button(role: .destructive) { perform(point) } label: {
                if deleting { Text("restore.delete") } else { Text("restore.apply") }
            }
            Button("game.detail.cancel", role: .cancel) {}
        } message: { point in
            Text(verbatim: point.created.formatted() + "\n" + (deleting
                ? String(localized: "restore.deleteWarning") : String(localized: "restore.warning")))
        }
    }

    private func row(_ point: BottleRestorePoint) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    switch point.reason {
                    case .manual: Text("restore.manual")
                    case .engine: Text("restore.engine")
                    case .dependencies: Text("restore.dependencies")
                    case .undo: Text("restore.undo")
                    }
                    if !point.label.isEmpty { Text(verbatim: point.label).lineLimit(1) }
                }
                let engine = point.engine ?? String(localized: "config.engineBinding.auto")
                Text(verbatim: [point.created.formatted(), engine,
                                ByteCountFormatter.string(fromByteCount: point.byteCount, countStyle: .file)]
                    .joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("restore.apply") {
                deleting = false
                target = point
                confirming = true
            }
            Button(role: .destructive) {
                deleting = true
                target = point
                confirming = true
            } label: {
                Label("restore.delete", systemImage: "trash").labelStyle(.iconOnly)
            }
        }
        .padding(.vertical, 4)
    }

    private func perform(_ point: BottleRestorePoint?) {
        guard !changing else { return }
        changing = true
        failure = nil
        Task {
            defer { changing = false }
            do {
                if let point {
                    if deleting {
                        try await BottleRecovery.shared.delete(point, from: bottle)
                    } else {
                        try await BottleRecovery.shared.restore(point, to: bottle)
                        restored()
                        return
                    }
                } else {
                    try await BottleRecovery.shared.create(for: bottle, label: label)
                    label = ""
                }
                points = try await BottleRecovery.shared.points(for: bottle)
            } catch {
                failure = error.localizedDescription
                if let refreshed = try? await BottleRecovery.shared.points(for: bottle) { points = refreshed }
            }
        }
    }
}

private struct RuntimeCacheSection: View {
    let bottle: Bottle
    @State private var showing = false
    @AppStorage private var limit: Int
    @AppStorage private var readAhead: Bool

    init(bottle: Bottle) {
        self.bottle = bottle
        _limit = AppStorage(wrappedValue: 0, RuntimeCacheManager.limitKey(for: bottle))
        _readAhead = AppStorage(wrappedValue: false, RuntimeCacheManager.readAheadKey(for: bottle))
    }

    var body: some View {
        Section("cache.title") {
            Toggle(isOn: $readAhead) {
                Text("cache.readAhead")
                Text("cache.readAheadHelp")
            }
            Picker("cache.limit", selection: $limit) {
                Text("cache.off").tag(0)
                ForEach([1, 2, 4, 8, 16, 32, 64], id: \.self) { amount in
                    Text(verbatim: "\(amount) GiB").tag(amount)
                }
            }
            LabeledContent {
                Button("cache.manage") { showing = true }
                    .sheet(isPresented: $showing) {
                        CacheManagerView(bottle: bottle, limit: limit)
                    }
            } label: {
                Text("cache.policy")
                Text("cache.policyHelp")
            }
        }
    }
}

private struct CacheManagerView: View {
    let bottle: Bottle
    let limit: Int
    @Environment(\.dismiss) private var dismiss
    @State private var entries = [RuntimeCacheFolder]()
    @State private var pending = [RuntimeCacheFolder]()
    @State private var working = false
    @State private var message: String?
    @State private var confirming = false

    private var stale: [RuntimeCacheFolder] {
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        return entries.filter { !$0.pinned && $0.lastUsed < cutoff }
    }

    private func size(_ items: [RuntimeCacheFolder]) -> String {
        let bytes = items.reduce(Int64(0)) { $0 + Int64($1.bytes) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("cache.title").font(.title2.bold())
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Text(verbatim: size(entries) + (limit > 0 ? " / \(limit) GiB" : ""))
                    .monospacedDigit()
                Button { Task { await refresh() } } label: {
                    Label("cache.refresh", systemImage: "arrow.clockwise")
                }
                .disabled(working)
            }
            Text("cache.scope").font(.callout).foregroundStyle(.secondary)
            List(entries) { entry in
                row(entry)
            }
            .overlay {
                if entries.isEmpty && !working {
                    ContentUnavailableView("cache.emptyList", systemImage: "internaldrive")
                }
            }
            .disabled(working)
            if let message {
                Text(verbatim: message).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Button("cache.clearOld") { confirm(stale) }
                    .disabled(stale.isEmpty || working)
                if !stale.isEmpty { Text(verbatim: size(stale)).foregroundStyle(.secondary) }
                Spacer()
                Button("cache.done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working)
            }
        }
        .padding(20)
        .frame(width: 660, height: 490)
        .interactiveDismissDisabled(working)
        .task { await refresh() }
        .confirmationDialog("cache.confirm", isPresented: $confirming, titleVisibility: .visible) {
            Button("cache.remove", role: .destructive) {
                let selected = pending
                Task { await update(selected, pinned: nil) }
            }
            Button("cache.cancel", role: .cancel) {}
        } message: {
            Text("cache.warning \(pending.count) \(size(pending))")
        }
    }

    private func row(_ entry: RuntimeCacheFolder) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: entry.game).lineLimit(1).truncationMode(.middle)
                    if entry.trial { Text("cache.trial").font(.caption).foregroundStyle(.secondary) }
                }
                HStack {
                    Text(verbatim: "\(entry.kind) · \(entry.generation)")
                    Text("cache.used")
                    Text(entry.lastUsed, format: .dateTime.year().month().day().hour().minute())
                }
                .foregroundStyle(.secondary)
                .font(.caption)
            }
            Spacer()
            Text(verbatim: size([entry])).monospacedDigit()
            Button {
                Task { await update([entry], pinned: !entry.pinned) }
            } label: {
                Label(LocalizedStringKey(entry.pinned ? "cache.unpin" : "cache.pin"),
                      systemImage: entry.pinned ? "pin.fill" : "pin")
            }
            .help(Text(LocalizedStringKey(entry.pinned ? "cache.unpin" : "cache.pin")))
            Button(role: .destructive) { confirm([entry]) } label: {
                Label("cache.remove", systemImage: "trash")
            }
            .disabled(entry.pinned)
            .help(Text("cache.remove"))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }

    private func confirm(_ items: [RuntimeCacheFolder]) {
        pending = items
        confirming = true
    }

    private func refresh() async {
        guard !working else { return }
        working = true
        message = nil
        entries = await RuntimeCacheManager.shared.inventory(for: bottle)
        working = false
    }

    private func update(_ items: [RuntimeCacheFolder], pinned: Bool?) async {
        guard !working else { return }
        working = true
        message = nil
        do {
            for item in items {
                if let pinned {
                    try await RuntimeCacheManager.shared.setPinned(pinned, entry: item, for: bottle)
                } else {
                    try await RuntimeCacheManager.shared.remove(item, for: bottle)
                }
            }
        } catch {
            message = String(localized: "cache.failed") + " " + error.localizedDescription
        }
        entries = await RuntimeCacheManager.shared.inventory(for: bottle)
        working = false
    }
}
