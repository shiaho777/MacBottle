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
import Darwin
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
                                      componentID: String? = nil, environment: inout [String: String]) throws {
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
        guard environment["DXVK_SHADER_CACHE_PATH"] == nil, environment["DXVK_SHADER_CACHE"] != "0" else {
            return
        }
        let driver = environment[KosmicKrispDriver.key].map { "KosmicKrisp-" + $0 }
        let variant = componentID.map { RuntimeSnapshot.digest([$0, driver ?? "", String(asynchronous)]) } ?? driver
        let key = RuntimeSnapshot.trialCacheID(executable, variant: variant)
        let folder = prefix.appending(path: "drive_c/.macbottle/DXVKShaders").appending(path: key)
        try RuntimeCacheManager.prepare(folder, prefix: prefix, executable: executable)
        environment["DXVK_SHADER_CACHE_PATH"] = WinePath.windowsPath(for: folder, inBottle: prefix)
    }

    private static func disableCaches(in environment: inout [String: String]) {
        environment["DXVK_STATE_CACHE"] = "0"
        environment["DXVK_SHADER_CACHE"] = "0"
        environment["DXVK_PIPELINE_REPLAY"] = "0"
    }

    static func configureDXMT(prefix: URL, executable: URL, snapshot: RuntimeSnapshot?,
                              environment: inout [String: String], inherited: [String: String]) {
        guard let snapshot, snapshot.shaderCache, snapshot.gameBuild != nil,
              environment["DXMT_SHADER_CACHE_PATH"] == nil, inherited["DXMT_SHADER_CACHE_PATH"] == nil,
              (environment["DXMT_SHADER_CACHE"] ?? inherited["DXMT_SHADER_CACHE"]) != "0" else { return }
        let folder = prefix.appending(path: "drive_c/.macbottle/DXMT").appending(path: snapshot.cacheID)
        if (try? RuntimeCacheManager.prepare(folder, prefix: prefix, executable: executable)) != nil {
            environment["DXMT_SHADER_CACHE_PATH"] = folder.path
        }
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
            if (try? RuntimeCacheManager.prepare(shaders, prefix: bottle, executable: executable)) != nil {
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
            let imported = previousRoot.appending(path: ".macbottle-imported")
            let firstBuild = cacheID != nil && !manager.fileExists(atPath: directory.path)
                && !manager.fileExists(atPath: imported.path)
                && (try? manager.contentsOfDirectory(atPath: previousRoot.path).contains { $0.count == 64 }) != true
            if cacheID == nil {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            } else {
                try RuntimeCacheManager.prepare(directory, prefix: bottle, executable: executable)
            }
            for suffix in ["dxvk-cache", "dxvk-cache-base"] where cacheID == nil || firstBuild {
                let adjacent = executable.deletingPathExtension().appendingPathExtension(suffix)
                let previous = legacy.appending(path: adjacent.lastPathComponent)
                let stored = previousRoot.appending(path: adjacent.lastPathComponent)
                let prior = manager.fileExists(atPath: previous.path) ? previous : adjacent
                let old = manager.fileExists(atPath: stored.path) ? stored : prior
                let cache = directory.appending(path: old.lastPathComponent)
                guard let info = try? old.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink == false,
                      !manager.fileExists(atPath: cache.path) else { continue }
                let temporary = directory.appending(path: UUID().uuidString)
                defer { try? manager.removeItem(at: temporary) }
                try manager.copyItem(at: old, to: temporary)
                do {
                    try manager.moveItem(at: temporary, to: cache)
                } catch CocoaError.fileWriteFileExists { }
            }
            if firstBuild { try? Data().write(to: imported, options: .withoutOverwriting) }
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

public struct RuntimeCacheReport: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case managed, disabled, external, engine, requested
    }

    public let name: String
    public let mode: Mode
    public let beforeBytes: Int?
    public let afterBytes: Int?
    public var readAheadBytes: Int?
}

