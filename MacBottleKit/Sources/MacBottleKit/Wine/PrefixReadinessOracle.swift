//
//  PrefixReadinessOracle.swift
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
import Darwin
import os.log

/// Predicts, from cheap on-disk evidence, whether a Wine prefix is
/// boot-complete — without spawning `wineboot` (10–15 s) or any wine
/// process at all.
///
/// The oracle is the heart of the ZeroPath launch path. Wine itself
/// answers "is this prefix updated?" by comparing the mtime of
/// `.update-timestamp` against the installed wine build, then running a
/// full `wineboot -u` when in doubt. All of that is serialized behind a
/// wineserver round-trip the user waits on. The oracle instead reads a
/// constant-size tuple of prefix state —
/// `.update-timestamp` mtime/size, `system.reg` mtime,
/// `drive_c/windows/explorer.exe` mtime/size — and compares it to a
/// fingerprint captured immediately after a *confirmed* successful
/// boot. A matching fingerprint is proof by construction that the
/// prefix is in the exact state wineboot leaves behind, so the entire
/// boot-check phase is skippable.
public struct PrefixFingerprint: Codable, Sendable, Equatable {
    public var updateTimestampMTime: Date
    public var updateTimestampSize: Int
    public var systemRegMTime: Date
    public var explorerMTime: Date
    public var explorerSize: Int

    init(
        updateTimestampMTime: Date,
        updateTimestampSize: Int,
        systemRegMTime: Date,
        explorerMTime: Date,
        explorerSize: Int
    ) {
        self.updateTimestampMTime = updateTimestampMTime
        self.updateTimestampSize = updateTimestampSize
        self.systemRegMTime = systemRegMTime
        self.explorerMTime = explorerMTime
        self.explorerSize = explorerSize
    }

    /// Fingerprint reduced to the boot-state witness tuple (registry
    /// mtime excluded — game runs mutate registry files freely).
    var bootWitness: PrefixFingerprint {
        PrefixFingerprint(
            updateTimestampMTime: updateTimestampMTime,
            updateTimestampSize: updateTimestampSize,
            systemRegMTime: .distantPast,
            explorerMTime: explorerMTime,
            explorerSize: explorerSize
        )
    }
}

public struct PrefixReadinessVerdict: Sendable, Equatable {
    /// True when the fingerprint match proves the prefix is
    /// boot-complete; the launch skips wineboot entirely.
    public let isReady: Bool

    /// Why the verdict was reached — for logs and telemetry.
    public let reason: String

    /// The fingerprint observed right now, to be persisted after the
    /// launch confirms the prefix worked.
    public let observed: PrefixFingerprint?
}

public struct PrefixBaseline: Sendable, Equatable {
    public let fingerprint: PrefixFingerprint
    public let engineBuildID: String

    public init(fingerprint: PrefixFingerprint, engineBuildID: String) {
        self.fingerprint = fingerprint
        self.engineBuildID = engineBuildID
    }
}

public enum PrefixReadinessOracle {
    static let explorerRelativePath = "drive_c/windows/explorer.exe"

    // MARK: - Observation

    public static func observe(bottleURL: URL) -> PrefixFingerprint? {
        let fileManager = FileManager.default
        let timestampURL = bottleURL.appending(path: ".update-timestamp")
        let systemRegURL = bottleURL.appending(path: "system.reg")
        let explorerURL = bottleURL.appending(path: explorerRelativePath)

        guard let timestampAttrs = attrs(of: timestampURL, fm: fileManager),
              let explorerAttrs = attrs(of: explorerURL, fm: fileManager) else {
            return nil
        }
        let systemRegAttrs = attrs(of: systemRegURL, fm: fileManager)

        return PrefixFingerprint(
            updateTimestampMTime: timestampAttrs.modification,
            updateTimestampSize: timestampAttrs.size,
            systemRegMTime: systemRegAttrs?.modification ?? .distantPast,
            explorerMTime: explorerAttrs.modification,
            explorerSize: explorerAttrs.size
        )
    }

    private static func attrs(of url: URL, fm fileManager: FileManager) -> (modification: Date, size: Int)? {
        guard let raw = try? fileManager.attributesOfItem(atPath: url.path(percentEncoded: false)),
              let date = raw[.modificationDate] as? Date,
              let size = (raw[.size] as? NSNumber)?.intValue else {
            return nil
        }
        return (date, size)
    }

