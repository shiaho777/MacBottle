//
//  RecipeSyncToolbarButton.swift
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

struct RecipeSyncToolbarButton: View {
    let controller: RecipeSyncController

    var body: some View {
        Button {
            controller.check()
        } label: {
            icon
                .help(helpText)
        }
        .accessibilityLabel(Text(helpText))
        .disabled(isBusy)
    }

    @ViewBuilder
    private var icon: some View {
        switch controller.phase {
        case .checking:
            ProgressView().controlSize(.small)
        case .upToDate:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(AppColor.symbol)
        case .failed:
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .foregroundStyle(AppColor.symbol)
        default:
            Image(systemName: "arrow.triangle.2.circlepath.circle")
        }
    }

    private var isBusy: Bool {
        controller.phase == .checking || controller.phase == .applying
    }

    private var helpText: LocalizedStringKey {
        switch controller.phase {
        case .checking:
            return "sync.check.checking"
        case .upToDate:
            return "sync.check.current"
        case .failed:
            return "sync.check.failed"
        default:
            return "sync.check.action"
        }
    }
}

struct RecipeSyncPresentation: ViewModifier {
    @Bindable var controller: RecipeSyncController
    @State private var checkError: String?

    func body(content: Content) -> some View {
        content
            .sheet(item: $controller.pending, onDismiss: controller.dismiss) { pending in
                RecipeSyncView(controller: controller, pending: pending)
            }
            .alert("sync.check.failed", isPresented: Binding(
                get: { checkError != nil },
                set: { if !$0 { checkError = nil } }
            )) {
                Button("setup.retry") { controller.check() }
                Button("sync.action.close", role: .cancel) {}
            } message: {
                Text(verbatim: checkError ?? "")
            }
            .onChange(of: controller.phase) { _, phase in
                if case .failed(let message) = phase, controller.pending == nil {
                    checkError = message
                }
            }
            .task(id: controller.phase) {
                guard controller.phase == .upToDate else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { controller.phase = .idle }
            }
    }
}
