//
//  RosettaView.swift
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

struct RosettaView: View {
    @State private var failed = false
    @State private var attempt = 0
    @Binding var path: [SetupStage]
    @Binding var showSetup: Bool

    var body: some View {
        VStack(spacing: AppSpacing.large) {
            Text("setup.rosetta")
                .font(.system(size: 24, weight: .bold))
            Text("setup.rosetta.subtitle")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            if failed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(AppColor.symbol)
                Text("setup.rosetta.fail")
                    .multilineTextAlignment(.center)
            } else {
                ProgressView().controlSize(.large)
            }
            Spacer()
            if failed {
                HStack {
                    Button("game.detail.close") { showSetup = false }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("setup.retry") {
                        failed = false
                        attempt += 1
                    }
                    .appPrimaryButton()
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(AppSpacing.large)
        .controlSize(.large)
        .frame(width: 520, height: 366)
        .navigationBarBackButtonHidden(!failed)
        .task(id: attempt) {
            do {
                if !Rosetta2.isRosettaInstalled {
                    let installed = try await Rosetta2.installRosetta()
                    guard installed else {
                        failed = true
                        return
                    }
                }
                if !Task.isCancelled { proceed() }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    @MainActor
    func proceed() {
        if !EngineInstaller.isEngineInstalled() {
            path.append(.engineDownload)
            return
        }

        showSetup = false
    }
}

#Preview {
    RosettaView(path: .constant([]), showSetup: .constant(true))
}
