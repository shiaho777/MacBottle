//
//  Process+Extensions.swift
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

import Darwin
import Foundation
import os.log

public enum ProcessOutput: Hashable {
    case started(Process)
    case message(String)
    case error(String)
    case terminated(Process)
}

public extension Process {
    func runStream(
        name: String,
        fileHandle: FileHandle?,
        quiet: Bool = false,
        systemLog: Bool = true,
        fileCaptureOnly: Bool = false,
        frameRecorder: FrameTimeRecorder? = nil,
        outputMarker: String? = nil,
        onExit: (@Sendable (Int32) -> Void)? = nil
    ) throws -> AsyncStream<ProcessOutput> {
        var cleanupAfterFailedSpawn: (() -> Void)?
        let stream: AsyncStream<ProcessOutput>
        if fileCaptureOnly, let fileHandle {
            (stream, cleanupAfterFailedSpawn) = makeFileCaptureStream(
                name: name, fileHandle: fileHandle, frames: frameRecorder
            )
            if systemLog {
                Logger.wineKit.info("Running process \(name) (file-capture)")
            }
            fileHandle.writeInfo(for: self)
            fileHandle.write(line: outputMarker ?? ProgramRunCapture.outputMarker)
        } else if quiet, let fileHandle {
            (stream, cleanupAfterFailedSpawn) = makeFileCaptureStream(
                name: name, fileHandle: fileHandle, frames: frameRecorder
            )
            if systemLog {
                Logger.wineKit.info("Running process \(name) (quiet, file capture)")
            }
            fileHandle.writeInfo(for: self)
            fileHandle.write(line: outputMarker ?? ProgramRunCapture.outputMarker)
        } else if quiet {
            (stream, cleanupAfterFailedSpawn) = makeQuietStream(name: name, fileHandle: fileHandle)
            if systemLog {
                Logger.wineKit.info("Running process \(name) (quiet)")
            }
            fileHandle?.writeInfo(for: self)
        } else {
            (stream, cleanupAfterFailedSpawn) = makeVerboseStream(
                name: name, fileHandle: fileHandle, systemLog: systemLog, frames: frameRecorder
            )
            if systemLog {
                self.logProcessInfo(name: name)
            }
            fileHandle?.writeInfo(for: self)
        }
        if let onExit {
            let finish = terminationHandler
            terminationHandler = { process in
                onExit(process.terminationStatus)
                finish?(process)
            }
        }
        do {
            try run()
        } catch {
            cleanupAfterFailedSpawn?()
            throw error
        }
        return stream
    }

    private func makeVerboseStream(
        name: String,
        fileHandle: FileHandle?,
        systemLog: Bool,
        frames: FrameTimeRecorder?
    ) -> (stream: AsyncStream<ProcessOutput>, cleanup: @Sendable () -> Void) {
        let pipe = Pipe()
        let errorPipe = Pipe()
        standardOutput = pipe
        standardError = errorPipe

        let cleanup = PipeReaderCleanup(readers: [pipe.fileHandleForReading, errorPipe.fileHandleForReading])
        let stopReading: @Sendable () -> Void = { cleanup.finish() }
        // Both stdout and stderr handlers write to the same log file;
        // FileWriteBox serializes them and enforces the capture cap.
        let writeBox = fileHandle.map { FileWriteBox(handle: $0) }
        let outLines = LineAccumulator()
        let errLines = LineAccumulator()

        let stream = AsyncStream(ProcessOutput.self, bufferingPolicy: .unbounded) { continuation in
            continuation.onTermination = { @Sendable termination in
                switch termination {
                case .finished:
                    break
                case .cancelled:
                    guard self.isRunning else { return }
                    self.terminate()
                @unknown default:
                    break
                }
            }

            continuation.yield(.started(self))

            cleanup.start(output: { data in
                frames?.append(data, standardError: false)
                for line in outLines.append(data) {
                    continuation.yield(.message(line))
                    if systemLog {
                        Logger.wineKit.info("\(line, privacy: .public)")
                    }
                    writeBox?.write(line: line)
                }
            }, error: { data in
                frames?.append(data, standardError: true)
                for line in errLines.append(data) {
                    continuation.yield(.error(line))
                    if systemLog {
                        Logger.wineKit.warning("\(line, privacy: .public)")
                    }
                    writeBox?.write(line: line)
                }
            })

            self.terminationHandler = { (process: Process) in
                cleanup.finish()
                for line in outLines.flush() {
                    continuation.yield(.message(line))
                    writeBox?.write(line: line)
                }
                for line in errLines.flush() {
                    continuation.yield(.error(line))
                    writeBox?.write(line: line)
                }
                writeBox?.close()
                if writeBox == nil {
                    try? fileHandle?.close()
                }

                process.logTermination(name: name)
                continuation.yield(.terminated(process))
                continuation.finish()
            }
        }
        return (stream, stopReading)
    }

