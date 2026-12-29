//
//  PEImportScanner.swift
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

public enum GraphicsAPI: String, Sendable, Hashable, CaseIterable {
    case d3d12
    case d3d11
    case d3d10
    case d3d9
    case d3d8
    case ddraw
    case vulkan
    case opengl
    case unknown
}

public enum PEImportOrigin: String, Sendable, Hashable {
    case importTable
    case delayLoad
    case stringFallback
}

public struct PEImportProfile: Sendable, Hashable {
    public let architecture: Architecture
    public let importedDLLs: [String]
    public let delayLoadedDLLs: [String]
    public let graphicsAPIs: Set<GraphicsAPI>
    public let origins: [String: PEImportOrigin]

    public var preferredRenderer: RecipeRenderer {
        if graphicsAPIs.contains(.d3d12) || graphicsAPIs.contains(.d3d11) {
            return .d3dmetal
        }
        if graphicsAPIs.contains(.vulkan) {
            return .moltenvk
        }
        if graphicsAPIs.contains(.d3d10) {
            return .dxvk
        }
        if graphicsAPIs.contains(.d3d9)
            || graphicsAPIs.contains(.d3d8)
            || graphicsAPIs.contains(.opengl) {
            return .wined3d
        }
        return .wined3d
    }

    public var requiredGraphicsAPI: DXVersion? {
        guard graphicsAPIs.count == 1, let api = graphicsAPIs.first,
              origins.contains(where: {
                  $0.value == .importTable && PEImportScanner.graphicsDLLMap[$0.key] == api
              }) else { return nil }
        return DXVersion(rawValue: api.rawValue)
    }

    public var primaryGraphicsAPI: GraphicsAPI {
        let order: [GraphicsAPI] = [.d3d12, .d3d11, .vulkan, .d3d10, .d3d9, .d3d8, .ddraw, .opengl]
        for api in order where graphicsAPIs.contains(api) {
            return api
        }
        return .unknown
    }

    public var allDLLNames: [String] {
        Array(Set(importedDLLs + delayLoadedDLLs)).sorted()
    }
}

public enum PEImportScanner {
    fileprivate static let graphicsDLLMap: [String: GraphicsAPI] = [
        "d3d12.dll": .d3d12,
        "d3d11.dll": .d3d11,
        "d3d10.dll": .d3d10,
        "d3d10_1.dll": .d3d10,
        "d3d10core.dll": .d3d10,
        "d3d9.dll": .d3d9,
        "d3d8.dll": .d3d8,
        "ddraw.dll": .ddraw,
        "opengl32.dll": .opengl,
        "vulkan-1.dll": .vulkan
    ]

    private static let importDirectoryIndex: UInt32 = 1
    private static let delayImportDirectoryIndex: UInt32 = 13
    private struct CacheState {
        var profiles: [String: CachedProfile] = [:]
        var insertionOrder: [String] = []
    }

    private static let cache = LockedBox(CacheState())

    /// Scans are tiny (a page or two each); the cap exists so a session
    /// that touches hundreds of installers cannot grow the dictionary
    /// without bound. Oldest-inserted entries fall out first — insertion
    /// order is enough because re-inserting an evicted path is one cheap
    /// rescan.
    static let profileCacheLimit = 256

    private struct CachedProfile {
        let modificationDate: Date
        let fileSize: UInt64
        let profile: PEImportProfile
    }

    private static func insertIntoCache(
        path: String,
        modificationDate: Date,
        fileSize: UInt64,
        profile: PEImportProfile
    ) {
        cache.withLock { state in
            state.profiles[path] = CachedProfile(
                modificationDate: modificationDate,
                fileSize: fileSize,
                profile: profile
            )
            state.insertionOrder.append(path)
            while state.insertionOrder.count > profileCacheLimit {
                let oldest = state.insertionOrder.removeFirst()
                if oldest != path {
                    state.profiles.removeValue(forKey: oldest)
                }
            }
        }
    }

    public static func scan(url: URL) -> PEImportProfile? {
        let path = url.path(percentEncoded: false)
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let modificationDate = attrs?[.modificationDate] as? Date
        let fileSize = attrs?[.size] as? UInt64

        if let modificationDate, let fileSize {
            let cached = cache.withLock { state in
                state.profiles[path]
            }
            if let cached,
               cached.modificationDate == modificationDate,
               cached.fileSize == fileSize {
                return cached.profile
            }
        }

        guard let profile = scanUncached(url: url) else { return nil }

        if let modificationDate, let fileSize {
            insertIntoCache(
                path: path,
                modificationDate: modificationDate,
                fileSize: fileSize,
                profile: profile
            )
        }
        return profile
    }

