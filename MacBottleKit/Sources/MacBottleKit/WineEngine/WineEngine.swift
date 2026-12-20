//
//  WineEngine.swift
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
import SemanticVersion

// MARK: - WineEngine

/// The Wine flavour that MacBottle uses at runtime.
///
/// Different flavours (CrossOver-derived, pure upstream Wine, Apple GPTK)
/// differ in where their binaries live on disk, how they are installed or
/// updated, and what licence terms apply to redistributing them. The
/// `WineEngine` protocol captures only the minimum surface the rest of
/// MacBottle needs; concrete engines can add their own capabilities
/// without leaking into callers.
///
/// Engines are intentionally stateless from the app's point of view: all
/// state (installed version, disk paths) is computed from the engine's
/// `libraryRoot` on demand. This keeps substitution easy and makes unit
/// testing trivial — a fake engine pointing at a temp directory is enough.
public protocol WineEngine: Sendable {
    /// Stable machine identifier for this engine flavour. Used as a disk
    /// segment under `Application Support/<bundleID>/Engines/<identifier>/`
    /// so multiple flavours can coexist without clobbering each other.
    ///
    /// Examples: `crossover`, `upstream`, `gptk2`.
    var identifier: String { get }

    /// Human-readable name shown in the UI.
    var displayName: String { get }

    /// Where this engine installs its `bin/`, `lib/`, and version file.
    var libraryRoot: URL { get }

    /// Absolute path to the `wine64` (or equivalent) binary. May point to
    /// a file that does not yet exist if the engine has not been installed.
    var wineBinary: URL { get }

    /// Absolute path to the `wineserver` binary.
    var wineserverBinary: URL { get }

    /// Folder containing DXVK DLLs this engine ships with, or an empty
    /// folder if this engine does not package DXVK.
    var dxvkFolder: URL { get }

    /// Whether the engine is installed and usable right now.
    func isInstalled() -> Bool

    /// Reports the installed version if one can be determined.
    func installedVersion() -> SemanticVersion?

    /// Install the engine from a tarball URL produced by the engine's
    /// release channel. The tarball is deleted after successful extraction.
    func install(from tarball: URL) throws

    /// Remove the engine's installed files from disk. Bottles created
    /// against the engine are untouched.
    func uninstall() throws

    /// Check the engine's release feed for a newer version. Returns the
    /// latest remote version and whether it is strictly newer than the
    /// local one. Network failures surface as `(false, local ?? 0.0.0)`.
    func checkForUpdate() async -> (hasUpdate: Bool, remoteVersion: SemanticVersion)
}

// MARK: - Defaults

public extension WineEngine {
    /// Convenience that combines `isInstalled` and `installedVersion` in
    /// the pattern UI setup views use.
    func installedOrNil() -> SemanticVersion? {
        isInstalled() ? installedVersion() : nil
    }

    /// Whether this engine actually packages DXVK. A locally imported
    /// upstream build often does not, and installing
    /// `WINEDLLOVERRIDES` for DLLs that are not there breaks launches.
    var supportsDXVK: Bool {
        supportsDXVK(for: .x64) || supportsDXVK(for: .x32)
    }

    internal func supportsDXVK(for architecture: Architecture?) -> Bool {
        guard architecture?.isARM != true else { return false }
        let arch = architecture == .x32 ? "x32" : "x64"
        let folder = dxvkFolder.appending(path: arch)
        guard RendererDeployment.validDLL(at: folder.appending(path: "d3d11.dll"), arch: arch) else { return false }
        let dxgi = folder.appending(path: "dxgi.dll")
        if FileManager.default.fileExists(atPath: dxgi.path) {
            return RendererDeployment.validDLL(at: dxgi, arch: arch)
        }
        let wine = architecture == .x32 ? "i386-windows" : "x86_64-windows"
        return RendererDeployment.validDLL(at: libraryRoot.appending(path: "Wine/lib/wine/\(wine)/dxgi.dll"),
                                           arch: arch)
    }