struct RuntimeCacheAudit: Sendable {
    private struct Entry: Sendable {
        let name: String
        let mode: RuntimeCacheReport.Mode
        let folder: URL?
        let suffix: String
        let before: Int?
        var readAhead: Int?
    }

    private var entries = [Entry]()
    private let prefix: URL

    static func d3dMetalCache(for program: URL) -> URL? {
        let name = program.lastPathComponent
        guard name.lowercased().hasSuffix(".exe") else { return nil }
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, &path, path.count)
        guard length > 1, length <= path.count else { return nil }
        let bytes = path.prefix(length - 1).map { UInt8(bitPattern: $0) }
        guard let directory = String(bytes: bytes, encoding: .utf8) else { return nil }
        return URL(filePath: directory).resolvingSymlinksInPath()
            .appending(path: "d3dm").appending(component: name).appending(path: "shaders.cache")
    }

    static func prefetchD3DMetal(_ folder: URL, limit: Int = 16 * 1024 * 1024) -> Int {
        guard limit > 0, folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path else { return 0 }
        let deadline = ContinuousClock.now + .milliseconds(8)
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles]) else { return 0 }
        let names = ["pipeline_cache.bin", "bytecode_cache.bin", "stage_cache.bin", "functions.data", "libraries.data"]
        var candidates = [URL]()
        for case let file as URL in files.prefix(128) {
            if ContinuousClock.now >= deadline { break }
            if files.level == 2 {
                files.skipDescendants()
                if names.contains(file.lastPathComponent) { candidates.append(file) }
            }
        }
        var total = 0
        for name in names {
            for file in candidates where file.lastPathComponent == name {
                guard total < limit, ContinuousClock.now < deadline else { return total }
                let descriptor = open(CacheReceipt.physicalPath(file),
                                      O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
                guard descriptor >= 0 else { continue }
                defer { close(descriptor) }
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_size > 0 else { continue }
                let bytes = min(Int(info.st_size), limit - total, 8 * 1024 * 1024)
                var advice = radvisory(ra_offset: 0, ra_count: Int32(bytes))
                if fcntl(descriptor, F_RDADVISE, &advice) == 0 { total += bytes }
            }
        }
        return total
    }

    init(prefix: URL, runtime: LaunchRuntime, environment env: [String: String], d3dMetalCache: URL? = nil,
         bottle: Bottle? = nil) {
        self.prefix = prefix
        guard let snapshot = runtime.snapshot else { return }
        let route = snapshot.route
        if route.translator == .fex {
            if env["FEX_DISKCACHE"] == "1", let path = env["FEX_DISKCACHEPATH"] {
                add("FEX", prefix, path, suffix: ".foz", disabled: false)
            } else {
                engine("FEX", flag: env["FEX_DISKCACHE"])
            }
        }
        switch route.graphics {
        case .d3dmetal where runtime.metalSharp != nil:
            engine("D3DMetal", flag: env["METALSHARP_PIPELINE_CACHE"])
        case .d3dmetal, .engineDefault:
            if runtime.engineID == WineEngineCatalog.d3dMetalIdentifier, let folder = d3dMetalCache {
                for kind in ["pipeline", "bytecode"] {
                    let suffix = kind + "_cache.bin"
                    var info = stat()
                    let missing = lstat(folder.path, &info) != 0 && errno == ENOENT
                    let before = missing ? 0 : Self.bytes(folder, suffix: suffix)
                    entries.append(Entry(name: "D3DMetal " + kind + " (shared)", mode: .engine,
                                         folder: folder, suffix: suffix, before: before))
                }
            } else if route.graphics == .d3dmetal {
                engine("D3DMetal", flag: nil)
            }
        case .dxmt:
            add("DXMT", prefix, env["DXMT_SHADER_CACHE_PATH"], suffix: "",
                disabled: env["DXMT_SHADER_CACHE"] == "0")
        case .mullion:
            let folder = env["MULLION_SHADER_CACHE_PATH"] ?? env["MULLION_CACHE_ROOT"]
            add("Mullion", prefix, folder, suffix: "",
                disabled: env["MULLION_SHADER_CACHE"] == "0")
        case .dxvk:
            add("DXVK State", prefix, env["DXVK_STATE_CACHE_PATH"], suffix: ".dxvk-cache",
                disabled: env["DXVK_STATE_CACHE"] == "0")
            if snapshot.shaderCache || runtime.metalSharp != nil {
                let path = env["DXVK_SHADER_CACHE_PATH"]
                add("DXVK Shaders", prefix, path, suffix: ".dxvk.bin",
                    disabled: env["DXVK_SHADER_CACHE"] == "0")
                add("DXVK Replay", prefix, path, suffix: ".dxvk.replay",
                    disabled: env["DXVK_PIPELINE_REPLAY"] == "0")
            }
        default: break
        }
        if let bottle, UserDefaults.standard.bool(forKey: RuntimeCacheManager.readAheadKey(for: bottle)) {
            prefetch(prefix: prefix)
        }
    }

    private mutating func prefetch(prefix: URL) {
        let deadline = ContinuousClock.now + .milliseconds(8)
        var budget = 16 * 1_024 * 1_024
        for index in entries.indices {
            let entry = entries[index]
            guard entry.mode == .managed, let folder = entry.folder, (entry.before ?? 0) > 0,
                  budget > 0, ContinuousClock.now < deadline else { continue }
            let requested = Self.request(folder, prefix: prefix, suffix: entry.suffix, limit: budget,
                                         deadline: deadline)
            entries[index].readAhead = requested
            budget -= requested
        }
    }

    private static func request(_ folder: URL, prefix: URL, suffix: String, limit: Int,
                                deadline: ContinuousClock.Instant) -> Int {
        let root = prefix.appending(path: "drive_c/.macbottle")
        let parts = Array(folder.pathComponents.dropFirst(root.pathComponents.count))
        let index = CacheReceipt.directory(prefix).appending(path: CacheReceipt.filename(parts))
        guard let receipt = CacheReceipt.read(index), receipt.parts == parts, receipt.matches(folder),
              let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles]) else { return 0 }
        var total = 0
        for case let file as URL in files.prefix(128) {
            if total >= limit || ContinuousClock.now >= deadline { break }
            if files.level >= 2 { files.skipDescendants() }
            guard suffix.isEmpty || file.lastPathComponent.hasSuffix(suffix) else { continue }
            let descriptor = open(CacheReceipt.physicalPath(file),
                                      O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1, info.st_size > 0 else { continue }
            let amount = min(Int(info.st_size), limit - total, 4 * 1_024 * 1_024)
            var advice = radvisory(ra_offset: 0, ra_count: Int32(amount))
            if fcntl(descriptor, F_RDADVISE, &advice) == 0 { total += amount }
        }
        return total
    }

    private mutating func engine(_ name: String, flag: String?) {
        let mode: RuntimeCacheReport.Mode
        switch flag {
        case "0": mode = .disabled
        case "1", "full", "hack": mode = .requested
        default: mode = .engine
        }
        entries.append(Entry(name: name, mode: mode, folder: nil, suffix: "", before: nil))
    }

    private mutating func add(_ name: String, _ prefix: URL, _ path: String?,
                              suffix: String, disabled: Bool) {
        if disabled || path == nil {
            engine(name, flag: disabled ? "0" : nil)
            return
        }
        let folder: String
        switch suffix {
        case "": folder = name == "DXMT" ? "DXMT" : "Mullion"
        case ".foz": folder = "FEX"
        case ".dxvk-cache": folder = "DXVKState"
        default: folder = "DXVKShaders"
        }
        let root = prefix.appending(path: "drive_c/.macbottle/\(folder)")
        let native = folder == "Mullion" || folder == "DXMT"
        let base = native ? root.path + "/" : WinePath.windowsPath(for: root, inBottle: prefix) + "\\"
        let value = path ?? ""
        let parts = value.dropFirst(base.count).split(separator: native ? "/" : "\\")
        guard value.hasPrefix(base), (1...3).contains(parts.count),
              parts.allSatisfy({ [20, 64].contains($0.count) && $0.allSatisfy(\.isHexDigit) }) else {
            entries.append(Entry(name: name, mode: .external, folder: nil, suffix: suffix, before: nil))
            return
        }
        let url = parts.reduce(root) { $0.appending(path: String($1)) }
        entries.append(Entry(name: name, mode: .managed, folder: url, suffix: suffix,
                             before: Self.bytes(url, suffix: suffix)))
    }

    fileprivate static func bytes(_ folder: URL, suffix: String, thorough: Bool = false) -> Int? {
        guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        var failed = false
        guard let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in failed = true; return false }
        ) else { return nil }
        var total = 0
        let deadline = ContinuousClock.now + .milliseconds(25)
        for (index, item) in files.enumerated() {
            if index.isMultiple(of: 64), Task.isCancelled || (!thorough && ContinuousClock.now > deadline) {
                return nil
            }
            guard index < (thorough ? 250_000 : 4_096), let url = item as? URL else { return nil }
            guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink == false else { return nil }
            if info.isDirectory == true { continue }
            if suffix.hasPrefix(".") {
                guard url.lastPathComponent.hasSuffix(suffix) else { continue }
            } else if !suffix.isEmpty && url.lastPathComponent != suffix {
                continue
            }
            guard info.isRegularFile == true, let size = info.fileSize, size <= Int.max - total else { return nil }
            total += size
        }
        return failed ? nil : total
    }

    func finish() -> [RuntimeCacheReport]? {
        guard !entries.isEmpty else { return nil }
        for folder in Set(entries.filter { $0.mode == .managed }.compactMap(\.folder)) {
            CacheReceipt.touch(folder, prefix: prefix)
        }
        let reports = entries.compactMap { entry -> RuntimeCacheReport? in
            let after = entry.folder.flatMap { Self.bytes($0, suffix: entry.suffix) }
            if entry.mode == .engine, entry.folder != nil, (after ?? 0) == 0 { return nil }
            return RuntimeCacheReport(name: entry.name, mode: entry.mode, beforeBytes: entry.before,
                                      afterBytes: after, readAheadBytes: entry.readAhead)
        }
        return reports.isEmpty ? nil : reports
    }
}

