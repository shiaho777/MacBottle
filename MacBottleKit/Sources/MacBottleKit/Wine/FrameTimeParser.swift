//
//  FrameTimeParser.swift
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

public enum FrameTimeParser {
    public struct Window: Codable, Sendable, Hashable {
        public let startSeconds: Int
        public internal(set) var sampleCount: Int
        public internal(set) var slowFrameCount: Int
        public internal(set) var maximumMilliseconds: Double
    }

    public struct Stats: Codable, Sendable, Hashable {
        public let sampleCount: Int
        public let averageMilliseconds: Double
        public let p50Milliseconds: Double
        public let p95Milliseconds: Double
        public let onePercentLowFPS: Double

        public internal(set) var p99Milliseconds: Double?
        public internal(set) var maximumMilliseconds: Double?
        public internal(set) var slowFrameCount: Int?
        public internal(set) var worstFrameOffsetSeconds: Double?
        public internal(set) var source: String?
        public internal(set) var measuredSeconds: Double?
        public internal(set) var targetFPS: Int?
        public internal(set) var overBudgetCount: Int?
        public internal(set) var hitchCount: Int?
        public internal(set) var steadyHitchCount: Int?
        public internal(set) var steadySeconds: Double?

        var steadyHitchesPerMinute: Double? {
            guard let steadySeconds, steadySeconds.isFinite, steadySeconds >= 30, let measuredSeconds,
                  steadySeconds <= measuredSeconds, let steadyHitchCount, let hitchCount,
                  (0...sampleCount).contains(hitchCount), (0...hitchCount).contains(steadyHitchCount) else {
                return nil
            }
            return Double(steadyHitchCount) * 60 / steadySeconds
        }

        public var hitchesPerMinute: Double? {
            guard let measuredSeconds, measuredSeconds.isFinite, measuredSeconds > 0,
                  let hitchCount, (0...sampleCount).contains(hitchCount) else { return nil }
            return Double(hitchCount) * 60 / measuredSeconds
        }

        public var longFramesPerMinute: Double? {
            guard let measuredSeconds, measuredSeconds > 0, let overBudgetCount else { return nil }
            return Double(overBudgetCount) * 60 / measuredSeconds
        }

        public internal(set) var windowSeconds: Int?
        public internal(set) var windows: [Window]?

        public var averageFPS: Double {
            averageMilliseconds > 0 ? 1_000 / averageMilliseconds : 0
        }
    }

    private static let frameTimeRegex = try? NSRegularExpression(
        pattern: #"(?i)\bframe(?:\s*time)?\s*[:=]?\s*([0-9]+(?:\.[0-9]+)?)\s*ms\b"#
    )

    private static let aggregateRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(?:avg|average|mean|median|min|max|percentile|p\d{2,3})\b"#
    )

    public static func parse(_ text: String) -> [Double] {
        var samples: [Double] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let text = String(line)
            if let duration = sample(in: text) {
                samples.append(duration)
                if samples.count == 10_000 { break }
            }
        }
        return samples
    }

    static func sample(in text: String) -> Double? {
        if let duration = plainDuration(text) { return duration }
        guard text.range(of: "frame", options: .caseInsensitive) != nil else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard aggregateRegex?.firstMatch(in: text, range: range) == nil,
              let duration = firstDouble(in: text, regex: frameTimeRegex), duration.isFinite, duration > 0 else {
            return nil
        }
        return duration
    }

    private static func plainDuration(_ text: String) -> Double? {
        let bytes = text.utf8
        let prefix = bytes.starts(with: "frametime=".utf8) ? "frametime=" : "frame time: "
        guard bytes.starts(with: prefix.utf8) else { return nil }
        let body = bytes.dropFirst(prefix.utf8.count).dropLast(bytes.last == UInt8(ascii: "\r") ? 1 : 0)
        guard body.suffix(3).elementsEqual(" ms".utf8) else { return nil }
        let number = body.dropLast(3)
        let point = UInt8(ascii: ".")
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        guard number.first != point, number.last != point,
              number.allSatisfy({ $0 == point || digits.contains($0) }),
              let decimal = String(bytes: number, encoding: .utf8),
              let value = Double(decimal), value.isFinite, value > 0 else { return nil }
        return value
    }

    public static func stats(_ samples: [Double]) -> Stats? {
        guard samples.count >= 100, samples.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let sorted = samples.sorted()
        let average = sorted.reduce(0, +) / Double(sorted.count)
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        // "1% low" = the average of the slowest 1% of frames, converted
        // back to FPS. With few samples, the single slowest frame is the
        // honest floor.
        let slowCount = max(1, Int(Double(sorted.count) * 0.01))
        let slowest = sorted.suffix(slowCount)
        let slowAverage = slowest.reduce(0, +) / Double(slowest.count)
        return Stats(
            sampleCount: sorted.count,
            averageMilliseconds: average,
            p50Milliseconds: p50,
            p95Milliseconds: p95,
            onePercentLowFPS: slowAverage > 0 ? 1_000 / slowAverage : 0,
            p99Milliseconds: percentile(sorted, 0.99),
            measuredSeconds: average * Double(sorted.count) / 1_000,
            hitchCount: samples.lazy.filter { $0 > 100 }.count
        )
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int(ceil(Double(sorted.count) * fraction)) - 1
        let index = min(sorted.count - 1, max(0, rank))
        return sorted[index]
    }

    private static func firstDouble(in text: String, regex: NSRegularExpression?) -> Double? {
        guard let regex else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges == 2,
              let valueRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[valueRange])
    }

}

