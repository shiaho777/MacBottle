//
//  MacJavaRuntime.swift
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
import ZIPFoundation

public struct MacJavaRuntime: Sendable, Equatable, Identifiable {
    public let home: URL
    public let architecture: String?
    public let version: String

    public var id: String { home.path(percentEncoded: false) }

    public var javaBinary: URL {
        home.appending(path: "bin").appending(path: "java")
    }

    public var isUsable: Bool {
        FileManager.default.isExecutableFile(atPath: javaBinary.path(percentEncoded: false))
    }

    var majorVersion: Int { MacJavaRuntimeLocator.versionRank(version) / 1_000_000 }

    public var supportsIdleHeapReclaim: Bool {
        supportsGCPauseRecording
    }

    public var supportsGCPauseRecording: Bool {
        let server = home.appending(path: "lib/server/libjvm.dylib")
        return majorVersion >= 17 && FileManager.default.isReadableFile(atPath: server.path)
    }

    public var supportsGCWorkerLimit: Bool {
        supportsIdleHeapReclaim && ProcessInfo.processInfo.activeProcessorCount >= 8
    }

    public var supportsStartupCache: Bool {
        let archive = home.appending(path: "lib/server/classes.jsa")
        return supportsIdleHeapReclaim && FileManager.default.isReadableFile(atPath: archive.path)
    }

    public init(home: URL, version: String, architecture: String? = nil) {
        self.architecture = architecture
        self.home = home
        self.version = version
    }
}

public enum MacJavaRuntimeLocator {
    /// A Mac JDK runs the launcher's embedded JAR without Rosetta, which
    /// is the whole point: the JVM's JIT output is native arm64 code.
    public static func runtimes(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        extraRoots: [URL] = [],
        searchRoots: [URL]? = nil,
        pinnedHome: URL? = nil
    ) -> [MacJavaRuntime] {
        let fileManager = FileManager.default
        var homes: [URL] = pinnedHome.map { [$0] } ?? []

        if let javaHome = environment["JAVA_HOME"], !javaHome.isEmpty {
            homes.append(URL(fileURLWithPath: javaHome, isDirectory: true))
        }

        let roots = searchRoots ?? (extraRoots + [
            URL(fileURLWithPath: "/Library/Java/JavaVirtualMachines", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser
                .appending(path: "Library/Java/JavaVirtualMachines", directoryHint: .isDirectory)
        ])
        for root in roots {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries {
                if entry.lastPathComponent.hasSuffix(".jdk") || entry.lastPathComponent.hasSuffix(".jre") {
                    homes.append(entry.appending(path: "Contents").appending(path: "Home"))
                } else {
                    homes.append(entry)
                }
            }
        }

        var seen = Set<String>()
        let runtimes = homes.compactMap { home -> MacJavaRuntime? in
            let resolved = home.resolvingSymlinksInPath()
            let key = resolved.path(percentEncoded: false)
            guard seen.insert(key).inserted else { return nil }
            return runtime(at: resolved)
        }
        return runtimes.sorted {
            #if arch(arm64)
            let native = ["aarch64", "arm64"]
            let leftNative = native.contains($0.architecture?.lowercased() ?? "")
            let rightNative = native.contains($1.architecture?.lowercased() ?? "")
            if leftNative != rightNative { return leftNative }
            #endif
            return versionRank($0.version) > versionRank($1.version)
        }
    }

    public static func preferred(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        extraRoots: [URL] = [],
        searchRoots: [URL]? = nil
    ) -> MacJavaRuntime? {
        runtimes(
            environment: environment,
            extraRoots: extraRoots,
            searchRoots: searchRoots
        ).first
    }

    static func runtime(at home: URL) -> MacJavaRuntime? {
        let info = releaseInfo(at: home)
        guard let version = info["JAVA_VERSION"], !version.isEmpty else { return nil }
        let runtime = MacJavaRuntime(home: home, version: version, architecture: info["OS_ARCH"])
        return runtime.isUsable ? runtime : nil
    }

    private static func releaseInfo(at home: URL) -> [String: String] {
        let release = home.appending(path: "release")
        guard let text = try? String(contentsOf: release, encoding: .utf8) else { return [:] }
        var info: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                info[String(parts[0])] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return info
    }

    /// "21.0.9" → 21_000_009, "1.8.0_442" → 8_000_442. Good enough to
    /// order installed JDKs; not a full semver parser.
    static func versionRank(_ version: String) -> Int {
        var parts = version
            .split(separator: ".")
            .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        if parts.count >= 2, parts[0] == 1, parts[1] > 1 {
            parts.removeFirst()
        }
        while parts.count < 3 { parts.append(0) }
        return parts[0] * 1_000_000 + parts[1] * 1_000 + parts[2]
    }
}

public struct JavaGameCompatibility: Sendable {
    public private(set) var hasMainClass: Bool?
    public private(set) var windowsLibraries: [String] = []
    public private(set) var minimumJava: Int?
    public private(set) var usesGLFW = false
    private var usesOpenGL = false
    private var nativeEntries: [String: Set<String>] = [:]
    private var bindingVersions: [String: Set<String>] = [:]
    private var classPathIdentity = ""
    var hasClassPath = false

