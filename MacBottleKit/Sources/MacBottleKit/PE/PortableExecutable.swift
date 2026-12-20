//
//  PortableExecutable.swift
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
import os.log
import AppKit

public struct PEError: Error {
    public let message: String

    static let invalidPEFile = PEError(message: "Invalid PE file")
}

public enum Architecture: String, Codable, Hashable, Sendable {
    case x32
    case x64
    case arm64
    case arm64EC
    case arm64X
    case unknown

    var isARM: Bool { self == .arm64 || self == .arm64EC || self == .arm64X }

    public func toString() -> String? {
        switch self {
        case .x32:
            return "32-bit"
        case .x64:
            return "64-bit"
        case .arm64:
            return "ARM64"
        case .arm64EC:
            return "ARM64EC"
        case .arm64X:
            return "ARM64X"
        default:
            return nil
        }
    }
}

/// Microsoft Portable Executable
///
/// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format
public struct PEFile: Hashable, Equatable, Sendable {
    /// URL to the file
    public let url: URL
    /// COFF File Header (Object and Image)
    public let coffFileHeader: COFFFileHeader
    /// The Optional Header
    public let optionalHeader: OptionalHeader?
    /// The Section Table (Section Headers)
    public let sections: [Section]

    public init?(url: URL?) throws {
        guard let url else { return nil }
        try self.init(url: url)
    }

    public init(url: URL) throws {
        guard let mapped = MappedPEView(url: url) else { throw PEError.invalidPEFile }
        try self.init(url: url, mapped: mapped)
    }

    init(url: URL, mapped: MappedPEView) throws {
        self.url = url
        let fileHandle = try FileHandle(forReadingFrom: url)
        defer {
            try? fileHandle.close()
        }

        // (0x3C) Pointer to PE Header
        guard let peOffset = fileHandle.extract(UInt32.self, offset: 0x3C) else {
            throw PEError.invalidPEFile
        }
        var offset = UInt64(peOffset)
        guard let peHeader = fileHandle.extract(UInt32.self, offset: offset) else {
            throw PEError.invalidPEFile
        }
        // Check signature ("PE\0\0")
        guard peHeader.bigEndian == 0x50450000 else {
            throw PEError.invalidPEFile
        }

        let coffFileHeader = COFFFileHeader(handle: fileHandle, offset: offset)
        offset += 24 // Size of COFFHeader
        self.coffFileHeader = coffFileHeader

        if coffFileHeader.sizeOfOptionalHeader > 0 {
            self.optionalHeader = OptionalHeader(handle: fileHandle, offset: offset)
            offset += UInt64(coffFileHeader.sizeOfOptionalHeader)
        } else {
            self.optionalHeader = nil
        }

        var sections: [Section] = []
        for _ in 0..<coffFileHeader.numberOfSections {
            if let section = Section(handle: fileHandle, offset: offset) {
                sections.append(section)
            }
            offset += 40 // Size of Section
        }
        self.sections = sections
        self.architecture = Self.architecture(in: mapped, peOffset: Int(peOffset))
    }

    public let architecture: Architecture

    static func dllArchitecture(at url: URL) -> Architecture? {
        guard let image = MappedPEView(url: url),
              image.scalar(UInt16.self, at: 0) == 0x5a4d,
              let offset = image.scalar(UInt32.self, at: 0x3c),
              image.scalar(UInt32.self, at: Int(offset)) == 0x4550,
              let flags = image.scalar(UInt16.self, at: Int(offset) + 22),
              flags & 0x2000 != 0 else { return nil }
        return architecture(in: image, peOffset: Int(offset))
    }