public final class FrameTimeRecorder: Sendable {
    private struct Bucket {
        var count = 0
        var total = 0.0
        var mean: Double { total / Double(count) }
    }

    fileprivate struct Distribution {
        private var buckets: [Int: Bucket] = [:]
        var count = 0
        var total = 0.0
        var maximum = 0.0
        var worstOffset = 0.0
        var slowCount = 0
        var targetFPS = 60
        var overBudgetCount = 0
        var hitchCount = 0
        var steadyStart: Double?
        var steadyHitches = 0
        var windowSeconds = 30
        var windows: [Int: FrameTimeParser.Window] = [:]

        mutating func updateWindow(duration: Double, offset: Double) {
            let seconds = Int(offset)
            while seconds / windowSeconds >= 240 {
                windowSeconds *= 2
                var merged: [Int: FrameTimeParser.Window] = [:]
                for window in windows.values {
                    let start = window.startSeconds / windowSeconds * windowSeconds
                    var group = merged[start] ?? .init(startSeconds: start, sampleCount: 0, slowFrameCount: 0,
                                                       maximumMilliseconds: 0)
                    group.sampleCount += window.sampleCount
                    group.slowFrameCount += window.slowFrameCount
                    group.maximumMilliseconds = max(group.maximumMilliseconds, window.maximumMilliseconds)
                    merged[start] = group
                }
                windows = merged
            }
            let start = seconds / windowSeconds * windowSeconds
            var window = windows[start] ?? .init(startSeconds: start, sampleCount: 0, slowFrameCount: 0,
                                                 maximumMilliseconds: 0)
            window.sampleCount += 1
            if duration > 33.3 { window.slowFrameCount += 1 }
            window.maximumMilliseconds = max(window.maximumMilliseconds, duration)
            windows[start] = window
        }

        mutating func add(_ duration: Double, offset: Double) {
            guard duration.isFinite, duration > 0 else { return }
            let key = Int((log2(min(max(duration, 0.001), 1_000_000)) * 1024).rounded())
            buckets[key, default: Bucket()].count += 1
            buckets[key, default: Bucket()].total += duration
            updateWindow(duration: duration, offset: offset)
            count += 1
            if total >= 5_000 {
                if steadyStart == nil { steadyStart = total }
                if duration > 100 { steadyHitches += 1 }
            }
            total += duration
            if duration > 33.3 { slowCount += 1 }
            if duration > 2_000 / Double(targetFPS) { overBudgetCount += 1 }
            if duration > 100 { hitchCount += 1 }
            if duration > maximum {
                maximum = duration
                worstOffset = offset
            }
        }

        func stats(source: String) -> FrameTimeParser.Stats? {
            guard count >= 100 else { return nil }
            let sorted = buckets.sorted { $0.key < $1.key }.map(\.value)
            func percentile(_ fraction: Double) -> Double {
                let rank = Int(ceil(Double(count) * fraction))
                var cumulative = 0
                for bucket in sorted {
                    cumulative += bucket.count
                    if cumulative >= rank { return bucket.mean }
                }
                return maximum
            }
            let slowest = max(1, count / 100)
            var remaining = slowest
            var tail = 0.0
            for bucket in sorted.reversed() {
                let take = min(remaining, bucket.count)
                tail += Double(take) * bucket.mean
                remaining -= take
                if remaining == 0 { break }
            }
            return .init(sampleCount: count, averageMilliseconds: total / Double(count),
                         p50Milliseconds: percentile(0.50), p95Milliseconds: percentile(0.95),
                         onePercentLowFPS: 1_000 * Double(slowest) / tail, p99Milliseconds: percentile(0.99),
                         maximumMilliseconds: maximum, slowFrameCount: slowCount,
                         worstFrameOffsetSeconds: worstOffset, source: source, measuredSeconds: total / 1_000,
                         targetFPS: targetFPS, overBudgetCount: overBudgetCount, hitchCount: hitchCount,
                         steadyHitchCount: steadyHitches, steadySeconds: steadyStart.map { (total - $0) / 1_000 },
                         windowSeconds: windowSeconds,
                         windows: windows.values.sorted { $0.startSeconds < $1.startSeconds })
        }
    }