    static func gameProfile(at url: URL) -> PEImportProfile? {
        guard let main = scan(url: url) else { return nil }
        guard url.pathExtension.lowercased() == "exe" else { return main }
        var origins = main.origins
        var queue = GameLayout.companions(of: url)
        var visited = Set<String>()
        func enqueue(_ names: [String], beside image: URL) {
            let folder = image.deletingLastPathComponent()
            for name in names.prefix(max(0, 256 - queue.count)) where name.hasSuffix(".dll")
                && !name.contains("/") && !name.contains("\\") && !name.contains(":") {
                queue.append(folder.appending(component: name))
            }
        }
        enqueue(main.importedDLLs, beside: url)
        var read = 0
        var index = 0
        while index < queue.count, read < 16 {
            let file = queue[index]
            index += 1
            guard visited.insert(file.path).inserted, GameLayout.file(file) else { continue }
            read += 1
            guard let linked = scan(url: file), linked.architecture == main.architecture else { continue }
            enqueue(linked.importedDLLs, beside: file)
            for (dll, origin) in linked.origins {
                if origins[dll] == nil || origin == .importTable
                    || (origin == .delayLoad && origins[dll] == .stringFallback) { origins[dll] = origin }
            }
        }
        guard origins != main.origins else { return main }
        let direct = origins.filter { $0.value == .importTable }.keys.sorted()
        let delayed = origins.filter { $0.value == .delayLoad }.keys.sorted()
        var graphics = Set((direct + delayed).compactMap { graphicsDLLMap[$0] })
        if graphics.isEmpty { graphics = Set(origins.keys.compactMap { graphicsDLLMap[$0] }) }
        return PEImportProfile(architecture: main.architecture, importedDLLs: direct, delayLoadedDLLs: delayed,
                               graphicsAPIs: graphics, origins: origins)
    }

    public static func invalidateCache(for url: URL? = nil) {
        cache.withLock { state in
            if let url {
                state.profiles.removeValue(forKey: url.path(percentEncoded: false))
            } else {
                state.profiles.removeAll(keepingCapacity: false)
                state.insertionOrder.removeAll(keepingCapacity: false)
            }
        }
    }

    private static func scanUncached(url: URL) -> PEImportProfile? {
        do {
            guard let mapped = MappedPEView(url: url) else { return nil }
            let peFile = try PEFile(url: url, mapped: mapped)

            var origins: [String: PEImportOrigin] = [:]
            let importDLLs = scanImportDirectory(peFile: peFile, mapped: mapped)
            for dll in importDLLs {
                origins[dll.lowercased()] = .importTable
            }

            let delayDLLs = scanDelayLoadDirectory(peFile: peFile, mapped: mapped)
            for dll in delayDLLs {
                let key = dll.lowercased()
                if origins[key] == nil {
                    origins[key] = .delayLoad
                }
            }

            var apis = Set<GraphicsAPI>()
            let structured = Set(importDLLs.map { $0.lowercased() })
                .union(delayDLLs.map { $0.lowercased() })
            for dll in structured {
                if let api = graphicsDLLMap[dll] {
                    apis.insert(api)
                }
            }

            var fallbackDLLs: [String] = []
            if apis.isEmpty {
                fallbackDLLs = scanFallbackStrings(mapped: mapped, sections: peFile.sections)
                for dll in fallbackDLLs {
                    let key = dll.lowercased()
                    if origins[key] == nil {
                        origins[key] = .stringFallback
                    }
                    if let api = graphicsDLLMap[key] {
                        apis.insert(api)
                    }
                }
            }

            return PEImportProfile(
                architecture: peFile.architecture,
                importedDLLs: importDLLs.map { $0.lowercased() }.sorted(),
                delayLoadedDLLs: delayDLLs.map { $0.lowercased() }.sorted(),
                graphicsAPIs: apis,
                origins: origins
            )
        } catch {
            return nil
        }
    }

    private static func scanImportDirectory(peFile: PEFile, mapped: MappedPEView) -> [String] {
        guard peFile.optionalHeader != nil else { return [] }
        guard let importRVA = dataDirectoryRVA(mapped: mapped, index: importDirectoryIndex),
              importRVA > 0 else {
            return []
        }
        guard let fileOffset = rvaToFileOffset(rva: importRVA, sections: peFile.sections) else {
            return []
        }

        var dlls: [String] = []
        var descriptorOffset = Int(fileOffset)
        for _ in 0..<512 {
            let originalFirstThunk = mapped.scalar(UInt32.self, at: descriptorOffset)
            let nameRVA = mapped.scalar(UInt32.self, at: descriptorOffset + 12)
            let firstThunk = mapped.scalar(UInt32.self, at: descriptorOffset + 16)
            if nameRVA == 0 && firstThunk == 0 && originalFirstThunk == 0 {
                break
            }
            if let nameOffset = rvaToFileOffset(rva: nameRVA ?? 0, sections: peFile.sections),
               let name = mapped.cString(at: Int(nameOffset), maxLength: 260) {
                dlls.append(name)
            }
            descriptorOffset += 20
        }
        return dlls
    }

