//
//  ProgramRunLogStore.swift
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
import Darwin
import Observation
import CryptoKit
import os.log

public enum ProgramRunStatus: String, Codable, Sendable, Hashable {
    case running
    case finished
    case failed
}

public enum ProgramRunLogSort: String, CaseIterable, Identifiable, Sendable {
    case newest
    case oldest
    case failedFirst
    case longest

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .newest: return String(localized: "logs.sort.newest")
        case .oldest: return String(localized: "logs.sort.oldest")
        case .failedFirst: return String(localized: "logs.sort.failedFirst")
        case .longest: return String(localized: "logs.sort.longest")
        }
    }
}

public struct LaunchRuntime: Codable, Hashable, Sendable {
    public let engineID: String
    public let buildID: String
    public let renderer: RecipeRenderer?
    public let recipe: Recipe?
    public let snapshot: RuntimeSnapshot?
    public let metalSharp: MetalSharpSelection?
    init(metalSharp: MetalSharpSelection, version: String, snapshot: RuntimeSnapshot, recipe: Recipe?) {
        self.metalSharp = metalSharp
        self.snapshot = snapshot
        self.recipe = recipe
        renderer = metalSharp.mach9 == nil ? RecipeRenderer(rawValue: metalSharp.backend) : nil
        engineID = metalSharp.runtimeID
        buildID = engineID + "-" + version
    }

    init(engine: any WineEngine, renderer: RecipeRenderer?, recipe: Recipe?, snapshot: RuntimeSnapshot? = nil) {
        self.snapshot = snapshot
        metalSharp = nil
        engineID = engine.identifier
        buildID = Wine.buildID(for: engine)
        self.renderer = renderer
        self.recipe = recipe
    }

    var hasKnownBuild: Bool { !buildID.hasSuffix("-unknown") }

    func matches(engine: any WineEngine) -> Bool {
        engineID == engine.identifier && engine.installedVersion() != nil && buildID == Wine.buildID(for: engine)
    }
}

public struct ProgramRunRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var programKey: String
    public var programName: String
    public var programPath: String
    public var bottleKey: String
    public var bottleName: String
    public var bottlePath: String
    public var startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int32?
    public var status: ProgramRunStatus
    public var fileName: String
    public var byteCount: Int
    public var frameStats: FrameTimeParser.Stats?
    public var javaGCPauses: JavaGCPauseStats?
    public var observation: RuntimeObservation?
    public var runtimeConfirmed: Bool?
    public var visualIssue: Bool?
    public var excludedFromLearning: Bool?
    public var choiceSource: CompatibilityOption.Source?
    public var decisionMetrics: RuntimePerformance?
    public var crashDetected: Bool?
    public var runtime: LaunchRuntime?
    public var hostProcessID: Int32?
    public var caches: [RuntimeCacheReport]?
    public var spawnSeconds: Double?
    public var metalOverview: MetalOverview?
    public var metalFrameTrace: MetalFrameTrace.Layer?
    public var duration: TimeInterval {
        let end = endedAt ?? Date()
        return max(0, end.timeIntervalSince(startedAt))
    }

    public var statusLabel: String {
        switch status {
        case .running: return String(localized: "logs.status.running")
        case .finished: return String(localized: "logs.status.finished")
        case .failed: return String(localized: "logs.status.failed")
        }
    }
}

public struct ProgramRunProgramSummary: Identifiable, Hashable, Sendable {
    public var id: String { programKey }
    public var programKey: String
    public var programName: String
    public var programPath: String
    public var runCount: Int
    public var lastStartedAt: Date?
    public var hasRunning: Bool
}

@MainActor
@Observable
public final class ProgramRunLogSession: Identifiable {
    public let id: UUID
    public private(set) var record: ProgramRunRecord
    public private(set) var lines: [String] = []
    public private(set) var text: String = ""

    public var isLive: Bool { record.status == .running }

    fileprivate init(record: ProgramRunRecord) {
        self.id = record.id
        self.record = record
    }