    public func supports(_ runtime: MacJavaRuntime) -> Bool {
        guard let minimumJava else { return true }
        return runtime.majorVersion >= minimumJava
    }

    public func preferred(in candidates: [MacJavaRuntime]) -> MacJavaRuntime? {
        let compatible = candidates.filter(supports)
        guard usesGLFW else { return compatible.first }
        return compatible.first {
            guard let arch = $0.architecture?.lowercased(),
                  ["arm64", "aarch64", "x64", "amd64", "x86_64"].contains(arch) else { return false }
            return missingLibraries(for: $0).isEmpty
        } ?? compatible.first
    }

    public var missingMainMessage: String {
        String(localized: "nativeJava.noMain", defaultValue: "This JAR has no executable Main-Class in its manifest.")
    }

    public var versionRequirement: String {
        String(format: String(localized: "nativeJava.minimum %lld", defaultValue: "Requires Java %lld or later."),
               minimumJava ?? 0)
    }

    public func missingLibraries(for runtime: MacJavaRuntime) -> [String] {
        guard usesGLFW, let architecture = runtime.architecture else { return [] }
        let folder: String
        switch architecture.lowercased() {
        case "arm64", "aarch64": folder = "macos/arm64/"
        case "x64", "amd64", "x86_64": folder = "macos/x64/"
        default: return []
        }
        let required = ["liblwjgl.dylib", "libglfw.dylib"] + (usesOpenGL ? ["liblwjgl_opengl.dylib"] : [])
        return required.filter { name in
            let module = String(name.dropFirst(3).dropLast(6))
                .replacingOccurrences(of: "_", with: "-")
            let binding = bindingVersions[module == "glfw" ? "lwjgl-glfw" : module] ?? []
            return !nativeEntries.contains { path, versions in
                path.hasPrefix(folder) && path.hasSuffix("/" + name)
                    && (binding.isEmpty || versions.contains("") || !versions.isDisjoint(with: binding))
            }
        }
    }

