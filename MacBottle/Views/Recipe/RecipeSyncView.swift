//
//  RecipeSyncView.swift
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

/// Modal sheet shown when the remote manifest publishes changes since the
/// user's last sync.
///
/// Presents each change as a row with a checkbox. The footer lets the
/// user sync every selected change in one click; empty selection disables
/// the primary action.
struct RecipeSyncView: View {
    var controller: RecipeSyncController
    let pending: RecipeSyncController.Pending

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            listBody
            Divider()
            footer
        }
        .frame(minWidth: 480, idealWidth: 580, minHeight: 340, idealHeight: 440)
        .background(AppColor.surface)
        .interactiveDismissDisabled(isApplying)
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isDone ? "sync.title.completed" : "sync.title.updatesAvailable")
                    .font(.title3.weight(.semibold))
                Text(verbatim: summaryLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if controller.canEditSelection {
                Button(allSelected ? "sync.action.deselectAll" : "sync.action.selectAll") {
                    controller.setAllSelected(!allSelected)
                }
                .buttonStyle(.link)
                .tint(AppColor.ink)
            }
        }
        .padding(16)
    }

    private var listBody: some View {
        List(pending.result.changes) { change in
            ChangeRow(
                change: change,
                applied: controller.appliedIDs.contains(change.id),
                error: controller.errorsByID[change.id],
                canSelect: controller.canEditSelection,
                isSelected: Binding(
                    get: { controller.selectedIDs.contains(change.id) },
                    set: { controller.setSelected($0, id: change.id) }
                )
            )
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(AppColor.canvas)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: AppSpacing.medium) {
            if isApplying {
                ProgressView(value: Double(controller.applyProgress.completed),
                             total: Double(max(controller.applyProgress.total, 1))) {
                    Text(verbatim: String(format: String(localized: "sync.progress.applying"),
                                          controller.applyProgress.completed, controller.applyProgress.total))
                }
            } else if case .failed(let message) = controller.phase {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isDone {
                    Label(String(format: String(localized: "sync.applied.count"), controller.appliedIDs.count),
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.primary)
                }
                Spacer()
                if isDone {
                    Button("sync.action.close") { controller.dismiss() }
                        .appPrimaryButton()
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("sync.action.cancel", role: .cancel) { controller.dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isApplying)
                    Button(primaryActionLabel) { controller.applySelection() }
                        .keyboardShortcut(.defaultAction)
                        .appPrimaryButton()
                        .disabled(controller.selectedIDs.isEmpty || isApplying)
                }
            }
        }
        .padding(AppSpacing.large)
    }

    // MARK: - Derived

    private var summaryLine: String {
        let added = pending.result.changes.filter { $0.kind == .added }.count
        let updated = pending.result.changes.filter { $0.kind == .updated }.count
        let removed = pending.result.changes.filter { $0.kind == .removed }.count
        return String(
            format: String(localized: "sync.summary.line"),
            added, updated, removed
        )
    }

    private var allSelected: Bool {
        !controller.remainingIDs.isEmpty && controller.selectedIDs == controller.remainingIDs
    }

    private var isApplying: Bool {
        if case .applying = controller.phase { return true }
        return false
    }

    private var isDone: Bool {
        if case .done = controller.phase { return true }
        return false
    }

    private var primaryActionLabel: String {
        if !controller.selectedIDs.isEmpty && controller.selectedIDs.isSubset(of: controller.errorsByID.keys) {
            return String(format: String(localized: "sync.retry.count"), controller.selectedIDs.count)
        }
        return controller.selectedIDs.count == pending.result.changes.count
            ? String(localized: "sync.action.syncAll")
            : String(format: String(localized: "sync.action.syncSelected"), controller.selectedIDs.count)
    }
}

// MARK: - Row

private struct ChangeRow: View {
    let change: RecipeChange
    let applied: Bool
    let error: String?
    let canSelect: Bool
    @Binding var isSelected: Bool

    var body: some View {
        Group {
            if applied {
                HStack(spacing: AppSpacing.medium) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppColor.symbol)
                        .accessibilityLabel(Text("sync.status.applied"))
                    rowContent
                }
                .accessibilityElement(children: .combine)
            } else {
                Toggle(isOn: $isSelected) { rowContent }
                    .toggleStyle(.checkbox)
                    .disabled(!canSelect)
            }
        }
        .padding(.vertical, AppSpacing.tiny)
    }

    private var rowContent: some View {
        HStack(spacing: AppSpacing.medium) {
            iconView
                .frame(width: 64, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: change.title)
                    .font(.body.weight(.medium))
                if change.title != change.id {
                    Text(verbatim: change.id)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            KindBadge(kind: change.kind)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var iconView: some View {
        CachedAsyncImage(
            url: change.iconURL,
            success: { image in
                image.resizable().scaledToFill()
            },
            placeholder: {
                ProgressView().controlSize(.small)
            },
            failure: {
                placeholder
            }
        )
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(AppColor.tint)
            Image(systemName: "gamecontroller")
                .foregroundStyle(.secondary)
        }
    }
}

private struct KindBadge: View {
    let kind: RecipeChange.Kind

    var body: some View {
        StatusPill(title: label, systemImage: symbol)
    }

    private var label: String {
        switch kind {
        case .added:   return String(localized: "sync.kind.added")
        case .updated: return String(localized: "sync.kind.updated")
        case .removed: return String(localized: "sync.kind.removed")
        }
    }

    private var symbol: String {
        switch kind {
        case .added:   return "plus"
        case .updated: return "arrow.triangle.2.circlepath"
        case .removed: return "minus"
        }
    }
}
