//
//  ContentView.swift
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
import UniformTypeIdentifiers
import MacBottleKit
import SemanticVersion

struct ContentView: View {
    @AppStorage("selectedBottleURL") private var selectedBottleURL: URL?
    @Environment(BottleVM.self) private var bottleVM
    @Environment(\.openSettings) private var openSettings
    @Binding var showSetup: Bool

    @State private var selection: SidebarSelection? = .discover
    @State private var showBottleCreation: Bool = false
    @State private var bottlesLoaded: Bool = false
    @State private var newlyCreatedBottleURL: URL?
    @State private var opener = GameOpener.shared
    @State private var isFileTarget = false
    @State private var triggerRefresh: Bool = false
    @State private var refreshAnimation: Angle = .degrees(0)
    @State private var bottleFilter = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentEngineID = WineEngineRegistry.shared.current.identifier
    @State private var engineBusy = false
    @State private var engineError: String?
    @State private var setupStartsAtDownload = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .frame(minWidth: 204)
                .navigationSplitViewColumnWidth(min: 216, ideal: 236, max: 312)
                .onDrop(of: [.fileURL], isTargeted: $isFileTarget) { opener.acceptDrop($0) }
        } detail: {
            detail
                .onDrop(of: [.fileURL], isTargeted: $isFileTarget) { opener.acceptDrop($0) }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(opener)
        .onReceive(NotificationCenter.default.publisher(for: .macbottleInstalledGamesChanged)) { _ in
            if opener.presented?.source != nil { selection = .library }
        }
        .overlay {
            if isFileTarget {
                ZStack {
                    AppColor.accent.opacity(0.12)
                    Label("open.add", systemImage: "folder.badge.plus")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(AppColor.ink)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                        .background(AppColor.surface, in: Capsule())
                }
                .allowsHitTesting(false)
            }
        }
        .toolbar {
            if !selectionIsBottle {
                ToolbarItem(placement: .automatic) {
                    Menu {
                        ForEach(WineEngineCatalog.allEngines(), id: \.identifier) { engine in
                            Button {
                                switchEngine(to: engine.identifier)
                            } label: {
                                if engine.identifier == currentEngineID {
                                    Label(WineEngineCatalog.describe(engine), systemImage: "checkmark")
                                } else {
                                    Text(WineEngineCatalog.describe(engine))
                                }
                            }
                        }
                    } label: {
                        if engineBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(MacBottleTheme.engineLabel(for: currentEngineID), systemImage: "cpu")
                                .labelStyle(.titleAndIcon)
                                .lineLimit(1)
                        }
                    }
                    .disabled(engineBusy)
                    .help("toolbar.engine.help")
                }
            }
        }
        .sheet(isPresented: $showBottleCreation) {
            BottleCreationView(newlyCreatedBottleURL: $newlyCreatedBottleURL)
        }
        .sheet(isPresented: $showSetup, onDismiss: resetSetupStart) {
            SetupView(
                showSetup: $showSetup,
                firstTime: !EngineInstaller.isEngineInstalled(),
                initialPath: setupStartsAtDownload ? [.engineDownload] : []
            )
        }
        .sheet(item: $opener.presented) { request in
            FileOpenView(request: request, currentBottle: selectedBottleURL)
        }
        .onChange(of: opener.pending?.id) { _, _ in presentRequest() }
        .alert("bottle.run.info.failed.title", isPresented: Binding(
            get: { opener.error != nil }, set: { if !$0 { opener.error = nil } }
        )) {
            Button("button.ok") { opener.error = nil }
        } message: {
            Text(verbatim: opener.error ?? "")
        }
        .onChange(of: selection) { _, newValue in
            #if DEBUG
            if Self.qaRoute != nil { return }
            #endif
            switch newValue {
            case .bottle(let url):
                selectedBottleURL = url
            default:
                selectedBottleURL = nil
            }
        }
        .handlesExternalEvents(preferring: [], allowing: ["*"])
        .onOpenURL { url in
            opener.open(url, review: NSEvent.modifierFlags.contains(.option))
        }
        .onReceive(NotificationCenter.default.publisher(for: WineEngineRegistry.engineDidChangeNotification)) { _ in
            currentEngineID = WineEngineRegistry.shared.current.identifier
        }
        .onReceive(NotificationCenter.default.publisher(for: .macbottleNewBottle)) { _ in
            showBottleCreation = true
        }
        .alert(
            String(localized: "toolbar.engine.error.title"),
            isPresented: Binding(get: { engineError != nil }, set: { if !$0 { engineError = nil } })
        ) {
            Button("OK") { engineError = nil }
        } message: {
            if let engineError { Text(engineError) }
        }
        .task {
            bottleVM.loadBottles()
            bottlesLoaded = true
            currentEngineID = WineEngineRegistry.shared.current.identifier

            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-settings") {
                try? await Task.sleep(for: .milliseconds(600))
                openSettings()
            }
            #endif

            if let route = Self.qaRoute {
                selection = route
            } else if let restored = selectedBottleURL,
                      let bottle = bottleVM.bottles.first(where: {
                          $0.isAvailable && Self.canonicalPath($0.url) == Self.canonicalPath(restored)
                      }) {
                selection = .bottle(bottle.url)
            } else {
                selection = InstalledGameRegistry.shared.all().isEmpty ? .discover : .library
            }

            if needsSetup {
                showSetup = true
            } else {
                presentRequest()
            }
            let task = Task.detached {
                return await EngineInstaller.shouldUpdateEngine()
            }
            let updateInfo = await task.value
            if updateInfo.0 {
                let alert = NSAlert()
                alert.messageText = String(localized: "update.whiskywine.title")
                alert.informativeText = String(format: String(localized: "update.whiskywine.description"),
                                               String(EngineInstaller.engineVersion()
                                                      ?? SemanticVersion(0, 0, 0)),
                                               String(updateInfo.1))
                alert.alertStyle = .warning
                alert.addButton(withTitle: String(localized: "update.whiskywine.update"))
                alert.addButton(withTitle: String(localized: "button.removeAlert.cancel"))

                let response = alert.runModal()

                if response == .alertFirstButtonReturn {
                    setupStartsAtDownload = true
                    showSetup = true
                }
            }
        }
    }

    private var needsSetup: Bool {
        !EngineInstaller.isEngineInstalled() || (WineEngineRegistry.shared.current.requiresRosetta &&
            (!Rosetta2.isSupported || !Rosetta2.isRosettaInstalled))
    }

    private func presentRequest() {
        guard bottlesLoaded, !showSetup, let request = opener.pending else { return }
        guard !needsSetup else {
            showSetup = true
            return
        }
        if request.bottle == nil && request.source == nil && !request.isBatch { selection = .library }
        opener.pending = nil
        opener.presented = request
    }

    private func resetSetupStart() {
        setupStartsAtDownload = false
        if needsSetup, opener.pending != nil {
            opener.pending = nil
            opener.error = String(localized: "open.needsSetup")
        } else if !needsSetup, opener.pending == nil {
            Task(priority: .utility) { await Wine.prebuildGamePrefix() }
        } else {
            presentRequest()
        }
    }

    var sidebar: some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                Section {
                    Label("games.discover", systemImage: "safari.fill")
                        .tag(SidebarSelection.discover)
                    Label("games.mine", systemImage: "gamecontroller.fill")
                        .tag(SidebarSelection.library)
                    Label("sidebar.activity", systemImage: "waveform.path.ecg")
                        .tag(SidebarSelection.activity)
                }
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))

                Section {
                    if bottleVM.bottles.count > 5 || !bottleFilter.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("sidebar.bottles.search", text: $bottleFilter)
                                .textFieldStyle(.plain)
                            if !bottleFilter.isEmpty {
                                Button { bottleFilter = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("library.empty.filtered.reset")
                            }
                        }
                        .padding(7)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
                        .selectionDisabled(true)
                    }
                    if !bottleFilter.isEmpty && filteredBottles.isEmpty {
                        Text("sidebar.bottles.noMatches")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .selectionDisabled(true)
                    }
                    ForEach(filteredBottles) { bottle in
                        if bottle.inFlight {
                            HStack(spacing: 8) {
                                Image(systemName: "shippingbox")
                                    .foregroundStyle(.secondary)
                                Text(bottle.settings.name)
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                            .opacity(0.5)
                            .tag(SidebarSelection.bottle(bottle.url))
                            .id(bottle.url)
                        } else {
                            BottleListEntry(
                                bottle: bottle,
                                selection: $selection,
                                refresh: $triggerRefresh
                            )
                            .selectionDisabled(!bottle.isAvailable)
                            .tag(SidebarSelection.bottle(bottle.url))
                            .id(bottle.url)
                        }
                    }
                } header: {
                    if !bottleVM.bottles.isEmpty || !bottleFilter.isEmpty {
                        Text("sidebar.bottles")
                    }
                }
            }
            .animation(reduceMotion ? nil : AppMotion.quick, value: bottleVM.bottles)
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 38, height: 38)
                        .accessibilityHidden(true)
                    Text(verbatim: "MacBottle")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15)
                .padding(.vertical, 8)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        showBottleCreation = true
                    } label: {
                        Label("button.createBottle", systemImage: "plus.circle.fill")
                            .lineLimit(1)
                    }
                    .help("button.createBottle")
                    Spacer(minLength: 0)
                    Button { refreshBottles() } label: {
                        Image(systemName: "arrow.clockwise").rotationEffect(refreshAnimation)
                    }
                    .help("button.refresh")
                    .accessibilityLabel("button.refresh")
                    SettingsLink {
                        Image(systemName: "gearshape")
                    }
                    .help("settings.open")
                    .accessibilityLabel("settings.title")
                }
                .font(.system(size: 13, weight: .medium))
                .buttonStyle(BounceButtonStyle())
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
            }
            .onChange(of: newlyCreatedBottleURL) { _, url in
                guard let url else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(200))
                    selection = .bottle(url)
                    withAnimation {
                        proxy.scrollTo(url, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    var detail: some View {
        switch selection {
        case .library?, .discover?:
            GameLibraryView(
                discovering: selection == .discover,
                switchPage: { selection = $0 },
                openBottle: { url in
                    selectedBottleURL = url
                    selection = .bottle(url)
                }
            )
        case .activity?:
            ActivityCenterView(selection: $selection)
        case .bottle(let url)?:
            if let bottle = bottleVM.bottles.first(where: { $0.url == url }) {
                BottleView(bottle: bottle)
                    .disabled(bottle.inFlight)
                    .id(bottle.url)
            } else {
                EmptyStateCard(
                    systemImage: "questionmark.folder",
                    title: "bottle.unavailable.title",
                    message: "bottle.unavailable.message"
                )
            }
        case nil:
            if (bottleVM.bottles.isEmpty || bottleVM.countActive() == 0) && bottlesLoaded {
                EmptyStateCard(
                    systemImage: "shippingbox.and.arrow.backward",
                    title: "main.createFirst",
                    message: "main.createFirst.message",
                    actionTitle: "button.createBottle"
                ) {
                    showBottleCreation.toggle()
                }
            } else {
                EmptyStateCard(
                    systemImage: "sidebar.left",
                    title: "main.pickSidebar.title",
                    message: "main.pickSidebar.message"
                )
            }
        }
    }

    var filteredBottles: [Bottle] {
        if bottleFilter.isEmpty {
            return bottleVM.bottles.sorted(by: Bottle.nameOrder)
        }
        return bottleVM.bottles
            .filter { $0.settings.name.localizedCaseInsensitiveContains(bottleFilter) }
            .sorted(by: Bottle.nameOrder)
    }

    private var selectionIsBottle: Bool {
        if case .bottle = selection {
            return true
        }
        return false
    }

    private static func canonicalPath(_ url: URL) -> String {
        (url.path(percentEncoded: false) as NSString).expandingTildeInPath
    }

    private static var qaRoute: SidebarSelection? {
        #if DEBUG
        let prefix = "--ui-route="
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }) else {
            return nil
        }
        switch argument.dropFirst(prefix.count) {
        case "discover": return .discover
        case "library": return .library
        case "activity": return .activity
        default: return nil
        }
        #else
        return nil
        #endif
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

    private func switchEngine(to identifier: String) {
        guard !engineBusy, identifier != currentEngineID else { return }
        guard confirmEngineSwitch() else { return }
        engineBusy = true
        Task.detached(priority: .userInitiated) {
            do {
                await MainActor.run { MacBottleApp.killBottles() }
                let engine = try WineEngineRegistry.shared.select(
                    identifier: identifier,
                    installIfNeeded: true
                )
                await MainActor.run {
                    ProgramLaunchCoordinator.shared.invalidateEngineBoundState()
                    engineBusy = false
                    currentEngineID = engine.identifier
                }
            } catch {
                await MainActor.run {
                    engineBusy = false
                    engineError = error.localizedDescription
                }
            }
        }
    }

    private func refreshBottles() {
        bottleVM.loadBottles()
        if case .bottle(let url)? = selection,
           let bottle = bottleVM.bottles.first(where: { $0.url == url }) {
            bottle.updateInstalledPrograms()
        }
        triggerRefresh.toggle()
        guard !reduceMotion else { return }
        withAnimation(.default) {
            refreshAnimation = .degrees(360)
        } completion: {
            refreshAnimation = .degrees(0)
        }
    }
}

#Preview {
    ContentView(showSetup: .constant(false))
        .environment(BottleVM.shared)
}

extension Notification.Name {
    static let macbottleNewBottle = Notification.Name("app.macbottle.newBottle")
}
