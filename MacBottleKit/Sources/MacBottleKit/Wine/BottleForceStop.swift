//
//  BottleForceStop.swift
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
import Darwin
import os.log

public final class BottleProcessRegistry: @unchecked Sendable {
    public static let shared = BottleProcessRegistry()

    private let lock = NSLock()
    private var processes: [String: [Process]] = [:]

    private init() {}

    public func register(_ process: Process, bottle: Bottle) {
        let key = Self.key(for: bottle)
        lock.lock()
        defer { lock.unlock() }
        var list = processes[key] ?? []
        list = list.filter { $0.isRunning }
        list.append(process)
        processes[key] = list
    }

    public func unregisterFinished(for bottle: Bottle) {
        let key = Self.key(for: bottle)
        lock.lock()
        defer { lock.unlock() }
        processes[key] = (processes[key] ?? []).filter { $0.isRunning }
        if processes[key]?.isEmpty == true {
            processes[key] = nil
        }
    }

    public func registeredProcesses(for bottle: Bottle) -> [Process] {
        let key = Self.key(for: bottle)
        lock.lock()
        defer { lock.unlock() }
        let list = (processes[key] ?? []).filter { $0.isRunning }
        processes[key] = list
        return list
    }

    public func allRegisteredProcesses() -> [Process] {
        lock.lock()
        defer { lock.unlock() }
        return processes.values.flatMap { $0 }.filter(\.isRunning)
    }

    public static func key(for bottle: Bottle) -> String {
        bottle.url.standardizedFileURL.path
    }
}

public enum BottleForceStop {
    /// `waitForWineserver` blocks until `wineserver -k` exits (or the
    /// 1.5 s cap). UI callers leave it `false` so the main thread never
    /// stalls; termination paths pass `true` because the process is
    /// about to exit and the detached task would never finish.
    public static func forceStop(
        bottle: Bottle,
        reason: String = "force-stop",
        waitForWineserver: Bool = false
    ) {
        let prefix = bottle.url.standardizedFileURL.path
        Logger.wineKit.warning("BottleForceStop \(reason) for \(prefix, privacy: .public)")

        for process in BottleProcessRegistry.shared.registeredProcesses(for: bottle) {
            hardKill(process: process)
        }

        requestWineserverKill(prefix: prefix, wait: waitForWineserver)
        let hostPIDs = hostPIDs(matchingPrefix: prefix)
        for pid in hostPIDs {
            hardKill(pid: pid)
        }

        BottleProcessRegistry.shared.unregisterFinished(for: bottle)
        Task { @MainActor in
            ProgramLaunchCoordinator.shared.clearWarm(bottle: bottle)
            ProgramRunLogStore.shared.markBottleRunsInterrupted(bottle: bottle)
        }
    }

    public static func forceStopAllBottles(
        bottles: [Bottle],
        waitForWineserver: Bool = false
    ) {
        for bottle in bottles {
            forceStop(
                bottle: bottle,
                reason: "app-terminate",
                waitForWineserver: waitForWineserver
            )
        }
        for process in BottleProcessRegistry.shared.allRegisteredProcesses() {
            hardKill(process: process)
        }
        Task { @MainActor in
            ProgramLaunchCoordinator.shared.clearAllWarm()
        }
    }

    private static func requestWineserverKill(prefix: String, wait: Bool) {
        let wineserver = EngineInstaller.binFolder.appending(path: "wineserver")
        guard FileManager.default.fileExists(atPath: wineserver.path(percentEncoded: false)) else { return }

        let environment = [
            "WINEPREFIX": prefix,
            "WINEDEBUG": "-all",
            "PATH": EngineInstaller.binFolder.path
        ]
        let killWineserver: @Sendable () -> Void = {
            do {
                _ = try ProcessRunner.runSync(
                    executable: wineserver,
                    arguments: ["-k"],
                    environment: environment,
                    timeout: .milliseconds(1500)
                )
            } catch {
                Logger.wineKit.error(
                    "BottleForceStop wineserver -k failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }

        if wait {
            killWineserver()
        } else {
            Task.detached(priority: .userInitiated) {
                killWineserver()
            }
        }
    }

    private static func candidatePIDs(gameName: String? = nil) -> [Int32] {
        var buffer = [pid_t](repeating: 0, count: 4096)
        let count = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &buffer, Int32(MemoryLayout<pid_t>.stride * buffer.count))
        let processCount = Int(count) / MemoryLayout<pid_t>.stride
        guard processCount > 0 else { return [] }
        return buffer.prefix(processCount).filter { pid in
            guard pid > 0, let path = processPath(pid: pid) else { return false }
            let base = URL(fileURLWithPath: path).lastPathComponent.lowercased()
            return base.hasPrefix("wine") || base == gameName
        }
    }

    private static func hostPIDs(matchingPrefix prefix: String) -> [Int32] {
        candidatePIDs().filter { pid in
            guard let info = processInfo(pid: pid) else { return false }
            if let actual = info.environment["WINEPREFIX"] {
                return actual.hasPrefix("/") && URL(filePath: actual).resolvingSymlinksInPath().path
                    == URL(filePath: prefix).resolvingSymlinksInPath().path
            }
            return info.arguments.contains { $0 == prefix }
        }
    }

    static func gamePID(_ request: SteamLaunch, prefix: URL, current: Int32? = nil) -> Int32? {
        func matches(_ pid: Int32) -> Bool {
            guard let info = processInfo(pid: pid) else { return false }
            return request.matches(info.arguments, environment: info.environment, prefix: prefix)
        }
        if let current, matches(current) { return current }
        return candidatePIDs(gameName: request.game?.lastPathComponent.lowercased()).first(where: matches)
    }

    private static func processInfo(pid: Int32) -> (arguments: [String], environment: [String: String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: size_t = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size <= buffer.count,
              size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, argc < size else { return nil }
        var index = MemoryLayout<Int32>.size
        while index < size && buffer[index] != 0 { index += 1 }
        while index < size && buffer[index] == 0 { index += 1 }

        var arguments: [String] = []
        for _ in 0..<argc {
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            guard index < size else { return nil }
            guard let value = String(bytes: buffer[start..<index], encoding: .utf8) else { return nil }
            arguments.append(value)
            index += 1
        }
        while index < size && buffer[index] == 0 { index += 1 }

        var environment: [String: String] = [:]
        while index < size && buffer[index] != 0 {
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            if let entry = String(bytes: buffer[start..<index], encoding: .utf8),
               let separator = entry.firstIndex(of: "=") {
                environment[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
            }
            index += 1
        }
        return (arguments, environment)
    }

    private static func hardKill(process: Process) {
        let pid = process.processIdentifier
        if process.isRunning {
            process.terminate()
        }
        usleep(120_000)
        if process.isRunning {
            hardKill(pid: pid)
        }
    }

    private static func hardKill(pid: Int32) {
        guard pid > 1 else { return }
        let identity = processPath(pid: pid)
        kill(pid, SIGTERM)
        usleep(80_000)
        // The PID may have been recycled during the grace period; only
        // SIGKILL when the same executable still owns it.
        guard isAlive(pid: pid), processPath(pid: pid) == identity else { return }
        kill(pid, SIGKILL)
    }

    private static func isAlive(pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    private static func processPath(pid: Int32) -> String? {
        var nameBytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let pathLen = proc_pidpath(pid, &nameBytes, UInt32(nameBytes.count))
        guard pathLen > 0 else { return nil }
        return String(bytes: nameBytes.prefix(Int(pathLen)), encoding: .utf8)
    }
}
