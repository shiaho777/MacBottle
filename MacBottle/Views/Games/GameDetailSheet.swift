//
//  GameDetailSheet.swift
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
import ImageIO
import MacBottleKit

extension GameGenre {
    var label: String {
        switch self {
        case .action: return String(localized: "games.genre.action")
        case .adventure: return String(localized: "games.genre.adventure")
        case .puzzle: return String(localized: "games.genre.puzzle")
        case .strategy: return String(localized: "games.genre.strategy")
        case .simulation: return String(localized: "games.genre.simulation")
        case .racing: return String(localized: "games.genre.racing")
        case .other: return String(localized: "games.genre.other")
        }
    }
}

extension CatalogGame {
    var category: GameGenre { genre ?? .other }

    func represents(_ game: InstalledGame) -> Bool {
        game.id == libraryID || game.packageDigest == sha256
    }

    var localizedSummary: String {
        if Locale.preferredLanguages.first?.hasPrefix("zh") == true { return summaryZH ?? summary }
        return summary
    }

    var fileSize: String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct GameCoverImage: View {
    private static let images: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()

    private let image: NSImage
    private let verticalFocus: CGFloat

    init?(game: CatalogGame) {
        guard let url = game.coverURL else { return nil }
        verticalFocus = game.cover?.focusY ?? 0.5
        if let cached = Self.images.object(forKey: url as NSURL) {
            image = cached
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 800
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            image = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
            Self.images.setObject(image, forKey: url as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
        }
    }

    var body: some View {
        Color.clear.aspectRatio(2, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let scale = max(proxy.size.width / image.size.width, proxy.size.height / image.size.height)
                    let width = scale * image.size.width
                    let height = scale * image.size.height
                    Image(nsImage: image)
                        .resizable().interpolation(.high)
                        .frame(width: width, height: height)
                        .offset(x: (proxy.size.width - width) / 2,
                                y: (proxy.size.height - height) * verticalFocus)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

struct GameDetailSheet: View {
    let game: CatalogGame

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let cover = GameCoverImage(game: game) {
                cover
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium))
                    .frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                Text(verbatim: game.title)
                    .font(.system(size: 24, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: game.localizedSummary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text("games.release").foregroundStyle(.secondary)
                    Text(verbatim: game.version + "  ·  " + game.category.label + "  ·  " + game.fileSize)
                }
                GridRow {
                    Text("games.entry").foregroundStyle(.secondary)
                    Text(verbatim: game.executable).lineLimit(2).truncationMode(.middle)
                }
                GridRow {
                    Text("games.host").foregroundStyle(.secondary)
                    Text(verbatim: game.download.host ?? game.download.absoluteString).textSelection(.enabled)
                }
                GridRow {
                    Text("games.publisher").foregroundStyle(.secondary)
                    Link(destination: game.homepage) {
                        Label(game.homepage.host ?? game.title, systemImage: "arrow.up.right.square")
                    }
                }
            }
            DisclosureGroup("games.sourceDetails") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: game.download.absoluteString)
                    Text(verbatim: "SHA-256  " + game.sha256).monospaced()
                }
                .textSelection(.enabled)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            Label("games.trust", systemImage: "checkmark.shield")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GameTransferProgress: View {
    let stage: GamePackage.Stage

    var body: some View {
        switch stage {
        case .downloading(let value):
            bar("games.downloading", value)
        case .verifying:
            ProgressView("games.verifying").controlSize(.small)
        case .extracting(let value):
            bar("games.extracting", value)
        }
    }

    private func bar(_ label: LocalizedStringKey, _ value: Double) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(label)
                Spacer()
                Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            ProgressView(value: value)
        }
    }
}

extension GameInstaller {
    static func message(for error: Error) -> String {
        if let error = error as? GamePackageError {
            switch error {
            case .catalog: return String(localized: "games.error.catalog")
            case .download: return String(localized: "games.error.download")
            case .checksum: return String(localized: "games.error.checksum")
            case .archive: return String(localized: "games.error.archive")
            case .size: return String(localized: "games.error.size")
            case .missingEntry: return String(localized: "games.error.entry")
            }
        }
        if error is URLError { return String(localized: "games.error.download") }
        return error.localizedDescription
    }
}
