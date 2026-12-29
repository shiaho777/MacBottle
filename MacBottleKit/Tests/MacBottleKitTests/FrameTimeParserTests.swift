//
//  FrameTimeParserTests.swift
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

final class FrameTimeParserTests: XCTestCase {
    func testOnlyExplicitFrameDurationsAreFrameSamples() {
        let log = "shader compilation: 120 ms\nnetwork latency: 80 ms\nFPS: 60\nframetime: 16 ms"
        XCTAssertEqual(FrameTimeParser.parse(log), [16])
        XCTAssertTrue(FrameTimeParser.parse("average frame time: 18 ms\np95 frametime 40 ms").isEmpty)
        XCTAssertNil(FrameTimeParser.stats(FrameTimeParser.parse(log)))
    }

    func testSessionSampleLimit() {
        XCTAssertEqual(FrameTimeParser.parse(String(repeating: "frame 8 ms\n", count: 10_010)).count, 10_000)
    }

    func testPrefersExplicitFrameTimeOverFPSOnSameLine() {
        let samples = FrameTimeParser.parse("frametime 12.5 ms (FPS: 80)")
        XCTAssertEqual(samples, [12.5])
    }

    func testParsesBareMilliseconds() {
        XCTAssertEqual(FrameTimeParser.parse("frame 8.0 ms"), [8.0])
    }

    func testWindowsFrameLinesKeepTheSameNumericAndAggregateRules() {
        let log = "frame time: 8.125 ms\r\nframetime=12 ms\r\nframe time: 30 ms p99\r\nFRAME time: 6 ms"
        XCTAssertEqual(FrameTimeParser.parse(log), [8.125, 12, 6])
        XCTAssertEqual(FrameTimeParser.sample(in: "frametime=111.25 ms\r"), 111.25)
        for invalid in ["", "+8", "1e3", ".5", "3.", "0", "0.0", "2.3.4", "nan", "inf"] {
            XCTAssertNil(FrameTimeParser.sample(in: "frame time: \(invalid) ms"))
        }
    }

    func testIgnoresImplausibleValues() {
        XCTAssertTrue(FrameTimeParser.parse("FPS: 0\nframetime 0 ms\n").isEmpty)
    }