    fileprivate func append(line: String) {
        lines.append(line)
        // The UI renders only the tail; 2 000 lines covers any visible
        // scrollback. Full fidelity lives on disk via the capture file,
        // so the in-RAM copy is a viewport, not an archive.
        if lines.count > 2000 {
            lines.removeFirst(lines.count - 2000)
        }
        text.append(line)
        if text.count > 2_000_000 {
            text = String(text.suffix(1_500_000))
        }
    }

    fileprivate func update(record: ProgramRunRecord) {
        self.record = record
    }

    fileprivate func replaceText(_ value: String) {
        text = value
        lines = value.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) + "\n" }
        if lines.count > 2000 {
            lines = Array(lines.suffix(2000))
        }
    }
}

private struct ProgramRunIndexFile: Codable {
    var runs: [ProgramRunRecord]
}

public struct ProgramRunCapture: @unchecked Sendable {
    let frames: FrameTimeRecorder
    public let record: ProgramRunRecord
    public let fileHandle: FileHandle
    public let fileURL: URL
    public let outputStartOffset: UInt64
    static let outputMarker = "\n---- Windows process output ----\n"

    func outputByteCount() -> UInt64? {
        guard let reader = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? reader.close() }
        guard let size = try? reader.seekToEnd(), size >= outputStartOffset,
              (try? reader.seek(toOffset: outputStartOffset)) != nil,
              let header = try? reader.read(upToCount: 512 * 1_024) else { return nil }
        let metadataBytes = header.range(of: Data(Self.outputMarker.utf8))?.upperBound ?? 0
        return size - outputStartOffset - UInt64(metadataBytes)
    }
}

@MainActor
@Observable
public final class ProgramRunLogStore {
    public static let shared = ProgramRunLogStore()
    nonisolated public static let verboseWineDebugDefaultsKey = "macbottle.verboseWineDebug"
    /// Diagnostic channels, opt-in only. `fixme-all` and the trace
    /// channels make Wine format a line for nearly every unimplemented
    /// call or server round-trip, which can cost measurable CPU and
    /// produce megabytes of log per second.
    nonisolated public static let verboseWineDebugChannels =
        "+timestamp,+tid,+err,+seh,+loaddll,+module,+process,+thread,+pid,fixme-all"
    /// Default channels. Errors and SEH warnings only: enough to diagnose
    /// a failed launch without paying for the per-call `fixme` stream.
    nonisolated public static let performanceWineDebugChannels =
        "err+all,warn+seh"

