//
//  RecipeProvisioner.swift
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

/// The side-effectful half of a recipe: winetricks verbs and registry
/// writes. `RecipeApplier` deliberately stays pure and only merges
/// environment variables; this type runs the parts that mutate the
/// bottle, once per (bottle, recipe) pairing, with an on-disk receipt so
/// a failed or interrupted run resumes instead of repeating expensive
/// verbs.
public struct RecipeProvisioningPlan: Sendable, Equatable {
    public let verbs: [String]
    public let registry: [RegistryEntry]

    public init(recipe: Recipe) {
        self.verbs = recipe.winetricks
        self.registry = recipe.registry
    }

    public var isEmpty: Bool {
        verbs.isEmpty && registry.isEmpty
    }

    /// Stable identity of the recipe's side-effect payload. Environment
    /// changes do not re-run provisioning; a new verb or registry entry
    /// does.
    public var fingerprint: String {
        var material: [String] = ["verbs"]
        material.append(contentsOf: verbs.sorted())
        material.append("registry")
        material.append(contentsOf: registry.map(Self.canonical).sorted())
        let digest = SHA256.hash(data: Data(material.joined(separator: "\u{1F}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func canonical(_ entry: RegistryEntry) -> String {
        "\(entry.path)|\(entry.key)|\(entry.type.rawValue)|\(entry.value)"
    }
}

public struct RecipeProvisioningRecord: Codable, Sendable, Equatable {
    public var recipeID: String
    public var fingerprint: String
    public var completedVerbs: [String]
    public var completedRegistry: [String]
    public var appliedAt: Date?

    public init(
        recipeID: String,
        fingerprint: String,
        completedVerbs: [String] = [],
        completedRegistry: [String] = [],
        appliedAt: Date? = nil
    ) {
        self.recipeID = recipeID
        self.fingerprint = fingerprint
        self.completedVerbs = completedVerbs
        self.completedRegistry = completedRegistry
        self.appliedAt = appliedAt
    }

    public var isComplete: Bool {
        appliedAt != nil
    }
}

public enum RecipeProvisioningError: Error, LocalizedError {
    case winetricksUnavailable(URL)
    case verbFailed(verb: String, output: String)
    case registryFailed(entry: RegistryEntry, output: String)

    public var errorDescription: String? {
        switch self {
        case .winetricksUnavailable(let url):
            return "winetricks is not available at \(url.path)."
        case .verbFailed(let verb, let output):
            return "winetricks \(verb) failed: \(Self.tail(output))"
        case .registryFailed(let entry, let output):
            return "registry write \(entry.path)\\\(entry.key) failed: \(Self.tail(output))"
        }
    }

    private static func tail(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 600 else { return trimmed }
        return String(trimmed.suffix(600))
    }
}

/// On-disk receipts under
/// `Application Support/<bundleID>/RecipeProvisioning/<bottleKey>.json`.
public final class RecipeProvisioningStore: @unchecked Sendable {
    public static let shared = RecipeProvisioningStore()

    public let root: URL
    private let lock = NSLock()

    public init(root: URL? = nil) {
        if let root {
            self.root = root
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            )[0]
            self.root = base
                .appending(path: Bundle.macBottleBundleIdentifier)
                .appending(path: "RecipeProvisioning")
        }
    }

    public func records(bottleKey: String) -> [String: RecipeProvisioningRecord] {
        lock.lock(); defer { lock.unlock() }
        return loadLocked(bottleKey: bottleKey).records
    }

    public func record(bottleKey: String, recipeID: String) -> RecipeProvisioningRecord? {
        lock.lock(); defer { lock.unlock() }
        return loadLocked(bottleKey: bottleKey).records[recipeID]
    }

    public func save(_ record: RecipeProvisioningRecord, bottleKey: String) throws {
        lock.lock(); defer { lock.unlock() }
        var file = loadLocked(bottleKey: bottleKey)
        file.records[record.recipeID] = record
        try saveLocked(file, bottleKey: bottleKey)
    }

    public func remove(bottleKey: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL(bottleKey: bottleKey))
    }

    public func remove(bottleKey: String, recipeID: String) {
        lock.lock(); defer { lock.unlock() }
        var file = loadLocked(bottleKey: bottleKey)
        guard file.records.removeValue(forKey: recipeID) != nil else { return }
        try? saveLocked(file, bottleKey: bottleKey)
    }

    func archivedRecords(bottleKey: String) throws -> [String: RecipeProvisioningRecord] {
        lock.lock()
        defer { lock.unlock() }
        let file = fileURL(bottleKey: bottleKey)
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            if errno == ENOENT { return [:] }
            throw CocoaError(.fileReadNoPermission)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size < 16 * 1024 * 1024,
              root.resolvingSymlinksInPath().path == root.standardizedFileURL.path else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try Data(contentsOf: file)
        if let current = try? decoder.decode(StoreFile.self, from: data), current.schema == 1 { return current.records }
        let legacy = try decoder.decode(RecipeProvisioningRecord.self, from: data)
        return [legacy.recipeID: legacy]
    }

    func replace(_ records: [String: RecipeProvisioningRecord], bottleKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveLocked(StoreFile(records: records), bottleKey: bottleKey)
    }

    private struct StoreFile: Codable {
        var schema: Int = 1
        var records: [String: RecipeProvisioningRecord] = [:]
    }

    private func loadLocked(bottleKey: String) -> StoreFile {
        guard let data = try? Data(contentsOf: fileURL(bottleKey: bottleKey)) else {
            return StoreFile()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let file = try? decoder.decode(StoreFile.self, from: data) {
            return file
        }
        // Migrate the v1 single-record file.
        if let legacy = try? decoder.decode(RecipeProvisioningRecord.self, from: data) {
            return StoreFile(records: [legacy.recipeID: legacy])
        }
        return StoreFile()
    }

    private func saveLocked(_ file: StoreFile, bottleKey: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(file)
        try data.write(to: fileURL(bottleKey: bottleKey), options: .atomic)
    }

    private func fileURL(bottleKey: String) -> URL {
        root.appending(path: "\(bottleKey).json")
    }
}

/// Runs winetricks verbs and registry writes, resumably.
public actor RecipeProvisioner {
    public static let shared = RecipeProvisioner()

    public typealias VerbRunner = @Sendable (String, Bottle) async throws -> Void
    public typealias RegistryRunner = @Sendable (RegistryEntry, Bottle) async throws -> Void

    private let store: RecipeProvisioningStore
    private let customVerbRunner: VerbRunner?
    private let runRegistry: RegistryRunner

    public init(
        store: RecipeProvisioningStore = .shared,
        runVerb: VerbRunner? = nil,
        runRegistry: RegistryRunner? = nil
    ) {
        self.store = store
        self.customVerbRunner = runVerb
        self.runRegistry = runRegistry ?? Self.defaultRegistryRunner
    }

    /// Returns true when this call performed work, false when the recipe
    /// was already fully applied.
    @discardableResult
    public func provisionIfNeeded(
        recipe: Recipe,
        bottle: Bottle,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> Bool {
        let plan = RecipeProvisioningPlan(recipe: recipe)
        guard !plan.isEmpty else { return false }

        let bottleKey = ProgramRunLogStore.bottleKey(for: bottle)
        var record: RecipeProvisioningRecord
        var saved = store.record(bottleKey: bottleKey, recipeID: recipe.id)
        if saved == nil, recipe.id == RecipeStore.witcherTwo,
           var legacy = store.record(bottleKey: bottleKey, recipeID: RecipeStore.witcherLegacy),
           legacy.fingerprint == plan.fingerprint {
            legacy.recipeID = recipe.id
            try store.save(legacy, bottleKey: bottleKey)
            saved = legacy
        }
        if let existing = saved, existing.fingerprint == plan.fingerprint {
            record = existing
        } else {
            record = RecipeProvisioningRecord(
                recipeID: recipe.id,
                fingerprint: plan.fingerprint
            )
        }
        if record.isComplete { return false }

        let session = store === RecipeProvisioningStore.shared
            ? try RendererDeployment(prefix: bottle.url).recoveryLease(exclusive: false) : nil
        defer { try? session?.close() }
        var didWork = false
        for verb in plan.verbs where !record.completedVerbs.contains(verb) {
            progress?("winetricks \(verb)")
            try await runVerb(verb, bottle, automatic: GameLaunchAttempt.current != nil)
            record.completedVerbs.append(verb)
            try store.save(record, bottleKey: bottleKey)
            didWork = true
        }

        for entry in plan.registry {
            let key = Self.registryKey(entry)
            guard !record.completedRegistry.contains(key) else { continue }
            progress?("registry \(entry.path)\\\(entry.key)")
            try await runRegistry(entry, bottle)
            record.completedRegistry.append(key)
            try store.save(record, bottleKey: bottleKey)
            didWork = true
        }

        record.appliedAt = Date()
        try store.save(record, bottleKey: bottleKey)
        return didWork
    }

    public func invalidate(recipeID: String, bottle: Bottle) {
        let bottleKey = ProgramRunLogStore.bottleKey(for: bottle)
        store.remove(bottleKey: bottleKey, recipeID: recipeID)
    }

    private static func registryKey(_ entry: RegistryEntry) -> String {
        "\(entry.path)|\(entry.key)"
    }

    // MARK: - Default runners

    private func runVerb(_ verb: String, _ bottle: Bottle, automatic: Bool) async throws {
        if let customVerbRunner { return try await customVerbRunner(verb, bottle) }
        let engine = Self.engine(for: bottle)
        let candidates = [engine.libraryRoot, EngineInstaller.libraryFolder].map { $0.appending(path: "winetricks") }
        let winetricks = candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? candidates[0]
        guard FileManager.default.isExecutableFile(atPath: winetricks.path) else {
            throw RecipeProvisioningError.winetricksUnavailable(winetricks)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["WINEPREFIX"] = bottle.url.path(percentEncoded: false)
        environment["WINE"] = engine.wineBinary.path(percentEncoded: false)
        environment["WINESERVER"] = engine.wineserverBinary.path
        environment["WINEDEBUG"] = "-all"
        if automatic { environment["WINETRICKS_LATEST_VERSION_CHECK"] = "disabled" }
        let bin = engine.wineBinary.deletingLastPathComponent().path(percentEncoded: false)
        let resources = Bundle.main.url(forResource: "cabextract", withExtension: nil)?.deletingLastPathComponent()
        environment["PATH"] = [bin, resources?.path, "/usr/bin:/bin:/usr/sbin:/sbin"].compactMap { $0 }
            .joined(separator: ":")

        let result = try await ProcessRunner.run(
            executable: winetricks,
            arguments: automatic ? ["-q", verb] : [verb],
            environment: environment,
            timeout: automatic ? .seconds(900) : nil
        )
        guard result.isSuccess else {
            throw RecipeProvisioningError.verbFailed(
                verb: verb,
                output: result.standardOutputString + "\n" + result.standardErrorString
            )
        }
        Logger.wineKit.info("RecipeProvisioner: winetricks \(verb) complete")
    }

    private static let defaultRegistryRunner: RegistryRunner = { entry, bottle in
        let engine = engine(for: bottle)
        let result = try await Wine.runWine(
            [
                "reg", "add", entry.path,
                "/v", entry.key,
                "/t", entry.type.rawValue,
                "/d", entry.value,
                "/f"
            ],
            bottle: bottle,
            engine: engine
        )
        if result.localizedCaseInsensitiveContains("error") {
            throw RecipeProvisioningError.registryFailed(entry: entry, output: result)
        }
        Logger.wineKit.info("RecipeProvisioner: registry \(entry.path)\\\(entry.key) written")
    }

    private static func engine(for bottle: Bottle) -> any WineEngine {
        if let engine = Wine.selection?.engine { return engine }
        if let id = bottle.settingsSnapshot.engineID,
           let engine = WineEngineCatalog.engine(id: id),
           engine.isInstalled() {
            return engine
        }
        return WineEngineRegistry.shared.current
    }
}

public struct BottleRestorePoint: Identifiable, Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Sendable {
        case manual, engine, dependencies, undo
    }

    public let id: UUID
    public let created: Date
    public let reason: Reason
    public let engine: String?
    public let byteCount: Int64
    public let fileCount: Int
    public let label: String
}

public actor BottleRecovery {
    public static let shared = BottleRecovery()

    public func points(for bottle: Bottle) throws -> [BottleRestorePoint] {
        try Archive(bottle).points()
    }

    public func delete(_ point: BottleRestorePoint, from bottle: Bottle) throws {
        let archive = try Archive(bottle)
        try archive.remove(point)
    }

    @discardableResult
    public func create(for bottle: Bottle, reason: BottleRestorePoint.Reason = .manual,
                       label: String = "") throws -> BottleRestorePoint {
        let session = try acquire(bottle)
        defer { try? session.close() }
        return try capture(bottle, reason: reason, label: label)
    }

    private func waitForIdle(_ bottle: Bottle) async throws {
        for _ in 0..<60 {
            try Task.checkCancellation()
            if !BottleForceStop.inUse(bottle) { return }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    func beginInstalling(_ verbs: [String], into bottle: Bottle) async throws -> FileHandle {
        try await waitForIdle(bottle)
        let session = try acquire(bottle)
        _ = try capture(bottle, reason: .dependencies, label: verbs.joined(separator: ", "))
        return session
    }

    private func capture(_ bottle: Bottle, reason: BottleRestorePoint.Reason,
                         label: String) throws -> BottleRestorePoint {
        let archive = try Archive(bottle)
        let point = try archive.capture(reason: reason, label: label)
        if reason == .engine || reason == .dependencies {
            let previous = try archive.points().filter { $0.reason == .engine || $0.reason == .dependencies }
            for old in previous.dropFirst(6) where old.id != point.id { try? archive.remove(old) }
        }
        return point
    }

    public func restore(_ point: BottleRestorePoint, to bottle: Bottle) async throws {
        let session = try acquire(bottle)
        defer { try? session.close() }
        let archive = try Archive(bottle)
        let desired = try archive.load(point)
        let undo = try archive.capture(reason: .undo, label: point.label)
        let original = try archive.load(undo)
        guard !BottleForceStop.inUse(bottle) else { throw RecoveryError.busy }
        do {
            try archive.apply(desired, replacing: original)
        } catch {
            do {
                try archive.apply(original, replacing: desired)
            } catch {
                throw RecoveryError.interrupted
            }
            throw error
        }
        PrefixReadinessOracle.invalidate(bottleKey: archive.key)
        await MainActor.run {
            bottle.reloadAfterRestore(desired.settings)
        }
    }

    public func beforeProvisioning(_ recipe: Recipe, bottle: Bottle) async throws {
        let plan = RecipeProvisioningPlan(recipe: recipe)
        guard !plan.isEmpty else { return }
        let key = ProgramRunLogStore.bottleKey(for: bottle)
        if let previous = RecipeProvisioningStore.shared.record(bottleKey: key, recipeID: recipe.id),
           previous.isComplete, previous.fingerprint == plan.fingerprint { return }
        if GameLaunchAttempt.current != nil { try await waitForIdle(bottle) }
        try create(for: bottle, reason: .dependencies, label: recipe.title)
    }

    private func acquire(_ bottle: Bottle) throws -> FileHandle {
        guard let session = try? RendererDeployment(prefix: bottle.url).recoveryLease(exclusive: true),
              !BottleForceStop.inUse(bottle) else { throw RecoveryError.busy }
        return session
    }

    private enum RecoveryError: LocalizedError {
        case busy, corrupt, interrupted

        var errorDescription: String? {
            switch self {
            case .busy:
                return String(localized: "restore.busy", defaultValue: "Stop the bottle and its programs first.")
            case .corrupt:
                return String(localized: "restore.invalid", defaultValue: "The restore point or bottle is invalid.")
            case .interrupted:
                return String(localized: "restore.interrupted",
                              defaultValue: "Recovery was interrupted. Restore the latest safety copy.")
            }
        }
    }
}

private extension BottleRecovery {
    struct Manifest: Codable {
        let point: BottleRestorePoint
        let bottle: String
        let checksums: [String: String]
    }

    struct State {
        let settings: BottleSettings
        let records: [String: RecipeProvisioningRecord]
        let files: [String: Data]
    }

    struct Archive {
        let manager = FileManager.default
        let prefix: URL
        let key: String
        let identity: String
        let root: URL
        let fixed = ["Metadata.plist", "user.reg", "system.reg", "userdef.reg"]
        let receipts = "receipts.json"

        init(_ bottle: Bottle) throws {
            prefix = bottle.url.resolvingSymlinksInPath().standardizedFileURL
            key = ProgramRunLogStore.bottleKey(for: bottle)
            var info = stat()
            guard stat(prefix.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw RecoveryError.corrupt
            }
            identity = key + "-" + String(info.st_ino)
            let base = RecipeProvisioningStore.shared.root.deletingLastPathComponent()
            root = base.appending(path: "RestorePoints").appending(component: identity)
            guard !root.standardizedFileURL.path.hasPrefix(prefix.path + "/") else { throw RecoveryError.corrupt }
            for directory in [root.deletingLastPathComponent(), root] {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
                try Self.checkDirectory(directory)
            }
        }

        static func checkDirectory(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw RecoveryError.corrupt }
        }

        func points() throws -> [BottleRestorePoint] {
            let names = try manager.contentsOfDirectory(atPath: root.path)
            return names.compactMap { name -> BottleRestorePoint? in
                guard let id = UUID(uuidString: name) else { return nil }
                return try? manifest(id).point
            }.sorted { $0.created > $1.created }
        }

        func remove(_ point: BottleRestorePoint) throws {
            guard try manifest(point.id).point == point else { throw RecoveryError.corrupt }
            try manager.removeItem(at: root.appending(component: point.id.uuidString))
        }

        func manifest(_ id: UUID) throws -> Manifest {
            let directory = root.appending(component: id.uuidString)
            try Self.checkDirectory(directory)
            let file = directory.appending(path: "manifest.json")
            try checkFile(file)
            let result = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: file))
            guard result.bottle == identity, result.point.id == id, result.checksums.count == result.point.fileCount,
                  result.checksums.count <= 4096 else { throw RecoveryError.corrupt }
            return result
        }

        func checkFile(_ file: URL) throws {
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size <= 128 * 1024 * 1024 else { throw RecoveryError.corrupt }
        }

        func settingsDirectory(create: Bool) throws -> URL {
            var directory = prefix
            for component in ["Program Settings", "ByPath"] {
                directory.append(component: component)
                if create && !manager.fileExists(atPath: directory.path) {
                    try manager.createDirectory(at: directory, withIntermediateDirectories: false)
                }
                var info = stat()
                if lstat(directory.path, &info) == 0 {
                    guard info.st_mode & S_IFMT == S_IFDIR else { throw RecoveryError.corrupt }
                } else if errno != ENOENT {
                    throw RecoveryError.corrupt
                }
            }
            return directory
        }

        func isProgram(_ name: String) -> Bool {
            name.utf8.count == 26 && name.hasSuffix(".plist") && name.prefix(20).allSatisfy {
                "0123456789abcdef".contains($0)
            }
        }

        func destination(_ name: String) throws -> URL {
            if fixed.contains(name) { return prefix.appending(component: name) }
            guard isProgram(name) else { throw RecoveryError.corrupt }
            return try settingsDirectory(create: true).appending(component: name)
        }

        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        func capture(reason: BottleRestorePoint.Reason, label: String) throws -> BottleRestorePoint {
            let id = UUID()
            let staging = root.appending(component: ".stage-" + id.uuidString)
            try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: staging) }
            let directory = try settingsDirectory(create: false)
            var names = fixed.filter { manager.fileExists(atPath: prefix.appending(component: $0).path) }
            if manager.fileExists(atPath: directory.path) {
                names += try manager.contentsOfDirectory(atPath: directory.path).filter(isProgram)
            }
            guard names.contains("Metadata.plist"), names.count < 4096 else { throw RecoveryError.corrupt }
            let store = ContentStore(root: staging)
            var hashes: [String: String] = [:]
            let records = try RecipeProvisioningStore.shared.archivedRecords(bottleKey: key)
            let data = try JSONEncoder().encode(records)
            try data.write(to: staging.appending(component: receipts), options: .atomic)
            hashes[receipts] = digest(data)
            var total = Int64(data.count)
            for name in names {
                let source = try destination(name)
                let copy = staging.appending(component: name)
                try checkFile(source)
                try store.materialize(from: source, to: copy)
                try checkFile(copy)
                let bytes = try Data(contentsOf: copy, options: .mappedIfSafe)
                if isProgram(name) { _ = try PropertyListDecoder().decode(ProgramSettings.self, from: bytes) }
                total += Int64(bytes.count)
                guard total <= 512 * 1024 * 1024 else { throw RecoveryError.corrupt }
                hashes[name] = digest(bytes)
            }
            let metadata = try Data(contentsOf: staging.appending(path: "Metadata.plist"))
            let settings = try PropertyListDecoder().decode(BottleSettings.self, from: metadata)
            guard settings.fileVersion == BottleSettings.defaultFileVersion else { throw RecoveryError.corrupt }
            let point = BottleRestorePoint(id: id, created: Date(), reason: reason, engine: settings.engineID,
                                           byteCount: total, fileCount: hashes.count, label: String(label.prefix(96)))
            let manifest = Manifest(point: point, bottle: identity, checksums: hashes)
            try JSONEncoder().encode(manifest).write(to: staging.appending(path: "manifest.json"), options: .atomic)
            try manager.moveItem(at: staging, to: root.appending(component: id.uuidString))
            return point
        }

        func load(_ point: BottleRestorePoint) throws -> State {
            let record = try manifest(point.id)
            guard record.point == point else { throw RecoveryError.corrupt }
            var files: [String: Data] = [:]
            var total: Int64 = 0
            let folder = root.appending(component: point.id.uuidString)
            for (name, checksum) in record.checksums {
                guard fixed.contains(name) || isProgram(name) || name == receipts else { throw RecoveryError.corrupt }
                let source = folder.appending(component: name)
                try checkFile(source)
                let data = try Data(contentsOf: source)
                total += Int64(data.count)
                guard total <= 512 * 1024 * 1024, digest(data) == checksum else { throw RecoveryError.corrupt }
                if isProgram(name) { _ = try PropertyListDecoder().decode(ProgramSettings.self, from: data) }
                files[name] = data
            }
            guard let metadata = files["Metadata.plist"], let data = files.removeValue(forKey: receipts),
                  total == point.byteCount else { throw RecoveryError.corrupt }
            let settings = try PropertyListDecoder().decode(BottleSettings.self, from: metadata)
            guard settings.fileVersion == BottleSettings.defaultFileVersion else { throw RecoveryError.corrupt }
            let records = try JSONDecoder().decode([String: RecipeProvisioningRecord].self, from: data)
            return State(settings: settings, records: records, files: files)
        }

        func apply(_ state: State, replacing previous: State) throws {
            for name in Set(previous.files.keys).union(state.files.keys).sorted() {
                let url = try destination(name)
                if manager.fileExists(atPath: url.path) { try checkFile(url) }
                if let bytes = state.files[name] {
                    try bytes.write(to: url, options: .atomic)
                } else if isProgram(name), manager.fileExists(atPath: url.path) {
                    try manager.removeItem(at: url)
                }
            }
            try RecipeProvisioningStore.shared.replace(state.records, bottleKey: key)
        }
    }
}

