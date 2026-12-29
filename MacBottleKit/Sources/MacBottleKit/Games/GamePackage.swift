//
//  GamePackage.swift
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
import Foundation
import ZIPFoundation

public enum GamePackageError: Error {
    case catalog, download, checksum, archive, size, missingEntry
}

public struct GamePackage: Sendable {
    public enum Stage: Sendable {
        case downloading(Double)
        case verifying
        case extracting(Double)
    }

    public let folder: URL
    public let entries: [GameEntry]
    public let preferred: GameEntry?
    public let digest: String
    public let existing: InstalledGame?
    static let maxBytes: Int64 = 128 * 1024 * 1024 * 1024
    private static let maxEntries = 50_000

    public static func prepare(url: URL, game: CatalogGame?, records: [InstalledGame],
                               progress: @escaping @Sendable (Stage) -> Void) async throws -> Self {
        if let game {
            guard game.isValid else { throw GamePackageError.catalog }
            progress(.downloading(0))
            let file = try await GameDownload.fetch(game.download, limit: game.bytes) {
                progress(.downloading($0))
            }
            defer { try? FileManager.default.removeItem(at: file) }
            return try unpack(file, game: game, records: records, progress: progress)
        }
        guard url.isFileURL else { throw GamePackageError.archive }
        return try unpack(url, game: nil, records: records, progress: progress)
    }

    static func unpack(_ file: URL, game: CatalogGame?, records: [InstalledGame] = [],
                       root: URL = GameCatalog.root, progress: (Stage) -> Void = { _ in }) throws -> Self {
        progress(.verifying)
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maxBytes else {
            throw GamePackageError.size
        }
        if let game, size != game.bytes { throw GamePackageError.checksum }
        let digest = try checksum(file)
        if let game, digest != game.sha256 { throw GamePackageError.checksum }
        if game == nil, let saved = records.first(where: { $0.packageDigest == digest && $0.executableURL != nil }),
           let folder = saved.sourceFolder, let url = saved.executableURL,
           let entry = try? GameEntry.discover(url).first, entry.url.path.hasPrefix(folder.path + "/") {
            return Self(folder: folder, entries: [entry], preferred: entry, digest: digest, existing: saved)
        }
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = root.resolvingSymlinksInPath().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            try extract(file, into: folder, progress: progress)
            try Task.checkCancellation()
            let entries = try GameEntry.discover(folder).filter { $0.kind == .game || $0.kind == .launcher }
            guard !entries.isEmpty else { throw GamePackageError.missingEntry }
            if let game {
                let target = folder.appending(path: game.executable)
                guard let entry = entries.first(where: { $0.url.path == target.path }) else {
                    throw GamePackageError.missingEntry
                }
                return Self(folder: folder, entries: [entry], preferred: entry, digest: digest, existing: nil)
            }
            return Self(folder: folder, entries: entries,
                        preferred: GameEntry.preferred(in: entries, folder: folder, records: []),
                        digest: digest, existing: nil)
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    static func safePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.contains("\\"), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count <= 64 && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func checksum(_ file: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func entryCount(_ file: URL) throws -> Int {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let length = try input.seekToEnd()
        try input.seek(toOffset: length - min(length, 65_557))
        guard let data = try input.readToEnd(), data.count >= 22 else { throw GamePackageError.archive }
        func word(_ index: Int) -> Int { Int(data[index]) + Int(data[index + 1]) * 256 }
        for offset in stride(from: data.count - 22, through: 0, by: -1) where data[offset] == 0x50 {
            guard word(offset) == 0x4b50, word(offset + 2) == 0x0605,
                  offset + 22 + word(offset + 20) == data.count else { continue }
            let count = word(offset + 10)
            guard count <= maxEntries else { throw GamePackageError.size }
            guard word(offset + 4) == 0, word(offset + 6) == 0, count > 0,
                  word(offset + 8) == count else { throw GamePackageError.archive }
            return count
        }
        throw GamePackageError.archive
    }

    private static func extract(_ file: URL, into folder: URL, progress: (Stage) -> Void) throws {
        let count = try entryCount(file)
        guard let archive = try? Archive(url: file, accessMode: .read, pathEncoding: nil) else {
            throw GamePackageError.archive
        }
        var plan = [(Entry, URL)]()
        var paths = Set<String>()
        var total: UInt64 = 0
        var visited = 0
        for item in archive {
            try Task.checkCancellation()
            visited += 1
            guard visited <= count, item.type != .symlink else { throw GamePackageError.archive }
            var path = item.path.replacingOccurrences(of: "\\", with: "/")
            if path.hasPrefix("./") { path.removeFirst(2) }
            if item.type == .directory && path.isEmpty { continue }
            if item.type == .directory && path.hasSuffix("/") { path.removeLast() }
            guard safePath(path), paths.insert(path.lowercased()).inserted else { throw GamePackageError.archive }
            if path.hasPrefix("__MACOSX/") { continue }
            let target = folder.appending(path: path).standardizedFileURL
            guard target.path.hasPrefix(folder.path + "/") else { throw GamePackageError.archive }
            guard item.uncompressedSize <= UInt64(maxBytes) - total else { throw GamePackageError.size }
            total += item.uncompressedSize
            plan.append((item, target))
        }
        guard visited == count, total > 0 else { throw GamePackageError.archive }
        if let available = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           available < Int64(total) + 64 * 1024 * 1024 { throw GamePackageError.size }
        var completed: UInt64 = 0
        var last = -1
        for (item, target) in plan {
            try Task.checkCancellation()
            let parent = item.type == .directory ? target : target.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            guard item.type == .file else { continue }
            let output = try FileHandle(forWritingToNewFile: target)
            defer { try? output.close() }
            var written: UInt64 = 0
            let checksum = try archive.extract(item, bufferSize: 256 * 1024) { data in
                try Task.checkCancellation()
                guard data.count <= item.uncompressedSize - written else { throw GamePackageError.archive }
                try output.write(contentsOf: data)
                written += UInt64(data.count)
                completed += UInt64(data.count)
                let percent = Int(completed * 100 / total)
                if percent != last {
                    progress(.extracting(Double(completed) / Double(total)))
                    last = percent
                }
            }
            guard written == item.uncompressedSize, item.checksum == checksum else { throw GamePackageError.archive }
        }
    }
}

private extension FileHandle {
    convenience init(forWritingToNewFile url: URL) throws {
        let descriptor = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        self.init(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}
