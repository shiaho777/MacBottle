//
//  FileManager+Extensions.swift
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

extension FileManager {
    func replaceDLLs(
        in destinationDirectory: URL, withContentsIn sourceDirectory: URL, makeOriginalCopy: Bool = false
    ) throws {
        let enumerator = FileManager.default.enumerator(
            at: sourceDirectory, includingPropertiesForKeys: [.isRegularFileKey])

        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "dll" else { continue }
            let originalURL = destinationDirectory.appending(path: fileURL.lastPathComponent)
            try FileManager.default.replaceFile(at: originalURL, with: fileURL, makeOriginalCopy: makeOriginalCopy)
        }
    }

    func replaceFile(at originalURL: URL, with replacementURL: URL, makeOriginalCopy: Bool = true) throws {
        let originalPath = originalURL.path(percentEncoded: false)
        let replacementPath = replacementURL.path(percentEncoded: false)
        guard fileExists(atPath: replacementPath) else { return }

        if fileExists(atPath: originalPath) {
            if makeOriginalCopy {
                let copyURL = originalURL.appendingPathExtension("orig")
                let copyPath = copyURL.path(percentEncoded: false)
                if fileExists(atPath: copyPath), filesLikelyIdentical(originalURL, replacementURL) {
                    return
                }
                // Keep the pristine original across engine upgrades.
                // Overwriting the backup with a newer DXVK DLL would
                // make the prefix impossible to restore.
                if !fileExists(atPath: copyPath) {
                    try FileManager.default.moveItem(at: originalURL, to: copyURL)
                }
            } else if filesLikelyIdentical(originalURL, replacementURL) {
                return
            }
            if fileExists(atPath: originalPath) {
                try FileManager.default.removeItem(at: originalURL)
            }
            try FileManager.default.copyItem(at: replacementURL, to: originalURL)
            return
        }

        try FileManager.default.copyItem(at: replacementURL, to: originalURL)
    }

    /// Restore every `*.dll.orig` snapshot in `directory` and remove the
    /// snapshot. Returns the number of restored fileManager.
    @discardableResult
    func restoreDLLs(in directory: URL) throws -> Int {
        guard let contents = try? contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else {
            return 0
        }
        var restored = 0
        for backup in contents where backup.pathExtension == "orig" {
            let original = backup.deletingPathExtension()
            guard original.pathExtension == "dll" else { continue }
            if fileExists(atPath: original.path(percentEncoded: false)) {
                try removeItem(at: original)
            }
            try moveItem(at: backup, to: original)
            restored += 1
        }
        return restored
    }

    private func filesLikelyIdentical(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = try? Data(contentsOf: lhs),
              let right = try? Data(contentsOf: rhs) else {
            return false
        }
        return left == right
    }
}

struct RendererDeployment {
    struct Receipt: Codable, Equatable {
        let engine: String
        let renderer: String
        let files: [String]
    }

    let prefix: URL
    private let fileManager = FileManager.default
    private let receiptName = ".macbottle-renderer.json"
    private let pendingName = ".macbottle-renderer-pending"
    private let legacy = [".macbottle-dxvk", ".macbottle-dxmt", ".macbottle-vkd3d"]

    init(prefix: URL) {
        self.prefix = prefix.resolvingSymlinksInPath().standardizedFileURL
    }

