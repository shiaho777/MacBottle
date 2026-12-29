//
//  RecipeStore.swift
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
import os.log

/// Loads recipes that ship with the app bundle.
///
/// Recipes live in the MacBottleKit package as JSON resources under
/// `Recipes/<platform>/<id>.json`. At build time they are copied into the
/// bundle by SwiftPM's resource processing. At runtime we walk the bundle's
/// `Recipes` directory and decode every `.json` file we find.
///
/// The loader is intentionally strict: a malformed recipe is logged and
/// skipped, but never silently accepted with incomplete data. CI catches
/// malformed recipes in PR review; this runtime check is a second line of
/// defense for end users.
///
/// Results are cached in memory on first access because recipes ship with
/// the app and never change at runtime. The cache is per-`RecipeStore`
/// instance to keep tests hermetic.
public final class RecipeStore: @unchecked Sendable {
    /// The process-wide store, bound to `MacBottleKit`'s resource bundle.
    /// Tests should construct their own `RecipeStore(bundle:)` for hermetic
    /// fixtures instead of mutating this instance.
    public static let shared = RecipeStore(bundle: .module, remoteCache: .default)

    private let bundle: Bundle
    private let remoteCache: RecipeCache?
    private let lock = NSLock()
    private var cache: [String: Recipe]?

    /// Construct a store backed by a specific bundle and, optionally, a
    /// remote-recipe cache. When a cache is supplied, recipes fetched
    /// from the upstream repository are merged on top of the bundled set
    /// at read time; cache entries win on conflict because they are the
    /// more recent source of truth.
    ///
    /// `Bundle.module` is internal to the package, so callers outside
    /// `MacBottleKit` (the app target, tests) must pass `.module` from within
    /// their own module or use `RecipeStore.shared`.
    public init(bundle: Bundle, remoteCache: RecipeCache? = nil) {
        self.bundle = bundle
        self.remoteCache = remoteCache
    }

    /// Returns every recipe available to the app, keyed by `id`.
    ///
    /// Merges two sources:
    ///
    /// 1. Recipes bundled with the app build (`Bundle.module`'s
    ///    `Recipes/` resource directory). Always present, never changes
    ///    at runtime. Acts as an offline baseline.
    /// 2. Recipes previously accepted from the upstream repository and
    ///    stored under `RecipeCache.default`. When a recipe exists in
    ///    both sources, the cache wins because it is the user's freshly
    ///    accepted copy.
    ///
    /// Missing `Recipes/` directory is treated as "no recipes shipped" and
    /// returns the cache-only set (which may be empty on first launch).
    public func loadAll() -> [String: Recipe] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache { return cached }

        var merged = Self.scan(bundle: bundle)
        if let remote = remoteCache?.loadAll(), !remote.isEmpty {
            merged.merge(remote, uniquingKeysWith: { _, remoteWins in remoteWins })
        }
        if let corrected = merged["steam.2358720"], merged["steam.2050650"]?.title == corrected.title {
            merged.removeValue(forKey: "steam.2050650")
        }
        if merged[Self.witcherLegacy]?.title == "The Witcher 2: Assassins of Kings",
           merged[Self.witcherTwo] != nil {
            merged.removeValue(forKey: Self.witcherLegacy)
        }
        cache = merged
        return merged
    }

    /// Drop the in-memory cache. Intended for tests only; the shipped app
    /// has no reason to invalidate because resources are read-only.
    public func invalidateCache() {
        lock.lock()
        cache = nil
        lock.unlock()
    }

    private static func scan(bundle: Bundle) -> [String: Recipe] {
        guard let rootURL = bundle.url(forResource: "Recipes", withExtension: nil) else {
            Logger.wineKit.info("MacBottle: no Recipes directory in bundle; shipping empty recipe set")
            return [:]
        }

        let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        var result: [String: Recipe] = [:]
        let decoder = JSONDecoder()

        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "json" else { continue }
            // Skip the generated manifest; only recipe payloads belong
            // in the scan.
            guard url.lastPathComponent != "_index.json" else { continue }
            do {
                let data = try Data(contentsOf: url)
                let recipe = try decoder.decode(Recipe.self, from: data)
                let problems = RecipeValidator.errors(for: recipe)
                guard problems.isEmpty else {
                    Logger.wineKit.error(
                        "MacBottle: recipe \(recipe.id) failed semantic validation: \(problems.joined(separator: "; "))"
                    )
                    continue
                }
                if let existing = result[recipe.id] {
                    Logger.wineKit.error(
                        // swiftlint:disable:next line_length
                        "MacBottle: duplicate recipe id \(recipe.id), keeping \(existing.title), skipping \(recipe.title)"
                    )
                    continue
                }
                result[recipe.id] = recipe
            } catch {
                Logger.wineKit.error(
                    "MacBottle: failed to decode recipe at \(url.lastPathComponent): \(error.localizedDescription)"
                )
            }
        }

        Logger.wineKit.info("MacBottle: loaded \(result.count) recipe(s) from bundle")
        return result
    }

    /// Look up a single recipe by its stable id.
    public func recipe(id: String) -> Recipe? {
        let catalog = loadAll()
        if id == "steam.2050650", catalog[id] == nil {
            return catalog["steam.2358720"]
        }
        return catalog[id]
    }
}

