//
//  ProgramRunLogStoreTests.swift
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

@MainActor
final class ProgramRunLogStoreTests: XCTestCase {
    func testReconcileMarksDeadHostProcessAsFailed() throws {
        let bottleURL = FileManager.default.temporaryDirectory
            .appending(path: "macbottle-runlog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bottleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bottleURL) }

        let bottle = Bottle(bottleUrl: bottleURL, inFlight: true)
        bottle.settings.name = "OrphanBottle"
        let programURL = bottleURL.appending(path: "drive_c/game.exe")

        let capture = try ProgramRunLogStore.shared.beginRun(programURL: programURL, bottle: bottle)
        XCTAssertEqual(capture.record.status, .running)

        ProgramRunLogStore.shared.attachHostProcess(runID: capture.record.id, processID: 2_147_483_646)
        ProgramRunLogStore.shared.reconcileStaleRunningRuns(for: bottle)

        let runs = ProgramRunLogStore.shared.runs(
            for: bottle,
            programKey: ProgramRunLogStore.programKey(for: programURL)
        )
        let record = runs.first(where: { $0.id == capture.record.id })
        XCTAssertEqual(record?.status, .failed)
        XCTAssertNotNil(record?.endedAt)
    }

    func testConcurrentPreparationsAllLandInIndex() async throws {
        let bottleURL = FileManager.default.temporaryDirectory
            .appending(path: "macbottle-runlog-race-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bottleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bottleURL) }

        let bottle = Bottle(bottleUrl: bottleURL, inFlight: true)
        bottle.settings.name = "RaceBottle"
        let programURL = bottleURL.appending(path: "drive_c/race.exe")
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }

        let count = 16
        let captures = try await withThrowingTaskGroup(of: ProgramRunCapture.self) { group in
            for _ in 0..<count {
                group.addTask {
                    try ProgramRunLogStore.prepareRunCapture(programURL: programURL, bottle: bottle)
                }
            }
            var results: [ProgramRunCapture] = []
            for try await capture in group {
                results.append(capture)
            }
            return results
        }
        XCTAssertEqual(captures.count, count)

        // Assert against index.json itself, not the store's merged view:
        // `runs(for:)` unions the index with live sessions, which would
        // mask exactly the lost-update bug this test guards against.
        let indexRuns = try Self.readIndexRuns(bottle: bottle, programURL: programURL)
        XCTAssertEqual(indexRuns.count, count, "every concurrent launch must survive in the index")

        for capture in captures {
            ProgramRunLogStore.shared.adoptPreparedCapture(capture)
            ProgramRunLogStore.shared.finishRun(runID: capture.record.id, exitCode: 0)
        }

        let finishedRuns = try Self.readIndexRuns(bottle: bottle, programURL: programURL)
        XCTAssertTrue(finishedRuns.allSatisfy { $0.status == .finished })
    }

    func testFinishedSessionsArePrunedToTheLimit() throws {
        let bottleURL = FileManager.default.temporaryDirectory
            .appending(path: "macbottle-runlog-prune-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bottleURL, withIntermediateDirectories: true)
        defer {
            ProgramRunLogStore.shared.clearBottle(Bottle(bottleUrl: bottleURL))
            try? FileManager.default.removeItem(at: bottleURL)
        }

        let bottle = Bottle(bottleUrl: bottleURL, inFlight: true)
        let programURL = bottleURL.appending(path: "drive_c/game.exe")
        let limit = ProgramRunLogStore.finishedSessionLimit
        let runCount = limit + 3

        var runIDs: [UUID] = []
        for _ in 0..<runCount {
            let capture = try ProgramRunLogStore.shared.beginRun(programURL: programURL, bottle: bottle)
            ProgramRunLogStore.shared.finishRun(runID: capture.record.id, exitCode: 0)
            runIDs.append(capture.record.id)
            Thread.sleep(forTimeInterval: 0.002)
        }

        let kept = runIDs.compactMap { ProgramRunLogStore.shared.liveSession(for: $0) }
        XCTAssertEqual(kept.count, limit, "finished run sessions must stay bounded")
        XCTAssertNil(ProgramRunLogStore.shared.liveSession(for: runIDs[0]))
        XCTAssertNotNil(ProgramRunLogStore.shared.liveSession(for: runIDs.last))
    }

    func testAttachMetalTraceRetainsProgramReportedFrames() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let bottle = Bottle(bottleUrl: url, inFlight: true)
        let store = ProgramRunLogStore.shared
        defer {
            store.clearBottle(bottle)
            try? FileManager.default.removeItem(at: url)
        }
        let program = url.appending(path: "game.exe")
        let capture = try store.beginRun(programURL: program, bottle: bottle)
        try capture.fileHandle.close()
        let programFrames = try XCTUnwrap(FrameTimeParser.stats(Array(repeating: 16.0, count: 100)))
        let metalFrames = try XCTUnwrap(FrameTimeParser.stats(Array(repeating: 12.0, count: 120)))
        let trace = MetalFrameTrace.Layer(traceRun: 1, processID: 123, processName: "wine", layerID: 42,
                                          stats: metalFrames)
        XCTAssertThrowsError(try store.attachMetalFrameTrace(trace, to: capture.record))
        store.finishRun(runID: capture.record.id, exitCode: 0, frameStats: programFrames)
        try store.attachMetalFrameTrace(trace, to: capture.record)
        let record = try XCTUnwrap(Self.readIndexRuns(bottle: bottle, programURL: program).first)
        XCTAssertEqual(record.metalFrameTrace, trace)
        XCTAssertEqual(record.frameStats, programFrames)
        XCTAssertEqual(record.status, .finished)
    }

    private struct BareIndex: Codable {
        var runs: [ProgramRunRecord]
    }

    private static func readIndexRuns(bottle: Bottle, programURL: URL) throws -> [ProgramRunRecord] {
        let directory = ProgramRunLogStore.rootFolder
            .appending(path: ProgramRunLogStore.bottleKey(for: bottle), directoryHint: .isDirectory)
            .appending(path: ProgramRunLogStore.programKey(for: programURL), directoryHint: .isDirectory)
        let indexURL = directory.appending(path: "index.json")
        let data = try Data(contentsOf: indexURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BareIndex.self, from: data).runs
    }
}

extension ProgramRunLogStoreTests {
    func testExcludingMeasurementSurvivesIndexReloadAndKeepsVisualReport() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bottle = Bottle(bottleUrl: root, inFlight: true)
        let store = ProgramRunLogStore.shared
        defer { store.clearBottle(bottle) }
        let url = root.appending(path: "game.exe")
        let capture = try store.beginRun(programURL: url, bottle: bottle)
        let run = capture.record
        XCTAssertThrowsError(try store.excludeFromLearning(true, for: run))
        store.finishRun(runID: run.id, exitCode: 0, confirmed: true)
        try store.setVisualIssue(true, for: run)
        let revision = store.revision
        try store.excludeFromLearning(true, for: run)
        XCTAssertGreaterThan(store.revision, revision)
        let excluded = try XCTUnwrap(ProgramRunLogStore.history(url: url, bottle: bottle).first)
        XCTAssertEqual(excluded.excludedFromLearning, true)
        XCTAssertEqual(excluded.visualIssue, true)
        try store.excludeFromLearning(false, for: run)
        let restored = try XCTUnwrap(ProgramRunLogStore.history(url: url, bottle: bottle).first)
        XCTAssertNil(restored.excludedFromLearning)
        XCTAssertEqual(restored.visualIssue, true)
    }
}