    private static func scanDelayLoadDirectory(peFile: PEFile, mapped: MappedPEView) -> [String] {
        guard peFile.optionalHeader != nil else { return [] }
        guard let delayRVA = dataDirectoryRVA(mapped: mapped, index: delayImportDirectoryIndex),
              delayRVA > 0 else {
            return []
        }
        guard let fileOffset = rvaToFileOffset(rva: delayRVA, sections: peFile.sections) else {
            return []
        }

        var dlls: [String] = []
        var descriptorOffset = Int(fileOffset)
        for _ in 0..<512 {
            let attributes = mapped.scalar(UInt32.self, at: descriptorOffset)
            let nameRVA = mapped.scalar(UInt32.self, at: descriptorOffset + 4)
            let moduleHandleRVA = mapped.scalar(UInt32.self, at: descriptorOffset + 8)
            let iatRVA = mapped.scalar(UInt32.self, at: descriptorOffset + 12)
            let intRVA = mapped.scalar(UInt32.self, at: descriptorOffset + 16)
            if attributes == 0 && nameRVA == 0 && moduleHandleRVA == 0 && iatRVA == 0 && intRVA == 0 {
                break
            }
            if nameRVA != 0, let nameRVA,
               let nameOffset = rvaToFileOffset(rva: nameRVA, sections: peFile.sections),
               let name = mapped.cString(at: Int(nameOffset), maxLength: 260) {
                dlls.append(name)
            }
            descriptorOffset += 32
        }
        return dlls
    }

    private static func dataDirectoryRVA(mapped: MappedPEView, index: UInt32) -> UInt32? {
        guard let peOffset = mapped.scalar(UInt32.self, at: 0x3C) else { return nil }
        let coffOffset = Int(peOffset) + 4
        let sizeOfOptionalHeader = mapped.scalar(UInt16.self, at: coffOffset + 16)
        guard let sizeOfOptionalHeader, sizeOfOptionalHeader > 0 else { return nil }

        let optionalOffset = coffOffset + 20
        let magic = mapped.scalar(UInt16.self, at: optionalOffset)

        let numberOfRvaAndSizesOffset: Int
        let dataDirectoryBase: Int
        if magic == PEFile.Magic.pe32Plus.rawValue {
            numberOfRvaAndSizesOffset = optionalOffset + 108
            dataDirectoryBase = optionalOffset + 112
        } else if magic == PEFile.Magic.pe32.rawValue {
            numberOfRvaAndSizesOffset = optionalOffset + 92
            dataDirectoryBase = optionalOffset + 96
        } else {
            return nil
        }

        let numberOfRvaAndSizes = mapped.scalar(UInt32.self, at: numberOfRvaAndSizesOffset) ?? 0
        guard index < numberOfRvaAndSizes else { return nil }

        let entryOffset = dataDirectoryBase + Int(index) * 8
        return mapped.scalar(UInt32.self, at: entryOffset)
    }

    private static func rvaToFileOffset(rva: UInt32, sections: [PEFile.Section]) -> UInt32? {
        for section in sections {
            let start = section.virtualAddress
            let span = max(section.virtualSize, section.sizeOfRawData)
            let end = start &+ span
            if rva >= start && rva < end {
                let delta = rva &- section.virtualAddress
                return section.pointerToRawData &+ delta
            }
        }
        return nil
    }

    private static func readCString(handle: FileHandle, offset: UInt64) -> String? {
        guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
        var bytes: [UInt8] = []
        for _ in 0..<260 {
            guard let data = try? handle.read(upToCount: 1), let byte = data.first else { break }
            if byte == 0 { break }
            bytes.append(byte)
        }
        guard !bytes.isEmpty else { return nil }
        return String(bytes: bytes, encoding: .ascii) ?? String(bytes: bytes, encoding: .utf8)
    }