    private func makeFileCaptureStream(
        name: String,
        fileHandle: FileHandle, frames: FrameTimeRecorder?
    ) -> (stream: AsyncStream<ProcessOutput>, cleanup: @Sendable () -> Void) {
        let outPipe = Pipe()
        let errPipe = Pipe()
        standardOutput = outPipe
        standardError = errPipe

        let cleanup = PipeReaderCleanup(readers: [outPipe.fileHandleForReading, errPipe.fileHandleForReading])
        let stopReading: @Sendable () -> Void = { cleanup.finish() }

        let stream = AsyncStream(ProcessOutput.self, bufferingPolicy: .unbounded) { continuation in
            continuation.onTermination = { @Sendable termination in
                if case .cancelled = termination, self.isRunning {
                    self.terminate()
                }
            }

            continuation.yield(.started(self))

            let box = FileWriteBox(handle: fileHandle)
            cleanup.start(output: { data in
                frames?.append(data, standardError: false)
                box.write(data)
            }, error: { data in
                frames?.append(data, standardError: true)
                box.write(data)
            })

            self.terminationHandler = { (process: Process) in
                cleanup.finish()
                box.close()
                process.logTermination(name: name)
                continuation.yield(.terminated(process))
                continuation.finish()
            }
        }
        return (stream, stopReading)
    }

    private func makeQuietStream(
        name: String,
        fileHandle: FileHandle?
    ) -> (stream: AsyncStream<ProcessOutput>, cleanup: @Sendable () -> Void) {
        standardOutput = FileHandle.nullDevice
        standardError = FileHandle.nullDevice

        let stream = AsyncStream(ProcessOutput.self, bufferingPolicy: .unbounded) { continuation in
            continuation.onTermination = { @Sendable termination in
                if case .cancelled = termination, self.isRunning {
                    self.terminate()
                }
            }

            continuation.yield(.started(self))

            self.terminationHandler = { (process: Process) in
                try? fileHandle?.close()
                process.logTermination(name: name)
                continuation.yield(.terminated(process))
                continuation.finish()
            }
        }
        return (stream, {})
    }

    private func logTermination(name: String) {
        if terminationStatus == 0 {
            Logger.wineKit.info(
                "Terminated \(name) with status code '\(self.terminationStatus, privacy: .public)'"
            )
        } else {
            Logger.wineKit.warning(
                "Terminated \(name) with status code '\(self.terminationStatus, privacy: .public)'"
            )
        }
    }

    private func logProcessInfo(name: String) {
        Logger.wineKit.info("Running process \(name)")

        if let arguments = arguments {
            Logger.wineKit.info("Arguments: `\(arguments.joined(separator: " "))`")
        }
        if let executableURL = executableURL {
            Logger.wineKit.info("Executable: `\(executableURL.path(percentEncoded: false))`")
        }
        if let directory = currentDirectoryURL {
            Logger.wineKit.info("Directory: `\(directory.path(percentEncoded: false))`")
        }
        if let environment = environment {
            // Values can contain tokens and user secrets; log the shape,
            // not the contents.
            Logger.wineKit.info("Environment keys: \(environment.keys.sorted().joined(separator: ","))")
        }
    }
}

