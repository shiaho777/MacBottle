// swift-tools-version: 5.9
//
//  Package.swift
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

import PackageDescription

let package = Package(
    name: "MacBottleKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MacBottleKit",
            targets: ["MacBottleKit"]
        )
    ],
    dependencies: [
      .package(url: "https://github.com/SwiftPackageIndex/SemanticVersion.git", from: "0.5.1"),
      .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.21")
    ],
    targets: [
        .target(
            name: "MacBottleKit",
            dependencies: ["SemanticVersion", "ZIPFoundation"],
            resources: [
                // MacBottle: ship recipes as bundled resources.
                // Each file under Recipes/ is a JSON recipe loaded by RecipeStore.
                .copy("Recipes"), .copy("Identities"), .copy("Games/catalog.json"), .copy("Games/Covers")
            ]
        ),
        .testTarget(
            name: "MacBottleKitTests",
            dependencies: ["MacBottleKit", "ZIPFoundation"]
        )
    ],
    swiftLanguageVersions: [.version("6")]
)
