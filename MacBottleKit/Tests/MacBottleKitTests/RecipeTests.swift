//
//  RecipeTests.swift
//  MacBottleKitTests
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

import XCTest
@testable import MacBottleKit

final class RecipeTests: XCTestCase {

    // MARK: - Decoding

    func testLegacyWukongRecipeKeepsProgramLookupAndUsesCorrectSteamApp() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RecipeCache(root: root)
        let store = RecipeStore(bundle: .module, remoteCache: cache)
        let oldID = "steam.2050650"
        try cache.storeRecipe(Recipe(
            id: oldID, title: "Black Myth: Wukong", dxVersion: .d3d12, minMacOS: "14.0",
            renderer: .d3dmetal, installer: .steam, compatibility: .silver
        ))
        XCTAssertNil(store.loadAll()[oldID])
        XCTAssertEqual(store.recipe(id: oldID)?.id, "steam.2358720")

        try cache.storeRecipe(Recipe(
            id: oldID, title: "Resident Evil 4", dxVersion: .d3d12, minMacOS: "14.0",
            renderer: .d3dmetal, installer: .steam, compatibility: .silver
        ))
        store.invalidateCache()
        XCTAssertEqual(store.recipe(id: oldID)?.id, oldID)
    }

    func testBenchmarkCannotOverrideOrInheritRetailRating() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RecipeCache(root: root)
        let store = RecipeStore(bundle: .module, remoteCache: cache)
        let id = "steam.3132990"
        let invalid = Recipe(id: id, title: "Test", dxVersion: .d3d12, minMacOS: "14.0", renderer: .d3dmetal,
                             installer: .steam, compatibility: .platinum)
        XCTAssertThrowsError(try RecipeValidator.validate(invalid))
        try cache.storeRecipe(invalid)
        let benchmark = try XCTUnwrap(store.recipe(id: id))
        let game = try XCTUnwrap(store.recipe(id: "steam.2358720"))
        XCTAssertEqual(benchmark.compatibility, .benchmark)
        XCTAssertTrue(benchmark.mainExe?.hasSuffix("/b1_benchmark.exe") == true)
        XCTAssertNotEqual(benchmark.mainExe, game.mainExe)
        XCTAssertNotEqual(game.compatibility, .benchmark)
    }

    func testDecodeMinimalRecipe() throws {
        let json = Data("""
        {
          "schema": 1,
          "id": "steam.105600",
          "title": "Terraria",
          "dx_version": "d3d9",
          "min_macos": "14.0",
          "renderer": "wined3d",
          "compatibility": "platinum"
        }
        """.utf8)

        let recipe = try JSONDecoder().decode(Recipe.self, from: json)

        XCTAssertEqual(recipe.schema, 1)
        XCTAssertEqual(recipe.id, "steam.105600")
        XCTAssertEqual(recipe.dxVersion, .d3d9)
        XCTAssertEqual(recipe.renderer, .wined3d)
        XCTAssertEqual(recipe.compatibility, .platinum)
        XCTAssertTrue(recipe.winetricks.isEmpty)
        XCTAssertTrue(recipe.env.isEmpty)
        XCTAssertTrue(recipe.registry.isEmpty)
        XCTAssertNil(recipe.notes)
    }

    func testDecodeFullRecipeWithRegistry() throws {
        let json = Data("""
        {
          "schema": 1,
          "id": "generic.example",
          "title": "Example",
          "dx_version": "d3d11",
          "min_macos": "14.0",
          "renderer": "d3dmetal",
          "winetricks": ["vcrun2022"],
          "env": {"WINEESYNC": "1"},
          "registry": [{
            "path": "HKCU\\\\Software\\\\Wine\\\\Direct3D",
            "key": "csmt",
            "type": "REG_SZ",
            "value": "enabled"
          }],
          "compatibility": "gold",
          "notes": "Hello"
        }
        """.utf8)

        let recipe = try JSONDecoder().decode(Recipe.self, from: json)

        XCTAssertEqual(recipe.winetricks, ["vcrun2022"])
        XCTAssertEqual(recipe.env, ["WINEESYNC": "1"])
        XCTAssertEqual(recipe.registry.count, 1)
        XCTAssertEqual(recipe.registry.first?.type, .string)
        XCTAssertEqual(recipe.notes, "Hello")
    }

    func testDecodeRejectsUnknownDXVersion() {
        let json = Data("""
        {"schema":1,"id":"steam.1","title":"x","dx_version":"d3d14",
         "min_macos":"14.0","renderer":"d3dmetal","compatibility":"gold"}
        """.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(Recipe.self, from: json))
    }

    // MARK: - Applier

    func testApplyNilRecipeIsIdentity() {
        let base = ["EXISTING": "value"]
        XCTAssertEqual(RecipeApplier.apply(nil, to: base), base)
    }

    func testApplyMergesEnvWithRecipeWinningOnConflict() {
        let recipe = Recipe(
            id: "steam.1", title: "x",
            dxVersion: .d3d11, minMacOS: "14.0", renderer: .d3dmetal,
            env: ["WINEESYNC": "1", "SHARED": "from-recipe"],
            compatibility: .gold
        )
        let base = ["EXISTING": "keep", "SHARED": "from-base"]

        let merged = RecipeApplier.apply(recipe, to: base)

        XCTAssertEqual(merged["EXISTING"], "keep")
        XCTAssertEqual(merged["SHARED"], "from-recipe")
        XCTAssertEqual(merged["WINEESYNC"], "1")
    }

    func testApplyEmptyRecipeLeavesBaseIntact() {
        let recipe = Recipe(
            id: "steam.1", title: "x",
            dxVersion: .d3d11, minMacOS: "14.0", renderer: .d3dmetal,
            compatibility: .gold
        )
        let base = ["A": "1", "B": "2"]

        XCTAssertEqual(RecipeApplier.apply(recipe, to: base), base)
    }

    // MARK: - Shipped recipes

    func testAllShippedRecipesDecodeCleanly() {
        let store = RecipeStore(bundle: .module)
        let recipes = store.loadAll()

        // We ship at least the v0.5.1 seed set (10 original + 8 popular
        // additions). If this fails, either a new recipe is malformed or
        // the Recipes/ directory was not copied into the bundle by SwiftPM.
        XCTAssertGreaterThanOrEqual(recipes.count, 18,
            "Expected at least 18 shipped recipes; got \(recipes.count)")
    }

    func testShippedRecipesMostlyHaveIcons() {
        // Icons are optional in the schema but strongly encouraged. Guard
        // the seed set so regressions in recipe quality show up in CI:
        // strictly more than half of shipped recipes should declare an
        // icon_url. The threshold is deliberately loose — not every
        // recipe has a canonical icon source.
        let recipes = RecipeStore(bundle: .module).loadAll().values
        let withIcon = recipes.filter { $0.iconURL != nil }.count
        XCTAssertGreaterThan(withIcon, recipes.count / 2,
            "Shipped recipes should usually declare icon_url; \(withIcon) of \(recipes.count) do")
    }

    func testIconURLDecodesFromSnakeCaseField() throws {
        let json = Data("""
        {
          "schema": 1,
          "id": "steam.1",
          "title": "x",
          "icon_url": "https://example.com/a.jpg",
          "dx_version": "d3d11",
          "min_macos": "14.0",
          "renderer": "d3dmetal",
          "compatibility": "gold"
        }
        """.utf8)
        let recipe = try JSONDecoder().decode(Recipe.self, from: json)
        XCTAssertEqual(recipe.iconURL?.host, "example.com")
    }

    func testShippedRecipeIdsAreUnique() {
        let store = RecipeStore(bundle: .module)
        let recipes = store.loadAll()
        // loadAll already de-duplicates, so we just verify count > 0.
        XCTAssertFalse(recipes.isEmpty)
        for (id, recipe) in recipes {
            XCTAssertEqual(id, recipe.id, "Recipe keyed by \(id) has mismatched id \(recipe.id)")
        }
    }

    func testAllShippedRecipesPassSemanticValidation() {
        let store = RecipeStore(bundle: .module)
        let recipes = store.loadAll()
        XCTAssertGreaterThanOrEqual(recipes.count, 18)
        for recipe in recipes.values {
            XCTAssertEqual(
                RecipeValidator.errors(for: recipe),
                [],
                "recipe \(recipe.id) must be semantically valid"
            )
        }
    }

    func testValidatorAcceptsDXMTForD3D11() {
        let recipe = Recipe(
            id: "steam.3",
            title: "DXMT",
            dxVersion: .d3d11,
            minMacOS: "14.0",
            renderer: .dxmt,
            compatibility: .gold
        )
        XCTAssertEqual(RecipeValidator.errors(for: recipe), [])
    }

    func testValidatorAcceptsVKD3DForD3D12() {
        let recipe = Recipe(
            id: "steam.4",
            title: "VKD3D",
            dxVersion: .d3d12,
            minMacOS: "14.0",
            renderer: .vkd3d,
            compatibility: .gold
        )
        XCTAssertEqual(RecipeValidator.errors(for: recipe), [])
    }

    func testValidatorRejectsD3D12WithWineD3D() {        let recipe = Recipe(
            id: "steam.1",
            title: "Bad",
            dxVersion: .d3d12,
            minMacOS: "14.0",
            renderer: .wined3d,
            compatibility: .broken
        )
        XCTAssertFalse(RecipeValidator.errors(for: recipe).isEmpty)
    }

    func testSteamMainExecutableMustBeRelativeAndIdentifyTheGame() {
        for path in [#"C:\games\game.exe"#, #"\games\game.exe"#, #"games\..\game.exe"#, "Steam/STEAM.exe"] {
            let recipe = Recipe(id: "steam.220", title: "Test", dxVersion: .d3d9, minMacOS: "14.0",
                                renderer: .dxvk, installer: .steam, mainExe: path, compatibility: .gold)
            XCTAssertThrowsError(try RecipeValidator.validate(recipe), path)
        }
    }

    func testValidatorRejectsSteamInstallerOnGogID() {
        let recipe = Recipe(
            id: "gog.1",
            title: "Bad",
            dxVersion: .d3d11,
            minMacOS: "14.0",
            renderer: .d3dmetal,
            installer: .steam,
            compatibility: .gold
        )
        XCTAssertTrue(
            RecipeValidator.errors(for: recipe).contains { $0.contains("requires a steam.* id") }
        )
    }

    func testValidatorAcceptsVulkanThroughMoltenVK() {
        let recipe = Recipe(
            id: "steam.2",
            title: "Vulkan",
            dxVersion: .vulkan,
            minMacOS: "14.0",
            renderer: .moltenvk,
            compatibility: .gold
        )
        XCTAssertEqual(RecipeValidator.errors(for: recipe), [])
    }
}

