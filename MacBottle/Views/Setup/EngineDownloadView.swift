//
//  EngineDownloadView.swift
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
import UniformTypeIdentifiers
import MacBottleKit

struct EngineDownloadView: View {
    @State private var importError: String?
    @State private var importing = false
    @State private var canReuseLegacy = false
    @State private var downloadingFallback = false
    @State private var fallbackProgress: Double?
    @Binding var showSetup: Bool
    @Binding var path: [SetupStage]

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            HStack(spacing: AppSpacing.medium) {
                AppIconTile(systemImage: "cpu", size: 48)
                Text("setup.engine.choose")
                    .font(.system(size: 24, weight: .bold))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.large) {
                    Text("setup.engine.fallback.note")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if downloadingFallback {
                        ProgressView(value: fallbackProgress) {
                            Text("setup.engine.fallback.downloading")
                        }
                        .progressViewStyle(.linear)
                    } else if importing {
                        ProgressView("setup.engine.importing")
                            .controlSize(.small)
                    } else {
                        if Rosetta2.isSupported {
                            Button("setup.engine.fallback", action: downloadFallback)
                                .appPrimaryButton()
                                .keyboardShortcut(.defaultAction)
                            Divider()
                        }
                        Button("setup.engine.import", action: importEngine)
                        if canReuseLegacy {
                            Button("setup.engine.reuseLegacy", action: reuseLegacyEngine)
                        }
                    }

                    if let importError {
                        Label(importError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppSpacing.large)
            }
            .scrollBounceBehavior(.basedOnSize)
            .appCard()
            Button("game.detail.close") { showSetup = false }
                .keyboardShortcut(.cancelAction)
                .disabled(importing || downloadingFallback)
        }
        .padding(AppSpacing.large)
        .controlSize(.large)
        .frame(width: 520, height: 366)
        .navigationBarBackButtonHidden(importing || downloadingFallback)
        .onAppear {
            canReuseLegacy = EngineRecovery.canRecover()
        }
    }

    private func finishSetup() {
        ProgramLaunchCoordinator.shared.invalidateEngineBoundState()
        if WineEngineRegistry.shared.current.requiresRosetta &&
            (!Rosetta2.isSupported || !Rosetta2.isRosettaInstalled) {
            path.removeAll()
        } else {
            showSetup = false
        }
    }

    private func downloadFallback() {
        guard !downloadingFallback, !importing else { return }
        downloadingFallback = true
        fallbackProgress = nil
        importError = nil

        Task {
            if let package = await EnginePackageCatalog.package(
                engineID: WineEngineCatalog.gcenxIdentifier
            ) {
                do {
                    let engine = try await EnginePackageInstaller.install(package) { progress in
                        Task { @MainActor in
                            fallbackProgress = progress.totalBytes > 0 ? min(1, max(0, progress.fraction)) : nil
                        }
                    }
                    _ = try WineEngineRegistry.shared.select(
                        identifier: engine.identifier,
                        installIfNeeded: false
                    )
                    await MainActor.run {
                        finishSetup()
                    }
                } catch {
                    await MainActor.run {
                        importError = error.localizedDescription
                        downloadingFallback = false
                    }
                }
                return
            }

            let release = await EngineFallbackCatalog.preferredFallback()
            let destination = FileManager.default.temporaryDirectory
                .appending(path: "MacBottle-\(release.engineID)-\(UUID().uuidString).tar.xz")
            do {
                try await EngineDownloadService.shared.download(
                    from: release.url,
                    to: destination,
                    expectedSHA256: release.sha256
                ) { progress in
                    Task { @MainActor in
                        fallbackProgress = progress.totalBytes > 0 ? min(1, max(0, progress.fraction)) : nil
                    }
                }
                defer { try? FileManager.default.removeItem(at: destination) }

                let engine = WineEngineCatalog.gcenxEngine()
                try await EngineImportService.importGcenxTarball(
                    at: destination,
                    engine: engine,
                    fallbackVersion: SemanticVersion(11, 21, 0)
                )
                _ = try WineEngineRegistry.shared.select(
                    identifier: engine.identifier,
                    installIfNeeded: false
                )
                await MainActor.run {
                    finishSetup()
                }
            } catch {
                try? FileManager.default.removeItem(at: destination)
                await MainActor.run {
                    importError = error.localizedDescription
                    downloadingFallback = false
                }
            }
        }
    }

    private func reuseLegacyEngine() {
        guard let source = EngineRecovery.legacyEngineRoot() else { return }
        importing = true
        importError = nil

        Task {
            do {
                let engine = CrossOverEngine.default
                try await EngineImportService.importFolder(
                    at: source,
                    into: engine.libraryRoot,
                    fallbackVersion: SemanticVersion(0, 0, 0)
                )
                _ = try WineEngineRegistry.shared.select(
                    identifier: engine.identifier,
                    installIfNeeded: false
                )
                await MainActor.run {
                    finishSetup()
                }
            } catch {
                await MainActor.run {
                    importError = error.localizedDescription
                    importing = false
                }
            }
        }
    }

    private func importEngine() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.gzip, .archive, .folder, .data]
        panel.message = String(localized: "setup.engine.import.panel")
        panel.prompt = String(localized: "setup.engine.import.prompt")
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            importing = true
            importError = nil

            Task {
                do {
                    let engine = WineEngineCatalog.arm64Engine()
                    var isDirectory: ObjCBool = false
                    let exists = FileManager.default.fileExists(
                        atPath: url.path(percentEncoded: false),
                        isDirectory: &isDirectory
                    )
                    if exists && isDirectory.boolValue {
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
                        finishSetup()
                    }
                } catch {
                    await MainActor.run {
                        importError = error.localizedDescription
                        importing = false
                    }
                }
            }
        }
    }
}