    func graphicsArguments(runtime: MacJavaRuntime, environment: [String: String]) -> [String] {
        guard usesGLFW else { return [] }
        let explicit = ["JDK_JAVA_OPTIONS", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS"]
            .compactMap { environment[$0] }.joined(separator: " ")
        var result: [String] = []
        if !explicit.contains("-XstartOnFirstThread"), !explicit.contains("glfw_async") {
            result.append("-XstartOnFirstThread")
        }
        if !explicit.contains("org.lwjgl.system.SharedLibraryExtract") {
            let identity = classPathIdentity + "|" + runtime.id
            let suffix = ProgramRunLogStore.stableKey(for: identity)
            result.append("-Dorg.lwjgl.system.SharedLibraryExtractDirectory=macbottle-lwjgl-" + suffix)
        }
        return result
    }

    public static func inspect(jar: URL, original: URL? = nil) -> Self {
        var report = Self()
        guard let archive = try? Archive(url: jar, accessMode: .read, pathEncoding: nil) else { return report }
        guard let attributes = manifestFields(in: archive) else { return report }
        report.hasMainClass = attributes["main-class"]?.isEmpty == false
        let base = (original ?? jar).deletingLastPathComponent()
        let paths = localClassPath(attributes["class-path"], base: base)
        report.hasClassPath = attributes["class-path"] != nil
        guard let main = attributes["main-class"] else { return report }
        let entry = main.replacingOccurrences(of: ".", with: "/") + ".class"
        guard let bytes = read(entry, from: archive, limit: 4_194_304), let info = JavaEntryClass(bytes) else {
            return report
        }
        report.minimumJava = info.majorVersion - 44
        report.usesGLFW = info.callsGLFW && !info.callsDesktopToolkit
        report.usesOpenGL = info.callsOpenGL
        guard report.usesGLFW || info.loadsNativeLibrary else { return report }

        var pending: [URL] = []
        var seen: Set<URL> = [jar.standardizedFileURL]
        func enqueue(_ paths: [URL]) {
            for path in paths {
                guard seen.count < 256 else { return }
                let path = path.standardizedFileURL
                if seen.insert(path).inserted { pending.append(path) }
            }
        }
        enqueue(paths)
        var files = [(original ?? jar).standardizedFileURL.path]
        var windows = Set<String>()
        var hasDarwinLibrary = false
        func inspectArchive(_ archive: Archive, fields: [String: String]) {
            let version = fields["specification-version"] ?? ""
            let module = fields["implementation-title"] ?? ""
            var containsBindings = false
            for entry in archive {
                if info.loadsNativeLibrary {
                    let name = (entry.path as NSString).lastPathComponent
                    if name.lowercased().hasSuffix(".dll"), windows.count < 16 { windows.insert(name) }
                    if name.lowercased().hasSuffix(".dylib") || name.hasSuffix(".jnilib") { hasDarwinLibrary = true }
                }
                if entry.path.hasPrefix("macos/"), entry.path.hasSuffix(".dylib"), entry.type == .file {
                    report.nativeEntries[entry.path, default: []].insert(version)
                } else if entry.path.hasPrefix("org/lwjgl/"), entry.path.hasSuffix(".class") {
                    containsBindings = true
                }
            }
            if containsBindings, !module.isEmpty, !version.isEmpty {
                report.bindingVersions[module, default: []].insert(version)
            }
        }
        inspectArchive(archive, fields: attributes)
        var index = 0
        while index < pending.count {
            let url = pending[index].standardizedFileURL
            index += 1
            guard let library = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { continue }
            files.append(url.path)
            let fields = manifestFields(in: library) ?? [:]
            inspectArchive(library, fields: fields)
            enqueue(localClassPath(fields["class-path"], base: url.deletingLastPathComponent()))
        }
        if !hasDarwinLibrary { report.windowsLibraries = windows.sorted() }
        let libraries = report.nativeEntries.map { $0.key + "=" + $0.value.sorted().joined(separator: ",") }
        report.classPathIdentity = (files + libraries.sorted()).joined(separator: "\n")
        return report
    }

    private enum ManifestRead: Error { case complete, tooLarge }

    static func startupCacheInputs(jar: URL, target: URL) -> [URL]? {
        var files = [target.standardizedFileURL]
        var seen = Set(files)
        var index = 0
        while index < files.count {
            let file = files[index]
            let archiveURL = index == 0 ? jar : file
            guard let archive = try? Archive(url: archiveURL, accessMode: .read, pathEncoding: nil),
                  let fields = manifestFields(in: archive) else { return nil }
            index += 1
            guard let field = fields["class-path"] else { continue }
            let paths = localClassPath(field, base: file.deletingLastPathComponent())
            guard paths.count == field.split(separator: " ").count else { return nil }
            for path in paths {
                let normalized = path.standardizedFileURL
                if seen.insert(normalized).inserted {
                    guard files.count < 256 else { return nil }
                    files.append(normalized)
                }
            }
        }
        return files
    }

    private static func manifestFields(in archive: Archive) -> [String: String]? {
        guard let entry = archive["META-INF/MANIFEST.MF"] else { return [:] }
        let separators = [Data([13, 10, 13, 10]), Data([10, 10]), Data([13, 13])]
        var data = Data()
        do {
            let checksum = try archive.extract(entry, bufferSize: 8192) { chunk in
                let from = max(0, data.count - 3)
                data.append(chunk)
                let ends = separators.compactMap { data.range(of: $0, in: from..<data.endIndex)?.lowerBound }
                if let end = ends.min() {
                    data = data.prefix(end)
                    throw ManifestRead.complete
                }
                if data.count > 524_288 { throw ManifestRead.tooLarge }
            }
            guard checksum == entry.checksum else { return nil }
        } catch ManifestRead.complete {
            return mainAttributes(data)
        } catch {
            return nil
        }
        return mainAttributes(data)
    }

    private static func mainAttributes(_ data: Data) -> [String: String] {
        var logicalLines: [Data] = []
        let normalized = data.contains(10) ? data : Data(data.map { $0 == 13 ? 10 : $0 })
        for physical in normalized.split(separator: 10, omittingEmptySubsequences: false) {
            let line = physical.last == 13 ? physical.dropLast() : physical[...]
            if line.isEmpty { break }
            if line.first == 32, !logicalLines.isEmpty {
                logicalLines[logicalLines.count - 1].append(contentsOf: line.dropFirst())
            } else {
                logicalLines.append(Data(line))
            }
        }
        var fields: [String: String] = [:]
        for bytes in logicalLines {
            guard let line = String(data: bytes, encoding: .utf8), let separator = line.firstIndex(of: ":") else {
                continue
            }
            fields[line[..<separator].lowercased()] = line[line.index(after: separator)...]
                .trimmingCharacters(in: .whitespaces)
        }
        return fields
    }

    private static func localClassPath(_ field: String?, base: URL) -> [URL] {
        (field ?? "").split(separator: " ").compactMap {
            guard let url = URL(string: String($0), relativeTo: base)?.absoluteURL,
                  url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
            return url
        }
    }

    private static func read(_ name: String, from archive: Archive, limit: Int) -> Data? {
        guard let entry = archive[name], entry.type == .file, entry.uncompressedSize <= limit else { return nil }
        var data = Data()
        let checksum = try? archive.extract(entry) { chunk in
            guard chunk.count <= limit - data.count else { throw CocoaError(.fileReadTooLarge) }
            data.append(chunk)
        }
        return checksum == entry.checksum ? data : nil
    }
}

private struct JavaEntryClass {
    var majorVersion: Int
    var callsGLFW = false
    var callsOpenGL = false
    var callsDesktopToolkit = false
    var loadsNativeLibrary = false