    private struct Lines {
        var partial = Data()
        var skipping = false

        mutating func consume(_ data: Data, line: (UnsafeRawBufferPointer) -> Void) {
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let base = bytes.baseAddress else { return }
                var start = 0
                while start < bytes.count {
                    let newline = memchr(base + start, 10, bytes.count - start)
                    let end = newline.map { base.distance(to: $0) } ?? bytes.count
                    if !skipping {
                        if partial.count + end - start > 65_536 {
                            partial.removeAll(keepingCapacity: true)
                            skipping = true
                        } else if partial.isEmpty, newline != nil {
                            line(UnsafeRawBufferPointer(rebasing: bytes[start..<end]))
                        } else {
                            partial.append(contentsOf: bytes[start..<end])
                            if newline != nil {
                                partial.withUnsafeBytes(line)
                                partial.removeAll(keepingCapacity: true)
                            }
                        }
                    }
                    guard newline != nil else { break }
                    skipping = false
                    start = end + 1
                }
            }
        }
    }

    private struct State {
        var output = Lines()
        var error = Lines()
        var game = Distribution()
        var firstSample: Double?
        var javaGC: JavaGCPauseRecorder?
    }

    private let state = LockedBox(State())
    private let started = ProcessInfo.processInfo.systemUptime
    private static let pauseMarker = Data(" Pause ".utf8)

    init(targetFPS: Int = 60) {
        if (1...360).contains(targetFPS) { state.withLock { $0.game.targetFPS = targetFPS } }
    }

    private static func containsFrame(_ line: UnsafeRawBufferPointer) -> Bool {
        guard line.count >= 8 else { return false }
        for offset in 0...(line.count - 5) where line[offset] | 32 == 102 {
            if line[offset + 1] | 32 == 114, line[offset + 2] | 32 == 97,
               line[offset + 3] | 32 == 109, line[offset + 4] | 32 == 101 { return true }
        }
        return false
    }

    func recordJavaGCPauses(startedAt: Date) {
        state.withLock { $0.javaGC = JavaGCPauseRecorder(startedAt: startedAt) }
    }

    func append(_ data: Data, standardError: Bool, elapsed: Double? = nil) {
        let offset = elapsed ?? (ProcessInfo.processInfo.systemUptime - started)
        state.withLock { state in
            func consume(_ data: UnsafeRawBufferPointer) {
                if standardError, state.javaGC != nil, data.first == 91,
                   Data(data).range(of: Self.pauseMarker) != nil,
                   let text = String(bytes: data, encoding: .utf8), state.javaGC?.recordPause(text) == true {
                    return
                }
                guard Self.containsFrame(data) else { return }
                if let text = String(bytes: data, encoding: .utf8), let duration = FrameTimeParser.sample(in: text) {
                    if state.firstSample == nil { state.firstSample = offset }
                    state.game.add(duration, offset: offset)
                    state.javaGC?.recordFrame(text, duration: duration)
                }
            }
            if standardError {
                state.error.consume(data, line: consume)
            } else {
                state.output.consume(data, line: consume)
            }
        }
    }

    var startupSamples: (count: Int, first: Double?) {
        state.withLock { ($0.game.count, $0.firstSample) }
    }

    func finish() -> FrameTimeParser.Stats? {
        for stderr in [false, true] { append(Data([10]), standardError: stderr) }
        return state.withLock { $0.game.stats(source: "program") }
    }

    var javaGCPauses: JavaGCPauseStats? {
        state.withLock { $0.javaGC?.summary }
    }
}

public struct JavaGCPauseStats: Codable, Hashable, Sendable {
    public struct FrameOverlap: Codable, Hashable, Sendable {
        public let frameMilliseconds: Double
        public let offsetSeconds: Double
        public let overlapMilliseconds: Double
    }

    public internal(set) var pauseCount = 0
    public internal(set) var totalMilliseconds = 0.0
    public internal(set) var longestMilliseconds = 0.0
    public internal(set) var slowestFrame: FrameOverlap?
}

struct JavaGCPauseRecorder {
    private struct Interval {
        let end: Double
        let duration: Double
        var start: Double { end - duration }
    }

