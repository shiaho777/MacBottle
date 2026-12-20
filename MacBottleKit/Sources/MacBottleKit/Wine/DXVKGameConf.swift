//
//  DXVKGameConf.swift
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

import CryptoKit
import Foundation
import os.log

/// Writers for the per-game `dxvk.conf` DXVK reads through
/// `DXVK_CONFIG_FILE`.
///
/// The file lives under Application Support, not next to the executable:
/// game directories can be read-only, and dropping a new file into a
/// Steam/GOG install can trip launcher or anti-cheat integrity checks.
/// A user-authored `<exe>.conf` still wins on DXVK's documented
/// precedence, which is exactly the behaviour we want.
public enum DXVKGameConf {
    public static let defaultFrameQueueLimit = 1

    static func normalizedFrameQueueLimit(_ value: Int?) -> Int {
        value.flatMap { (0...3).contains($0) ? $0 : nil } ?? defaultFrameQueueLimit
    }

    public struct Posture: Sendable, Equatable {
        var frameLimit: Int?
        var asynchronousCompilation: Bool?
        public var maxFrameLatency: Int
        public var maxDeviceMemoryMegabytes: Int

        public init(maxFrameLatency: Int, maxDeviceMemoryMegabytes: Int) {
            self.maxFrameLatency = maxFrameLatency
            self.maxDeviceMemoryMegabytes = maxDeviceMemoryMegabytes
        }

        public static func responsive(physicalMemoryBytes: UInt64) -> Posture {
            Posture(
                maxFrameLatency: defaultFrameQueueLimit,
                maxDeviceMemoryMegabytes: min(
                    max(Int(physicalMemoryBytes * 2 / 3 / 1_000_000), 8_192),
                    24_000
                )
            )
        }
    }

