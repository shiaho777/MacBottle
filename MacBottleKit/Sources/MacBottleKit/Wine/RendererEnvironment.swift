//
//  RendererEnvironment.swift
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

public enum MoltenVKMode: String, Codable, Sendable, CaseIterable {
    case driver
    case shaderControlled
    case synchronous
}

public struct MoltenVKConfiguration: Codable, Hashable, Sendable {
    public struct Parameter: Codable, Hashable, Sendable {
        public let value: String?
        public let source: String
    }

    static let fastKey = "MVK_CONFIG_FAST_MATH_ENABLED"
    static let queueKey = "MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS"
    public let fastMath: Parameter
    public let synchronousQueue: Parameter

    public init(mode: MoltenVKMode?, environment: [String: String], recipe: Recipe? = nil,
                inherited: [String: String] = ProcessInfo.processInfo.environment) {
        func parameter(_ key: String, _ value: String) -> Parameter {
            if let explicit = environment[key] {
                return Parameter(value: explicit, source: recipe?.env[key] == explicit ? "recipe" : "program")
            }
            if let host = inherited[key] { return Parameter(value: host, source: "host") }
            if mode == .driver { return Parameter(value: nil, source: "driver") }
            return Parameter(value: value, source: mode?.rawValue ?? "MacBottle")
        }
        fastMath = parameter(Self.fastKey, mode == .shaderControlled ? "2" : "1")
        synchronousQueue = parameter(Self.queueKey, mode == .synchronous ? "1" : "0")
    }

    public func apply(to environment: inout [String: String]) {
        environment[Self.fastKey] = fastMath.value
        environment[Self.queueKey] = synchronousQueue.value
    }
}

/// Environment policy for the renderer that is *not* DXVK.
///
/// macOS has no Apple-supplied Vulkan driver. A Vulkan title reaches Metal
/// through `winevulkan.dll` → the host Vulkan loader → MoltenVK. DXVK is
/// only for D3D9/10/11; putting it on a Vulkan title's path adds a
/// translation hop that buys nothing.
///
/// Everything here is conservative and opt-out: the variables are read by
/// MoltenVK at device creation, and removing them restores the engine's
/// defaults.
public enum RendererEnvironment {
    /// MoltenVK settings that are safe across the shipped engine range.
    /// They reduce per-frame bookkeeping and swapchain churn without
    /// changing rendering semantics.
    public static func moltenVKDefaults() -> [String: String] {
        [
            // Only surface errors; MoltenVK's info logging is not free.
            "MVK_CONFIG_LOG_LEVEL": "1",
            // Allocate swapchain images up front instead of stalling on
            // the first present of each frame.
            "MVK_CONFIG_PREALLOCATE_SWAPCHAIN_IMAGES": "1",
            // Do not block the CPU on every queue submit; Metal can
            // pipeline the work.
            "MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS": "0",
            // A lost device (GPU hang, display change) should recreate
            // rather than tear the process down.
            "MVK_CONFIG_RESUME_LOST_DEVICE": "1"
        ]
    }

    /// Locate MoltenVK's ICD manifest inside an engine install.
    public static func moltenVKICDManifest(in engine: any WineEngine) -> URL? {
        let candidates = [
            engine.libraryRoot.appending(path: "Wine/lib/external/MoltenVK_icd.json"),
            engine.libraryRoot.appending(path: "Wine/lib/MoltenVK_icd.json"),
            engine.libraryRoot.appending(path: "MoltenVK/MoltenVK_icd.json"),
            engine.libraryRoot.appending(path: "MoltenVK_icd.json")
        ]
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }
    }

    /// Apply the Vulkan-through-MoltenVK posture. Idempotent: callers may
    /// invoke it on every launch.
    public static func applyMoltenVK(
        to environment: inout [String: String],
        engine: (any WineEngine)? = nil
    ) {
        for (key, value) in moltenVKDefaults() where environment[key] == nil {
            environment[key] = value
        }
        if let engine, let icd = moltenVKICDManifest(in: engine) {
            environment["VK_ICD_FILENAMES"] = icd.path(percentEncoded: false)
        }
        // Explicitly keep Wine's own Vulkan loader. A stale DXVK-style
        // override such as `vulkan-1=n,b` would hand the game a DLL that
        // cannot speak to MoltenVK.
        environment["WINEDLLOVERRIDES"] = mergingOverride(
            "vulkan-1=b",
            into: environment["WINEDLLOVERRIDES"]
        )
    }

    /// Make sure DXVK/WineD3D overrides are not left in a contradictory
    /// state when a recipe asks for pure WineD3D.
    public static func applyWineD3D(to environment: inout [String: String]) {
        environment.removeValue(forKey: "DXVK_HUD")
        environment.removeValue(forKey: "DXVK_ASYNC")
        environment.removeValue(forKey: "DXVK_CONFIG_FILE")
        let keys = ["dxgi", "d3d9", "d3d10core", "d3d11"]
        for key in keys {
            environment["WINEDLLOVERRIDES"] = mergingOverride(
                "\(key)=b",
                into: environment["WINEDLLOVERRIDES"]
            )
        }
    }

    /// D3D11 through DXMT: one hop to Metal, no DXVK/Vulkan stage.
    public static func applyDXMT(to environment: inout [String: String]) {
        environment.removeValue(forKey: "DXVK_HUD")
        environment.removeValue(forKey: "DXVK_ASYNC")
        environment.removeValue(forKey: "DXVK_CONFIG_FILE")
        for key in ["dxgi", "d3d11"] {
            environment["WINEDLLOVERRIDES"] = mergingOverride(
                "\(key)=n,b",
                into: environment["WINEDLLOVERRIDES"]
            )
        }
    }

    /// D3D12 through vkd3d-proton → Vulkan → MoltenVK.
    public static func applyVKD3D(to environment: inout [String: String]) {
        environment.removeValue(forKey: "DXVK_HUD")
        environment.removeValue(forKey: "DXVK_ASYNC")
        environment.removeValue(forKey: "DXVK_CONFIG_FILE")
        for key in ["dxgi", "d3d12", "d3d12core"] {
            environment["WINEDLLOVERRIDES"] = mergingOverride(
                "\(key)=n,b",
                into: environment["WINEDLLOVERRIDES"]
            )
        }
    }

    static func mergingOverride(_ entry: String, into existing: String?) -> String {
        guard let existing, !existing.isEmpty else { return entry }
        var parts = existing
            .split(separator: ";")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let key = entry.split(separator: "=").first.map(String.init) ?? entry
        parts.removeAll { $0.split(separator: "=").first.map(String.init) == key }
        parts.append(entry)
        return parts.joined(separator: ";")
    }
}