    func activate(
        renderer: RecipeRenderer?, engine: any WineEngine, architecture: Architecture? = nil,
        removing: RecipeRenderer? = nil
    ) throws -> FileHandle {
        let gate = try lock(".macbottle-renderer.lock", LOCK_EX)
        defer { try? gate.close() }
        let session = try lock(".macbottle-renderer-session", LOCK_SH)
        let receiptURL = prefix.appending(path: receiptName)
        let pending = prefix.appending(path: pendingName)
        if exists(pending) {
            try exclusive(session)
            try restore(journal: pending)
            guard flock(session.fileDescriptor, LOCK_SH) == 0 else { throw POSIXError(.EIO) }
        }
        let old = try exists(receiptURL) ? JSONDecoder().decode(Receipt.self, from: Data(contentsOf: receiptURL)) : nil
        if let removing, old?.renderer != removing.rawValue,
           !exists(prefix.appending(path: ".macbottle-\(removing.rawValue)")) {
            return session
        }
        let sources = try payload(renderer, engine: engine, architecture: architecture)
        let new = Receipt(engine: Wine.buildID(for: engine), renderer: renderer?.rawValue ?? "default",
                          files: sources.keys.sorted())
        let markers = legacy.filter { exists(prefix.appending(path: $0)) }
        if old == new, markers.isEmpty,
           try sources.allSatisfy({ try matches(source: $0.value, relative: $0.key) }) {
            return session
        }
        try exclusive(session)
        var previous = Set(old?.files ?? [])
        if old == nil || !markers.isEmpty {
            previous.formUnion(try legacyFiles(markers: markers, engine: engine))
        }
        let files = previous.union(new.files).sorted()
        for path in files { _ = try destination(path) }
        let paths = files + files.map { $0 + ".orig" } + markers + [receiptName]
        try snapshot(paths, to: pending)
        do {
            for path in previous.subtracting(new.files) {
                let target = try destination(path)
                let backup = target.appendingPathExtension("orig")
                try removeIfPresent(target)
                if exists(backup) { try fileManager.moveItem(at: backup, to: target) }
            }
            for (path, source) in sources {
                let target = try destination(path)
                let backup = target.appendingPathExtension("orig")
                if !previous.contains(path), exists(target), !exists(backup) {
                    try fileManager.copyItem(at: target, to: backup)
                }
                if try !matches(source: source, relative: path) {
                    try removeIfPresent(target)
                    try fileManager.copyItem(at: source, to: target)
                }
                guard try matches(source: source, relative: path) else { throw CocoaError(.fileWriteUnknown) }
            }
            for marker in markers { try removeIfPresent(prefix.appending(path: marker)) }
            try JSONEncoder().encode(new).write(to: receiptURL, options: .atomic)
            try retire(pending)
        } catch {
            try restore(journal: pending)
            throw error
        }
        guard flock(session.fileDescriptor, LOCK_SH) == 0 else { throw POSIXError(.EIO) }
        return session
    }

    private func legacyFiles(markers: [String], engine: any WineEngine) throws -> Set<String> {
        let managed = ["dxgi", "d3d8", "d3d9", "d3d10", "d3d10_1", "d3d10core", "d3d11", "d3d12", "d3d12core"]
        let payloads = [engine.dxvkFolder, engine.dxmtFolder, engine.vkd3dFolder]
        var previous = Set<String>()
        for (arch, target) in [("x64", "system32"), ("x32", "syswow64")] {
            for name in managed {
                let path = "drive_c/windows/" + target + "/" + name + ".dll"
                let dll = try destination(path)
                let backup = exists(dll.appendingPathExtension("orig"))
                if backup && !markers.isEmpty {
                    previous.insert(path)
                } else if exists(dll), backup || !markers.isEmpty {
                    if payloads.contains(where: { folder in
                        let source = folder.appending(path: arch + "/" + name + ".dll")
                        return fileManager.contentsEqual(atPath: source.path, andPath: dll.path)
                    }) { previous.insert(path) }
                }
            }
        }
        return previous
    }

