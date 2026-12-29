//
//  GameCatalog.swift
//  MacBottleKit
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

import Foundation
import CryptoKit
import ImageIO

public enum GameGenre: String, Codable, CaseIterable, Sendable {
    case action, adventure, puzzle, strategy, simulation, racing, other
}

public struct GameCover: Codable, Equatable, Sendable {
    public let file: String
    public let sha256: String
    public private(set) var focusY: Double?
    static let maxBytes: Int64 = 3 * 1024 * 1024

    func valid(for id: String) -> Bool {
        (file == id + ".png" || file == id + ".jpg") && sha256.wholeMatch(of: /[a-f0-9]{64}/) != nil &&
            (0...1).contains(focusY ?? 0.5)
    }

    var bundledURL: URL? {
        Bundle.module.url(forResource: file, withExtension: nil, subdirectory: "Covers")
    }

    func cachedURL(in root: URL) -> URL {
        root.appending(path: "Covers").appending(path: sha256 + "-" + file)
    }

    func accepts(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= Self.maxBytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == (file.hasSuffix(".jpg") ? "public.jpeg" : "public.png"),
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...4096).contains(width) && (1...4096).contains(height)
    }

    func cache(_ data: Data, in root: URL) throws {
        guard accepts(data) else { throw GamePackageError.checksum }
        let url = cachedURL(in: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func refresh(in root: URL) async throws {
        if let local = try? Data(contentsOf: cachedURL(in: root)), accepts(local) { return }
        if let bundledURL, let local = try? Data(contentsOf: bundledURL), accepts(local) { return }
        guard let base = URL(string: GameCatalog.source) else { return }
        let url = base.deletingLastPathComponent().appending(path: "Covers").appending(path: file)
        let download = try await GameDownload.fetch(url, limit: Self.maxBytes)
        defer { try? FileManager.default.removeItem(at: download) }
        try Task.checkCancellation()
        try cache(Data(contentsOf: download), in: root)
    }
}

public struct CatalogGame: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    public let summaryZH: String?
    public let version: String
    public let homepage: URL
    public let download: URL
    public let bytes: Int64
    public let sha256: String
    public let executable: String
    public private(set) var genre: GameGenre?
    public private(set) var keywords: [String]?
    public private(set) var cover: GameCover?

    public var coverURL: URL? {
        guard let cover, cover.valid(for: id) else { return nil }
        let cached = cover.cachedURL(in: GameCatalog.root)
        return FileManager.default.isReadableFile(atPath: cached.path) ? cached : cover.bundledURL
    }

    public var libraryID: String { "game." + id }

    public func matches(_ query: String, including extra: [String] = []) -> Bool {
        let fields = [title, id, summary, summaryZH ?? "", genre?.rawValue ?? ""] + (keywords ?? []) + extra
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedStandardContains(String(word)) }
        }
    }

    private var validKeywords: Bool {
        guard let keywords else { return true }
        return keywords.count <= 24 && keywords.allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 64
        }
    }

    var isValid: Bool {
        id.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,79}/) != nil &&
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 120 &&
        !summary.isEmpty && !version.isEmpty && validKeywords && cover?.valid(for: id) != false &&
        GameDownload.allowed(homepage) && GameDownload.allowed(download) &&
        download.pathExtension.lowercased() == "zip" &&
        (1...GamePackage.maxBytes).contains(bytes) &&
        sha256.wholeMatch(of: /[a-f0-9]{64}/) != nil &&
        GamePackage.safePath(executable) && executable.lowercased().hasSuffix(".exe")
    }
}

public struct GameCatalog: Codable, Equatable, Sendable {
    public let schema: Int
    public let revision: Int
    public let games: [CatalogGame]

    static let maximumSize: Int64 = 4 * 1024 * 1024
    static let source = "https://raw.githubusercontent.com/shiaho777/MacBottle/main/" +
        "MacBottleKit/Sources/MacBottleKit/Games/catalog.json"

    public static var root: URL {
        URL.applicationSupportDirectory.appending(path: Bundle.macBottleBundleIdentifier)
            .appending(path: "Games", directoryHint: .isDirectory)
    }

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= maximumSize, let catalog = try? JSONDecoder().decode(Self.self, from: data),
              catalog.schema == 1, catalog.revision > 0,
              Set(catalog.games.map(\.id)).count == catalog.games.count,
              catalog.games.allSatisfy(\.isValid) else { throw GamePackageError.catalog }
        return catalog
    }

    static func bundled() throws -> Self {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "json") else {
            throw GamePackageError.catalog
        }
        return try parse(Data(contentsOf: url))
    }

    public static func current() throws -> Self {
        try current(in: root)
    }

    static func current(in folder: URL) throws -> Self {
        let bundled = try bundled()
        if let data = try? Data(contentsOf: folder.appending(path: "catalog.json")),
           let cached = try? parse(data), cached.revision > bundled.revision {
            return cached
        }
        return bundled
    }

    static func apply(_ data: Data, in folder: URL) throws -> Self {
        let next = try parse(data)
        let active = try current(in: folder)
        guard next.revision > active.revision else { return active }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: "catalog.json"), options: .atomic)
        return next
    }

    public static func refresh() async throws -> Self {
        guard let url = URL(string: source) else { throw GamePackageError.catalog }
        let file = try await GameDownload.fetch(url, limit: maximumSize)
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        let updated = try apply(Data(contentsOf: file), in: root)
        for game in updated.games {
            try Task.checkCancellation()
            try? await game.cover?.refresh(in: root)
        }
        return updated
    }
}