    // MARK: - Verdict

    /// Decide whether the launch can skip prefix boot-checking.
    ///
    /// - Parameters:
    ///   - bottleURL: prefix root.
    ///   - saved: fingerprint recorded the last time this prefix was
    ///     confirmed ready, against the wine build in use at that time.
    ///   - engineBuildID: opaque identity of the wine build about to run;
    ///     a different build invalidates the prediction (new wine ⇒ new
    ///     prefix upgrade work).
    public static func verdict(
        bottleURL: URL,
        saved: PrefixBaseline?,
        engineBuildID: String
    ) -> PrefixReadinessVerdict {
        guard let observed = observe(bottleURL: bottleURL) else {
            return PrefixReadinessVerdict(isReady: false, reason: "no-evidence", observed: nil)
        }
        guard let saved, saved.engineBuildID == engineBuildID else {
            return PrefixReadinessVerdict(
                isReady: false,
                reason: saved == nil ? "no-baseline" : "engine-changed",
                observed: observed
            )
        }
        // Registry files are mutated by every game run (wine flushes
        // its in-memory hive on shutdown), but their content does not
        // change boot state: wineboot rewrites .update-timestamp
        // whenever it changes prefix structure, so .update-timestamp is
        // the boot-state witness. systemRegMTime is recorded for
        // telemetry only and excluded from the equality that matters.
        let ready = observed.bootWitness == saved.fingerprint.bootWitness
        return PrefixReadinessVerdict(
            isReady: ready,
            reason: ready ? "fingerprint-match" : "prefix-evolved",
            observed: observed
        )
    }

    /// The subset of the fingerprint that identifies boot state.
    static func bootWitness(of fingerprint: PrefixFingerprint) -> PrefixFingerprint {
        fingerprint.bootWitness
    }

    // MARK: - Persistence

    nonisolated static var baselineURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: Bundle.macBottleBundleIdentifier)
            .appending(path: "prefix-readiness.json")
    }

    struct Baseline: Codable, Sendable {
        var bottleKey: String
        var engineBuildID: String
        var fingerprint: PrefixFingerprint
        var updatedAt: Date?
    }

    /// One file holds every bottle's baseline. A single-slot file meant
    /// only the most recently launched bottle could ever take the
    /// ZeroPath; every other bottle paid the double launch forever.
    struct BaselineStore: Codable, Sendable {
        var schema: Int = 1
        var baselines: [String: Baseline] = [:]

        init(schema: Int = 1, baselines: [String: Baseline] = [:]) {
            self.schema = schema
            self.baselines = baselines
        }

        // swiftlint:disable:next nesting
        enum CodingKeys: String, CodingKey {
            case schema
            case baselines
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.schema = try container.decodeIfPresent(Int.self, forKey: .schema) ?? 1
            self.baselines = try container.decodeIfPresent([String: Baseline].self, forKey: .baselines) ?? [:]
        }
    }

    private static let baselineLock = NSLock()
    private static let maxBaselines = 128

    static func invalidate(bottleKey: String) {
        baselineLock.lock()
        defer { baselineLock.unlock() }
        var store = loadStoreLocked()
        guard store.baselines.removeValue(forKey: bottleKey) != nil else { return }
        try? JSONEncoder().encode(store).write(to: baselineURL, options: .atomic)
    }

    public static func saveBaseline(
        bottleKey: String,
        engineBuildID: String,
        fingerprint: PrefixFingerprint
    ) {
        let baseline = Baseline(
            bottleKey: bottleKey,
            engineBuildID: engineBuildID,
            fingerprint: fingerprint,
            updatedAt: Date()
        )
        baselineLock.lock()
        defer { baselineLock.unlock() }
        var store = loadStoreLocked()
        store.baselines[bottleKey] = baseline
        if store.baselines.count > maxBaselines {
            let keep = store.baselines
                .sorted { ($0.value.updatedAt ?? .distantPast) > ($1.value.updatedAt ?? .distantPast) }
                .prefix(maxBaselines)
            store.baselines = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? FileManager.default.createDirectory(
            at: baselineURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: baselineURL, options: .atomic)
    }

    public static func loadBaseline(bottleKey: String) -> PrefixBaseline? {
        baselineLock.lock()
        defer { baselineLock.unlock() }
        guard let baseline = loadStoreLocked().baselines[bottleKey] else { return nil }
        return PrefixBaseline(
            fingerprint: baseline.fingerprint,
            engineBuildID: baseline.engineBuildID
        )
    }

    private static func loadStoreLocked() -> BaselineStore {
        guard let data = try? Data(contentsOf: baselineURL) else {
            return BaselineStore()
        }
        if let store = try? JSONDecoder().decode(BaselineStore.self, from: data),
           !store.baselines.isEmpty {
            return store
        }
        // Migration from the v1 single-baseline file.
        if let legacy = try? JSONDecoder().decode(Baseline.self, from: data) {
            return BaselineStore(baselines: [legacy.bottleKey: legacy])
        }
        return BaselineStore()
    }

    public static func resetForTests() {
        baselineLock.lock()
        defer { baselineLock.unlock() }
        try? FileManager.default.removeItem(at: baselineURL)
    }
}