    private static func scanFallbackStrings(mapped: MappedPEView, sections: [PEFile.Section]) -> [String] {
        let limit = 4 * 1024 * 1024
        let names = Array(graphicsDLLMap.keys)
        let needles = names.flatMap { name -> [[UInt8]] in
            let bytes = Array(name.utf8)
            return [bytes, bytes.flatMap { [$0, 0] }]
        }
        func matches(start: Int, end: Int) -> Set<Int> {
            guard start < end, let probe = mapped.bytes(at: start, count: min(limit, end - start)) else { return [] }
            return Set(ContiguousArray(probe).firstRanges(of: needles).map { $0 / 2 })
        }
        var hits = matches(start: 0, end: mapped.count)
        if let section = sections.first(where: { $0.name == ".rdata" }) {
            let offset = Int(section.pointerToRawData)
            let end = min(mapped.count, offset + Int(section.sizeOfRawData))
            if end > limit {
                hits.formUnion(matches(start: max(offset, limit - 32), end: end))
            }
        }
        return hits.sorted().map { names[$0] }
    }
}

private extension ContiguousArray where Element == UInt8 {
    /// Strided single-pass multi-needle search. Instead of scanning the
    /// 4 MB probe once per needle (36 full passes for the graphics DLL
    /// table, ~3.3 s on a PyInstaller launcher), every byte position is
    /// examined exactly once and matched against a first-byte index of
    /// all needles — O(n + total needle length) overall.
    func firstRanges(of needles: [[UInt8]]) -> [Int] {
        guard !needles.isEmpty, !isEmpty else { return [] }
        var byFirstByte = [[Int]](repeating: [], count: 256)
        for index in needles.indices where !needles[index].isEmpty {
            byFirstByte[Int(needles[index][0])].append(index)
        }
        func folded(_ byte: UInt8) -> UInt8 {
            byte >= 65 && byte <= 90 ? byte + 32 : byte
        }
        var hits = Set<Int>()
        var cursor = 0
        let lastStart = count - 1
        while cursor <= lastStart {
            let byte = folded(self[cursor])
            let candidates = byFirstByte[Int(byte)]
            guard !candidates.isEmpty else {
                cursor += 1
                continue
            }
            for needleIndex in candidates {
                let needle = needles[needleIndex]
                if cursor + needle.count > count { continue }
                var probe = 1
                while probe < needle.count, folded(self[cursor + probe]) == needle[probe] {
                    probe += 1
                }
                if probe == needle.count {
                    hits.insert(needleIndex)
                    cursor += needle.count - 1
                    break
                }
            }
            cursor += 1
        }
        return Array(hits)
    }
}

struct GameDependency: Hashable, Sendable {
    let verb: String
    let file: String

    static func library(_ filename: String, architecture: Architecture) -> Self? {
        let dll = filename.lowercased()
        guard dll.hasSuffix(".dll"), architecture == .x32 || architecture == .x64 else { return nil }
        let name = String(dll.dropLast(4))
        let verb: String
        switch name {
        case "vcruntime140", "vcruntime140_1", "msvcp140", "msvcp140_1", "msvcp140_2",
             "msvcp140_atomic_wait", "msvcp140_codecvt_ids", "concrt140", "vccorlib140",
             "mfc140", "mfc140u", "vcomp140", "vcamp140":
            verb = "vcrun2022"
        case "atl120", "msvcr120", "msvcp120", "mfc120", "mfc120u", "vcomp120": verb = "vcrun2013"
        case "atl110", "msvcr110", "msvcp110", "mfc110", "mfc110u", "vcomp110": verb = "vcrun2012"
        case "atl100", "msvcr100", "msvcp100", "mfc100", "mfc100u", "vcomp100": verb = "vcrun2010"
        case "atl90", "msvcr90", "msvcp90", "msvcm90", "mfc90", "mfc90u", "vcomp90": verb = "vcrun2008"
        case "atl80", "msvcr80", "msvcp80", "msvcm80", "mfc80", "mfc80u", "vcomp": verb = "vcrun2005"
        case "d3dcompiler_42", "d3dcompiler_43", "d3dcompiler_46", "d3dcompiler_47",
             "d3dx10_43", "d3dx11_42", "d3dx11_43": verb = name
        case "xinput1_1", "xinput1_2", "xinput1_3", "xinput9_1_0": verb = "xinput"
        case "openal32": verb = "openal"
        default:
            if (24...43).contains(where: { name == "d3dx9_\($0)" }) {
                verb = name
            } else if architecture == .x32 && name.range(
                of: #"^(xaudio2_[0-7]|x3daudio1_[0-7]|xapofx1_[1-5]|xactengine2_([0-9]|10)|xactengine3_[0-7])$"#,
                options: .regularExpression
            ) != nil {
                verb = "xact"
            } else {
                return nil
            }
        }
        return Self(verb: verb, file: dll)
    }