    private static let pauseLine = try? NSRegularExpression(
        pattern: #"^\[(\d{13})ms\]\[info *\]\[gc(?:,phases)? *\] GC\(\d+\) "#
            + #"(?:[YO]: )?Pause .*? (\d+(?:\.\d+)?)ms\s*$"#
    )
    private static let frameEnd = try? NSRegularExpression(pattern: #"\bendUnixMs=(\d{13})\b"#)
    private static let intervalLimit = 8_192
    private let startTime: Double
    private var stats = JavaGCPauseStats()
    private var intervals: [Interval] = []
    private var untrackedStart: Double?
    private var longestFrameDuration = 33.3
    private var longestFrame: Interval?

    init(startedAt: Date) {
        startTime = startedAt.timeIntervalSince1970 * 1_000
    }

    mutating func recordPause(_ line: String) -> Bool {
        guard let match = Self.pauseLine?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let time = Range(match.range(at: 1), in: line), let end = Double(line[time]), end >= startTime,
              let length = Range(match.range(at: 2), in: line), let duration = Double(line[length]),
              end - duration + 1 >= startTime else { return false }
        stats.pauseCount += 1
        stats.totalMilliseconds += duration
        stats.longestMilliseconds = max(stats.longestMilliseconds, duration)
        if duration > 1 {
            let interval = Interval(end: end, duration: duration)
            if intervals.count < Self.intervalLimit {
                intervals.append(interval)
            } else {
                untrackedStart = min(untrackedStart ?? interval.start, interval.start)
            }
        }
        return true
    }

    mutating func recordFrame(_ line: String, duration: Double) {
        guard duration > longestFrameDuration else { return }
        longestFrameDuration = duration
        longestFrame = nil
        guard let match = Self.frameEnd?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let time = Range(match.range(at: 1), in: line), let end = Double(line[time]),
              end - duration + 1 >= startTime, end <= Date().timeIntervalSince1970 * 1_000 else { return }
        longestFrame = Interval(end: end, duration: duration)
    }

    var summary: JavaGCPauseStats {
        var result = stats
        if let frame = longestFrame, frame.end < (untrackedStart ?? Double.infinity) {
            let matches = intervals.filter { min(frame.end, $0.end) - max(frame.start, $0.start) > 1 }
            var overlap = 0.0
            var coveredUntil = frame.start
            for pause in matches.sorted(by: { $0.start < $1.start }) {
                let end = min(frame.end, pause.end)
                overlap += max(0, end - max(pause.start, coveredUntil))
                coveredUntil = max(end, coveredUntil)
            }
            result.slowestFrame = .init(frameMilliseconds: frame.duration,
                                        offsetSeconds: (frame.end - startTime) / 1_000,
                                        overlapMilliseconds: overlap)
        }
        return result
    }
}

public enum MetalFrameTrace {
    public struct Layer: Codable, Hashable, Identifiable, Sendable {
        public let traceRun: Int
        public let processID: Int32
        public let processName: String
        public let layerID: UInt64
        public let stats: FrameTimeParser.Stats

        public var id: String { "\(traceRun)/\(processID)/\(layerID)" }
    }

    public static let intervalSchema = "metal-perf-overview-layer-per-frame-interval-metric"

    public static func load(_ url: URL, targetFPS: Int = 60) async throws -> [Layer] {
        if url.pathExtension.lowercased() != "trace" { return try parse(url, targetFPS: targetFPS) }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "MacBottle-Metal-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let xml = directory.appending(path: "frames.xml")
        let result = try await ProcessRunner.run(
            executable: URL(filePath: "/usr/bin/xcrun"),
            arguments: ["xctrace", "export", "--input", url.path, "--xpath",
                        "/trace-toc/run/data/table[@schema='\(intervalSchema)']", "--output", xml.path],
            timeout: .seconds(60)
        )
        guard result.isSuccess else {
            throw traceError(String(localized: "runtime.metalTraceExportError", defaultValue:
                "Could not export the trace. Install Xcode Instruments or import its Game Performance Overview XML."))
        }
        return try parse(xml, targetFPS: targetFPS)
    }

    static func parse(_ url: URL, targetFPS: Int = 60) throws -> [Layer] {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 128 * 1024 * 1024,
              let stream = InputStream(url: url) else { throw CocoaError(.fileReadTooLarge) }
        let parser = XMLParser(stream: stream)
        let reader = MetalFrameXMLReader()
        reader.targetFPS = (1...360).contains(targetFPS) ? targetFPS : 60
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { throw parser.parserError ?? CocoaError(.fileReadCorruptFile) }
        let layers = reader.layers
        guard !layers.isEmpty else {
            throw traceError(String(localized: "runtime.metalTraceNoFrames",
                                    defaultValue: "The trace has no Metal layer with at least 100 On Display samples."))
        }
        return layers
    }

