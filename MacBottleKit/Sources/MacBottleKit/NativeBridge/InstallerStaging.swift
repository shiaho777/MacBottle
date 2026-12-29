//
//  InstallerStaging.swift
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

public enum InstallerStaging {
    public static let stagingFolderName = "MacBottleImports"

    /// Copy an installer into the bottle so Wine can see it under a
    /// stable `C:` path. Files that already live inside the bottle are
    /// returned unchanged; non-ASCII names are replaced because the
    /// Windows installer sees the path through Wine's ANSI APIs.
    public static func stage(_ url: URL, inBottle bottleURL: URL) throws -> URL {
        let standardizedBottle = bottleURL.standardizedFileURL.path
        if url.standardizedFileURL.path.hasPrefix(standardizedBottle) {
            return url
        }

        let staging = bottleURL
            .appending(path: "drive_c")
            .appending(path: stagingFolderName)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        var name = url.lastPathComponent
        if name.unicodeScalars.contains(where: { !$0.isASCII }) {
            let ext = url.pathExtension
            name = "installer_\(Int(Date().timeIntervalSince1970))"
            if !ext.isEmpty {
                name += ".\(ext)"
            }
        }

        let destination = staging.appending(path: name)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: url, to: destination)
        return destination
    }
}

public struct GameEntry: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable {
        case game, launcher, installer, utility
    }

    public enum DiscoveryError: Error {
        case noGame, tooLarge, invalidFile
    }

    public let url: URL
    public let kind: Kind
    public var id: URL { url }
    public var name: String { url.deletingPathExtension().lastPathComponent }

    public static func discover(_ input: URL) throws -> [Self] {
        guard input.isFileURL else { throw DiscoveryError.invalidFile }
        let root = input.standardizedFileURL.resolvingSymlinksInPath()
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard values.isDirectory == true else {
            guard let entry = candidate(root) else { throw DiscoveryError.invalidFile }
            return [entry]
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard root.path != "/", values.isPackage != true,
              let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
              ) else { throw DiscoveryError.noGame }

        var found = [Self]()
        var visited = 0
        while let file = walker.nextObject() as? URL {
            try Task.checkCancellation()
            visited += 1
            guard visited <= 50_000 else { throw DiscoveryError.tooLarge }
            guard let attrs = try? file.resourceValues(forKeys: keys), attrs.isSymbolicLink != true else {
                walker.skipDescendants()
                continue
            }
            if attrs.isDirectory == true {
                let folder = file.lastPathComponent.lowercased()
                if walker.level >= 10 || ignoredFolders.contains(folder) || folder.hasSuffix("_data")
                    || (folder == "paks" &&
                        file.deletingLastPathComponent().lastPathComponent.lowercased() == "content")
                    || (folder == "engine" && GameLayout.directory(file, "Binaries")) {
                    walker.skipDescendants()
                }
            } else if attrs.isRegularFile == true, let entry = candidate(file), entry.kind != .utility {
                guard found.count < 256 else { throw DiscoveryError.tooLarge }
                found.append(entry)
            }
        }
        guard !found.isEmpty else { throw DiscoveryError.noGame }
        var ranked = found.map { (entry: $0, score: $0.priority(in: root)) }
        ranked.sort { left, right in
            if left.score == right.score { return left.entry.url.path < right.entry.url.path }
            return left.score > right.score
        }
        return ranked.map { $0.entry }
    }

    private static let ignoredFolders: Set<String> = [
        "windows", "_commonredist", "redist", "redistributables", "directx", "vcredist", "prereq",
        "prerequisites", "dotnet", "support", "mono", "monobleedingedge", "crashreporter",
        "__installer", "_redist", "vcredist_x64", "vcredist_x86", "directxredist", "shadercache", "swiftshader"
    ]

    public static func installedPrograms(in bottle: URL) throws -> Set<URL> {
        let drive = bottle.resolvingSymlinksInPath().appending(path: "drive_c")
        guard try drive.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw DiscoveryError.invalidFile
        }
        do {
            let candidates = try discover(drive).filter { entry in
                guard entry.kind == .game || entry.kind == .launcher,
                      entry.url.path.hasPrefix(drive.path + "/") else { return false }
                let path = entry.url.path.dropFirst(drive.path.count).lowercased()
                return !["/users/", "/programdata/", "/temp/"].contains(where: path.hasPrefix)
            }
            return Set(candidates.map(\.url))
        } catch DiscoveryError.noGame {
            return []
        }
    }

    public static func installedGame(in bottle: URL, since previous: Set<URL>) throws -> Self? {
        let added = try installedPrograms(in: bottle).subtracting(previous)
        let candidates = added.compactMap(candidate)
        guard let entry = preferred(in: candidates, folder: nil, records: []), entry.kind == .game else { return nil }
        return entry
    }

    private func priority(in root: URL) -> Int {
        if kind == .installer { return 0 }
        let sameName = name.caseInsensitiveCompare(root.lastPathComponent) == .orderedSame
        let direct = url.deletingLastPathComponent().path == root.path
        let unity = FileManager.default.fileExists(atPath: url.deletingPathExtension().path + "_Data")
        return (sameName ? 40 : 0) + (unity ? 30 : 0) + (direct ? 20 : 0) + (kind == .launcher ? 1 : 5)
    }

    private static func candidate(_ url: URL) -> Self? {
        let ext = url.pathExtension.lowercased()
        guard ["exe", "msi"].contains(ext),
              let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let file = MappedPEView(url: url) else { return nil }
        if ext == "msi" {
            guard file.scalar(UInt64.self, at: 0) == 0xe11ab1a1e011cfd0 else { return nil }
        } else {
            guard file.scalar(UInt16.self, at: 0) == 0x5a4d,
                  let offset = file.scalar(UInt32.self, at: 0x3c),
                  file.scalar(UInt32.self, at: Int(offset)) == 0x4550,
                  let flags = file.scalar(UInt16.self, at: Int(offset) + 22),
                  flags & 0x2002 == 2, let magic = file.scalar(UInt16.self, at: Int(offset) + 24),
                  magic == 0x10b || magic == 0x20b else { return nil }
        }
        var kind = classify(url)
        if kind == .game, let bytes = file.bytes(at: 0, count: min(524_288, file.count)) {
            let prefix = Data(bytes)
            if prefix.range(of: Data("Inno Setup Setup Data".utf8)) != nil ||
                prefix.range(of: Data([0xef, 0xbe, 0xad, 0xde] + Array("NullsoftInst".utf8))) != nil {
                kind = .installer
            }
        }
        return Self(url: url.resolvingSymlinksInPath().standardizedFileURL, kind: kind)
    }

    static func classify(_ url: URL) -> Kind {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let helpers = ["unins", "uninst", "unwise", "uninstall", "卸载", "vc_redist", "vcredist", "dxsetup",
                       "dotnetfx", "ueprereq", "ue4prereq", "crashreport", "crashpad", "unitycrashhandler",
                       "crashhandler", "easyanticheat", "installscript", "steamservice", "steamwebhelper",
                       "dotnet-runtime-", "windowsdesktop-runtime-", "oalinst", "ue5prereq",
                       "cefsubprocess", "qtwebengineprocess", "unitybugreporter", "crashsender", "crashuploader"]
        if helpers.contains(where: name.hasPrefix) || name.hasSuffix("uninstall")
            || name.hasSuffix("_crashhandler") || name.hasSuffix("crashreporter")
            || ["config", "configtool", "updater", "dxdiag", "reportbug", "steam", "dxwebsetup", "dxdiag64",
                "notification_helper", "nacl_helper", "unrealcefsubprocess", "shadercompileworker",
                "unityshadercompiler", "d3dconfig", "goggame-galaxyfilelist", "galaxyclientservice"].contains(name) {
            return .utility
        }
        if url.pathExtension.lowercased() == "msi" || name.hasPrefix("setup") || name.hasPrefix("install")
            || name.hasSuffix("setup") || name.hasSuffix("installer") || name.contains("安装")
            || name.range(of: #"[-_. ](setup|installer)([-_. 0-9]|$)"#, options: .regularExpression) != nil {
            return .installer
        }
        if name.contains("launcher") || name.contains("启动器") || ["start", "launch", "play"].contains(name) {
            return .launcher
        }
        return .game
    }

    public func suggestedRecipe(in recipes: [Recipe]) -> Recipe? {
        guard kind == .game || kind == .launcher else { return nil }
        let matches = GameIdentity.identify(url, recipes: recipes).filter {
            if $0.evidence == .product {
                return $0.recipe.installer != .steam || GameIdentity.matchesExecutable(url, recipe: $0.recipe)
            }
            return $0.evidence == .executable && $0.recipe.installer != .steam
        }
        return matches.count == 1 ? matches.first?.recipe : nil
    }
}

