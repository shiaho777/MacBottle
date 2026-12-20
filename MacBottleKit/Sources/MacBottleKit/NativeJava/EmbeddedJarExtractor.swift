//
//  EmbeddedJarExtractor.swift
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

public enum EmbeddedJarError: Error, LocalizedError, Equatable {
    case noEmbeddedJar
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .noEmbeddedJar:
            return "This executable does not contain an embedded JAR."
        case .unreadable:
            return "The executable could not be read."
        }
    }
}

/// launch4j and its relatives append a complete JAR to the EXE. The PE
/// import table never mentions `jvm.dll` (the wrapper loads it at
/// runtime), which is why a Java launcher like HMCL looks like a
/// non-Java game to name/import heuristics.
///
/// The JAR is a normal ZIP payload whose end-of-central-directory record
/// still sits at the end of the file. That gives an exact start offset
/// without guessing where the PE image ends.
public enum EmbeddedJarExtractor {
    private static let localHeader = Data([0x50, 0x4B, 0x03, 0x04]) // PK\x03\x04
    private static let centralHeader = Data([0x50, 0x4B, 0x01, 0x02]) // PK\x01\x02
    private static let endOfCentral = Data([0x50, 0x4B, 0x05, 0x06]) // PK\x05\x06

    /// Byte range of the embedded JAR inside `url`, if any.
    public static func embeddedJarRange(at url: URL) throws -> Range<Int>? {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        return try range(in: source)
    }

    private static func range(in source: FileHandle) throws -> Range<Int>? {
        let size = try source.seekToEnd()
        guard size >= 22, let length = Int(exactly: size) else { return nil }
        let start = max(0, length - 65_557)
        try source.seek(toOffset: UInt64(start))
        guard let tail = try source.read(upToCount: length - start) else { return nil }
        var end = tail.count
        while let marker = tail.range(of: endOfCentral, options: .backwards, in: 0..<end) {
            let offset = marker.lowerBound
            end = offset
            guard offset + 22 <= tail.count else { continue }
            let commentSize = Int(tail[offset + 20]) + Int(tail[offset + 21]) * 256
            let jarEnd = start + offset + 22 + commentSize
            guard jarEnd <= length else { continue }
            let centralSize = Int(tail.uint32LE(at: offset + 12))
            let centralOffset = Int(tail.uint32LE(at: offset + 16))
            let jarStart = start + offset - centralSize - centralOffset
            guard centralSize > 0, centralOffset > 0, jarStart >= 0 else { continue }
            try source.seek(toOffset: UInt64(jarStart))
            guard try source.read(upToCount: 4) == localHeader else { continue }
            try source.seek(toOffset: UInt64(jarStart + centralOffset))
            if try source.read(upToCount: 4) == centralHeader { return jarStart..<jarEnd }
        }
        return nil
    }

    public static func hasEmbeddedJar(at url: URL) -> Bool {
        (try? embeddedJarRange(at: url)) != nil
    }

    @discardableResult
    public static func extractJar(from executable: URL, to destination: URL) throws -> URL {
        let source = try FileHandle(forReadingFrom: executable)
        defer { try? source.close() }
        guard let range = try range(in: source) else { throw EmbeddedJarError.noEmbeddedJar }
        let directory = destination.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let stage = directory.appending(path: UUID().uuidString)
        try Data().write(to: stage, options: .withoutOverwriting)
        defer { try? manager.removeItem(at: stage) }
        let output = try FileHandle(forWritingTo: stage)
        defer { try? output.close() }
        try source.seek(toOffset: UInt64(range.lowerBound))
        var remaining = range.count
        while remaining > 0 {
            guard let data = try source.read(upToCount: min(remaining, 262_144)), !data.isEmpty else {
                throw EmbeddedJarError.unreadable
            }
            try output.write(contentsOf: data)
            remaining -= data.count
        }
        if rename(stage.path, destination.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return destination
    }
}

private extension Data {
    func uint32LE(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        return withUnsafeBytes { raw -> UInt32 in
            guard let base = raw.baseAddress?.advanced(by: offset) else { return 0 }
            return base.loadUnaligned(as: UInt32.self).littleEndian
        }
    }
}
