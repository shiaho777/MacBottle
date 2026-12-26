//
//  DesignSystem.swift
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

/// The single spacing scale. New screens should use these names instead of
/// hardcoded paddings; `MacBottleTheme` keeps aliases for older views.
enum AppSpacing {
    static let tiny: CGFloat = 4
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let large: CGFloat = 16
    static let extraLarge: CGFloat = 24
    static let doubleExtraLarge: CGFloat = 32

    static let page: CGFloat = 20
    static let section: CGFloat = 18
    static let grid: CGFloat = 14
}

enum AppRadius {
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let large: CGFloat = 16
}

enum AppColor {
    static let accent = Color("AccentColor")
    static let ink = Color("ThemeInk")
    static let symbol = Color("ThemeSymbol")
    static let onAccent = Color("ThemeOnAccent")
    static let canvas = Color("ThemeCanvas")
    static let surface = Color("ThemeSurface")
    static let tint = Color("ThemeTint")
    static let border = Color("ThemeBorder")
}

extension View {
    func appCard(radius: CGFloat = AppRadius.medium, highlighted: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(AppColor.surface, in: shape)
            .overlay {
                shape.strokeBorder(highlighted ? AppColor.accent : AppColor.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    func appPrimaryButton() -> some View {
        buttonStyle(.borderedProminent)
            .tint(AppColor.accent)
            .foregroundStyle(AppColor.onAccent)
    }

    func appGroupedForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(AppBackground())
    }
}

struct AppIconTile: View {
    let systemImage: String
    let size: CGFloat

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(AppColor.symbol)
            .frame(width: size, height: size)
            .background(AppColor.tint, in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .accessibilityHidden(true)
    }
}

enum AppMotion {
    static let standard = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.16)

    static func standard(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : standard
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey
    var trailingTitle: LocalizedStringKey?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
            Spacer()
            if let trailingTitle, let action {
                Button(trailingTitle, action: action)
                    .buttonStyle(.link)
                    .tint(AppColor.ink)
            }
        }
    }
}

struct AppBackground: View {
    var body: some View {
        AppColor.canvas.ignoresSafeArea()
    }
}

struct MetricTile: View {
    let title: LocalizedStringKey
    let value: String
    let systemImage: String

    var body: some View {
        HStack(spacing: AppSpacing.medium) {
            AppIconTile(systemImage: systemImage, size: 32)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: value)
                    .font(.headline)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(AppSpacing.medium)
        .appCard()
        .accessibilityElement(children: .combine)
    }
}

struct AppFilterChip: View {
    let title: LocalizedStringKey
    let isSelected: Bool
    var count: Int?
    var systemImage: String?
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage).accessibilityHidden(true)
                } else if isSelected {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                }
                Text(title)
                if let count {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                }
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(isSelected ? AppColor.onAccent : AppColor.ink)
            .background(isSelected ? AppColor.accent : (hovering ? AppColor.tint : AppColor.surface), in: Capsule())
            .overlay {
                Capsule().strokeBorder(isSelected ? AppColor.accent : AppColor.border, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : AppMotion.quick, value: hovering)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Badges

struct CompatibilityBadge: View {
    let tier: CompatibilityTier

    var body: some View {
        StatusPill(title: tier.localizedName, systemImage: tier.symbol)
    }
}

struct RendererBadge: View {
    let renderer: RecipeRenderer

    var body: some View {
        StatusPill(title: renderer.displayName, systemImage: renderer.symbol)
    }
}

extension CompatibilityTier {
    var symbol: String {
        switch self {
        case .benchmark: return "gauge.with.dots.needle.67percent"
        case .platinum: return "sparkles"
        case .gold: return "star.fill"
        case .silver: return "circle.lefthalf.filled"
        case .bronze: return "exclamationmark.triangle.fill"
        case .broken: return "xmark.octagon.fill"
        }
    }
}

extension RecipeRenderer {
    var displayName: String {
        switch self {
        case .d3dmetal: return "D3DMetal"
        case .dxvk: return "DXVK"
        case .dxmt: return "DXMT"
        case .vkd3d: return "vkd3d"
        case .moltenvk: return "MoltenVK"
        case .wined3d: return "WineD3D"
        }
    }

    var symbol: String {
        switch self {
        case .d3dmetal: return "sparkles"
        case .dxvk: return "hare.fill"
        case .dxmt: return "bolt.fill"
        case .vkd3d: return "cube.fill"
        case .moltenvk: return "flame.fill"
        case .wined3d: return "square.stack.3d.up.fill"
        }
    }
}