enum GameLayout: Equatable, Sendable {
    case unity, unreal(URL), godot, rpgMaker, renPy

    static func directory(_ folder: URL, _ name: String) -> Bool {
        let url = folder.appending(path: name)
        guard let attrs = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return attrs.isDirectory == true && attrs.isSymbolicLink != true
    }

    static func file(_ url: URL) -> Bool {
        let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard let attrs else { return false }
        return attrs.isRegularFile == true && attrs.isSymbolicLink != true
    }

    static func detect(_ executable: URL) -> Self? {
        let root = executable.deletingLastPathComponent()
        let title = executable.deletingPathExtension().lastPathComponent
        func has(_ path: String) -> Bool { file(root.appending(path: path)) }
        if directory(root, title + "_Data"), has("UnityPlayer.dll") || has(title + "_Data/globalgamemanagers") {
            return .unity
        }
        if has(title + ".pck") { return .godot }
        if title.lowercased() == "game", has("Game.ini") || has("www/js/rpg_core.js") || has("js/rmmz_core.js") {
            return .rpgMaker
        }
        if directory(root, "renpy") && directory(root, "game") && has(title + ".py") { return .renPy }
        if title.lowercased().hasSuffix("-win64-shipping"), root.lastPathComponent.lowercased() == "win64",
           root.deletingLastPathComponent().lastPathComponent.lowercased() == "binaries" {
            return .unreal(executable)
        }
        guard directory(root, title) else { return nil }
        let binary = root.appending(path: title + "/Binaries/Win64/" + title + "-Win64-Shipping.exe")
        guard file(binary), binary.resolvingSymlinksInPath().path == binary.path,
              (try? PEFile(url: binary).architecture) == .x64 else { return nil }
        return .unreal(binary)
    }

