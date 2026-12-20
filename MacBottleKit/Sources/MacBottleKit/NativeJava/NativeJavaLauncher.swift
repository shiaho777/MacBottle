//
//  NativeJavaLauncher.swift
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
import Darwin
import Foundation

public struct NativeJavaLaunch {
    public let jar: URL
    public let logFile: URL
    public let process: Process
    var events: AsyncStream<ProcessOutput>?
}

public enum NativeJavaLauncher {
    public static func cacheDirectory(bundleID: String = Bundle.macBottleBundleIdentifier) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: bundleID)
            .appending(path: "NativeJava", directoryHint: .isDirectory)
    }

    public static func logDirectory(bundleID: String = Bundle.macBottleBundleIdentifier) -> URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appending(path: "Logs")
            .appending(path: bundleID)
            .appending(path: "NativeJava", directoryHint: .isDirectory)
    }

    /// Extract the launcher's embedded JAR to a cache location. Reuses
    /// the previous extraction while the executable is unchanged.
    public static func prepareJar(
        from executable: URL,
        bundleID: String = Bundle.macBottleBundleIdentifier
    ) throws -> URL {
        if executable.pathExtension.lowercased() == "jar" { return executable }
        let directory = cacheDirectory(bundleID: bundleID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let manager = FileManager.default
        let attributes = try manager.attributesOfItem(atPath: executable.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let identity = "\(executable.standardizedFileURL.path)|\(inode)|\(size)|\(modified.bitPattern)"
        let digest = SHA256.hash(data: Data(identity.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        let base = executable.deletingPathExtension().lastPathComponent
        let destination = directory.appending(path: "\(base)-\(digest).jar")
        if manager.fileExists(atPath: destination.path) { return destination }
        return try EmbeddedJarExtractor.extractJar(from: executable, to: destination)
    }

    public static func launch(
        jar: URL,
        runtime: MacJavaRuntime,
        workingDirectory: URL? = nil,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        bundleID: String = Bundle.macBottleBundleIdentifier,
        original: URL? = nil,
        compatibility: JavaGameCompatibility? = nil,
        capture: ProgramRunCapture? = nil,
        reclaimIdleHeap: Bool = false,
        limitGCWorkers: Bool = false,
        recordGCPauses: Bool = false,
        cacheStartup: Bool = false
    ) throws -> NativeJavaLaunch {
        let report = compatibility ?? JavaGameCompatibility.inspect(jar: jar, original: original)
        if report.hasMainClass == false {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: report.missingMainMessage])
        }
        guard report.supports(runtime) else {
            throw CocoaError(.executableRuntimeMismatch,
                             userInfo: [NSLocalizedDescriptionKey: report.versionRequirement])
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        let name = jar.deletingPathExtension().lastPathComponent
        let logName = "\(formatter.string(from: Date()))-\(name)-\(UUID().uuidString.prefix(8)).log"
        let logFile = logDirectory(bundleID: bundleID).appending(path: logName)

        var resolved = ProcessInfo.processInfo.environment.merging(environment ?? [:]) { _, value in value }
        resolved["JAVA_HOME"] = runtime.home.path
        let bin = runtime.javaBinary.deletingLastPathComponent().path
        resolved["PATH"] = bin + ":" + (resolved["PATH"] ?? "/usr/bin:/bin")
        let options = JavaGameTuner.startupArguments(
            arguments: [], environment: resolved,
            reclaimIdleHeap: reclaimIdleHeap && runtime.supportsIdleHeapReclaim,
            limitGCWorkers: limitGCWorkers && runtime.supportsGCWorkerLimit
        )
        let target = report.hasClassPath ? original ?? jar : jar
        let jvmOptions = options + report.graphicsArguments(runtime: runtime, environment: resolved)
        let shouldUseArchive = cacheStartup && report.hasMainClass == true
            && !JavaGameTuner.hasExternalOptions(resolved) && resolved["JDK_ALTERNATE_VM"] == nil
        let startupArchive = shouldUseArchive
            ? NativeJavaStartupArchive.prepare(jar: jar, target: target, runtime: runtime, options: jvmOptions,
                                               root: NativeJavaStartupArchive.directory(for: original ?? jar,
                                                                                        bundleID: bundleID))
            : nil
        let traceGC = recordGCPauses && capture != nil && runtime.supportsGCPauseRecording
            && JavaGameTuner.canRecordGCPauses(resolved)
        let diagnosticOptions = traceGC ? [JavaGameTuner.gcPauseLoggingFlag] : []
        let javaArguments =
            jvmOptions + diagnosticOptions + (startupArchive?.arguments ?? []) + ["-jar", target.path] + arguments
        let onExit: (@Sendable (Int32) -> Void)? = startupArchive.map { archive in
            { @Sendable status in archive.finish(exitCode: status) }
        }
        var started = false
        defer { if !started { startupArchive?.finish(exitCode: -1) } }
        if let capture {
            let visibleLog = linkCapturedLog(capture.fileURL, at: logFile)
            capture.fileHandle.write(line: "Java runtime: \(runtime.version) (\(runtime.architecture ?? "unknown"))\n")
            if traceGC {
                capture.frames.recordJavaGCPauses(startedAt: capture.record.startedAt)
            }
            if recordGCPauses {
                let mode = traceGC ? "recording pauses" : "using JDK or explicit logging settings"
                capture.fileHandle.write(line: "Java GC logging: " + mode + "\n")
            }
            if reclaimIdleHeap {
                let mode = options.contains(JavaGameTuner.idleHeapReclaimFlag)
                    ? "G1 periodic collection enabled (5 s interval)"
                    : "using JDK or explicit JVM settings"
                capture.fileHandle.write(line: "Java idle heap: " + mode + "\n")
            }
            if limitGCWorkers {
                let mode = JavaGameTuner.gcWorkerLimitFlags.allSatisfy(options.contains)
                    ? "G1 configured for 4 parallel workers and 1 concurrent worker"
                    : "using JDK or explicit JVM settings"
                capture.fileHandle.write(line: "Java GC workers: " + mode + "\n")
            }
            if cacheStartup {
                let status = startupArchive?.status ?? "using JDK or explicit JVM settings"
                capture.fileHandle.write(line: "Java startup cache: " + status + "\n")
            }
            let missing = report.missingLibraries(for: runtime)
            if !missing.isEmpty {
                let libraries = missing.joined(separator: ", ")
                capture.fileHandle.write(line: "Matching native libraries not found in JARs: " + libraries + "\n")
            }
            let process = Process()
            process.executableURL = runtime.javaBinary
            process.arguments = javaArguments
            process.environment = resolved
            process.currentDirectoryURL = workingDirectory
            process.qualityOfService = .userInitiated
            let events = try process.runStream(name: name, fileHandle: capture.fileHandle, systemLog: false,
                                               fileCaptureOnly: true, frameRecorder: capture.frames,
                                               outputMarker: "\n---- Java process output ----\n", onExit: onExit)
            started = true
            return NativeJavaLaunch(jar: jar, logFile: visibleLog, process: process, events: events)
        }
        let process = try ProcessRunner.launch(
            executable: runtime.javaBinary, arguments: javaArguments, currentDirectory: workingDirectory,
            environment: resolved, qualityOfService: .userInitiated, outputFile: logFile, onExit: onExit
        )
        started = true
        return NativeJavaLaunch(jar: jar, logFile: logFile, process: process)
    }

    private static func linkCapturedLog(_ source: URL, at destination: URL) -> URL {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.linkItem(at: source, to: destination)
            return destination
        } catch {
            return (try? manager.createSymbolicLink(at: destination, withDestinationURL: source)) == nil
                ? source : destination
        }
    }
}

struct NativeJavaStartupArchive: Sendable {
    let archive: URL
    let pending: URL?
    let usesAOT: Bool

    var status: String {
        let mode = usesAOT ? "AOT" : "AppCDS"
        return pending == nil ? "offering \(mode) archive to the JVM" : "recording \(mode) archive on exit"
    }

    var arguments: [String] {
        if usesAOT {
            let flag = pending.map { "-XX:AOTCacheOutput=" + $0.path } ?? "-XX:AOTCache=" + archive.path
            return ["-XX:AOTMode=auto", flag]
        }
        let flag = pending.map { "-XX:ArchiveClassesAtExit=" + $0.path } ?? "-XX:SharedArchiveFile=" + archive.path
        return ["-Xshare:auto", flag]
    }

    static func directory(for program: URL, bundleID: String) -> URL {
        let key = ProgramRunLogStore.stableKey(for: program.standardizedFileURL.path)
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: bundleID + "/JavaStartup/" + key, directoryHint: .isDirectory)
    }

    static func prepare(
        jar: URL, target: URL, runtime: MacJavaRuntime, options: [String], root: URL
    ) -> Self? {
        guard runtime.supportsStartupCache, !root.path.contains(":"), !root.path.contains("%"),
              let inputs = JavaGameCompatibility.startupCacheInputs(jar: jar, target: target) else { return nil }
        let base = runtime.home.appending(path: "lib/server/classes.jsa")
        let files = inputs + [runtime.javaBinary, runtime.home.appending(path: "lib/server/libjvm.dylib"), base]
        let fingerprints = files.compactMap { file in fingerprint(file).map { file.path + "|" + $0 } }
        guard fingerprints.count == files.count else { return nil }
        let identity = (fingerprints + options + [runtime.version]).joined(separator: "\n")
        let key = ProgramRunLogStore.stableKey(for: identity)
        let aot = runtime.majorVersion >= 25
        let fileName = aot ? "startup.aot" : "startup.jsa"
        let slot = root.appending(path: key + ".cache", directoryHint: .isDirectory)
        let archive = slot.appending(path: fileName)
        if isReusable(archive) { return Self(archive: archive, pending: nil, usesAOT: aot) }

        let manager = FileManager.default
        let stage = root.appending(path: "pending-" + UUID().uuidString, directoryHint: .isDirectory)
        do {
            try manager.createDirectory(at: stage, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            if manager.fileExists(atPath: slot.path), !isReusable(archive) {
                try manager.removeItem(at: slot)
            }
            return Self(archive: archive, pending: stage.appending(path: fileName), usesAOT: aot)
        } catch {
            try? manager.removeItem(at: stage)
            return nil
        }
    }

    func finish(exitCode: Int32) {
        guard let pending else { return }
        let manager = FileManager.default
        let stage = pending.deletingLastPathComponent()
        defer { try? manager.removeItem(at: stage) }
        guard exitCode == 0, Self.isValidArchive(pending), let stamp = Self.fingerprint(pending) else { return }
        do {
            try Data(stamp.utf8).write(to: stage.appending(path: "stamp"), options: .atomic)
            try manager.moveItem(at: stage, to: archive.deletingLastPathComponent())
            prune()
        } catch {
            return
        }
    }

    private func prune() {
        let slot = archive.deletingLastPathComponent()
        let folder = slot.deletingLastPathComponent()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
        let manager = FileManager.default
        guard let children = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        else { return }
        let files = children.compactMap { child -> (URL, Date)? in
            guard child != slot, let values = try? child.resourceValues(forKeys: keys),
                  values.isDirectory == true,
                  let date = values.contentModificationDate else { return nil }
            if child.lastPathComponent.hasPrefix("pending-"), date.timeIntervalSinceNow < -604_800 {
                try? manager.removeItem(at: child)
            }
            guard child.pathExtension == "cache" else { return nil }
            return (child, date)
        }
        for (file, _) in files.sorted(by: { $0.1 > $1.1 }).dropFirst() {
            try? manager.removeItem(at: file)
        }
    }

    private static func isReusable(_ archive: URL) -> Bool {
        let stampURL = archive.deletingLastPathComponent().appending(path: "stamp")
        guard let stamp = fingerprint(archive),
              let file = try? FileHandle(forReadingFrom: stampURL) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 1024)) == Data(stamp.utf8)
    }

    private static func isValidArchive(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let size = info.fileSize, (4096...134_217_728).contains(size),
              let file = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? file.close() }
        let magic = url.pathExtension == "aot" ? Data([0xa2, 0xab, 0x0b, 0xf0]) : Data([0xa8, 0xab, 0x0b, 0xf0])
        return (try? file.read(upToCount: 4)) == magic
    }

    private static func fingerprint(_ url: URL) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let mtime = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        let ctime = "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
        return "\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(mtime)|\(ctime)"
    }
}