extension RecipeStore {
    static let witcherLegacy = "gog.1207658924"
    static let witcherTwo = "gog.1207658930"

    static func migratedID(_ id: String, executable: String?) -> String {
        guard id == witcherLegacy, let executable else { return id }
        let parts = executable.lowercased().split { $0 == "/" || $0 == "\\" }
        return parts.last == "witcher2.exe" || parts.contains(where: { $0.hasPrefix("the witcher 2") })
            ? witcherTwo : id
    }
}

public struct GameIdentity: Sendable, Hashable {
    public enum Evidence: Sendable, Hashable {
        case product, related, executable
    }

    public let recipe: Recipe
    public let evidence: Evidence
    public let product: String?
    public let umuID: String?

    private struct Catalog: Decodable {
        let products: [String: String]
    }

    private static func resource<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Identities"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static let products = resource("umu", as: Catalog.self)?.products ?? [:]
    private static let executables = resource("executables", as: [String: [String]].self) ?? [:]

    public static func aliases(for id: String) -> [String] {
        guard let umu = products[id.lowercased()] else { return [] }
        return [umu] + products.compactMap { $0.value == umu && $0.key != id ? $0.key : nil }.sorted()
    }

    static func matchesExecutable(_ url: URL, recipe: Recipe) -> Bool {
        var names = executables[recipe.id.lowercased()] ?? []
        if let main = recipe.mainExe { names.append(main.replacingOccurrences(of: "\\", with: "/")) }
        names += (recipe.variants ?? []).filter { $0.source == .curated }.map(\.executable)
        let name = url.lastPathComponent.lowercased()
        return !["setup.exe", "launcher.exe", "game.exe", "steam.exe"].contains(name)
            && names.contains { url.path.lowercased().hasSuffix("/" + $0.lowercased()) }
    }

    public static func identify(_ file: URL, recipes: [Recipe]) -> [Self] {
        guard file.isFileURL, file.pathExtension.lowercased() == "exe",
              readable(file, limit: Int.max) else { return [] }
        let url = file.resolvingSymlinksInPath()
        let ids = productIDs(url)
        guard ids.count <= 1 else { return [] }
        let product = ids.first
        let umu = product.flatMap { products[$0] }
        let name = url.lastPathComponent.lowercased()
        return recipes.compactMap { recipe -> Self? in
            let id = recipe.id.lowercased()
            let match: Evidence
            if let product {
                if id == product {
                    match = .product
                } else if let umu, products[id] == umu {
                    match = .related
                } else {
                    return nil
                }
            } else {
                guard matchesExecutable(url, recipe: recipe) else { return nil }
                match = .executable
            }
            if (name == "b1_benchmark.exe") != (recipe.id == "steam.3132990") { return nil }
            return Self(recipe: recipe, evidence: match, product: product, umuID: umu ?? products[id])
        }.sorted { left, right in
            if left.evidence != right.evidence { return left.evidence == .product }
            return left.recipe.id < right.recipe.id
        }
    }

    private static func readable(_ file: URL, limit: Int = 2_097_152) -> Bool {
        guard let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true, let size = attrs.fileSize else { return false }
        return size > 0 && size <= limit
    }

    private static func productIDs(_ file: URL) -> Set<String> {
        if let library = SteamManifest.library(containing: file) {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: library.path)) ?? []
            let matches = files.compactMap { name -> String? in
                guard name.hasPrefix("appmanifest_"), name.hasSuffix(".acf"),
                      let id = Int(name.dropFirst(12).dropLast(4)), id > 0,
                      readable(library.appending(component: name)),
                      let manifest = try? SteamManifest.read(in: library, appID: id),
                      manifest.contains(file) else { return nil }
                return "steam." + String(id)
            }
            return Set(matches)
        }
        var folder = file.deletingLastPathComponent()
        for _ in 0..<7 {
            if folder.path == "/" { break }
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            var ids = Set<String>()
            for name in files where name.hasPrefix("goggame-") && name.hasSuffix(".info") {
                let id = String(name.dropFirst(8).dropLast(5))
                let item = folder.appending(component: name)
                guard UInt64(id) != nil, let metadata = json(item),
                      String(describing: metadata["gameId"] ?? "") == id else { continue }
                ids.insert("gog." + id)
            }
            let epic = folder.appending(path: ".egstore")
            if files.contains(".egstore"), epic.resolvingSymlinksInPath().path == epic.path {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: epic.path)) ?? []
                    where name.hasSuffix(".mancpn") {
                    if let code = json(epic.appending(component: name))?["AppName"] as? String, !code.isEmpty {
                        ids.insert("egs." + code.lowercased())
                    }
                }
            }
            if !ids.isEmpty { return ids }
            if folder.lastPathComponent == "drive_c" || folder == FileManager.default.homeDirectoryForCurrentUser {
                break
            }
            folder.deleteLastPathComponent()
        }
        return []
    }

    private static func json(_ url: URL) -> [String: Any]? {
        guard readable(url), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