extension RecipeProvisioner {
    @discardableResult
    func install(_ dependencies: [GameDependency], for game: GameRequirements, bottle: Bottle,
                 progress: @Sendable (String) async -> Void) async throws -> [String] {
        let groups = Dictionary(grouping: dependencies, by: \.verb)
        let verbs = groups.keys.sorted()
        guard !verbs.isEmpty else { return [] }
        let key = ProgramRunLogStore.bottleKey(for: bottle)
        let lease = store === RecipeProvisioningStore.shared
            ? try await BottleRecovery.shared.beginInstalling(verbs, into: bottle) : nil
        defer { try? lease?.close() }
        var installed = [String]()
        for verb in verbs {
            try Task.checkCancellation()
            let required = groups[verb] ?? []
            let absent = required.filter {
                !$0.present(for: game.executable, prefix: bottle.url, architecture: game.architecture)
            }
            guard !absent.isEmpty else { continue }
            let id = "automatic." + game.architecture.rawValue + "." + verb
            await progress(verb)
            PrefixReadinessOracle.invalidate(bottleKey: key)
            try await runVerb(verb, bottle, automatic: true)
            try Task.checkCancellation()
            if let missing = absent.first(where: {
                !$0.present(for: game.executable, prefix: bottle.url, architecture: game.architecture)
            }) {
                let message = String(localized: "compat.verify %@",
                                     defaultValue: "The installer finished but %@ is still missing.")
                throw RecipeProvisioningError.verbFailed(verb: verb, output: String(format: message, missing.file))
            }
            let record = RecipeProvisioningRecord(recipeID: id, fingerprint: verb, completedVerbs: [verb],
                                                  appliedAt: Date())
            try store.save(record, bottleKey: key)
            installed.append(verb)
        }
        return installed
    }
}