struct GamePrefixImage: Sendable {
    private struct Manifest: Codable {
        let identity: String
        let digest: String
    }

    let directory: URL
    let identity: String
    private var files: FileManager { .default }
    private static let entries = ["drive_c", ".update-timestamp", "user.reg", "system.reg", "userdef.reg"]
    private var image: URL { directory.appending(path: "prefix") }
    private var manifest: URL { directory.appending(path: "manifest.json") }

    init(directory: URL, identity: String) {
        self.directory = directory
        self.identity = identity
    }

    static func identity(engine: any WineEngine, version: WinVersion) -> String {
        let wine = engine.libraryRoot.appending(path: "Wine")
        let binaries = [engine.wineBinary, engine.wineserverBinary, wine.appending(path: "share/wine/wine.inf"),
                        wine.appending(path: "lib/wine/x86_64-windows/wineboot.exe"),
                        wine.appending(path: "lib/wine/x86_64-unix/ntdll.so")]
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let context = ["1", Wine.buildID(for: engine), version.rawValue, wine.resolvingSymlinksInPath().path,
                       system, Locale.current.identifier, Locale.preferredLanguages.joined(separator: ","),
                       NSUserName(), NSHomeDirectory()]
        return RuntimeSnapshot.digest(context + binaries.map { RuntimeSnapshot.moduleDigest($0) ?? "-" })
    }