extension DXVKGameConf {
    static func scopeSteam(game: URL, prefix: URL, runtime: LaunchRuntime,
                           environment: inout [String: String]) throws -> SteamDXVKRule? {
        guard runtime.renderer == .dxvk, let snapshot = runtime.snapshot, let queue = snapshot.frameQueue,
              environment["DXVK_CONFIG_FILE"] == nil, environment["DXVK_CONFIG"] == nil else { return nil }
        let name = game.lastPathComponent
        guard !name.isEmpty, !name.contains("["), !name.contains("]"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var posture = Posture.responsive(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
        if environment["DXVK_FRAME_RATE"] == nil {
            posture.frameLimit = snapshot.frameLimit.flatMap { (1...360).contains($0) ? $0 : nil }
        }
        posture.asynchronousCompilation = snapshot.dxvkAsync
        posture.maxFrameLatency = normalizedFrameQueueLimit(queue)
        let folder = prefix.appending(path: "drive_c/.macbottle/DXVKSteam")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rule = try SteamDXVKRule(folder: folder, name: name, options: lines(for: posture))
        environment["DXVK_CONFIG_FILE"] = WinePath.windowsPath(for: rule.file, inBottle: prefix)
        return rule
    }
}

struct SteamDXVKRule {
    let name: String
    let file: URL
    private let lease: FileHandle

    init(folder: URL, name: String, options: [String]) throws {
        self.name = name
        file = folder.appending(path: "games.conf")
        let key = RuntimeSnapshot.digest(name.lowercased())
        lease = try Self.lock(folder.appending(path: key + ".lock"), mode: LOCK_EX | LOCK_NB)
        try update(options)
    }

    private static func lock(_ url: URL, mode: Int32) throws -> FileHandle {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, flock(descriptor, mode) == 0 else {
            throw POSIXError(.EBUSY)
        }
        return handle
    }

    private func update(_ options: [String]) throws {
        let gate = try Self.lock(file.appendingPathExtension("lock"), mode: LOCK_EX)
        defer { try? gate.close() }
        var lines = [String]()
        var keep = false
        if FileManager.default.fileExists(atPath: file.path) {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size < 1_048_576 else { throw CocoaError(.fileReadCorruptFile) }
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                if line.first == "[" {
                    keep = line.lowercased() != "[\(name.lowercased())]"
                }
                if keep { lines.append(String(line)) }
            }
        }
        if !options.isEmpty { lines += ["[" + name + "]"] + options }
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    func release() {
        try? update([])
        try? lease.close()
    }
}

public enum CachePhase: String, Codable, Hashable, Sendable {
    case populated, empty, unknown, disabled, external

    var priority: Int {
        switch self {
        case .populated: 0
        case .empty: 1
        case .unknown: 2
        case .disabled: 3
        case .external: 4
        }
    }
}

public extension ProgramRunRecord {
    var requestedReadAhead: Bool {
        caches?.contains(where: { ($0.readAheadBytes ?? 0) > 0 }) == true
    }

    var cachePhase: CachePhase {
        guard let caches, !caches.isEmpty else { return .unknown }
        if caches.contains(where: { $0.mode == .external }) { return .external }
        let active = caches.filter { $0.mode != .disabled }
        guard !active.isEmpty else { return .disabled }
        guard active.allSatisfy({ $0.beforeBytes != nil }) else { return .unknown }
        return active.contains { ($0.beforeBytes ?? 0) > 0 } ? .populated : .empty
    }

    var hasComparableBackend: Bool {
        guard let route = runtime?.snapshot?.route, hasEngineEvidence else { return false }
        if route.api == nil && observation?.graphics == nil { return true }
        guard let observed = observation?.graphics else { return false }
        return observed == route.graphics || route.graphics == .engineDefault
    }
}

private struct CacheReceipt: Codable, Equatable, Sendable {
    let parts: [String]
    let game: String
    let device: dev_t
    let inode: ino_t
    let created: Int
    let nanoseconds: Int
    var lastUsed: Date
    var pinned = false

    static func directory(_ prefix: URL) -> URL {
        URL.applicationSupportDirectory.appending(path: Bundle.macBottleBundleIdentifier)
            .appending(path: "RuntimeCacheIndex")
            .appending(path: RuntimeSnapshot.digest(prefix.standardizedFileURL.path))
    }

    static func folder(_ parts: [String], in prefix: URL) -> URL? {
        guard let kind = parts.first, ["FEX", "DXMT", "DXVKState", "DXVKShaders", "Mullion"].contains(kind),
              parts.count == 2 || parts.count == 4, parts.last?.count == 64,
              parts.dropFirst().dropLast().allSatisfy({ $0.count == 20 }),
              parts.dropFirst().allSatisfy({ $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return parts.reduce(prefix.appending(path: "drive_c/.macbottle")) { $0.appending(component: $1) }
    }

    static func physicalPath(_ url: URL) -> String {
        let path = url.path
        return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
    }

    static func identity(_ folder: URL) -> stat? {
        let descriptor = open(CacheReceipt.physicalPath(folder), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        return info
    }

    func matches(_ folder: URL) -> Bool {
        guard let info = Self.identity(folder) else { return false }
        return info.st_dev == device && info.st_ino == inode && info.st_birthtimespec.tv_sec == created
            && info.st_birthtimespec.tv_nsec == nanoseconds
    }

    static func touch(_ folder: URL, prefix: URL) {
        let root = prefix.appending(path: "drive_c/.macbottle")
        let parts = Array(folder.pathComponents.dropFirst(root.pathComponents.count))
        let index = directory(prefix).appending(path: filename(parts))
        guard var record = read(index), record.parts == parts, record.matches(folder) else { return }
        record.lastUsed = Date()
        try? record.save(in: prefix)
    }

    static func read(_ url: URL) -> Self? {
        let descriptor = open(CacheReceipt.physicalPath(url),
                              O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 8_192,
              let data = try? file.read(upToCount: 8_192) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(in prefix: URL) throws {
        let directory = Self.directory(prefix)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard Self.identity(directory) != nil else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(self).write(to: directory.appending(path: Self.filename(parts)), options: .atomic)
    }

    static func filename(_ parts: [String]) -> String { RuntimeSnapshot.digest(parts) + ".json" }
}

public struct RuntimeCacheFolder: Identifiable, Sendable {
    public let id: String
    public let bytes: Int
    public let trial: Bool
    public var kind: String { receipt.parts.first ?? "" }
    public var generation: String { String((receipt.parts.last ?? "").prefix(10)) }
    public var game: String { receipt.game }
    public var lastUsed: Date { receipt.lastUsed }
    public var pinned: Bool { receipt.pinned }
    fileprivate let prefix: URL
    fileprivate let receipt: CacheReceipt
}

public actor RuntimeCacheManager {
    public static let shared = RuntimeCacheManager()
    private var pending = Set<String>()

    public static func readAheadKey(for bottle: Bottle) -> String {
        "runtimeCacheReadAhead." + ProgramRunLogStore.bottleKey(for: bottle)
    }

    public static func limitKey(for bottle: Bottle) -> String {
        "runtimeCacheLimitGiB." + ProgramRunLogStore.bottleKey(for: bottle)
    }

    static func prepare(_ folder: URL, prefix: URL, executable: URL) throws {
        let base = prefix.appending(path: "drive_c/.macbottle").standardizedFileURL
        let parts = Array(folder.standardizedFileURL.pathComponents.dropFirst(base.pathComponents.count))
        guard folder.standardizedFileURL.path.hasPrefix(base.path + "/"),
              let last = parts.last, !last.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        let created = try createDirectory(parts, in: prefix)
        guard CacheReceipt.folder(parts, in: prefix)?.path == folder.path,
              let info = CacheReceipt.identity(folder) else { return }
        if created {
            let receipt = CacheReceipt(parts: parts, game: executable.lastPathComponent,
                                       device: info.st_dev, inode: info.st_ino,
                                       created: info.st_birthtimespec.tv_sec,
                                       nanoseconds: info.st_birthtimespec.tv_nsec, lastUsed: Date())
            try? receipt.save(in: prefix)
        } else {
            CacheReceipt.touch(folder, prefix: prefix)
        }
    }

    private static func createDirectory(_ parts: [String], in prefix: URL) throws -> Bool {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        var parent = open(CacheReceipt.physicalPath(prefix), flags)
        guard parent >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(parent) }
        var created = false
        for part in ["drive_c", ".macbottle"] + parts {
            guard part != ".", part != "..", !part.isEmpty, !part.contains("/") else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            created = mkdirat(parent, part, 0o700) == 0
            guard created || errno == EEXIST else { throw CocoaError(.fileWriteNoPermission) }
            let child = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            close(parent)
            parent = child
        }
        return created
    }

    private func prefixes(for bottle: Bottle) -> [URL] {
        let trials = URL.applicationSupportDirectory.appending(path: Bundle.macBottleBundleIdentifier)
            .appending(path: "FEXTrials")
        let name = ProgramRunLogStore.bottleKey(for: bottle) + "-"
        let children = (try? FileManager.default.contentsOfDirectory(at: trials, includingPropertiesForKeys: nil)) ?? []
        return [bottle.url] + children.compactMap { workspace in
            guard workspace.lastPathComponent.hasPrefix(name),
                  CacheReceipt.identity(workspace) != nil else { return nil }
            return workspace.appending(path: "prefix")
        }
    }

    public func inventory(for bottle: Bottle) -> [RuntimeCacheFolder] {
        var entries = [RuntimeCacheFolder]()
        for prefix in prefixes(for: bottle) {
            let index = CacheReceipt.directory(prefix)
            guard CacheReceipt.identity(index) != nil, let files = try? FileManager.default.contentsOfDirectory(
                at: index, includingPropertiesForKeys: nil
            ) else { continue }
            for file in files where file.pathExtension == "json" {
                if Task.isCancelled { return [] }
                guard let record = CacheReceipt.read(file),
                      CacheReceipt.filename(record.parts) == file.lastPathComponent,
                      let folder = CacheReceipt.folder(record.parts, in: prefix), record.matches(folder),
                      let bytes = RuntimeCacheAudit.bytes(folder, suffix: "", thorough: true) else { continue }
                entries.append(RuntimeCacheFolder(id: RuntimeSnapshot.digest(folder.path), bytes: bytes,
                                                  trial: prefix.path != bottle.url.path,
                                                  prefix: prefix, receipt: record))
            }
        }
        return entries.sorted { $0.lastUsed > $1.lastUsed }
    }

    private func lockTrial(_ prefix: URL) throws -> FileHandle {
        let marker = prefix.deletingLastPathComponent().appending(path: ".macbottle-fex-trial.json")
        let descriptor = open(CacheReceipt.physicalPath(marker),
                              O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(.EBUSY) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0, !BottleForceStop.inUse(prefix: prefix) else {
            throw POSIXError(.EBUSY)
        }
        return handle
    }

    private func change(_ entry: RuntimeCacheFolder, bottle: Bottle, pinned: Bool?) throws {
        guard prefixes(for: bottle).contains(where: { $0.path == entry.prefix.path }),
              !BottleForceStop.inUse(bottle) else { throw POSIXError(.EBUSY) }
        let lease = try RendererDeployment(prefix: bottle.url).recoveryLease(exclusive: true)
        defer { try? lease.close() }
        let trial = entry.trial ? try lockTrial(entry.prefix) : nil
        defer { try? trial?.close() }
        let file = CacheReceipt.directory(entry.prefix).appending(path: CacheReceipt.filename(entry.receipt.parts))
        guard var current = CacheReceipt.read(file), current == entry.receipt,
              let folder = CacheReceipt.folder(current.parts, in: entry.prefix), current.matches(folder) else {
            throw CocoaError(.fileReadUnknown)
        }
        if let pinned {
            current.pinned = pinned
            try current.save(in: entry.prefix)
            return
        }
        guard !current.pinned, RuntimeCacheAudit.bytes(folder, suffix: "", thorough: true) == entry.bytes,
              current.matches(folder) else { throw POSIXError(.EBUSY) }
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.removeItem(at: file)
    }

    public func setPinned(_ pinned: Bool, entry: RuntimeCacheFolder, for bottle: Bottle) throws {
        try change(entry, bottle: bottle, pinned: pinned)
    }

    public func remove(_ entry: RuntimeCacheFolder, for bottle: Bottle) throws {
        try change(entry, bottle: bottle, pinned: nil)
    }

    func trim(_ bottle: Bottle, key: String, now: Date = Date()) throws {
        guard UserDefaults.standard.integer(forKey: key) > 0 else { return }
        let rows = inventory(for: bottle)
        var size = rows.reduce(0.0) { $0 + Double($1.bytes) }
        let cutoff = now.addingTimeInterval(-86_400)
        for row in rows.reversed() where !row.pinned && row.lastUsed < cutoff {
            let limit = UserDefaults.standard.integer(forKey: key)
            guard limit > 0, size > Double(limit) * 1_073_741_824 else { break }
            try remove(row, for: bottle)
            size -= Double(row.bytes)
        }
    }

    static func schedule(for bottle: Bottle) {
        let key = limitKey(for: bottle)
        guard UserDefaults.standard.integer(forKey: key) > 0 else { return }
        Task(priority: .utility) { await shared.afterExit(bottle, key: key) }
    }

    private func afterExit(_ bottle: Bottle, key: String) async {
        guard pending.insert(key).inserted else { return }
        defer { pending.remove(key) }
        for delay in [8, 45] {
            do {
                try await Task.sleep(for: .seconds(delay))
                try trim(bottle, key: key)
                return
            } catch is CancellationError { return } catch { continue }
        }
    }
}