    private static func traceError(_ message: String) -> CocoaError {
        CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private final class MetalFrameXMLReader: NSObject, XMLParserDelegate {
    private enum Column: String {
        case start = "start-time"
        case duration
        case metric = "metal-performance-overview-layer-per-frame-interval-metric-name"
        case process
        case name = "process-name"
        case layer = "uint64"
    }

    private struct LayerKey: Hashable {
        let traceRun: Int
        let processID: Int32
        let layerID: UInt64
    }

    private struct LayerData {
        let name: String
        var lastStart: UInt64?
        var distribution = FrameTimeRecorder.Distribution()
    }

    var targetFPS = 60
    private var traceRun = 0
    private var nodeCount = 0
    private var matchesSchema = false
    private var depth = 0
    private var rowDepth: Int?
    private var fields: [Column: String] = [:]
    private var references: [String: String] = [:]
    private var layerData: [LayerKey: LayerData] = [:]
    private var column: Column?
    private var id: String?
    private var pidID: String?
    private var raw = ""
    private var readsText = false

    var layers: [MetalFrameTrace.Layer] {
        layerData.compactMap { key, data in
            guard let stats = data.distribution.stats(source: "metalTrace") else { return nil }
            return MetalFrameTrace.Layer(traceRun: key.traceRun, processID: key.processID, processName: data.name,
                                         layerID: key.layerID, stats: stats)
        }.sorted {
            if $0.stats.sampleCount != $1.stats.sampleCount { return $0.stats.sampleCount > $1.stats.sampleCount }
            return ($0.traceRun, $0.processID, $0.layerID) < ($1.traceRun, $1.processID, $1.layerID)
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        depth += 1
        if depth > 32 { parser.abortParsing() }
        if depth == 2, name == "node" {
            nodeCount += 1
            let run = attributes["xpath"]?.components(separatedBy: "/run[").dropFirst().first
            traceRun = run?.split(separator: "]").first.flatMap { Int($0) } ?? nodeCount
            references.removeAll(keepingCapacity: true)
            matchesSchema = false
        } else if depth == 3, name == "schema" {
            matchesSchema = attributes["name"] == MetalFrameTrace.intervalSchema
        } else if depth == 3, name == "row", matchesSchema {
            rowDepth = depth
            fields.removeAll(keepingCapacity: true)
        } else if let rowDepth, depth == rowDepth + 1, let field = Column(rawValue: name) {
            column = field
            id = attributes["id"]
            raw = attributes["ref"].flatMap { references[$0] } ?? ""
            readsText = field != .process && attributes["ref"] == nil
        } else if let rowDepth, depth == rowDepth + 2, column == .process, name == "pid" {
            pidID = attributes["id"]
            raw = attributes["ref"].flatMap { references[$0] } ?? ""
            readsText = attributes["ref"] == nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readsText, raw.utf8.count < 512 { raw += string.prefix(512) }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        guard let rowDepth else { return }
        if depth == rowDepth + 1, let column {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            fields[column] = value
            if let id { references[id] = value }
            readsText = false
            self.column = nil
        } else if depth == rowDepth + 2, column == .process, name == "pid" {
            if let pidID { references[pidID] = raw.trimmingCharacters(in: .whitespacesAndNewlines) }
            pidID = nil
            readsText = false
        } else if depth == rowDepth {
            if references.count > 800_000 || layerData.count > 256 { parser.abortParsing() }
            addDisplayInterval()
            self.rowDepth = nil
        }
    }

    private func addDisplayInterval() {
        guard fields[.metric] == "On Display", let process = fields[.process].flatMap(Int32.init), process > 0,
              let layer = fields[.layer].flatMap(UInt64.init), let start = fields[.start].flatMap(UInt64.init),
              let duration = fields[.duration].flatMap(UInt64.init), duration > 0 else { return }
        let key = LayerKey(traceRun: traceRun, processID: process, layerID: layer)
        var data = layerData.removeValue(forKey: key) ?? LayerData(name: fields[.name] ?? "")
        if start != data.lastStart {
            data.distribution.targetFPS = targetFPS
            data.distribution.add(Double(duration) / 1_000_000, offset: Double(start) / 1_000_000_000)
            data.lastStart = start
        }
        layerData[key] = data
    }
}

public struct RuntimePerformance: Codable, Sendable, Hashable {
    public struct Frames: Codable, Sendable, Hashable {
        public let source: String
        public let sessions: Int
        public let p95: Double
        public let p99: Double
        public let onePercentLowFPS: Double

        public let recentCostMilliseconds: Double?
        public var medianAverageMilliseconds: Double?
        public var recentHitchesPerMinute: Double?
        public var comparisonCost: Double?
        public var variation: Double?
        public var cachePhase: CachePhase?
        public var readAhead: Bool?
        public var targetFPS: Int?
        public var limit: Int?

        public var medianCostMilliseconds: Double {
            0.3 * p95 + 0.4 * p99 + 0.3 * (1_000 / onePercentLowFPS)
        }

        public var costMilliseconds: Double {
            max(medianCostMilliseconds, recentCostMilliseconds ?? 0)
        }
    }

    public let attempts: Int
    public let starts: Int
    public let crashes: Int
    public let completions: Int
    public let frames: Frames?
    public let compared: Bool
    public var goal: LearningGoal?
    public var closeToBest: Bool?
    public var heldPrevious: Bool?
    public var comparisonCount: Int?
    public var skippedFrames: Int?
    public var medianSpawnSeconds: Double?

    public var crashRate: Double { Double(crashes) / Double(max(1, attempts)) }
    public var startupRate: Double { Double(starts) / Double(max(1, attempts)) }
    var completionRate: Double { Double(completions) / Double(max(1, attempts)) }

    func preferred(over other: Self) -> Bool? {
        if crashRate != other.crashRate { return crashRate < other.crashRate }
        if startupRate != other.startupRate { return startupRate > other.startupRate }
        if completionRate != other.completionRate { return completionRate > other.completionRate }
        if goal != .stability {
            if compared != other.compared { return compared }
            if compared, let frames, let right = other.frames {
                if closeToBest != other.closeToBest { return closeToBest == true }
                if closeToBest == true {
                    if heldPrevious != other.heldPrevious { return heldPrevious == true }
                } else {
                    let leftCost = frames.comparisonCost ?? frames.costMilliseconds
                    let rightCost = right.comparisonCost ?? right.costMilliseconds
                    if leftCost != rightCost { return leftCost < rightCost }
                }
            }
        }
        if completions != other.completions { return completions > other.completions }
        return nil
    }
}

struct PerformanceHistory {
    struct Series: Hashable {
        let source: String
        let process: String?
        let target: Int
        let limit: Int?
        let phase: CachePhase
        let readAhead: Bool

        var order: String {
            "\(phase.priority)/\(readAhead)/\(source)/\(process ?? "")/\(target)/\(limit ?? 0)"
        }
    }

    private var attempts = 0
    var full: Bool { attempts >= 12 }
    private var starts = 0
    private var crashes = 0
    private var completions = 0
    private var spawn = [Double]()
    private var skipped = 0
    private var series: [Series: [FrameTimeParser.Stats]] = [:]

    mutating func record(_ run: ProgramRunRecord, success: Bool) {
        guard !full else { return }
        attempts += 1
        let display = run.metalFrameTrace
        if success || (run.frameStats?.sampleCount ?? 0) >= 100 || (display?.stats.sampleCount ?? 0) >= 100 {
            starts += 1
        }
        if run.crashDetected == true { crashes += 1 }
        guard success else { return }
        completions += 1
        if let value = run.spawnSeconds, value.isFinite, value > 0 { spawn.append(value) }
        guard run.hasComparableBackend else {
            if display != nil || run.frameStats != nil { skipped += 1 }
            return
        }
        if let display, let pid = run.observation?.sampledPID ?? run.hostProcessID, display.processID == pid {
            append(display.stats, source: "metalTrace", process: display.processName,
                   run: run)
        } else if display != nil {
            skipped += 1
        }
        append(run.frameStats, source: "program", process: nil, run: run)
    }

    private mutating func append(_ stats: FrameTimeParser.Stats?, source: String, process: String?,
                                 run: ProgramRunRecord) {
        guard let stats, stats.source == source, let target = stats.targetFPS, target > 0,
              let seconds = stats.measuredSeconds, seconds.isFinite, seconds > 0,
              stats.sampleCount >= 300, seconds >= 5 || stats.sampleCount >= 1_200,
              let p99 = stats.p99Milliseconds, p99 >= stats.p95Milliseconds,
              [stats.p95Milliseconds, p99, stats.onePercentLowFPS, 1_000 / stats.onePercentLowFPS,
               stats.averageMilliseconds].allSatisfy({ $0 > 0 && $0.isFinite }) else {
            if stats != nil { skipped += 1 }
            return
        }
        let key = Series(source: source, process: process, target: target, limit: run.runtime?.snapshot?.frameLimit,
                         phase: run.cachePhase, readAhead: run.requestedReadAhead)
        series[key, default: []].append(stats)
    }

    private var qualified: [Series] {
        series.compactMap { $0.value.count >= 2 ? $0.key : nil }
    }

    static func commonSeries(_ histories: [Self]) -> Series? {
        var support: [Series: Int] = [:]
        for history in histories {
            for key in history.qualified { support[key, default: 0] += 1 }
        }
        return support.filter { $0.value >= 2 }.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key.order < $1.key.order
        }.first?.key
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[(values.count - 1) / 2] * 0.5 + sorted[values.count / 2] * 0.5
    }

    func summary(comparing key: Series?, goal: LearningGoal = .balanced) -> RuntimePerformance {
        let compared = key.map { qualified.contains($0) } ?? false
        let selected = compared ? key : qualified.sorted { $0.order < $1.order }.first
        let frames = selected.flatMap { key -> RuntimePerformance.Frames? in
            guard let samples = series[key] else { return nil }
            func aggregate(_ runs: ArraySlice<FrameTimeParser.Stats>,
                           recent: Double? = nil) -> RuntimePerformance.Frames {
                .init(source: key.source, sessions: runs.count,
                      p95: median(runs.map(\.p95Milliseconds)),
                      p99: median(runs.compactMap(\.p99Milliseconds)),
                      onePercentLowFPS: median(runs.map(\.onePercentLowFPS)),
                      recentCostMilliseconds: recent)
            }
            let recent = samples.count > 3 ? aggregate(samples.prefix(3)).medianCostMilliseconds : nil
            var frames = aggregate(samples[...], recent: recent)
            frames.medianAverageMilliseconds = median(samples.map(\.averageMilliseconds))
            let recentSamples = samples.prefix(3)
            let rates = recentSamples.compactMap(\.steadyHitchesPerMinute)
            if rates.count == recentSamples.count, rates.count >= 2 {
                frames.recentHitchesPerMinute = rates.sorted(by: >)[1]
            }
            frames.targetFPS = key.target
            frames.limit = key.limit
            frames.cachePhase = key.phase
            frames.readAhead = key.readAhead
            let costs: [Double] = samples.map { stat in
                let tail = stat.p99Milliseconds ?? stat.p95Milliseconds
                let low = 1_000 / stat.onePercentLowFPS
                switch goal {
                case .throughput: return 0.7 * stat.averageMilliseconds + 0.2 * tail + 0.1 * low
                case .smooth: return 0.6 * tail + 0.4 * low
                default: return 0.3 * stat.p95Milliseconds + 0.4 * tail + 0.3 * low
                }
            }
            let center = median(costs)
            let score = max(center, median(Array(costs.prefix(3))))
            frames.comparisonCost = goal == .balanced ? frames.costMilliseconds : score
            frames.variation = median(costs.map { abs($0 - center) }) / center
            return frames
        }
        return RuntimePerformance(attempts: attempts, starts: starts, crashes: crashes,
                                  completions: completions, frames: frames, compared: compared, goal: goal,
                                  skippedFrames: skipped, medianSpawnSeconds: spawn.count > 1 ? median(spawn) : nil)
    }
}

public struct MetalOverview: Codable, Hashable, Sendable {
    public let processID: Int32?
    public let fields: [String]
    private static let limit = 8 * 1024 * 1024

    public static var available: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    public enum Signal: String, Hashable, Sendable, CaseIterable {
        case cpu, gpu, memory
    }

    public var signals: [Signal] {
        guard processID != nil else { return [] }
        var groups = [String: [String: Double]]()
        for field in fields {
            guard let split = field.range(of: " = ", options: .backwards),
                  let value = Double(field[split.upperBound...]), value.isFinite, value > 0 else { continue }
            let path = field[..<split.lowerBound]
            let name = path.split(separator: ".").last ?? ""
            let key = name.lowercased().filter(\.isLetter)
            let group = String(path.dropLast(name.count))
            if key == "memorybudgetbytes" || key == "memoryusedbytes" || key == "footprintbytes" {
                groups[group, default: [:]][key] = value
                continue
            }
            for (suffix, scale) in [("ms", 1.0), ("us", 0.001), ("ns", 0.000001)] where key.hasSuffix(suffix) {
                let metric = String(key.dropLast(suffix.count))
                let names = ["cpu": "cpu", "cputime": "cpu", "cpuframetime": "cpu",
                             "gpu": "gpu", "gputime": "gpu", "gpuframetime": "gpu",
                             "frametime": "frame", "frameinterval": "frame"]
                if let normalized = names[metric] {
                    groups[group, default: [:]][normalized] = value * scale
                }
            }
        }
        var found = Set<Signal>()
        for group in groups.values {
            if let budget = group["memorybudgetbytes"], let used = group["memoryusedbytes"] ?? group["footprintbytes"],
               used >= 0.9 * budget { found.insert(.memory) }
            guard let frame = group["frame"], let cpu = group["cpu"], let gpu = group["gpu"],
                  max(cpu, gpu) >= frame * 0.8 else { continue }
            if gpu >= cpu * 1.2 { found.insert(.gpu) }
            if cpu >= gpu * 1.2 { found.insert(.cpu) }
        }
        return Signal.allCases.filter { found.contains($0) }
    }

    static func parse(_ data: Data, pid: Int32?) throws -> MetalOverview {
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        let json = try JSONSerialization.jsonObject(with: data)
        let names = ["gpu", "cpu", "memory", "resident", "footprint", "disk", "readbytes", "writebytes",
                     "frametime", "frameinterval", "fps", "hitch", "stutter"]
        var scoped = [String]()
        var global = [String]()
        var hasPID = false
        var visited = 0
        func visit(_ value: Any, _ path: String, _ process: Int32?, _ depth: Int) throws {
            visited += 1
            guard visited <= 50000, depth < 32, path.count <= 512 else { throw CocoaError(.fileReadTooLarge) }
            if let object = value as? [String: Any] {
                var owner = process
                if let id = object["pid"] ?? object["processID"] ?? object["processId"] {
                    hasPID = true
                    guard let parsed = Int32(String(describing: id)), parsed > 0, pid == nil || parsed == pid else {
                        return
                    }
                    owner = parsed
                }
                for key in object.keys.sorted() where key != "timeline" {
                    if let child = object[key] {
                        try visit(child, path.isEmpty ? key : path + "." + key, owner, depth + 1)
                    }
                }
            } else if let array = value as? [Any] {
                for (index, child) in array.enumerated() {
                    try visit(child, path + "[\(index)]", process, depth + 1)
                }
            } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite {
                let key = path.lowercased().filter(\.isLetter)
                guard names.contains(where: key.contains) else { return }
                let field = "\(path) = \(number.stringValue)"
                if process != nil, scoped.count < 64 {
                    scoped.append(field)
                } else if process == nil, global.count < 64 {
                    global.append(field)
                }
            }
        }
        try visit(json, "", nil, 0)
        let fields = hasPID && pid != nil ? scoped : global
        guard !fields.isEmpty else { throw failure() }
        return MetalOverview(processID: hasPID ? pid : nil, fields: fields)
    }

    public static func load(_ file: URL?, run: ProgramRunRecord) async throws -> MetalOverview {
        let pid = run.metalFrameTrace?.processID ?? run.hostProcessID
        if let file, file.pathExtension.lowercased() == "json" {
            let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= limit else {
                throw CocoaError(.fileReadTooLarge)
            }
            return try parse(Data(contentsOf: file), pid: pid)
        }
        guard available, let pid, pid > 0, let end = run.endedAt, end > run.startedAt else { throw failure() }
        if let file { return try await overview(file, pid: pid) }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Int(run.startedAt.timeIntervalSince1970)
        let stop = min(Int(Date().timeIntervalSince1970), Int(end.timeIntervalSince1970.rounded(.up)))
        guard stop > start else { throw failure() }
        _ = try await execute(["collect", "--start", "@\(start)", "--end", "@\(stop)", directory.path])
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var match: MetalOverview?
        for file in files where file.pathExtension.lowercased() == "atrc" {
            guard let report = try? await overview(file, pid: pid), report.processID == pid else { continue }
            guard match == nil else { throw failure() }
            match = report
        }
        guard let match else { throw failure() }
        return match
    }

    private static func overview(_ file: URL, pid: Int32) async throws -> MetalOverview {
        let data = try await execute(["overview", "--json", "--predicate", "pid == \(pid)", file.path])
        return try parse(data, pid: pid)
    }

    private static func execute(_ arguments: [String]) async throws -> Data {
        let direct = FileManager.default.isExecutableFile(atPath: "/usr/bin/metalperftrace")
        let result = try await ProcessRunner.run(
            executable: URL(filePath: direct ? "/usr/bin/metalperftrace" : "/usr/bin/xcrun"),
            arguments: direct ? arguments : ["metalperftrace"] + arguments, timeout: .seconds(60))
        guard result.isSuccess else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                String(result.standardErrorString.prefix(512))])
        }
        return result.standardOutput
    }

    private static func failure() -> CocoaError {
        CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
            String(localized: "runtime.noMetalOverview", defaultValue:
                "No unique Metal overview for this process. Check the time range and rendering PID, or import JSON.")])
    }
}