    func testStatsP50P95AndOnePercentLow() {
        let stats = FrameTimeParser.stats(Array(repeating: [10.0, 20, 30, 40, 50], count: 20).flatMap { $0 })
        XCTAssertEqual(stats?.sampleCount, 100)
        XCTAssertEqual(stats?.averageMilliseconds ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(stats?.p50Milliseconds, 30)
        XCTAssertEqual(stats?.p95Milliseconds, 50)
        XCTAssertEqual(stats?.onePercentLowFPS ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(stats?.averageFPS ?? 0, 1_000.0 / 30.0, accuracy: 0.001)
    }

    func testTargetBasedLongFramesAndMixedCaseAcrossBufferEdges() throws {
        let recorder = FrameTimeRecorder(targetFPS: 30)
        recorder.append(Data("warning: not frame data\nFR".utf8), standardError: false)
        recorder.append(Data("AME time: 80 ms\n".utf8), standardError: false)
        let line = "frame time: 40 ms\n"
        recorder.append(Data(String(repeating: line, count: 99).utf8), standardError: true)
        let stats = try XCTUnwrap(recorder.finish())
        XCTAssertEqual(stats.targetFPS, 30)
        XCTAssertEqual(stats.slowFrameCount, 100)
        XCTAssertEqual(stats.overBudgetCount, 1)
        XCTAssertEqual(try XCTUnwrap(stats.longFramesPerMinute), 60 / 4.04, accuracy: 0.001)
        XCTAssertEqual(stats.sampleCount, 100)
    }

    func testIndependentOutputStreamsAndTruncatedLines() throws {
        let recorder = FrameTimeRecorder()
        recorder.append(Data("frame ti".utf8), standardError: false)
        recorder.append(Data("compiler 900 ms\nframe time: 111".utf8), standardError: true)
        recorder.append(Data("me: 66 ms\n".utf8), standardError: false)
        recorder.append(Data(" ms\n".utf8), standardError: true)
        recorder.append(Data(repeating: 97, count: 70_000), standardError: false)
        recorder.append(Data(("frame time: 999 ms\n" + String(repeating: "frame time: 10 ms\n", count: 98)).utf8),
                        standardError: false)
        let stats = try XCTUnwrap(recorder.finish())
        XCTAssertEqual(stats.sampleCount, 100)
        XCTAssertEqual(stats.maximumMilliseconds, 111)
        XCTAssertEqual(stats.slowFrameCount, 2)
        XCTAssertEqual(stats.p99Milliseconds, 66)
        XCTAssertEqual(recorder.finish(), stats)
    }

    func testMultiHourTimelinePreservesEarlyAndLateStalls() throws {
        let recorder = FrameTimeRecorder()
        recorder.append(Data("frame time: 140 ms\n".utf8), standardError: false, elapsed: 1)
        for minute in 1...240 {
            recorder.append(Data("frame time: 10 ms\n".utf8), standardError: false, elapsed: Double(minute * 60))
        }
        recorder.append(Data("frame time: 80 ms\n".utf8), standardError: false, elapsed: 14_490)
        let stats = try XCTUnwrap(recorder.finish())
        let windows = try XCTUnwrap(stats.windows)
        XCTAssertLessThanOrEqual(windows.count, 240)
        XCTAssertEqual(windows.reduce(0) { $0 + $1.sampleCount }, 242)
        XCTAssertEqual(windows.filter { $0.slowFrameCount > 0 }.map(\.maximumMilliseconds), [140, 80])
        XCTAssertEqual(stats.worstFrameOffsetSeconds, 1)
    }

    func testJavaPausesMatchFrameTimestampAcrossStreams() throws {
        let recorder = FrameTimeRecorder()
        recorder.recordJavaGCPauses(startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        recorder.append(Data("frametime=60 ms endUnixMs=1700000000460\n".utf8), standardError: false)
        recorder.append(Data("[1700000000430ms][info][gc       ] GC(2) Pause".utf8), standardError: true)
        let remaining = """
         Full (System.gc()) 50M->45M(68M) 12ms
        [1700000000445ms][info][gc,phases] GC(3) Y: Pause Mark Start (Major) 20.0ms
        [1700000000451ms][info][gc,phases] GC(3) O: Pause Mark End 0.005ms
        [1700000000470ms][info][gc,phases] GC(3) Concurrent Mark 40.0ms
        [1700000000500ms][info][gc] GC(4) Pause Young (Normal) 9.0ms
        """
        recorder.append(Data(remaining.utf8), standardError: true)
        _ = recorder.finish()

        let stats = try XCTUnwrap(recorder.javaGCPauses)
        XCTAssertEqual(stats.pauseCount, 4)
        XCTAssertEqual(stats.totalMilliseconds, 41.005, accuracy: 0.001)
        XCTAssertEqual(stats.longestMilliseconds, 20)
        let slowest = try XCTUnwrap(stats.slowestFrame)
        XCTAssertEqual(slowest.frameMilliseconds, 60)
        XCTAssertEqual(slowest.offsetSeconds, 0.46, accuracy: 0.0001)
        XCTAssertEqual(slowest.overlapMilliseconds, 27, accuracy: 0.001)
    }

    func testJavaPauseOverlapRequiresTimestampOnSlowestFrame() throws {
        let recorder = FrameTimeRecorder()
        XCTAssertNil(recorder.javaGCPauses)
        recorder.recordJavaGCPauses(startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        recorder.append(Data("frametime=40 ms endUnixMs=1700000000650\n".utf8), standardError: false)
        XCTAssertEqual(recorder.javaGCPauses?.slowestFrame?.overlapMilliseconds, 0)
        recorder.append(Data("frametime=90 ms\n".utf8), standardError: false)
        XCTAssertNil(recorder.javaGCPauses?.slowestFrame)
    }

    func testLegacyStatsRemainReadable() throws {
        let data = Data("""
            {"sampleCount":120,"averageMilliseconds":16,"p50Milliseconds":16,"p95Milliseconds":20,"onePercentLowFPS":40}
            """.utf8)
        let stats = try JSONDecoder().decode(FrameTimeParser.Stats.self, from: data)
        XCTAssertEqual(stats.sampleCount, 120)
        XCTAssertNil(stats.slowFrameCount)
        XCTAssertNil(stats.windows)
    }

    func testMetalTraceKeepsDisplayIntervalsByLayer() throws {
        let schema = MetalFrameTrace.intervalSchema
        let metric = "metal-performance-overview-layer-per-frame-interval-metric-name"
        let rows = (0...100).map { sample -> String in
            let time = 1_000_000_000 + sample * 16_000_000
            if sample == 0 {
                return """
                    <row><start-time id="1">\(time)</start-time><duration id="2">16000000</duration>
                    <\(metric) id="3">On Display</\(metric)>
                    <process id="4"><pid>612</pid><device-session>TODO</device-session></process>
                    <process-name id="5">wine</process-name><uint64 id="6">456</uint64></row>
                    """
            }
            let duration = sample == 100 ? "<duration>84000000</duration>" : "<duration ref=\"2\"/>"
            return """
                <row><start-time>\(time)</start-time>\(duration)<\(metric) ref="3"/>
                <process ref="4"/><process-name ref="5"/><uint64 ref="6"/></row>
                <row><start-time>\(time)</start-time><duration>200000000</duration>
                <\(metric)>GPU Begin to End</\(metric)><process ref="4"/><uint64 ref="6"/></row>
                """
        }.joined()
        let xml = """
            <trace-query-result><node xpath="/trace-toc/run[4]/data/table[1]"><schema name="\(schema)"/>\(rows)
            <row><start-time ref="1"/><duration>96000000</duration><\(metric) ref="3"/>
            <process ref="4"/><process-name ref="5"/><uint64>999</uint64></row>
            </node></trace-query-result>
            """
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".xml")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(xml.utf8).write(to: file)
        let layers = try MetalFrameTrace.parse(file, targetFPS: 30)
        let layer = try XCTUnwrap(layers.first)
        XCTAssertEqual(layer.stats.targetFPS, 30)
        XCTAssertEqual(layer.stats.overBudgetCount, 1)
        XCTAssertEqual(layers.count, 1)
        XCTAssertEqual(layer.traceRun, 4)
        XCTAssertEqual(layer.processID, 612)
        XCTAssertEqual(layer.layerID, 456)
        XCTAssertEqual(layer.stats.sampleCount, 101)
        XCTAssertEqual(layer.stats.slowFrameCount, 1)
        XCTAssertEqual(layer.stats.maximumMilliseconds, 84)
        XCTAssertEqual(layer.stats.worstFrameOffsetSeconds, 2.6)
    }

    func testOverviewSignalsRequireMatchedProcessUnitsAndLayer() throws {
        let json = Data("""
        {"layers":[{"pid":9,"cpuTimeMS":14,"gpuTimeMS":3,"frameIntervalMS":16},
        {"pid":7,"cpuTimeNS":4000000,"gpuTimeUS":15000,"frameTimeMS":16,
        "memoryBudgetBytes":100,"memoryUsedBytes":91},{"pid":7,"cpuTimeMS":18}]}
        """.utf8)
        XCTAssertEqual(try MetalOverview.parse(json, pid: 7).signals, [.gpu, .memory])
        XCTAssertEqual(try MetalOverview.parse(json, pid: 9).signals, [.cpu])
        let unknown = Data(#"{"pid":7,"cpuTime":20,"gpuTime":2,"frameTimeMS":22}"#.utf8)
        XCTAssertTrue(try MetalOverview.parse(unknown, pid: 7).signals.isEmpty)
    }

    func testMetalOverviewIsolatesProcessesAndKeepsOriginalUnits() throws {
        let json = Data("""
        {"gpuMs":900,"layers":[{"pid":80,"cpuMS":91},{"pid":42,"GPU time (ns)":123,
        "cpuBusy":true,"diskReadBytes":50,"timeline":[{"gpu":100}]}]}
        """.utf8)
        let report = try MetalOverview.parse(json, pid: 42)
        XCTAssertEqual(report.processID, 42)
        XCTAssertEqual(report.fields, ["layers[1].GPU time (ns) = 123", "layers[1].diskReadBytes = 50"])
        XCTAssertThrowsError(try MetalOverview.parse(json, pid: 900))
        let unscoped = try MetalOverview.parse(Data(#"{"memoryMB":12}"#.utf8), pid: 42)
        XCTAssertNil(unscoped.processID)
        XCTAssertThrowsError(try MetalOverview.parse(Data(#"{"label":"fps"}"#.utf8), pid: nil))
    }

    func testEmptyStats() {
        XCTAssertNil(FrameTimeParser.stats([]))
    }
}

extension RuntimeRecoveryTests {
    @MainActor
    func testRepeatedHitchesBreakTiesOnlyForLongMatchedSessions() throws {
        try installFixture()
        let url = prefix.appending(path: "game.exe")
        try LaunchEnginePolicyTests.writePEFixture(optionalHeaderMagic: 0x20b, to: url)
        let bottle = Bottle(bottleUrl: prefix, inFlight: true)
        defer { ProgramRunLogStore.shared.clearBottle(bottle) }
        var smooth = try measuredRun(bottle: bottle, url: url, renderer: .dxvk, milliseconds: 24)
        var previous = try measuredRun(bottle: bottle, url: url, renderer: .wined3d, milliseconds: 24)
        previous.choiceSource = .verified
        let recorder = FrameTimeRecorder()
        recorder.append(Data(String(repeating: "frame 24 ms\n", count: 2_348).utf8), standardError: false)
        recorder.append(Data("frame 101 ms\nframe 102 ms\n".utf8), standardError: false)
        let hitches = try XCTUnwrap(recorder.finish())
        XCTAssertEqual(hitches.hitchCount, 2)
        XCTAssertEqual(try XCTUnwrap(hitches.hitchesPerMinute), 120 / 56.555, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(hitches.steadyHitchesPerMinute), 120 / 51.539, accuracy: 0.001)
        let loading = FrameTimeRecorder()
        loading.append(Data("frame 200 ms\nframe 201 ms\n".utf8), standardError: false)
        loading.append(Data(String(repeating: "frame 24 ms\n", count: 2_348).utf8), standardError: false)
        XCTAssertEqual(loading.finish()?.hitchCount, 2)
        XCTAssertEqual(loading.finish()?.steadyHitchesPerMinute, 0)
        func pick(_ other: ProgramRunRecord, _ goal: LearningGoal) -> RecipeRenderer? {
            var history = [smooth, previous, smooth, other]
            for index in history.indices {
                history[index].id = UUID()
                history[index].startedAt = Date(timeIntervalSince1970: Double(index + 1))
            }
            var settings = ProgramSettings()
            settings.learningGoal = goal
            let planner = CompatibilityPlanner.make(url: url, bottle: bottle.settings, settings: settings,
                                                     recipe: nil, arguments: [])
            return planner.ranked(engines: [engine], history: history).first?.renderer
        }
        var intermittent = previous
        previous.frameStats = hitches
        XCTAssertEqual(pick(intermittent, .balanced), .wined3d)
        XCTAssertEqual(pick(previous, .throughput), .wined3d)
        XCTAssertEqual(pick(previous, .balanced), .dxvk)
        intermittent.frameStats = hitches
        intermittent.frameStats?.hitchCount = nil
        XCTAssertEqual(pick(intermittent, .balanced), .wined3d)
        smooth.frameStats?.measuredSeconds = 10
        XCTAssertEqual(pick(previous, .balanced), .wined3d)
    }
}
