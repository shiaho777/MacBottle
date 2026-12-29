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

    static let page: CGFloat = 24
    static let section: CGFloat = 24
    static let grid: CGFloat = 18
}

enum AppRadius {
    static let small: CGFloat = 14
    static let medium: CGFloat = 22
    static let large: CGFloat = 32
}

enum AppColor {
    static let accent = Color("AccentColor")
    static let ink = Color("ThemeInk")
    static let symbol = Color("ThemeSymbol")
    static let onAccent = Color("ThemeOnAccent")
    static let canvas = Color("ThemeCanvas")
    static let surface = Color("ThemeSurface")
    static let tint = Color("ThemeTint")
}

extension View {
    func appCard(radius: CGFloat = AppRadius.medium, highlighted: Bool = false) -> some View {
        background(highlighted ? AppColor.tint : AppColor.surface,
                   in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    @ViewBuilder func appPrimaryButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            buttonStyle(.glassProminent).tint(AppColor.accent)
        } else {
            classicAction()
        }
        #else
        classicAction()
        #endif
    }

    private func classicAction() -> some View {
        buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(AppColor.accent)
            .foregroundStyle(AppColor.onAccent)
    }

    @ViewBuilder func appControlBar() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
        #else
        background(.regularMaterial, in: Capsule())
        #endif
    }

    func appGroupedForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .tint(AppColor.accent)
    }
}

struct PageTitle: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.system(size: 29, weight: .heavy, design: .rounded))
            .tracking(-0.5)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct AppIconTile: View {
    let systemImage: String
    let size: CGFloat
    var tint: Color = AppColor.symbol

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.46, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.37, style: .continuous))
            .accessibilityHidden(true)
    }
}

enum AppMotion {
    static let standard = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.16)
    static let rebound = Animation.spring(response: 0.34, dampingFraction: 0.50)

    static func standard(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : standard
    }
}

struct BounceButtonStyle: ButtonStyle {
    enum Kind {
        case plain, card, primary, secondary, icon
    }

    private let kind: Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    init(_ kind: Kind = .plain) {
        self.kind = kind
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        let raised = hovering && isEnabled && !pressed
        let card = kind == .card
        let scale: CGFloat = raised ? (card ? 1.014 : 1.045) : 1
        return label(configuration.label)
            .scaleEffect(x: reduceMotion ? 1 : (pressed ? (card ? 0.98 : 0.95) : scale),
                         y: reduceMotion ? 1 : (pressed ? (card ? 0.945 : 0.85) : scale))
            .offset(y: reduceMotion ? 0 : (pressed ? 1 : (raised && card ? -2 : 0)))
            .opacity(pressed ? 0.79 : 1)
            .animation(reduceMotion ? nil : (pressed ? .easeOut(duration: 0.075) : AppMotion.rebound),
                       value: pressed)
            .animation(reduceMotion ? nil : AppMotion.rebound, value: hovering)
            .onHover { hovering = $0 }
    }

    @ViewBuilder private func label(_ content: Configuration.Label) -> some View {
        switch kind {
        case .primary, .secondary:
            let filled = kind == .primary || hovering
            content
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .lineLimit(1)
                .foregroundStyle(filled ? AppColor.onAccent : AppColor.ink)
                .padding(.horizontal, 17)
                .frame(height: 36)
                .background(filled ? AppColor.accent : AppColor.tint, in: Capsule())
                .contentShape(Capsule())
        case .icon:
            content
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(hovering ? AppColor.ink : Color.primary)
                .frame(width: 36, height: 36)
                .background(hovering ? AppColor.tint : AppColor.surface, in: Circle())
                .contentShape(Circle())
        case .plain, .card:
            content.contentShape(Rectangle())
        }
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey
    var trailingTitle: LocalizedStringKey?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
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
    var tint: Color = AppColor.symbol
    let title: LocalizedStringKey
    let value: String
    let systemImage: String

    var body: some View {
        HStack(spacing: AppSpacing.medium) {
            AppIconTile(systemImage: systemImage, size: 40, tint: tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: value)
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(AppSpacing.large)
        .appCard()
        .accessibilityElement(children: .combine)
    }
}

struct AppFilterChip: View {
    let title: LocalizedStringKey
    let isSelected: Bool
    var count: Int?
    var systemImage: String?
    var iconColor: Color?
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(isSelected ? AppColor.onAccent : (iconColor ?? .secondary))
                        .accessibilityHidden(true)
                }
                Text(title)
                if let count {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                }
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, 13)
            .frame(height: 33)
            .foregroundStyle(isSelected ? AppColor.onAccent : Color.primary)
            .background {
                Capsule().fill(isSelected ? AppColor.accent : (hovering ? AppColor.tint : .clear))
            }
        }
        .buttonStyle(BounceButtonStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : AppMotion.quick, value: isSelected)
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
