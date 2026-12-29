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
    @State private var createAfterSetup = false
    @State private var showBottleCreation: Bool = false
    @State private var bottlesLoaded: Bool = false
    @State private var newlyCreatedBottleURL: URL?
    @State private var opener = GameOpener.shared
    @State private var isFileTarget = false
    @State private var downloads = DownloadCenter.shared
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
        .onReceive(NotificationCenter.default.publisher(for: .showDiscover)) { _ in selection = .discover }
        .onReceive(NotificationCenter.default.publisher(for: .showDownloads)) { _ in selection = .downloads }
        .onReceive(NotificationCenter.default.publisher(for: .showGameLibrary)) { _ in selection = .library }
        .onReceive(NotificationCenter.default.publisher(for: .showEnvironment)) { event in
            if let url = event.object as? URL { selection = .bottle(url) }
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
        .sheet(item: $opener.presented, onDismiss: opener.advance) { request in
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
        .onReceive(NotificationCenter.default.publisher(for: .macbottleNewBottle)) { _ in
            if GameOpener.needsSetup {
                createAfterSetup = true
                showSetup = true
            } else {
                showBottleCreation = true
            }
        }
        .task {
            bottleVM.loadBottles()
            bottlesLoaded = true

            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-settings") {
                try? await Task.sleep(for: .milliseconds(600))
                openSettings()
            }
            #endif

            selection = Self.qaRoute ?? (InstalledGameRegistry.shared.all().isEmpty ? .discover : .library)
            selectedBottleURL = nil
            presentRequest()
            guard EngineInstaller.isEngineInstalled() else { return }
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

    private func presentRequest() {
        guard bottlesLoaded, !showSetup, let request = opener.pending else { return }
        if (request.requiresEngine || request.isBatch) && GameOpener.needsSetup {
            showSetup = true
            return
        }
        if request.installed != nil && selection == .downloads { selection = .library }
        if request.bottle == nil && request.source == nil && request.installed == nil && !request.isBatch {
            selection = .library
        }
        opener.pending = nil
        opener.presented = request
    }

    private func resetSetupStart() {
        setupStartsAtDownload = false
        if createAfterSetup {
            createAfterSetup = false
            showBottleCreation = !GameOpener.needsSetup
        } else if GameOpener.needsSetup, opener.pending != nil {
            opener.pending = nil
            opener.error = String(localized: "open.needsSetup")
            opener.advance()
        } else if !GameOpener.needsSetup, opener.pending == nil {
            Task(priority: .utility) { await Wine.prebuildGamePrefix() }
        } else {
            presentRequest()
        }
    }

    var sidebar: some View {
        List(selection: $selection) {
            Label("games.discover", systemImage: "safari.fill").tag(SidebarSelection.discover)
            Label("games.mine", systemImage: "gamecontroller.fill").tag(SidebarSelection.library)
            Label("downloads.title", systemImage: "arrow.down.circle.fill")
                .badge(downloads.count).tag(SidebarSelection.downloads)
            Label("sidebar.activity", systemImage: "waveform.path.ecg").tag(SidebarSelection.activity)
        }
        .font(.system(size: 14, weight: .semibold, design: .rounded))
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
            SettingsLink {
                Label("settings.title", systemImage: "gearshape.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(BounceButtonStyle(.secondary))
            .padding(14)
        }
        .onChange(of: newlyCreatedBottleURL) { _, url in
            if let url { selection = .bottle(url) }
        }
    }

    @ViewBuilder
    var detail: some View {
        switch selection {
        case .library?, .discover?, nil:
            NavigationStack {
                GameLibraryView(discovering: selection == .discover, switchPage: { selection = $0 },
                                openBottle: { selection = .bottle($0) })
            }
            .id(selection)
        case .downloads?:
            DownloadsView()
        case .activity?:
            ActivityCenterView(selection: $selection)
        case .bottle(let url)?:
            if let bottle = bottleVM.bottles.first(where: { $0.url == url }) {
                BottleView(bottle: bottle)
                    .toolbar {
                        Button { selection = .library } label: {
                            Label("games.mine", systemImage: "chevron.backward")
                        }
                    }
                    .disabled(bottle.inFlight)
                    .id(bottle.url)
            } else {
                EmptyStateCard(
                    systemImage: "questionmark.folder",
                    title: "bottle.unavailable.title",
                    message: "bottle.unavailable.message"
                )
            }
        }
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
        case "downloads": return .downloads
        default: return nil
        }
        #else
        return nil
        #endif
    }

}

#Preview {
    ContentView(showSetup: .constant(false))
        .environment(BottleVM.shared)
}

extension Notification.Name {
    static let macbottleNewBottle = Notification.Name("app.macbottle.newBottle")
}