    nonisolated public static var verboseWineDebugEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: verboseWineDebugDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: verboseWineDebugDefaultsKey) }
    }

    public private(set) var sessions: [UUID: ProgramRunLogSession] = [:]
    public var revision: Int = 0

    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    nonisolated public static var rootFolder: URL {
        Wine.logsFolder.appending(path: "ProgramRuns", directoryHint: .isDirectory)
    }

    nonisolated public static let previewMaxBytes = 128 * 1024
    nonisolated public static let captureMaxBytes = 12 * 1024 * 1024

    private init() {}

    nonisolated public static func bottleKey(for bottle: Bottle) -> String {
        stableKey(for: bottle.url.standardizedFileURL.path(percentEncoded: false))
    }

    nonisolated public static func programKey(for url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let base = url.deletingPathExtension().lastPathComponent
        let safe = sanitize(base)
        return "\(safe)-\(stableKey(for: path))"
    }
    nonisolated public static func prepareRunCapture(
        programURL: URL,
        bottle: Bottle,
        runtime: LaunchRuntime? = nil,
        choice: CompatibilityOption? = nil,
        nativeJava: Bool = false
    ) throws -> ProgramRunCapture {
        let bottleKey = bottleKey(for: bottle)
        let programKey = programKey(for: programURL)
        let runID = UUID()
        let fileName = "\(runID.uuidString).log"
        let directory = programDirectory(bottleKey: bottleKey, programKey: programKey)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fileURL = directory.appending(path: fileName)
        try "".write(to: fileURL, atomically: true, encoding: .utf8)
        let handle = try FileHandle(forWritingTo: fileURL)

        let record = ProgramRunRecord(
            id: runID,
            programKey: programKey,
            programName: programURL.lastPathComponent,
            programPath: programURL.standardizedFileURL.path(percentEncoded: false),
            bottleKey: bottleKey,
            bottleName: bottle.settingsSnapshot.name,
            bottlePath: bottle.url.standardizedFileURL.path(percentEncoded: false),
            startedAt: Date(),
            endedAt: nil,
            exitCode: nil,
            status: .running,
            fileName: fileName,
            byteCount: 0,
            choiceSource: choice?.source ?? (runtime?.metalSharp == nil ? nil : .manual),
            decisionMetrics: choice?.performance,
            runtime: runtime,
            hostProcessID: nil
        )

        handle.writeApplicationInfo()
        handle.writeInfo(for: bottle)
        handle.write(line: "Program: \(record.programName)\n")
        handle.write(line: "Program Path: \(record.programPath)\n")
        if let runtime {
            handle.write(line: "Engine: \(runtime.buildID)\n")
            if let source = record.choiceSource { handle.write(line: "Selection: \(source.rawValue)\n") }
            if let snapshot = runtime.snapshot {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                if let encoded = try? encoder.encode(snapshot), let json = String(data: encoded, encoding: .utf8) {
                    handle.write(line: "Runtime: \(json)\n")
                }
            }
            handle.write(line: "Recipe: \(runtime.recipe?.id ?? "none")\n")
            let requested = runtime.recipe?.requestedRenderer(variantID: runtime.snapshot?.variantID)
            handle.write(line: "Requested renderer: \(requested?.rawValue ?? "auto")\n")
            let renderer = runtime.snapshot?.route.graphics.rawValue ?? runtime.renderer?.rawValue ?? "engine default"
            handle.write(line: "Configured renderer: \(renderer)\n")
        }
        handle.write(line: "Run ID: \(runID.uuidString)\n")
        let debugMode = verboseWineDebugEnabled
            ? "verbose (\(verboseWineDebugChannels))"
            : "performance (\(performanceWineDebugChannels))"
        handle.write(line: "Capture Mode: \(nativeJava ? "macOS Java" : debugMode)\n")
        handle.write(line: "---- begin process output ----\n\n")
        let outputStartOffset = handle.offsetInFile

        try Self.mutateIndex(bottleKey: bottleKey, programKey: programKey) { index in
            index.runs.insert(record, at: 0)
            return true
        }

        return ProgramRunCapture(
            frames: FrameTimeRecorder(targetFPS: runtime?.snapshot?.frameLimit ?? 60),
            record: record,
            fileHandle: handle,
            fileURL: fileURL,
            outputStartOffset: outputStartOffset
        )
    }
    public func beginRun(
        programURL: URL,
        bottle: Bottle
    ) throws -> ProgramRunCapture {
        let capture = try Self.prepareRunCapture(programURL: programURL, bottle: bottle)
        adoptPreparedCapture(capture)
        return capture
    }
    public func adoptPreparedCapture(_ capture: ProgramRunCapture) {
        guard sessions[capture.record.id] == nil else { return }
        sessions[capture.record.id] = ProgramRunLogSession(record: capture.record)
        bump()
    }
    public func appendLine(runID: UUID, line: String, isError: Bool = false) {
        guard let session = sessions[runID] else { return }
        let prefix = isError ? "[stderr] " : ""
        let entry = line.hasSuffix("\n") ? "\(prefix)\(line)" : "\(prefix)\(line)\n"
        session.append(line: entry)
        if session.lines.count % 24 == 0 {
            bump()
        }
    }
    public func noteHeartbeat(runID: UUID, tick: Int, processID: Int32) {
        guard let session = sessions[runID] else { return }
        let line = "[heartbeat] still running (tick \(tick), pid \(processID))\n"
        session.append(line: line)
        bump()
    }
    public func attachHostProcess(runID: UUID, processID: Int32) {
        func updateIndex(record: ProgramRunRecord) {
            try? Self.mutateIndex(
                bottleKey: record.bottleKey, programKey: record.programKey
            ) { index in
                guard let idx = index.runs.firstIndex(where: { $0.id == runID }) else { return false }
                index.runs[idx] = record
                return true
            }
        }
        if let session = sessions[runID] {
            var record = session.record
            record.hostProcessID = processID
            if record.spawnSeconds == nil { record.spawnSeconds = max(0, Date().timeIntervalSince(record.startedAt)) }
            session.update(record: record)
            updateIndex(record: record)
            bump()
            return
        }
        guard var record = findRecordInIndexes(runID: runID) else { return }
        record.hostProcessID = processID
        updateIndex(record: record)
        bump()
    }

    static func recordPreparationFailure(url: URL, bottle: Bottle, message: String) {
        guard let capture = try? prepareRunCapture(programURL: url, bottle: bottle) else { return }
        try? capture.fileHandle.write(contentsOf: Data((message + "\n").utf8))
        try? capture.fileHandle.close()
        shared.adoptPreparedCapture(capture)
        shared.finishRun(runID: capture.record.id, exitCode: -1)
    }

    public func finishRun(runID: UUID, exitCode: Int32?, confirmed: Bool = false,
                          frameStats: FrameTimeParser.Stats? = nil, javaGCPauses: JavaGCPauseStats? = nil,
                          observation: RuntimeObservation? = nil, crashDetected: Bool? = nil,
                          caches: [RuntimeCacheReport]? = nil) {
        guard var record = sessions[runID]?.record
            ?? findRecord(runID: runID)
            ?? findRecordInIndexes(runID: runID) else { return }
        if record.status != .running, record.endedAt != nil {
            return
        }
        record.endedAt = Date()
        record.exitCode = exitCode
        record.observation = observation
        record.caches = caches
        record.crashDetected = crashDetected
        record.frameStats = frameStats
        record.javaGCPauses = javaGCPauses
        let failed = observation?.presentationFailed == true || (exitCode ?? 0) != 0
        record.runtimeConfirmed = confirmed && exitCode == 0 && record.runtime != nil && !failed
            && record.hasEngineEvidence
        if failed {
            record.status = .failed
        } else {
            record.status = .finished
        }
        let fileURL = logFileURL(for: record)
        if let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path(percentEncoded: false)),
           let size = attrs[.size] as? NSNumber {
            record.byteCount = size.intValue
        }

        try? Self.mutateIndex(
            bottleKey: record.bottleKey, programKey: record.programKey
        ) { index in
            if let idx = index.runs.firstIndex(where: { $0.id == runID }) {
                index.runs[idx] = record
            } else {
                index.runs.insert(record, at: 0)
            }
            return true
        }

        if let session = sessions[runID] {
            session.update(record: record)
            if let content = Self.readTailText(url: fileURL, maxBytes: 400_000), !content.isEmpty {
                session.replaceText(content)
            }
        }

        pruneFinishedSessions()
        bump()
    }

    /// Finished sessions keep up to 400 KB of tail text for the log
    /// window. Without a cap, a long session with many launches pins one
    /// of those per run; the full logs are on disk anyway.
    nonisolated static let finishedSessionLimit = 6

    private func pruneFinishedSessions(limit: Int = ProgramRunLogStore.finishedSessionLimit) {
        let finished = sessions.values
            .filter { !$0.isLive }
            .sorted { $0.record.startedAt < $1.record.startedAt }
        guard finished.count > limit else { return }
        for session in finished.prefix(finished.count - limit) {
            sessions[session.id] = nil
        }
    }

    public func liveSession(for id: UUID?) -> ProgramRunLogSession? {
        guard let id else { return nil }
        return sessions[id]
    }

    public func programs(for bottle: Bottle, sort: ProgramRunLogSort = .newest) -> [ProgramRunProgramSummary] {
        let bottleKey = Self.bottleKey(for: bottle)
        let root = Self.bottleDirectory(bottleKey: bottleKey)
        guard let programDirs = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return mergeRunningPrograms(for: bottleKey, into: [])
        }

        var summaries: [ProgramRunProgramSummary] = []
        for dir in programDirs {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: dir.path(percentEncoded: false), isDirectory: &isDir),
                  isDir.boolValue else { continue }
            let programKey = dir.lastPathComponent
            let index = loadIndex(bottleKey: bottleKey, programKey: programKey)
            guard let first = index.runs.first else { continue }
            let hasRunning = index.runs.contains(where: { $0.status == .running })
                || sessions.values.contains(where: { $0.record.programKey == programKey && $0.isLive })
            let last = index.runs.map(\.startedAt).max()
            summaries.append(
                ProgramRunProgramSummary(
                    programKey: programKey,
                    programName: first.programName,
                    programPath: first.programPath,
                    runCount: index.runs.count,
                    lastStartedAt: last,
                    hasRunning: hasRunning
                )
            )
        }

        summaries = mergeRunningPrograms(for: bottleKey, into: summaries)
        switch sort {
        case .newest, .failedFirst, .longest:
            summaries.sort { ($0.lastStartedAt ?? .distantPast) > ($1.lastStartedAt ?? .distantPast) }
        case .oldest:
            summaries.sort { ($0.lastStartedAt ?? .distantFuture) < ($1.lastStartedAt ?? .distantFuture) }
        }
        return summaries
    }

    public func runs(
        for bottle: Bottle,
        programKey: String,
        sort: ProgramRunLogSort = .newest
    ) -> [ProgramRunRecord] {
        let bottleKey = Self.bottleKey(for: bottle)
        var runs = loadIndex(bottleKey: bottleKey, programKey: programKey).runs
        for session in sessions.values where session.record.programKey == programKey
            && session.record.bottleKey == bottleKey {
            if let idx = runs.firstIndex(where: { $0.id == session.id }) {
                runs[idx] = session.record
            } else {
                runs.insert(session.record, at: 0)
            }
        }
        return sortRuns(runs, by: sort)
    }

    public func lastSuccessfulRuntime(for program: Program) -> LaunchRuntime? {
        lastSuccessfulRuntime(url: program.url, bottle: program.bottle)
    }

    func lastSuccessfulRuntime(url: URL, bottle: Bottle) -> LaunchRuntime? {
        runs(for: bottle, programKey: Self.programKey(for: url)).first {
            $0.visualIssue != true && $0.runtimeConfirmed == true && $0.status == .finished && $0.exitCode == 0
                && $0.runtime?.hasKnownBuild == true && $0.hasEngineEvidence
        }?.runtime
    }

    public func allRuns(for bottle: Bottle, sort: ProgramRunLogSort = .newest) -> [ProgramRunRecord] {
        let programs = programs(for: bottle, sort: sort)
        var all: [ProgramRunRecord] = []
        for program in programs {
            all.append(contentsOf: runs(for: bottle, programKey: program.programKey, sort: sort))
        }
        return sortRuns(all, by: sort)
    }

    public func logFileURL(for record: ProgramRunRecord) -> URL {
        Self.programDirectory(bottleKey: record.bottleKey, programKey: record.programKey)
            .appending(path: record.fileName)
    }

    public func readLogText(for record: ProgramRunRecord) -> String {
        if let session = sessions[record.id], !session.text.isEmpty {
            return session.text
        }
        return Self.readTailText(url: logFileURL(for: record), maxBytes: Self.previewMaxBytes) ?? ""
    }

    nonisolated public static func readPreviewText(url: URL, maxBytes: Int = 128 * 1024) -> String {
        let body = readTailText(url: url, maxBytes: maxBytes) ?? ""
        if body.isEmpty { return body }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
           let size = attrs[.size] as? NSNumber,
           size.intValue > maxBytes {
            return "[showing last \(maxBytes) bytes of \(size.intValue)-byte log]\n\n" + body
        }
        return body
    }

    public func loadSessionText(for record: ProgramRunRecord) -> ProgramRunLogSession {
        let preview = Self.readPreviewText(url: logFileURL(for: record), maxBytes: Self.previewMaxBytes)
        if let existing = sessions[record.id] {
            existing.replaceText(preview)
            return existing
        }
        let session = ProgramRunLogSession(record: record)
        session.replaceText(preview)
        sessions[record.id] = session
        return session
    }

    public func deleteRuns(_ records: [ProgramRunRecord]) {
        var grouped: [String: [ProgramRunRecord]] = [:]
        for record in records {
            let key = "\(record.bottleKey)|\(record.programKey)"
            grouped[key, default: []].append(record)
        }

        for (_, group) in grouped {
            guard let first = group.first else { continue }
            let ids = Set(group.map(\.id))
            for record in group {
                let url = logFileURL(for: record)
                try? fileManager.removeItem(at: url)
                sessions[record.id] = nil
            }
            var remaining = 0
            try? Self.mutateIndex(
                bottleKey: first.bottleKey, programKey: first.programKey
            ) { index in
                index.runs.removeAll { ids.contains($0.id) }
                remaining = index.runs.count
                return true
            }
            if remaining == 0 {
                let dir = Self.programDirectory(bottleKey: first.bottleKey, programKey: first.programKey)
                try? fileManager.removeItem(at: dir)
            }
        }
        bump()
    }

    public func clearProgram(bottle: Bottle, programKey: String) {
        let bottleKey = Self.bottleKey(for: bottle)
        let index = loadIndex(bottleKey: bottleKey, programKey: programKey)
        deleteRuns(index.runs)
        for session in sessions.values where session.record.bottleKey == bottleKey
            && session.record.programKey == programKey {
            sessions[session.id] = nil
        }
        let dir = Self.programDirectory(bottleKey: bottleKey, programKey: programKey)
        try? fileManager.removeItem(at: dir)
        bump()
    }

    public func clearBottle(_ bottle: Bottle) {
        let bottleKey = Self.bottleKey(for: bottle)
        let root = Self.bottleDirectory(bottleKey: bottleKey)
        if let programDirs = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        ) {
            for dir in programDirs {
                try? fileManager.removeItem(at: dir)
            }
        }
        for session in sessions.values where session.record.bottleKey == bottleKey {
            sessions[session.id] = nil
        }
        try? fileManager.removeItem(at: root)
        bump()
    }

    public func exportRun(_ record: ProgramRunRecord, to destination: URL) throws {
        let source = logFileURL(for: record)
        if fileManager.fileExists(atPath: destination.path(percentEncoded: false)) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
    }
}