    private func payload(
        _ renderer: RecipeRenderer?, engine: any WineEngine, architecture: Architecture?
    ) throws -> [String: URL] {
        let folder: URL
        let required: Set<String>
        switch renderer {
        case .dxvk: (folder, required) = (engine.dxvkFolder, ["d3d11.dll", "dxgi.dll"])
        case .dxmt: (folder, required) = (engine.dxmtFolder, ["d3d11.dll", "dxgi.dll"])
        case .vkd3d:
            guard architecture == nil || architecture == .x64 || architecture == .unknown,
                  let files = engine.vkd3dPayload else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: engine.vkd3dFolder.path])
            }
            return Dictionary(uniqueKeysWithValues: files.map {
                ("drive_c/windows/system32/" + $0.lastPathComponent, $0)
            })
        default: return [:]
        }
        guard architecture?.isARM != true else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: folder.path])
        }
        var sources: [String: URL] = [:]
        for (arch, target) in [("x64", "system32"), ("x32", "syswow64")] {
            let dir = folder.appending(path: arch)
            let mandatory = architecture == .x32 ? arch == "x32" : arch == "x64"
            let destination = prefix.appending(path: "drive_c/windows/" + target)
            if !mandatory && (!exists(dir) || !exists(destination)) { continue }
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
            let files = try fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)
                .filter { $0.pathExtension.lowercased() == "dll" }
            if !mandatory && files.isEmpty { continue }
            var available = Set(files.map { $0.lastPathComponent.lowercased() })
            if renderer == .dxvk {
                let wineArch = arch == "x32" ? "i386-windows" : "x86_64-windows"
                let builtin = engine.libraryRoot.appending(path: "Wine/lib/wine/" + wineArch + "/dxgi.dll")
                if Self.validDLL(at: builtin, arch: arch) { available.insert("dxgi.dll") }
            }
            guard required.isSubset(of: available) else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: dir.path])
            }
            for file in files {
                let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard attributes.isRegularFile == true, (attributes.fileSize ?? 0) > 0,
                      Self.validDLL(at: file, arch: arch) else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
                }
                sources["drive_c/windows/" + target + "/" + file.lastPathComponent.lowercased()] = file
            }
        }
        return sources
    }

    static func validDLL(at url: URL, arch: String) -> Bool {
        PEFile.dllArchitecture(at: url) == (arch == "x32" ? .x32 : .x64)
    }

    private func matches(source: URL, relative: String) throws -> Bool {
        fileManager.contentsEqual(atPath: source.path, andPath: try destination(relative).path)
    }

    private func exists(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)) != nil
    }

    private func removeIfPresent(_ url: URL) throws {
        if exists(url) { try fileManager.removeItem(at: url) }
    }

    private func destination(_ relative: String) throws -> URL {
        let url = prefix.appending(path: relative)
        let components = relative.components(separatedBy: "/")
        let safeDLL = components.count == 4 && components[0] == "drive_c" && components[1] == "windows"
            && ["system32", "syswow64"].contains(components[2])
            && (components[3].hasSuffix(".dll") || components[3].hasSuffix(".dll.orig"))
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        guard safeDLL || legacy.contains(relative) || relative == receiptName,
              parent.hasPrefix(prefix.path + "/") || parent == prefix.path else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        if let type = try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
           type != .typeRegular && type != .typeSymbolicLink { throw CocoaError(.fileWriteInvalidFileName) }
        return url
    }

    func recoveryLease(exclusive: Bool) throws -> FileHandle {
        let lease = try lock(".macbottle-renderer-session", (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB)
        guard !exists(prefix.appending(path: pendingName)) else { throw POSIXError(.EBUSY) }
        return lease
    }

    private func lock(_ name: String, _ mode: Int32) throws -> FileHandle {
        let descriptor = open(prefix.appending(path: name).path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(descriptor, mode) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return handle
    }

    private func exclusive(_ session: FileHandle) throws {
        guard flock(session.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            if code == EWOULDBLOCK {
                let reason = String(localized: "runtime.busy", defaultValue: "Close the running program and try again.")
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                              userInfo: [NSLocalizedDescriptionKey: reason])
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EBUSY)
        }
    }

    private func snapshot(_ paths: [String], to journal: URL) throws {
        let stage = prefix.appending(path: ".macbottle-stage-" + UUID().uuidString)
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: stage) }
        for (index, path) in paths.enumerated() {
            let url = try destination(path)
            if exists(url) { try fileManager.copyItem(at: url, to: stage.appending(path: String(index))) }
        }
        try JSONEncoder().encode(paths).write(to: stage.appending(path: "paths.json"))
        try fileManager.moveItem(at: stage, to: journal)
    }

    private func restore(journal: URL) throws {
        let manifest = try Data(contentsOf: journal.appending(path: "paths.json"))
        let paths = try JSONDecoder().decode([String].self, from: manifest)
        for (index, path) in paths.enumerated() {
            let url = try destination(path)
            let snapshot = journal.appending(path: String(index))
            try removeIfPresent(url)
            if exists(snapshot) { try fileManager.copyItem(at: snapshot, to: url) }
        }
        try retire(journal)
    }

    private func retire(_ journal: URL) throws {
        let retired = prefix.appending(path: ".macbottle-complete-" + UUID().uuidString)
        try fileManager.moveItem(at: journal, to: retired)
        try? fileManager.removeItem(at: retired)
    }
}