    public static func defaultRoot() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: Bundle.macBottleBundleIdentifier)
            .appending(path: "DXVKConfig")
    }

    /// Stable per-executable filename. The hash keeps two games with the
    /// same basename (`game.exe` is common) from sharing a config.
    public static func configurationURL(
        for executable: URL,
        root: URL? = nil
    ) -> URL {
        let base = executable.deletingPathExtension().lastPathComponent
        let safe = base.isEmpty ? "game" : base
        let digest = SHA256.hash(
            data: Data(executable.standardizedFileURL.path(percentEncoded: false).utf8)
        )
        let suffix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return (root ?? defaultRoot())
            .appending(path: "\(safe)-\(suffix).conf")
    }

    static func lines(for posture: Posture) -> [String] {
        let queue = posture.maxFrameLatency
        let latency = queue > 0 ? ["dxgi.maxFrameLatency = \(queue)", "d3d9.maxFrameLatency = \(queue)"] : []
        return latency + [
            "dxgi.maxDeviceMemory = \(posture.maxDeviceMemoryMegabytes)",
            "dxgi.maxSharedMemory = \(posture.maxDeviceMemoryMegabytes)"
        ] + (posture.frameLimit.map { ["dxgi.maxFrameRate = \($0)", "d3d9.maxFrameRate = \($0)"] } ?? [])
            + (posture.asynchronousCompilation.map { ["dxvk.enableAsync = \($0 ? "True" : "False")"] } ?? [])
    }

    /// Writes the posture and returns the file DXVK must be pointed at
    /// via `DXVK_CONFIG_FILE`.
    @discardableResult
    public static func apply(
        posture: Posture,
        executable: URL,
        root: URL? = nil
    ) -> URL {
        let url = configurationURL(for: executable, root: root)
        let fileManager = FileManager.default
        let desired = lines(for: posture)

        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var merged = existing
        if posture.maxFrameLatency <= 0 {
            let queueKeys = ["dxgi.maxFrameLatency", "d3d9.maxFrameLatency"]
            merged = existing.components(separatedBy: "\n").filter { line in
                guard let separator = line.firstIndex(of: "=") else { return true }
                let key = line[..<separator].trimmingCharacters(in: .whitespaces)
                return !queueKeys.contains(key)
            }.joined(separator: "\n")
        }
        let existingLines = Set(merged.components(separatedBy: .newlines))
        if merged == existing, desired.allSatisfy(existingLines.contains) {
            return url
        }

        for line in desired {
            let key = line.split(separator: " ").first.map(String.init) ?? line
            merged = upsertLine(in: merged, key: key, line: line)
        }
        do {
            try fileManager.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try merged.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Logger.wineKit.error("DXVKGameConf write failed: \(error.localizedDescription)")
        }
        return url
    }

    static func configure(
        executable: URL, bottle: URL, frameLimit: Int?, environment: inout [String: String],
        asynchronousCompilation: Bool? = nil, frameQueueLimit: Int = defaultFrameQueueLimit,
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) {
        guard environment["DXVK_CONFIG_FILE"] == nil, inherited["DXVK_CONFIG_FILE"] == nil else { return }
        let local = executable.deletingLastPathComponent().appending(path: "dxvk.conf")
        let limit = frameLimit.flatMap { (1...360).contains($0) ? $0 : nil }
        let explicitRate = environment["DXVK_FRAME_RATE"] ?? inherited["DXVK_FRAME_RATE"]
        let zDrive = bottle.appending(path: "dosdevices/z:").resolvingSymlinksInPath().standardizedFileURL.path
        let root = zDrive == "/" ? defaultRoot() : bottle.appending(path: "drive_c/.macbottle/DXVKConfig")
        let url: URL
        if FileManager.default.fileExists(atPath: local.path) {
            url = local
        } else {
            var posture = Posture.responsive(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
            posture.frameLimit = explicitRate == nil ? limit : nil
            posture.asynchronousCompilation = asynchronousCompilation
            posture.maxFrameLatency = normalizedFrameQueueLimit(frameQueueLimit)
            environment["DXVK_FRAME_RATE"] = explicitRate ?? limit.map(String.init)
            var directory = posture.frameLimit.map { root.appending(path: "\($0)fps") } ?? root
            if let asynchronousCompilation {
                directory = directory.appending(path: compilationDirectory(asynchronousCompilation))
                environment["DXVK_ASYNC"] = asynchronousCompilation ? "1" : "0"
            }
            url = apply(posture: posture, executable: executable,
                        root: directory.appending(path: "queue-\(posture.maxFrameLatency)"))
        }
        let path = WinePath.windowsPath(for: url, inBottle: bottle)
        if path.hasPrefix("C:") {
            environment["DXVK_CONFIG_FILE"] = path
        } else if zDrive == "/" {
            environment["DXVK_CONFIG_FILE"] = "Z:" + path
        }
    }

    public static func configureTrial(prefix: URL, executable: URL, asynchronous: Bool,
                                      queue: Int = 0, frameLimit: Int? = nil, disableCache: Bool = false,
                                      environment: inout [String: String]) throws {
        environment["DXVK_ASYNC"] = asynchronous ? "1" : "0"
        var options = ["dxvk.enableAsync = \(asynchronous ? "True" : "False")"]
        if (1...3).contains(queue) {
            options += ["dxgi.maxFrameLatency = \(queue)", "d3d9.maxFrameLatency = \(queue)"]
        }
        if let frameLimit, (1...360).contains(frameLimit) {
            environment["DXVK_FRAME_RATE"] = String(frameLimit)
        }
        environment["DXVK_CONFIG"] = options.joined(separator: "; ")
        if disableCache {
            disableCaches(in: &environment)
            return
        }
        let key = RuntimeSnapshot.trialCacheID(executable)
        let folder = prefix.appending(path: "drive_c/.macbottle/DXVKShaders").appending(path: key)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        environment["DXVK_SHADER_CACHE_PATH"] = WinePath.windowsPath(for: folder, inBottle: prefix)
    }

    private static func disableCaches(in environment: inout [String: String]) {
        environment["DXVK_STATE_CACHE"] = "0"
        environment["DXVK_SHADER_CACHE"] = "0"
        environment["DXVK_PIPELINE_REPLAY"] = "0"
    }

    static func configureStateCache(
        executable: URL, bottle: URL, engineBuild: String, environment: inout [String: String],
        cacheID: String? = nil, supportsShaderCache: Bool = false, disabled: Bool = false,
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) {
        if disabled {
            disableCaches(in: &environment)
            return
        }
        let identity = ProgramSettings.identity(for: executable, bottle: bottle)
        let scope = ProgramRunLogStore.stableKey(for: identity)
        let manager = FileManager.default
        if supportsShaderCache, let cacheID,
           environment["DXVK_SHADER_CACHE_PATH"] == nil, inherited["DXVK_SHADER_CACHE_PATH"] == nil,
           (environment["DXVK_SHADER_CACHE"] ?? inherited["DXVK_SHADER_CACHE"]) != "0" {
            let shaders = bottle.appending(path: "drive_c/.macbottle/DXVKShaders")
                .appending(path: ProgramRunLogStore.stableKey(for: engineBuild))
                .appending(path: scope).appending(path: cacheID)
            if (try? manager.createDirectory(at: shaders, withIntermediateDirectories: true)) != nil {
                environment["DXVK_SHADER_CACHE_PATH"] = WinePath.windowsPath(for: shaders, inBottle: bottle)
            }
        }
        guard environment["DXVK_STATE_CACHE_PATH"] == nil, inherited["DXVK_STATE_CACHE_PATH"] == nil,
              (environment["DXVK_STATE_CACHE"] ?? inherited["DXVK_STATE_CACHE"]) != "0" else { return }
        let root = bottle.appending(path: "drive_c/.macbottle/DXVKState")
            .appending(path: ProgramRunLogStore.stableKey(for: engineBuild))
        let previousRoot = root.appending(path: scope)
        let directory = cacheID.map { previousRoot.appending(path: $0) } ?? previousRoot
        let legacy = root.appending(path: ProgramRunLogStore.programKey(for: executable))
        do {
            let firstBuild = cacheID != nil && !manager.fileExists(atPath: directory.path)
                && (try? manager.contentsOfDirectory(atPath: previousRoot.path).contains { $0.count == 64 }) != true
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            for suffix in ["dxvk-cache", "dxvk-cache-base"] where cacheID == nil || firstBuild {
                let adjacent = executable.deletingPathExtension().appendingPathExtension(suffix)
                let previous = legacy.appending(path: adjacent.lastPathComponent)
                let stored = previousRoot.appending(path: adjacent.lastPathComponent)
                let prior = manager.fileExists(atPath: previous.path) ? previous : adjacent
                let old = manager.fileExists(atPath: stored.path) ? stored : prior
                let cache = directory.appending(path: old.lastPathComponent)
                guard manager.fileExists(atPath: old.path), !manager.fileExists(atPath: cache.path) else { continue }
                let temporary = directory.appending(path: UUID().uuidString)
                defer { try? manager.removeItem(at: temporary) }
                try manager.copyItem(at: old, to: temporary)
                do {
                    try manager.moveItem(at: temporary, to: cache)
                } catch CocoaError.fileWriteFileExists { }
            }
            environment["DXVK_STATE_CACHE_PATH"] = WinePath.windowsPath(for: directory, inBottle: bottle)
        } catch {
            Logger.wineKit.info("DXVK state cache uses the engine default: \(error.localizedDescription)")
        }
    }

    public static func remove(executable: URL, root: URL? = nil) {
        let directory = root ?? defaultRoot()
        let manager = FileManager.default
        let variants = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let frameDirectories = variants.filter { variant in
            let name = variant.lastPathComponent
            guard name.hasSuffix("fps"), let limit = Int(name.dropLast(3)) else { return false }
            return (1...360).contains(limit)
        }
        let profiles = ([directory] + frameDirectories).flatMap { parent in
            [parent] + [false, true].map { parent.appending(path: compilationDirectory($0)) }
        }
        for profile in profiles {
            let queues = (0...3).map { profile.appending(path: "queue-\($0)") }
            for path in [profile] + queues {
                try? manager.removeItem(at: configurationURL(for: executable, root: path))
            }
        }
    }

    private static func compilationDirectory(_ asynchronous: Bool) -> String {
        asynchronous ? "shaders-async" : "shaders-sync"
    }

    static func upsertLine(in text: String, key: String, line: String) -> String {
        // A '#' comment (DXVK's shipped defaults) is not a setting:
        // upsert replaces the live line and strips the commented
        // sibling so the file states one truth per key.
        let escaped = NSRegularExpression.escapedPattern(for: key)
        guard let liveRegex = try? NSRegularExpression(
            pattern: "^(\(escaped))\\s*=.*$",
            options: .anchorsMatchLines
        ), let commentRegex = try? NSRegularExpression(
            pattern: "^#\\s*\(escaped)\\s*=.*$",
            options: .anchorsMatchLines
        ) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var result = text
        if let match = liveRegex.firstMatch(in: result, options: [], range: range),
           let matchRange = Range(match.range, in: result) {
            result.replaceSubrange(matchRange, with: line)
        } else {
            if !result.isEmpty, !result.hasSuffix("\n") {
                result += "\n"
            }
            result += line + "\n"
        }
        let postRange = NSRange(result.startIndex..<result.endIndex, in: result)
        if let commentMatch = commentRegex.firstMatch(in: result, options: [], range: postRange),
           let commentLine = Range(commentMatch.range, in: result) {
            result.removeSubrange(commentLine)
        }
        return result
    }
}