    private struct Framework: Decodable {
        let name: String
        let version: String
    }

    private struct Options: Decodable {
        var framework: Framework?
        var frameworks: [Framework]?
    }

    private struct Config: Decodable {
        let runtimeOptions: Options
    }

    static func dotNet(for executable: URL) -> [Self] {
        let url = executable.deletingPathExtension().appendingPathExtension("runtimeconfig.json")
        guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink == false, let size = attrs.fileSize, size <= 65536,
              let data = try? Data(contentsOf: url),
              let options = try? JSONDecoder().decode(Config.self, from: data).runtimeOptions else { return [] }
        let frameworks = options.frameworks ?? [options.framework].compactMap { $0 }
        var result = [Self]()
        for framework in frameworks.prefix(4) {
            guard let major = Int(framework.version.prefix { $0.isNumber }), (6...10).contains(major),
                  framework.version.hasPrefix("\(major).0."),
                  ["Microsoft.NETCore.App", "Microsoft.WindowsDesktop.App"].contains(framework.name) else { continue }
            let desktop = framework.name == "Microsoft.WindowsDesktop.App"
            let verb = (desktop ? "dotnetdesktop" : "dotnet") + String(major)
            result.append(Self(verb: verb, file: framework.name + "/" + String(major)))
        }
        return result.filter { item in
            !result.contains { $0.verb == item.verb.replacingOccurrences(of: "dotnet", with: "dotnetdesktop") }
        }
    }

    func covered(by verbs: Set<String>) -> Bool {
        if verbs.contains(verb) { return true }
        if verb == "vcrun2022" {
            return !verbs.isDisjoint(with: ["vcrun2015", "vcrun2017", "vcrun2019", "vcrun2026"])
        }
        return (verb.hasPrefix("d3dx9_") && verbs.contains("d3dx9"))
            || (verb == "d3dx10_43" && verbs.contains("d3dx10"))
    }

    func present(for game: URL, prefix: URL, architecture: Architecture) -> Bool {
        let manager = FileManager.default
        let directory = game.deletingLastPathComponent()
        let drive = prefix.appending(path: "drive_c")
        if verb.hasPrefix("dotnet") {
            if PEFile.dllArchitecture(at: directory.appending(path: "coreclr.dll")) == architecture { return true }
            let programs = architecture == .x32 ? "Program Files (x86)" : "Program Files"
            let framework = drive.appending(path: programs + "/dotnet/shared/" + file)
            let parent = framework.deletingLastPathComponent()
            let versions = (try? manager.contentsOfDirectory(atPath: parent.path)) ?? []
            return versions.contains {
                $0.hasPrefix(framework.lastPathComponent + ".0.") &&
                    manager.fileExists(atPath: parent.appending(path: $0 + "/" +
                        parent.lastPathComponent + ".deps.json").path)
            }
        }
        let windows = drive.appending(path: "windows")
        let wow64 = windows.appending(path: "syswow64")
        let system = architecture == .x32 && manager.fileExists(atPath: wow64.path)
            ? wow64 : windows.appending(path: "system32")
        func matches(_ folder: URL) -> Bool {
            PEFile.dllArchitecture(at: folder.appending(component: file)) == architecture
        }
        if matches(directory) || matches(system) { return true }
        if case .unreal(let payload) = GameLayout.detect(game), payload != game,
           matches(payload.deletingLastPathComponent()) { return true }
        guard verb == "vcrun2005" || verb == "vcrun2008" else { return false }
        let sideBySide = windows.appending(path: "winsxs")
        let arch = architecture == .x32 ? "x86" : "amd64"
        let library = arch + (verb == "vcrun2005" ? "_microsoft.vc80." : "_microsoft.vc90.")
        let assemblies = (try? manager.contentsOfDirectory(atPath: sideBySide.path)) ?? []
        return assemblies.contains {
            $0.lowercased().hasPrefix(library) && matches(sideBySide.appending(component: $0))
        }
    }
}

struct GameRequirements: Sendable {
    let executable: URL
    let architecture: Architecture
    let dependencies: [GameDependency]

    init(executable: URL, profile: PEImportProfile) {
        self.executable = executable
        let cpu = profile.architecture
        architecture = cpu
        let libraries = profile.importedDLLs.compactMap { GameDependency.library($0, architecture: cpu) }
        dependencies = libraries + GameDependency.dotNet(for: executable)
    }

    func missing(in prefix: URL, excluding verbs: [String]) -> [GameDependency] {
        let covered = Set(verbs)
        return dependencies.filter {
            !$0.covered(by: covered) && !$0.present(for: executable, prefix: prefix, architecture: architecture)
        }
    }
}