struct KosmicKrispDriver {
    static let key = "MACBOTTLE_KOSMICKRISP_ICD"
    private static let selectors = ["VK_DRIVER_FILES", "VK_ICD_FILENAMES", "VK_ADD_DRIVER_FILES"]
    let manifest: URL

    static func resolve(_ path: String?, supported: Bool, environment: [String: String],
                        inherited: [String: String] = [:]) throws -> Self? {
        guard let path else { return nil }
        guard supported, !selectors.contains(where: { environment[$0] != nil || inherited[$0] != nil }) else {
            throw MetalSharpError("KosmicKrisp requires a Vulkan backend and no other Vulkan driver override.")
        }
        guard path.hasPrefix("/"), !path.contains(":"), !path.contains("\0") else {
            throw MetalSharpError("Use an absolute path to one KosmicKrisp driver manifest.")
        }
        let url = URL(filePath: path).standardizedFileURL
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard url.pathExtension.lowercased() == "json",
              info.isRegularFile == true, let size = info.fileSize, (1...65536).contains(size),
              let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              object["file_format_version"] is String, let icd = object["ICD"] as? [String: Any],
              icd["api_version"] is String, let library = icd["library_path"] as? String,
              !library.contains("\0"), library.contains("/"), !library.hasPrefix("@") else {
            throw MetalSharpError("Invalid KosmicKrisp driver manifest.")
        }
        let binary = URL(filePath: library, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
        guard binary.lastPathComponent == "libvulkan_kosmickrisp.dylib",
              (try binary.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true,
              FileManager.default.isReadableFile(atPath: binary.path) else {
            throw MetalSharpError("The KosmicKrisp driver library is unavailable.")
        }
        return Self(manifest: url)
    }

    func apply(to environment: inout [String: String]) {
        environment.removeValue(forKey: Self.key)
        environment["VK_DRIVER_FILES"] = manifest.path
        environment["VK_ICD_FILENAMES"] = manifest.path
    }
}

public struct GraphicsDeviceFailure: Codable, Hashable, Sendable {
    public let reason: String
    public let api: DXVersion?

    static func detect(_ text: String) -> Self? {
        guard text.contains("device") || text.contains("gpu crash") || text.contains("0x887a") else { return nil }
        guard !text.contains("recovered"), !text.contains("simulat"), !text.contains("test only"),
              !text.contains("not removed"), !text.contains("not lost") else { return nil }
        if text.contains("d3d12::error(): device removed") {
            return Self(reason: "D3D12 device removed", api: .d3d12)
        }
        let direct12 = text.contains("d3d12") || text.contains("direct3d 12")
        let direct11 = text.contains("d3d11") || text.contains("direct3d 11")
        let api: DXVersion? = direct12 == direct11 ? nil : (direct12 ? .d3d12 : .d3d11)
        let fatal = text.contains("fatal error") || text.contains("gpu crashed or d3d device removed")
            || text.contains("exiting due to d3d device being lost")
        let failed = text.contains("failed") || text.contains("returned error") || text.contains("error:")
            || text.contains("err:") || text.contains("error result")
        guard fatal || failed else { return nil }
        if text.contains("vk_error_device_lost"), fatal || text.contains("present") || text.contains("submit") {
            return Self(reason: "VK_ERROR_DEVICE_LOST", api: nil)
        }
        if !fatal && !text.contains("present") && !text.contains("getdeviceremovedreason")
            && !text.contains("fence") && !text.contains("executecommandlists") { return nil }
        for (name, code) in [("HUNG", "0x887a0006"), ("RESET", "0x887a0007"), ("REMOVED", "0x887a0005")] {
            let reason = "DXGI_ERROR_DEVICE_" + name
            if text.contains(reason.lowercased()) || text.contains(code) {
                return Self(reason: reason, api: api)
            }
        }
        if fatal && (text.contains("d3d device removed") || text.contains("d3d device being lost")) {
            return Self(reason: "D3D device lost", api: api)
        }
        return nil
    }
}

extension ProgramRunRecord {
    var requiresDX11Recovery: Bool {
        guard status == .failed, let exitCode, ![130, 137, 143].contains(exitCode),
              choiceSource != .manual, excludedFromLearning != true, visualIssue != true,
              verificationScope == .failed, hasEngineEvidence, runtime?.metalSharp == nil,
              let route = runtime?.snapshot?.route, route.api == nil || route.api == .d3d12,
              let observation, observation.stableGameWindow == true,
              observation.graphics == route.graphics, observation.presentationFailed == true,
              let failure = observation.deviceFailure else { return false }
        return failure.api == .d3d12 || (failure.api == nil && route.api == .d3d12)
    }
}
