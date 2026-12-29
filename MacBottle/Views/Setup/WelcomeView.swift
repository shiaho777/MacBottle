//
//  WelcomeView.swift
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

struct WelcomeView: View {
    @State var rosettaInstalled: Bool?
    @State private var needsRosetta = false
    @State var engineInstalled: Bool?
    @State private var confirmUninstall = false
    @Binding var path: [SetupStage]
    @Binding var showSetup: Bool
    var firstTime: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            HStack(spacing: AppSpacing.large) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 76, height: 76)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppSpacing.tiny) {
                    Text(firstTime ? "setup.welcome" : "setup.title")
                        .font(.system(size: 24, weight: .bold))
                    Text("setup.subtitle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SurfaceCard {
                VStack(spacing: AppSpacing.large) {
                    if needsRosetta {
                        if Rosetta2.isSupported {
                            statusRow("Rosetta 2", installed: rosettaInstalled)
                        } else {
                            Text("runtime.armEngineRequired")
                        }
                        Divider()
                    }
                    HStack {
                        statusRow("Wine", installed: engineInstalled)
                        if engineInstalled == true {
                            Button("setup.uninstall", role: .destructive) { confirmUninstall = true }
                        }
                    }
                }
            }

            if engineInstalled == false && Rosetta2.isSupported {
                Label("setup.engineHint", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppSpacing.tiny)
            }
            Spacer(minLength: 0)
            HStack {
                Button("game.detail.close") { showSetup = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(rosettaInstalled == true && engineInstalled == true ? "setup.done" : "setup.next") {
                    if engineInstalled == false || (needsRosetta && !Rosetta2.isSupported) {
                        path.append(.engineDownload)
                    } else if rosettaInstalled == false {
                        path.append(.rosetta)
                    } else {
                        showSetup = false
                    }
                }
                .appPrimaryButton()
                .keyboardShortcut(.defaultAction)
                .disabled(rosettaInstalled == nil || engineInstalled == nil)
            }
        }
        .padding(AppSpacing.large)
        .controlSize(.large)
        .frame(width: 520, height: 366)
        .onAppear(perform: checkInstallStatus)
        .confirmationDialog("setup.uninstallWine", isPresented: $confirmUninstall, titleVisibility: .visible) {
            Button("setup.uninstall", role: .destructive) {
                EngineInstaller.uninstall()
                checkInstallStatus()
            }
        }
    }

    private func statusRow(_ name: String, installed: Bool?) -> some View {
        HStack(spacing: AppSpacing.medium) {
            if let installed {
                Image(systemName: installed ? "checkmark.circle.fill" : "arrow.down.circle")
                    .font(.title2)
                    .foregroundStyle(installed ? Color.green : AppColor.symbol)
                    .accessibilityHidden(true)
                let format = installed ? String(localized: "setup.install.installed")
                    : String(localized: "setup.install.notInstalled")
                Text(verbatim: String(format: format, name))
            } else {
                ProgressView().controlSize(.small)
                Text(verbatim: String(format: String(localized: "setup.install.checking"), name))
            }
            Spacer()
        }
    }

    private func checkInstallStatus() {
        engineInstalled = EngineInstaller.isEngineInstalled()
        needsRosetta = engineInstalled == true && WineEngineRegistry.shared.current.requiresRosetta
        rosettaInstalled = !needsRosetta || (Rosetta2.isSupported && Rosetta2.isRosettaInstalled)
    }
}