    private func check(_ url: URL, directory: Bool) throws {
        let attrs = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isSymbolicLink != true, (directory ? attrs.isDirectory : attrs.isRegularFile) == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private func inventory(_ root: URL, clean: Bool) throws -> String {
        try check(root, directory: true)
        guard Set(try files.contentsOfDirectory(atPath: root.path)) == Set(Self.entries),
              let witness = PrefixReadinessOracle.observe(bottleURL: root),
              witness.explorerSize > 0, witness.updateTimestampSize > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var digests = [String: String]()
        var links = [URL]()
        var contents = [(String, URL)]()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        var readError: Error?
        guard let listing = files.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                             errorHandler: { _, error in readError = error; return false }) else {
            throw CocoaError(.fileReadUnknown)
        }
        for case let url as URL in listing {
            try Task.checkCancellation()
            let key = url.pathComponents.suffix(listing.level).joined(separator: "/")
            let attributes = try url.resourceValues(forKeys: keys)
            if attributes.isSymbolicLink == true {
                guard clean, key.hasPrefix("drive_c/users/") else { throw CocoaError(.fileReadCorruptFile) }
                listing.skipDescendants()
                links.append(url)
                digests[key] = "directory"
            } else if attributes.isDirectory == true {
                digests[key] = "directory"
            } else {
                guard attributes.isRegularFile == true else { throw CocoaError(.fileReadCorruptFile) }
                contents.append((key, url))
            }
        }
        if let readError { throw readError }
        for link in links {
            try files.removeItem(at: link)
            try files.createDirectory(at: link, withIntermediateDirectories: false)
        }
        let entries = contents
        let workers = min(4, max(1, entries.count))
        let hashes = LockedBox(digests)
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var local = [String: String]()
            for index in stride(from: worker, to: entries.count, by: workers) {
                let (name, file) = entries[index]
                guard !Task.isCancelled, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return }
                local[name] = Data(SHA256.hash(data: data)).base64EncodedString()
            }
            hashes.withLock { $0.merge(local) { original, _ in original } }
        }
        try Task.checkCancellation()
        let inventory = hashes.withLock { $0 }
        guard inventory.count == digests.count + entries.count else { throw CocoaError(.fileReadCorruptFile) }
        return RuntimeSnapshot.digest(inventory)
    }

    func seal(cleanPrefix: URL) throws {
        try files.createDirectory(at: image, withIntermediateDirectories: false)
        for name in Self.entries {
            let item = cleanPrefix.appending(component: name)
            try check(item, directory: name == "drive_c")
            try files.moveItem(at: item, to: image.appending(component: name))
        }
        try setMachineID(in: image, to: "00000000-0000-0000-0000-000000000000")
        let sealed = Manifest(identity: identity, digest: try inventory(image, clean: true))
        try JSONEncoder().encode(sealed).write(to: manifest, options: .atomic)
    }

    private func setMachineID(in root: URL, to id: String) throws {
        let registry = root.appending(path: "system.reg")
        var text = try String(contentsOf: registry, encoding: .utf8)
        let key = "\"MachineGuid\"=\""
        guard let start = text.range(of: "\n" + key)?.upperBound,
              let end = text[start...].firstIndex(of: "\""),
              UUID(uuidString: String(text[start..<end])) != nil else { throw CocoaError(.fileReadCorruptFile) }
        text.replaceSubrange(start..<end, with: id)
        try text.write(to: registry, atomically: true, encoding: .utf8)
    }

    private func readManifest() throws -> Manifest {
        try check(directory, directory: true)
        try check(manifest, directory: false)
        let record = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest))
        guard record.identity == identity, !record.digest.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return record
    }

    var exists: Bool { (try? readManifest()) != nil }

    func install(into destination: URL) throws {
        let record = try readManifest()
        try check(destination, directory: true)
        guard Set(try files.contentsOfDirectory(atPath: destination.path)).isSubset(of: ["Metadata.plist"]) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let stage = destination.appending(path: ".prefix-" + UUID().uuidString)
        defer { try? files.removeItem(at: stage) }
        try check(image, directory: true)
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_CLONE)
        guard copyfile(image.path, stage.path, nil, flags) == 0 else { throw POSIXError(.EIO) }
        guard try inventory(stage, clean: false) == record.digest else { throw CocoaError(.fileReadCorruptFile) }
        try setMachineID(in: stage, to: UUID().uuidString.lowercased())
        let drives = stage.appending(path: "dosdevices")
        try files.createDirectory(at: drives, withIntermediateDirectories: false)
        try files.createSymbolicLink(atPath: drives.appending(component: "c:").path, withDestinationPath: "../drive_c")
        try files.createSymbolicLink(atPath: drives.appending(component: "z:").path, withDestinationPath: "/")
        try Task.checkCancellation()
        var installed = [URL]()
        do {
            for name in Self.entries + ["dosdevices"] {
                let target = destination.appending(component: name)
                try files.moveItem(at: stage.appending(component: name), to: target)
                installed.append(target)
            }
        } catch {
            for url in installed { try files.removeItem(at: url) }
            throw error
        }
    }
}