    init?(_ bytes: Data) {
        guard bytes.count >= 10, bytes.prefix(4) == Data([0xca, 0xfe, 0xba, 0xbe]) else { return nil }
        func word(_ offset: Int) -> Int { Int(bytes[offset]) * 256 + Int(bytes[offset + 1]) }
        majorVersion = word(6)
        guard majorVersion >= 45 else { return nil }
        let count = word(8)
        var strings: [Int: String] = [:]
        var classes: [Int: Int] = [:]
        var names: [Int: Int] = [:]
        var methods: [(Int, Int)] = []
        var offset = 10
        var index = 1
        while index < count {
            guard offset + 3 <= bytes.count else { return nil }
            let tag = bytes[offset]
            offset += 1
            let value = word(offset)
            switch tag {
            case 1:
                offset += 2
                guard offset + value <= bytes.count else { return nil }
                strings[index] = String(bytes: bytes[offset..<(offset + value)], encoding: .utf8)
                offset += value
            case 7:
                classes[index] = value
                offset += 2
            case 8, 16, 19, 20: offset += 2
            case 3, 4, 9, 17, 18: offset += 4
            case 5, 6:
                offset += 8
                index += 1
            case 10, 11:
                guard offset + 4 <= bytes.count else { return nil }
                methods.append((value, word(offset + 2)))
                offset += 4
            case 12:
                names[index] = value
                offset += 4
            case 15: offset += 3
            default: return nil
            }
            guard offset <= bytes.count else { return nil }
            index += 1
        }
        for (owner, signature) in methods {
            guard let type = classes[owner].flatMap({ strings[$0] }),
                  let method = names[signature].flatMap({ strings[$0] }) else { continue }
            if type == "org/lwjgl/glfw/GLFW" && ["glfwInit", "glfwCreateWindow"].contains(method) {
                callsGLFW = true
            }
            if type == "com/badlogic/gdx/backends/lwjgl3/Lwjgl3Application", method == "<init>" {
                callsGLFW = true
                callsOpenGL = true
            }
            if ["java/lang/System", "java/lang/Runtime"].contains(type), ["load", "loadLibrary"].contains(method) {
                loadsNativeLibrary = true
            }
            if type.hasPrefix("org/lwjgl/opengl/") { callsOpenGL = true }
            if ["java/awt/", "javax/swing/", "javafx/"].contains(where: type.hasPrefix) { callsDesktopToolkit = true }
        }
    }
}