    /// Optional DXMT payload, dropped into `Engines/<id>/DXMT`.
    var dxmtFolder: URL {
        libraryRoot.appending(path: "DXMT")
    }

    /// Optional vkd3d-proton payload, dropped into
    /// `Engines/<id>/VKD3D`.
    var vkd3dFolder: URL {
        libraryRoot.appending(path: "VKD3D")
    }

    var supportsDXMT: Bool {
        supportsDXMT(for: .x64) || supportsDXMT(for: .x32)
    }

    internal func supportsDXMT(for architecture: Architecture?) -> Bool {
        guard architecture?.isARM != true else { return false }
        let arch = architecture == .x32 ? "x32" : "x64"
        return ["d3d11.dll", "dxgi.dll"].allSatisfy {
            RendererDeployment.validDLL(at: dxmtFolder.appending(path: arch + "/" + $0), arch: arch)
        }
    }

    var supportsVKD3D: Bool {
        vkd3dPayload != nil
    }

    internal var vkd3dPayload: [URL]? {
        let folder = vkd3dFolder.appending(path: "x64")
        let dxgi = folder.appending(path: "dxgi.dll")
        let provider = FileManager.default.fileExists(atPath: dxgi.path)
            ? dxgi : dxvkFolder.appending(path: "x64/dxgi.dll")
        let files = [folder.appending(path: "d3d12.dll"), folder.appending(path: "d3d12core.dll"), provider]
        return files.allSatisfy { RendererDeployment.validDLL(at: $0, arch: "x64") } ? files : nil
    }

    internal func supportsMetal(_ api: DXVersion?) -> Bool {
        guard let local = self as? LocalPathEngine, local.supportsD3DMetalBridge else { return false }
        guard api == .d3d12 else { return true }
        return WineArchitecture.all.contains {
            let module = libraryRoot.appending(path: "Wine/lib/wine/" + $0.unixDirectoryName + "/d3d12.so")
            return FileManager.default.fileExists(atPath: module.path)
        }
    }

    internal func hasBuiltinD3D12(for architecture: Architecture?) -> Bool {
        let arm = architecture?.isARM == true
        let arch = architecture == .x32 ? "i386" : (arm ? "aarch64" : "x86_64")
        let folder = libraryRoot.appending(path: "Wine/lib/wine/\(arch)-windows")
        return ["d3d12.dll", "dxgi.dll"].allSatisfy {
            guard let cpu = PEFile.dllArchitecture(at: folder.appending(path: $0)) else { return false }
            if arm { return cpu == architecture || cpu == .arm64X }
            return cpu == (architecture == .x32 ? .x32 : .x64)
        }
    }

    internal func canRunD3D12(for architecture: Architecture?) -> Bool {
        let x64 = architecture?.isARM != true && architecture != .x32
        return (x64 && (supportsMetal(.d3d12) || supportsVKD3D)) || hasBuiltinD3D12(for: architecture)
    }

    /// Verify a downloaded engine archive against an expected digest
    /// before handing it to the (destructive) install path. Callers that
    /// have a manifest should always use this overload.
    func install(from tarball: URL, expectedSHA256: String) throws {
        let actual = ChunkedDownloader.sha256Hex(of: tarball)
        guard !actual.isEmpty else {
            throw WineEngineIntegrityError.unreadable(tarball)
        }
        guard actual == expectedSHA256.lowercased() else {
            throw WineEngineIntegrityError.checksumMismatch(
                expected: expectedSHA256,
                actual: actual
            )
        }
        try install(from: tarball)
    }
}

public enum WineEngineIntegrityError: Error, LocalizedError {
    case unreadable(URL)
    case checksumMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let url):
            return "Could not read the engine archive at \(url.path)."
        case .checksumMismatch(let expected, let actual):
            return "Engine archive failed integrity verification (expected \(expected), got \(actual))."
        }
    }
}
