//
//  LocalPathEngine.swift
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
import SemanticVersion

public struct LocalPathEngine: WineEngine, Sendable, Equatable {
    public let identifier: String
    public let displayName: String
    public let libraryRoot: URL
    public let manifestEngineID: String?

    public init(
        identifier: String,
        displayName: String,
        libraryRoot: URL,
        manifestEngineID: String? = nil
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.libraryRoot = libraryRoot
        self.manifestEngineID = manifestEngineID
    }

    public var wineBinary: URL {
        let wine64 = libraryRoot.appending(path: "Wine").appending(path: "bin").appending(path: "wine64")
        if FileManager.default.fileExists(atPath: wine64.path(percentEncoded: false)) {
            return wine64
        }
        return libraryRoot.appending(path: "Wine").appending(path: "bin").appending(path: "wine")
    }

    public var wineserverBinary: URL {
        libraryRoot.appending(path: "Wine").appending(path: "bin").appending(path: "wineserver")
    }

    public var dxvkFolder: URL {
        libraryRoot.appending(path: "DXVK")
    }

    private var versionPlistURL: URL {
        libraryRoot.appending(path: "WhiskyWineVersion").appendingPathExtension("plist")
    }

    public func isInstalled() -> Bool {
        guard installedVersion() != nil else { return false }
        return FileManager.default.isExecutableFile(atPath: wineBinary.path(percentEncoded: false))
    }

    public func installedVersion() -> SemanticVersion? {
        if let data = try? Data(contentsOf: versionPlistURL),
           let info = try? PropertyListDecoder().decode(EngineVersionInfo.self, from: data) {
            return info.version
        }
        return nil
    }

    public func install(from tarball: URL) throws {
        let parent = libraryRoot.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        // Tar.untar extracts into staging and only then swaps top-level
        // items into place, so a bad archive leaves the previous engine
        // intact.
        try Tar.untar(tarBall: tarball, toURL: libraryRoot)
    }

    public func uninstall() throws {
        guard FileManager.default.fileExists(atPath: libraryRoot.path) else { return }
        try FileManager.default.removeItem(at: libraryRoot)
    }

    public func checkForUpdate() async -> (hasUpdate: Bool, remoteVersion: SemanticVersion) {
        let local = installedVersion() ?? SemanticVersion(0, 0, 0)
        guard let manifestEngineID, isInstalled() else {
            return (false, local)
        }
        let remote = await EngineFallbackCatalog.signedRelease(engineID: manifestEngineID)
        return EngineFallbackCatalog.updateStatus(installed: local, remote: remote)
    }

    public var supportsD3DMetalBridge: Bool {
        let framework = libraryRoot
            .appending(path: "Wine")
            .appending(path: "lib")
            .appending(path: "external")
            .appending(path: "D3DMetal.framework")
        guard FileManager.default.fileExists(atPath: framework.path) else {
            return false
        }
        return WineArchitecture.all.contains {
            let unix = libraryRoot
                .appending(path: "Wine")
                .appending(path: "lib")
                .appending(path: "wine")
                .appending(path: $0.unixDirectoryName)
            return FileManager.default.fileExists(
                atPath: unix.appending(path: "d3d11.so").path
            )
        }
    }
}

struct Mach9Runtime {
    static let incomplete = MetalSharpError(String(localized: "runtime.mach9Incomplete",
        defaultValue: "Choose the full Mach9 runtime with its original bin, lib and wine.app layout."))
    static let unsupported = MetalSharpError(String(localized: "runtime.mach9Unsupported",
        defaultValue: "Use an x64 D3D11 or D3D12 game with FEX and no MetalSharp options."))
    static let tree = "SharedSupport/wine"
    static let library = tree + "/lib/wine/"
    let app: URL
    let hybrid: Bool

    var wine: URL { app.deletingLastPathComponent().appending(path: "bin/wine") }
    var binaries: [String] {
        let common = ["aarch64-unix/compatdb.so", "aarch64-unix/ntdll.so", "aarch64-unix/libarm64ecfex.so",
                      "aarch64-windows/xtajit64.dll", "aarch64-windows/libarm64ecfex.dll",
                      "dxgi/dxmt/aarch64-windows/dxgi.dll",
                      "dxgi/dxmt/aarch64-windows/d3d11.dll", "aarch64-unix/winemetal.so"]
        let extra = hybrid ? ["d3d12/mullion/aarch64-windows/d3d12.dll",
                              "d3d12/mullion/aarch64-windows/d3d12core.dll",
                              "d3d12/mullion/aarch64-unix/mullionmetal.so"] : []
        return [Self.tree + "/bin/wine"] + (common + extra).map { Self.library + $0 }
    }

    func validate(_ components: [String: String]) throws {
        let target = app.appending(path: "Contents/" + Self.tree + "/bin/wine")
        guard wine.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path,
              FileManager.default.isExecutableFile(atPath: wine.path),
              binaries.allSatisfy({ components[$0] != nil }) else {
            throw Self.incomplete
        }
    }

    func rule(for target: URL) throws -> String {
        let name = target.lastPathComponent
        guard target.pathExtension.lowercased() == "exe", !name.contains("*"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let escaped = name.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: ";", with: "%3B")
        return "exe=" + escaped + ";dxgi=" + (hybrid ? "dxmt-mullion" : "dxmt-vkd3d")
    }

    func route(cpu: Architecture, api: DXVersion?) throws -> RuntimeRoute {
        let requested: DXVersion = hybrid ? .d3d12 : .d3d11
        guard cpu == .x64, api == nil || api == requested else {
            throw Self.unsupported
        }
        return RuntimeRoute(mac: .aarch64, wine: .aarch64, program: cpu, translator: .fex,
                            graphics: hybrid ? .mullion : .dxmt, api: requested, fallback: nil)
    }
}

extension MetalSharpSelection {
    var mach9: Mach9Runtime? {
        guard backend == "mach9-dxmt" || backend == "mach9-mullion" else { return nil }
        return Mach9Runtime(app: app, hybrid: backend == "mach9-mullion")
    }

    func route(cpu: Architecture, renderer: RecipeRenderer, target: URL, version: String,
               arguments: [String], recipe: Recipe? = nil) throws -> RuntimeRoute {
        let profile = PEImportScanner.scan(url: target)
        let detected: DXVersion?
        if let recipe, recipe.variants != nil {
            detected = recipe.api(for: target, profile: profile, arguments: arguments)
        } else {
            detected = LaunchEnginePolicy.graphicsAPI(profile: profile, recipe: nil, arguments: arguments)
        }
        if let mach9 { return try mach9.route(cpu: cpu, api: detected) }
        return RuntimeRoute.trial(program: cpu, backend: renderer, crossArchitecture: crossArchitecture,
                                  api: detected,
                                  metalSharpMajor: version.split(separator: ".").first.flatMap { Int($0) })
    }
}