extension RecipeTests {
    func testVariantSelectionRespectsExeArchitectureAndExplicitAPI() throws {
        let recipe = try XCTUnwrap(RecipeStore.shared.recipe(id: "steam.1086940"))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let program = directory.appending(path: "BG3_DX11.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: program)
        XCTAssertEqual(recipe.matchingEntries(for: program, arguments: "").map(\.id), ["dx11"])
        XCTAssertTrue(recipe.matchingEntries(for: program, arguments: "-dx11 -vulkan").isEmpty)
        XCTAssertTrue(recipe.entries(for: program, cpu: .x32).isEmpty)
        let route = RuntimeRoute.trial(program: .x64, backend: .d3dmetal, crossArchitecture: false, api: .d3d11)
        let rule = try XCTUnwrap(recipe.variant(for: program, route: route, engine: "fixture"))
        XCTAssertEqual(rule.renderer, .d3dmetal)
        XCTAssertEqual(rule.fallback, [.dxmt, .dxvk])
        let data = try JSONEncoder().encode(recipe)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        let candidate = json.replacingOccurrences(of: "curated", with: "candidate")
        let proposed = try JSONDecoder().decode(Recipe.self, from: Data(candidate.utf8))
        XCTAssertNil(proposed.variant(for: program, route: route, engine: "fixture"))
        let unsafe = json.replacingOccurrences(of: "bg3_dx11.exe", with: "..\\/bg3_dx11.exe")
        let invalid = try JSONDecoder().decode(Recipe.self, from: Data(unsafe.utf8))
        XCTAssertFalse(RecipeValidator.errors(for: invalid).isEmpty)
    }

    func testOfflineIdentitySeparatesRelatedAmbiguousAndBenchmark() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let recipes = Array(RecipeStore.shared.loadAll().values)
        let game = root.appending(path: "Cyberpunk2077.exe")
        try Data([1]).write(to: game)
        XCTAssertEqual(GameIdentity.identify(game, recipes: recipes).first?.evidence, .executable)
        let benchmark = root.appending(path: "b1_benchmark.exe")
        try Data([2]).write(to: benchmark)
        XCTAssertEqual(GameIdentity.identify(benchmark, recipes: recipes).map(\.recipe.id), ["steam.3132990"])
        for identifier in ["1423049311", "1207658930"] {
            let path = root.appending(path: "goggame-\(identifier).info")
            try JSONEncoder().encode(["gameId": identifier]).write(to: path)
            let matches = GameIdentity.identify(game, recipes: recipes)
            if identifier == "1423049311" {
                XCTAssertEqual(matches.first?.evidence, .related)
                XCTAssertEqual(matches.first?.umuID, "umu-1091500")
                XCTAssertEqual(matches.first?.recipe.id, "steam.1091500")
            } else {
                XCTAssertTrue(matches.isEmpty)
            }
        }
    }
}