    private static func architecture(in image: MappedPEView, peOffset: Int) -> Architecture {
        let optional = peOffset + 24
        guard let machine = image.scalar(UInt16.self, at: peOffset + 4),
              let length = image.scalar(UInt16.self, at: peOffset + 20),
              length >= 2, optional + Int(length) <= image.count,
              let raw = image.scalar(UInt16.self, at: optional) else { return .unknown }
        switch (machine, Magic(rawValue: raw)) {
        case (0x014c, .pe32): return .x32
        case (0xa641, .pe32Plus): return .arm64EC
        case (0xa64e, .pe32Plus): return .arm64X
        case (0x8664, .pe32Plus), (0xaa64, .pe32Plus):
            let hybrid = hasHybridMetadata(in: image, optional: optional, length: Int(length))
            if machine == 0xaa64 { return hybrid ? .arm64X : .arm64 }
            return hybrid ? .arm64EC : .x64
        default: return .unknown
        }
    }

    private static func hasHybridMetadata(in image: MappedPEView, optional: Int, length: Int) -> Bool {
        let loadConfig = optional + 112 + 10 * 8
        guard length >= 200, let count = image.scalar(UInt32.self, at: optional + 108), count > 10,
              let rva = image.scalar(UInt32.self, at: loadConfig), rva != 0,
              let size = image.scalar(UInt32.self, at: loadConfig + 4), size >= 208,
              let sections = image.scalar(UInt16.self, at: optional - 18) else { return false }
        for index in 0..<Int(sections) {
            let section = optional + length + 40 * index
            guard let virtual = image.scalar(UInt32.self, at: section + 12),
                  let bytes = image.scalar(UInt32.self, at: section + 16),
                  let start = image.scalar(UInt32.self, at: section + 20) else { break }
            let delta = Int(rva) - Int(virtual)
            guard delta >= 0, delta + 208 <= Int(bytes) else { continue }
            let directory = Int(start) + delta
            guard let length = image.scalar(UInt32.self, at: directory), length >= 208,
                  let metadata = image.scalar(UInt64.self, at: directory + 200) else { return false }
            return metadata != 0
        }
        return false
    }

    /// Read the resource section
    /// 
    /// - Parameters:
    ///   - handle: The `FileHandle` to read the resource table section from.
    ///   - types: Only read entrys of the given types. Only applies to the root table. Default includes all types.
    /// - Returns: The resource table section
    private func rsrc(handle: FileHandle, types: [ResourceType] = ResourceType.allCases) -> ResourceDirectoryTable? {
        if let resourceSection = sections.first(where: { $0.name == ".rsrc" }) {
            return ResourceDirectoryTable(
                handle: handle,
                pointerToRawData: UInt64(resourceSection.pointerToRawData),
                types: types
            )
        } else {
            return nil
        }
    }

    /// The Resource Directory Table
    public var rsrc: ResourceDirectoryTable? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer {
            try? handle.close()
        }

        return rsrc(handle: handle)
    }

    /// The best icon for this executable
    /// - Returns: An `NSImage` if there is a renderable icon in the resource directory table
    public func bestIcon() -> NSImage? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer {
            try? handle.close()
        }

        guard let rsrc = rsrc(handle: handle, types: [.icon]) else { return nil }
        let icons = rsrc.allEntries
            .compactMap { entry -> NSImage? in
                guard let offset = entry.resolveRVA(sections: sections) else { return nil }
                let bitmapInfo = BitmapInfoHeader(handle: handle, offset: UInt64(offset))
                if bitmapInfo.size != 40 {
                    do {
                        try handle.seek(toOffset: UInt64(offset))
                        if let iconData = try handle.read(upToCount: Int(entry.size)) {
                            if let rep = NSBitmapImageRep(data: iconData) {
                                let image = NSImage(size: rep.size)
                                image.addRepresentation(rep)
                                return image
                            }
                        }
                    } catch {
                        Logger.wineKit.debug("Failed to get icon")
                    }
                } else if bitmapInfo.colorFormat != .unknown {
                    return bitmapInfo.renderBitmap(handle: handle, offset: UInt64(offset + bitmapInfo.size))
                }

                return nil
            }
            .filter { $0.isValid }

        if !icons.isEmpty {
            return icons.max(by: { $0.size.height < $1.size.height })
        } else {
            return NSImage()
        }
    }
}