private final class PipeReaderCleanup: @unchecked Sendable {
    private let readers: [FileHandle]
    private let queue = DispatchQueue(label: "MacBottle.process.output")
    private var buffer = [UInt8](repeating: 0, count: 16_384)
    private var sources: [DispatchSourceRead] = []
    private var consumers: [@Sendable (Data) -> Void] = []

    init(readers: [FileHandle]) {
        self.readers = readers
    }

    func start(output: @escaping @Sendable (Data) -> Void, error: @escaping @Sendable (Data) -> Void) {
        queue.sync {
            consumers = [output, error]
            for (index, handle) in readers.enumerated() {
                let descriptor = handle.fileDescriptor
                _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
                let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
                source.setEventHandler { [weak self] in self?.drain(index: index) }
                source.setCancelHandler { try? handle.close() }
                sources.append(source)
                source.resume()
            }
        }
    }

    private func drain(index: Int) {
        guard consumers.indices.contains(index), !sources[index].isCancelled else { return }
        for _ in 0..<64 {
            let count = Darwin.read(readers[index].fileDescriptor, &buffer, buffer.count)
            if count > 0 {
                buffer.withUnsafeBytes { consumers[index](Data($0.prefix(count))) }
            } else if count == 0 {
                sources[index].cancel()
                return
            } else if errno != EINTR {
                return
            }
        }
    }

    func finish() {
        queue.sync {
            for index in sources.indices {
                drain(index: index)
                sources[index].cancel()
            }
            consumers.removeAll()
            sources.removeAll()
        }
    }
}

private final class FileWriteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private static let tailBytes = 240 * 1024
    private var remaining = 12 * 1024 * 1024 - tailBytes - 128
    private var tail = Data()
    private var cursor = 0
    private var wrapped = false

    init(handle: FileHandle) {
        self.handle = handle
    }

    func write(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        let count = min(remaining, data.count)
        if count > 0 {
            try? handle.write(contentsOf: data.prefix(count))
            remaining -= count
        }
        guard count < data.count else { return }
        let bytes = data.dropFirst(count)
        let capacity = Self.tailBytes
        if bytes.count >= capacity {
            wrapped = wrapped || !tail.isEmpty || bytes.count > capacity
            tail = Data(bytes.suffix(capacity))
            cursor = 0
        } else if bytes.count + tail.count <= capacity {
            tail.append(bytes)
        } else {
            wrapped = true
            if tail.count < capacity { cursor = tail.count }
            let first = min(bytes.count, capacity - cursor)
            tail.replaceSubrange(cursor..<min(cursor + first, tail.count), with: bytes.prefix(first))
            if first < bytes.count {
                tail.replaceSubrange(0..<(bytes.count - first), with: bytes.dropFirst(first))
            }
            cursor = (cursor + bytes.count) % capacity
        }
    }

    func write(line: String) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        write(data)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if wrapped {
            try? handle?.write(contentsOf: Data("\n---- log truncated (capture size limit), final output ----\n".utf8))
        }
        if !tail.isEmpty {
            try? handle?.write(contentsOf: tail.dropFirst(cursor))
            if cursor > 0 { try? handle?.write(contentsOf: tail.prefix(cursor)) }
        }
        try? handle?.close()
        handle = nil
    }
}

/// Reassembles complete UTF-8 lines from arbitrary pipe chunks.
///
/// `availableData` can split a multi-byte character across reads, and the
/// old `String(data:encoding:)` shortcut dropped the whole chunk when
/// that happened. This keeps bytes until a newline arrives and decodes
/// lossily only at the boundary.
private final class LineAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            lines.append(Self.decode(lineData))
        }
        // A pathological line without a newline must not grow forever.
        if buffer.count > 64 * 1024 {
            lines.append(Self.decode(buffer))
            buffer.removeAll(keepingCapacity: true)
        }
        return lines
    }

    func flush() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard !buffer.isEmpty else { return [] }
        let remaining = buffer
        buffer.removeAll(keepingCapacity: true)
        return [Self.decode(remaining)]
    }

    private static func decode(_ data: Data) -> String {
        // swiftlint:disable:next optional_data_string_conversion
        var text = String(decoding: data, as: UTF8.self)
        if text.hasSuffix("\r") {
            text.removeLast()
        }
        return text
    }
}