    static func companions(of executable: URL) -> [URL] {
        let folder = executable.deletingLastPathComponent()
        switch detect(executable) {
        case .unity:
            return ["UnityPlayer.dll", "GameAssembly.dll"].map { folder.appending(component: $0) }.filter(file)
        case .unreal(let binary) where binary != executable:
            return [binary]
        default: return []
        }
    }

    static func dx11Argument(for executable: URL, profile: PEImportProfile?) -> String? {
        guard let profile, profile.graphicsAPIs.isSuperset(of: [.d3d11, .d3d12]) else { return nil }
        let flag: String
        switch detect(executable) {
        case .unity: flag = "-force-d3d11"
        case .unreal(let binary) where binary != executable: flag = "-dx11"
        default: return nil
        }
        let root = executable.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              !names.contains(where: { protectedName($0.lowercased()) }),
              !protectedLauncher(in: root, entries: []) else { return nil }
        return flag
    }

    private static func protectedName(_ name: String) -> Bool {
        name == "start_protected_game.exe" || name.hasSuffix("_be.exe") || name.hasSuffix("_eac.exe")
    }

    static func protectedLauncher(in root: URL, entries: [GameEntry]) -> Bool {
        if entries.contains(where: { protectedName($0.url.lastPathComponent.lowercased()) }) { return true }
        return ["EasyAntiCheat", "EasyAntiCheat_EOS", "BattlEye"].contains { directory(root, $0) }
    }

    static func primary(in entries: [GameEntry], folder: URL?) -> GameEntry? {
        guard entries.count > 1, entries.count <= 48 else { return nil }
        if let folder, let result = storefront(in: folder, entries: entries) { return result }
        let matches = entries.filter { entry in
            guard entry.kind == .game, let layout = detect(entry.url) else { return false }
            let root = entry.url.deletingLastPathComponent()
            guard !protectedLauncher(in: root, entries: entries) else { return false }
            return entries.allSatisfy { other in
                if other == entry { return true }
                if other.kind == .launcher && other.url.deletingLastPathComponent().path == root.path { return true }
                switch layout {
                case .unreal(let binary): return other.url.path == binary.path
                case .renPy: return other.url.path.hasPrefix(root.appending(path: "lib").path + "/")
                case .godot: return other.url.path == entry.url.deletingPathExtension().path + ".console.exe"
                case .unity, .rpgMaker: return false
                }
            }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private struct PlayTask: Decodable {
        let isPrimary: Bool?
        let type: String?
        let path: String?
        let arguments: String?
    }

    private struct GOG: Decodable {
        let gameId: String
        let playTasks: [PlayTask]
    }

    private static func storefront(in folder: URL, entries: [GameEntry]) -> GameEntry? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let names = files.filter { $0.hasPrefix("goggame-") && $0.hasSuffix(".info") }
        guard names.count == 1, let name = names.first else { return nil }
        let url = folder.appending(component: name)
        guard file(url), let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 262144,
              let data = try? Data(contentsOf: url), let metadata = try? JSONDecoder().decode(GOG.self, from: data),
              UInt64(metadata.gameId) != nil, name == "goggame-\(metadata.gameId).info" else { return nil }
        let tasks = metadata.playTasks.filter { $0.isPrimary == true }
        guard tasks.count == 1, let task = tasks.first, task.type == "FileTask",
              task.arguments?.isEmpty != false, let path = task.path?.replacingOccurrences(of: "\\", with: "/"),
              !path.contains(":"), !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        let target = folder.appending(path: path).standardizedFileURL
        let matches = entries.filter { $0.url.path.caseInsensitiveCompare(target.path) == .orderedSame }
        return matches.count == 1 ? matches.first : nil
    }
}