actor GamePrefixTemplates {
    static let shared = GamePrefixTemplates()
    private var builders = [String: Task<Void, Error>]()
    private var files: FileManager { .default }

    func prepare(engine: any WineEngine, version: WinVersion, destination: URL?,
                 progress: @MainActor @Sendable (String) -> Void) async throws -> Bool {
        guard [WineEngineCatalog.modernIdentifier, WineEngineCatalog.d3dMetalIdentifier].contains(engine.identifier),
              engine.installedVersion() != nil, version == .win10,
              let base = files.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        let root = base.appending(path: "app.macbottle.MacBottle/GamePrefixes")
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let space = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard (space ?? 0) > 1_073_741_824 else { return false }
        let key = GamePrefixImage.identity(engine: engine, version: version)
        let slot = root.appending(component: engine.identifier)
        let image = GamePrefixImage(directory: slot, identity: key)
        if !image.exists {
            await progress(String(localized: "open.prefix.build"))
            if let pending = builders[key] {
                try await pending.value
            } else if !image.exists {
                let work = Task { try await build(image: image, engine: engine, version: version) }
                builders[key] = work
                defer { builders[key] = nil }
                try await work.value
            }
        }
        guard let destination else { return true }
        try Task.checkCancellation()
        await progress(String(localized: "open.prefix.clone"))
        do {
            try image.install(into: destination)
            return true
        } catch CocoaError.fileReadCorruptFile {
            try? files.removeItem(at: slot.appending(path: "manifest.json"))
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private func build(image: GamePrefixImage, engine: any WineEngine, version: WinVersion) async throws {
        let slot = image.directory
        let root = slot.deletingLastPathComponent()
        let lock = root.appending(component: engine.identifier + ".lock")
        let descriptor = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.EACCES) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EBUSY) }
        if image.exists { return }
        let scratch = root.appending(component: ".build-" + engine.identifier)
        let fresh = scratch.appending(path: "clean")
        if files.fileExists(atPath: scratch.path) {
            guard !BottleForceStop.inUse(prefix: fresh) else { throw POSIXError(.EBUSY) }
            try files.removeItem(at: scratch)
        }
        try files.createDirectory(at: fresh, withIntermediateDirectories: true)
        let bottle = await Bottle(bottleUrl: fresh, inFlight: true)
        try await Wine.bootGamePrefix(bottle, engine: engine, version: version)
        guard !BottleForceStop.inUse(bottle),
              image.identity == GamePrefixImage.identity(engine: engine, version: version) else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { try? files.removeItem(at: scratch) }
        let prepared = scratch.appending(path: "ready")
        try files.createDirectory(at: prepared, withIntermediateDirectories: false)
        try GamePrefixImage(directory: prepared, identity: image.identity).seal(cleanPrefix: fresh)
        if files.fileExists(atPath: slot.path) { try files.removeItem(at: slot) }
        try files.moveItem(at: prepared, to: slot)
    }
}

extension Wine {
    static func bootGamePrefix(_ bottle: Bottle, engine: any WineEngine, version: WinVersion) async throws {
        let environment = Wine.constructWineEnvironment(for: bottle, engine: engine)
        let result = try await ProcessRunner.run(executable: engine.wineBinary,
                                                  arguments: ["winecfg", "-v", version.rawValue],
                                                  environment: environment, timeout: .seconds(120))
        let server = Wine.constructWineServerEnvironment(for: bottle, engine: engine)
        let drain = try await ProcessRunner.run(executable: engine.wineserverBinary, arguments: ["-w"],
                                                environment: server, timeout: .seconds(20))
        guard result.exitCode == 0, drain.exitCode == 0, prefixBootComplete(bottle: bottle),
              GameLayout.directory(bottle.url, "drive_c/windows") else {
            throw NSError(domain: "MacBottle.Prefix", code: Int(result.exitCode),
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "alert.createBottle.failed")])
        }
    }

    public static func prebuildGamePrefix() async {
        guard LaunchEnginePolicy.autoSelectEnabled else { return }
        let metal = WineEngineCatalog.d3dMetalEngine()
        let engine: any WineEngine = metal.isInstalled() ? metal : WineEngineRegistry.shared.current
        _ = try? await GamePrefixTemplates.shared.prepare(engine: engine, version: .win10, destination: nil) { _ in }
    }

    public static func prepareGamePrefix(
        _ bottle: Bottle, version: WinVersion,
        progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> Bool {
        if let selection, !selection.decision.bottlePinned, LaunchEnginePolicy.autoSelectEnabled {
            do {
                if try await GamePrefixTemplates.shared.prepare(engine: selection.engine, version: version,
                                                                destination: bottle.url, progress: progress) {
                    return true
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Logger.wineKit.warning("Prefix template unavailable: \(error.localizedDescription, privacy: .public)")
                let items = try FileManager.default.contentsOfDirectory(atPath: bottle.url.path)
                guard Set(items).isSubset(of: ["Metadata.plist"]) else { throw error }
            }
        }
        try Task.checkCancellation()
        await progress(String(localized: "open.prefix.initialize"))
        try await bootGamePrefix(bottle, engine: selection?.engine ?? WineEngineRegistry.shared.current,
                                 version: version)
        return false
    }
}