extension ProgramRunLogStore {
    private func mergeRunningPrograms(
        for bottleKey: String,
        into summaries: [ProgramRunProgramSummary]
    ) -> [ProgramRunProgramSummary] {
        var map = Dictionary(uniqueKeysWithValues: summaries.map { ($0.programKey, $0) })
        for session in sessions.values where session.record.bottleKey == bottleKey {
            let key = session.record.programKey
            if var existing = map[key] {
                existing.hasRunning = existing.hasRunning || session.isLive
                existing.runCount = max(existing.runCount, 1)
                if let last = existing.lastStartedAt {
                    existing.lastStartedAt = max(last, session.record.startedAt)
                } else {
                    existing.lastStartedAt = session.record.startedAt
                }
                map[key] = existing
            } else {
                map[key] = ProgramRunProgramSummary(
                    programKey: key,
                    programName: session.record.programName,
                    programPath: session.record.programPath,
                    runCount: 1,
                    lastStartedAt: session.record.startedAt,
                    hasRunning: session.isLive
                )
            }
        }
        return Array(map.values)
    }

    private func sortRuns(_ runs: [ProgramRunRecord], by sort: ProgramRunLogSort) -> [ProgramRunRecord] {
        switch sort {
        case .newest:
            return runs.sorted { $0.startedAt > $1.startedAt }
        case .oldest:
            return runs.sorted { $0.startedAt < $1.startedAt }
        case .failedFirst:
            return runs.sorted { lhs, rhs in
                if lhs.status == .failed && rhs.status != .failed { return true }
                if lhs.status != .failed && rhs.status == .failed { return false }
                return lhs.startedAt > rhs.startedAt
            }
        case .longest:
            return runs.sorted { $0.duration > $1.duration }
        }
    }

