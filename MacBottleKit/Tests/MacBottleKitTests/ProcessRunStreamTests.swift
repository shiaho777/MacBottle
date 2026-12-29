//
//  ProcessRunStreamTests.swift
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

import XCTest
@testable import MacBottleKit

final class ProcessRunStreamTests: XCTestCase {
    private func makeLogFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(component: "macbottle-runstream-\(UUID().uuidString).log")
        try Data().write(to: url)
        return url
    }

    func testProcessCompletionDoesNotWaitForInheritedOutputHandles() async throws {
        for quiet in [true, false] {
            let log = try makeLogFile()
            defer { try? FileManager.default.removeItem(at: log) }
            let child = Process()
            child.executableURL = URL(filePath: "/bin/sh")
            child.arguments = ["-c", "sleep 4 & printf final-output; exit 37"]
            let start = Date()
            let stream = try child.runStream(name: "fixture", fileHandle: FileHandle(forWritingTo: log),
                                             quiet: quiet, systemLog: false)
            var status: Int32?
            for await event in stream {
                if case .terminated(let result) = event { status = result.terminationStatus }
            }
            XCTAssertEqual(status, 37)
            XCTAssertLessThan(Date().timeIntervalSince(start), 3)
            XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).hasSuffix("final-output\n")
                          || String(contentsOf: log, encoding: .utf8).hasSuffix("final-output"))
        }
    }

    func testQuietRunWithFileHandleCapturesOutputToLog() async throws {
        let logURL = try makeLogFile()
        defer { try? FileManager.default.removeItem(at: logURL) }
        let handle = try FileHandle(forWritingTo: logURL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["pvzhe-capture-ok"]

        let stream = try process.runStream(
            name: "echo",
            fileHandle: handle,
            quiet: true,
            systemLog: false
        )
        for await _ in stream {}

        let data = try Data(contentsOf: logURL)
        let content = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(content.contains("pvzhe-capture-ok"), "run log was missing process output: \(content)")
    }

    func testMeasuresEarlyAndLateFramesAcrossCaptureLimit() async throws {
        let url = try makeLogFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = FrameTimeRecorder()
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sh")
        child.arguments = ["-c", """
            printf 'frame time: 140 ms\\n'
            head -c 14000000 /dev/zero
            printf '\\n'
            awk 'BEGIN { for (i=0; i<10100; i++) print "frame time: 10 ms" }'
            printf 'frame time: ' >&2
            printf '80 ms' >&2
            """]
        let stream = try child.runStream(name: "long log", fileHandle: FileHandle(forWritingTo: url),
                                         quiet: true, systemLog: false, frameRecorder: frames)
        for await _ in stream {}
        let stats = try XCTUnwrap(frames.finish())
        XCTAssertEqual(stats.sampleCount, 10_102)
        XCTAssertEqual(stats.maximumMilliseconds, 140)
        XCTAssertEqual(stats.p99Milliseconds, 10)
        XCTAssertEqual(stats.slowFrameCount, 2)
        let log = try Data(contentsOf: url)
        XCTAssertLessThan(log.count, 13_000_000)
        let start = try XCTUnwrap(String(bytes: log.prefix(4096), encoding: .utf8))
        let tail = try XCTUnwrap(String(bytes: log.suffix(252_000), encoding: .utf8))
        XCTAssertTrue(start.contains("frame time: 140 ms"))
        XCTAssertTrue(tail.contains("log truncated"))
        XCTAssertTrue(tail.contains("frame time: 10 ms"))
    }

    func testQuietRunWithoutFileHandleStaysSilent() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["quiet-discarded"]

        let stream = try process.runStream(
            name: "echo",
            fileHandle: nil,
            quiet: true,
            systemLog: false
        )
        for await _ in stream {}
    }

    func testVerboseRunMeasuresBothOutputStreams() async throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sh")
        child.arguments = ["-c", """
            awk 'BEGIN {for(i=0;i<99;i++) print "frametime: 12 ms"}'; printf 'frame: 81 ms' >&2
            """]
        let frames = FrameTimeRecorder()
        let stream = try child.runStream(name: "frame probe", fileHandle: nil, systemLog: false, frameRecorder: frames)
        for await _ in stream {}
        let stats = try XCTUnwrap(frames.finish())
        XCTAssertEqual(stats.sampleCount, 100)
        XCTAssertEqual(stats.slowFrameCount, 1)
        XCTAssertEqual(stats.maximumMilliseconds, 81)
    }
}
