//
//  MacBottleTheme.swift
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

enum MacBottleTheme {
    static let cardRadius = AppRadius.medium
    static let compactRadius = AppRadius.small
    static let tileRadius = AppRadius.medium

    static let pagePadding = AppSpacing.page
    static let sectionSpacing = AppSpacing.section
    static let gridSpacing = AppSpacing.grid
    static let contentSpacing = AppSpacing.medium
    static let rowSpacing: CGFloat = 10
    static let tightSpacing: CGFloat = 6

    static func engineLabel(for engineID: String?) -> String {
        guard let engineID,
              let engine = WineEngineCatalog.engine(id: engineID) else {
            return String(localized: "engine.auto")
        }
        if engineID == WineEngineCatalog.d3dMetalIdentifier {
            return "D3DMetal"
        }
        if engineID == WineEngineCatalog.modernIdentifier {
            return "Modern"
        }
        return engine.displayName
    }
}

struct StatusPill: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .foregroundStyle(AppColor.symbol)
            Text(verbatim: title)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(.primary)
        .background(Color.primary.opacity(0.055), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
    }
}

struct EmptyStateCard: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var actionTitle: LocalizedStringKey?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: MacBottleTheme.gridSpacing) {
            AppIconTile(systemImage: systemImage, size: 56)
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(BounceButtonStyle(.primary))
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

struct SurfaceCard<Content: View>: View {
    var radius: CGFloat = MacBottleTheme.cardRadius
    var padding: CGFloat = MacBottleTheme.contentSpacing
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .appCard(radius: radius)
    }
}

struct BottleHeroHeader: View {
    let bottle: Bottle

    private var engineID: String? {
        bottle.settings.engineID
    }

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            AppIconTile(systemImage: "shippingbox.fill", size: 58)

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(bottle.settings.name)
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .lineLimit(1)
                    if !bottle.isAvailable {
                        StatusPill(
                            title: String(localized: "bottle.unavailable.title"),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                    }
                }

                HStack(spacing: 6) {
                    StatusPill(
                        title: MacBottleTheme.engineLabel(for: engineID),
                        systemImage: "cpu"
                    )
                    StatusPill(
                        title: bottle.settings.windowsVersion.pretty(),
                        systemImage: "desktopcomputer"
                    )
                    if bottle.settings.dxvk {
                        StatusPill(title: "DXVK", systemImage: "hare.fill")
                    }
                }
                .accessibilityElement(children: .combine)
            }

            Spacer(minLength: 0)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([bottle.url])
            } label: {
                Label("button.showInFinder", systemImage: "folder")
                    .labelStyle(.iconOnly)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(BounceButtonStyle())
            .appControlBar()
            .help(bottle.url.path(percentEncoded: false))
        }
    }
}

struct QuickActionTile: View {
    let title: LocalizedStringKey
    let systemImage: String
    let subtitle: LocalizedStringKey

    var body: some View {
        SurfaceCard(padding: MacBottleTheme.tileRadius) {
            HStack(spacing: MacBottleTheme.contentSpacing) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(AppColor.symbol)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

extension CompatibilityTier {
    var localizedName: String {
        switch self {
        case .benchmark: return String(localized: "compatibility.benchmark")
        case .platinum: return String(localized: "compatibility.platinum")
        case .gold:     return String(localized: "compatibility.gold")
        case .silver:   return String(localized: "compatibility.silver")
        case .bronze:   return String(localized: "compatibility.bronze")
        case .broken:   return String(localized: "compatibility.broken")
        }
    }
}

struct GameIcon: View {
    let file: URL?
    var size: CGFloat = 44
    @State private var image: Image?

    var body: some View {
        ZStack {
            if let image {
                image.resizable().interpolation(.high).scaledToFit()
            } else {
                AppIconTile(systemImage: file == nil ? "folder.badge.questionmark" : "app.dashed", size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: file) {
            image = nil
            guard let file else { return }
            let loaded = await Task.detached(priority: .utility) {
                guard let icon = try? PEFile(url: file).bestIcon() else { return nil as Image? }
                return Image(nsImage: icon)
            }.value
            if !Task.isCancelled { image = loaded }
        }
    }
}