    private func findRecord(runID: UUID) -> ProgramRunRecord? {
        if let session = sessions[runID] {
            return session.record
        }
        return nil
    }

    public func markBottleRunsInterrupted(bottle: Bottle) {
        let bottleKey = Self.bottleKey(for: bottle)
        let root = Self.bottleDirectory(bottleKey: bottleKey)
        guard let programDirs = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            for session in sessions.values where session.record.bottleKey == bottleKey && session.isLive {
                finishRun(runID: session.id, exitCode: 137)
            }
            bump()
            return
        }

        for dir in programDirs {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: dir.path(percentEncoded: false), isDirectory: &isDir),
                  isDir.boolValue else { continue }
            let programKey = dir.lastPathComponent
            try? Self.mutateIndex(bottleKey: bottleKey, programKey: programKey) { index in
                var changed = false
                for idx in index.runs.indices where index.runs[idx].status == .running {
                    var record = index.runs[idx]
                    record.endedAt = Date()
                    record.exitCode = 137
                    record.status = .failed
                    index.runs[idx] = record
                    if let session = sessions[record.id] {
                        session.update(record: record)
                        session.append(line: "\n---- force stopped (runtime interrupted) ----\n")
                    }
                    changed = true
                }
                return changed
            }
        }
        for session in sessions.values where session.record.bottleKey == bottleKey && session.isLive {
            finishRun(runID: session.id, exitCode: 137)
        }
        bump()
    }

    public func reconcileStaleRunningRuns(for bottle: Bottle) {
        let bottleKey = Self.bottleKey(for: bottle)
        let root = Self.bottleDirectory(bottleKey: bottleKey)
        guard let programDirs = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            reconcileLiveSessions(bottleKey: bottleKey)
            return
        }

        for dir in programDirs {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: dir.path(percentEncoded: false), isDirectory: &isDir),
                  isDir.boolValue else { continue }
            let programKey = dir.lastPathComponent
            try? Self.mutateIndex(bottleKey: bottleKey, programKey: programKey) { index in
                var changed = false
                for idx in index.runs.indices where index.runs[idx].status == .running {
                    var record = index.runs[idx]
                    if shouldKeepRunning(record) {
                        continue
                    }
                    record.endedAt = Date()
                    record.status = .failed
                    if record.exitCode == nil {
                        record.exitCode = -1
                    }
                    index.runs[idx] = record
                    if let session = sessions[record.id] {
                        session.update(record: record)
                    }
                    changed = true
                    appendStaleNote(for: record)
                }
                return changed
            }
        }
        reconcileLiveSessions(bottleKey: bottleKey)
        bump()
    }

    private func reconcileLiveSessions(bottleKey: String) {
        for session in sessions.values where session.record.bottleKey == bottleKey && session.isLive {
            if shouldKeepRunning(session.record) {
                continue
            }
            finishRun(runID: session.id, exitCode: session.record.exitCode ?? -1)
        }
    }

    private func shouldKeepRunning(_ record: ProgramRunRecord) -> Bool {
        if let session = sessions[record.id], session.isLive {
            if let pid = record.hostProcessID ?? session.record.hostProcessID {
                return Self.isHostProcessAlive(pid)
            }
            return true
        }
        if let pid = record.hostProcessID {
            return Self.isHostProcessAlive(pid)
        }
        return false
    }

    private static func isHostProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0
    }

    private func appendStaleNote(for record: ProgramRunRecord) {
        let url = logFileURL(for: record)
        let note = "\n---- process ended unexpectedly (status reconciled) ----\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            if let data = note.data(using: .utf8) {
                try? handle.write(contentsOf: data)
            }
        }
        if let session = sessions[record.id] {
            session.append(line: note)
        }
    }

    private func findRecordInIndexes(runID: UUID) -> ProgramRunRecord? {
        for session in sessions.values where session.id == runID {
            return session.record
        }
        guard let bottleDirs = try? fileManager.contentsOfDirectory(
            at: Self.rootFolder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for bottleDir in bottleDirs {
            guard let programDirs = try? fileManager.contentsOfDirectory(
                at: bottleDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for programDir in programDirs {
                let index = loadIndex(
                    bottleKey: bottleDir.lastPathComponent,
                    programKey: programDir.lastPathComponent
                )
                if let record = index.runs.first(where: { $0.id == runID }) {
                    return record
                }
            }
        }
        return nil
    }
    private func loadIndex(bottleKey: String, programKey: String) -> ProgramRunIndexFile {
        Self.loadIndexStatic(bottleKey: bottleKey, programKey: programKey)
    }

    nonisolated public static func readTailText(url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size <= maxBytes {
            try? handle.seek(toOffset: 0)
        } else {
            try? handle.seek(toOffset: size - UInt64(maxBytes))
        }
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    private func bump() {
        revision &+= 1
    }
}

extension ProgramRunLogStore {
    nonisolated static func history(url: URL, bottle: Bottle) -> [ProgramRunRecord] {
        loadIndexStatic(bottleKey: bottleKey(for: bottle), programKey: programKey(for: url)).runs
    }
    public func excludeFromLearning(_ value: Bool, for run: ProgramRunRecord) throws {
        try updateFinished(run) { $0.excludedFromLearning = value ? true : nil }
    }
    public func setVisualIssue(_ value: Bool, for run: ProgramRunRecord) throws {
        try updateFinished(run) { $0.visualIssue = value }
    }
    public func attachMetalFrameTrace(_ layer: MetalFrameTrace.Layer, to run: ProgramRunRecord) throws {
        try updateFinished(run) { $0.metalFrameTrace = layer }
    }
    public func attachMetalOverview(_ overview: MetalOverview, to run: ProgramRunRecord) throws {
        try updateFinished(run) { $0.metalOverview = overview }
    }
    private func updateFinished(_ run: ProgramRunRecord, change: (inout ProgramRunRecord) -> Void) throws {
        var updated: ProgramRunRecord?
        try Self.mutateIndex(bottleKey: run.bottleKey, programKey: run.programKey) { index in
            guard let position = index.runs.firstIndex(where: { $0.id == run.id }),
                  index.runs[position].status != .running else { return false }
            change(&index.runs[position])
            updated = index.runs[position]
            return true
        }
        guard let updated else { throw CocoaError(.fileNoSuchFile) }
        sessions[updated.id]?.update(record: updated)
        bump()
    }

    /// Serializes whole read-modify-write sequences on `index.json`.
    /// `prepareRunCapture` mutates off the main actor while the store's
    /// own methods mutate on it; without this lock, two concurrent
    /// launches (or a launch racing a finish/cleanup) each load the same
    /// index and the second save silently drops the first record.
    nonisolated private static let indexLock = NSLock()

    /// Runs `mutation` against the on-disk index atomically: load, mutate,
    /// and save all happen under `indexLock`. The closure returns whether
    /// anything changed; unchanged indexes are not rewritten.
    nonisolated private static func mutateIndex(
        bottleKey: String,
        programKey: String,
        _ mutation: (inout ProgramRunIndexFile) -> Bool
    ) throws {
        indexLock.lock()
        defer { indexLock.unlock() }
        var index = loadIndexStatic(bottleKey: bottleKey, programKey: programKey)
        if mutation(&index) {
            try saveIndexStatic(index, bottleKey: bottleKey, programKey: programKey)
        }
    }

    nonisolated private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    nonisolated private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    nonisolated private static func loadIndexStatic(bottleKey: String, programKey: String) -> ProgramRunIndexFile {
        let url = indexURL(bottleKey: bottleKey, programKey: programKey)
        guard let data = try? Data(contentsOf: url),
              let index = try? makeDecoder().decode(ProgramRunIndexFile.self, from: data) else {
            return ProgramRunIndexFile(runs: [])
        }
        return index
    }

    nonisolated private static func saveIndexStatic(
        _ index: ProgramRunIndexFile,
        bottleKey: String,
        programKey: String
    ) throws {
        let directory = programDirectory(bottleKey: bottleKey, programKey: programKey)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(index)
        try data.write(to: indexURL(bottleKey: bottleKey, programKey: programKey), options: .atomic)
    }

    nonisolated private static func bottleDirectory(bottleKey: String) -> URL {
        rootFolder.appending(path: bottleKey, directoryHint: .isDirectory)
    }

    nonisolated private static func programDirectory(bottleKey: String, programKey: String) -> URL {
        bottleDirectory(bottleKey: bottleKey).appending(path: programKey, directoryHint: .isDirectory)
    }

    nonisolated private static func indexURL(bottleKey: String, programKey: String) -> URL {
        programDirectory(bottleKey: bottleKey, programKey: programKey).appending(path: "index.json")
    }

    nonisolated static func stableKey(for path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func sanitize(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(scalars)
        if result.isEmpty { return "program" }
        return String(result.prefix(48))
    }
}
