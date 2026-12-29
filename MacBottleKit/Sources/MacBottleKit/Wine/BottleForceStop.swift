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
import CoreGraphics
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

    public static func inUse(_ bottle: Bottle) -> Bool {
        BottleProcessRegistry.shared.registeredProcesses(for: bottle).contains(where: { $0.isRunning })
            || !hostPIDs(matchingPrefix: bottle.url.standardizedFileURL.path).isEmpty
    }

    static func inUse(prefix: URL) -> Bool {
        !hostPIDs(matchingPrefix: prefix.standardizedFileURL.path).isEmpty
    }

    static func hasRunningGame(_ url: URL, in prefix: URL) -> Bool {
        var targets = [url]
        if case .unreal(let game) = GameLayout.detect(url) { targets.append(game) }
        let names = Set(targets.map { $0.lastPathComponent.lowercased() })
        return hostPIDs(matchingPrefix: prefix.standardizedFileURL.path).contains { pid in
            guard let info = processInfo(pid: pid) else { return false }
            return info.arguments.contains { arg in
                let path = arg.replacingOccurrences(of: "\\", with: "/")
                return path.split(separator: "/").last.map { names.contains($0.lowercased()) } ?? false
            }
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

    static func gameEnvironment(_ request: SteamLaunch, prefix: URL, pid: Int32) -> [String: String]? {
        guard let info = processInfo(pid: pid),
              request.matches(info.arguments, environment: info.environment, prefix: prefix) else { return nil }
        return info.environment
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

    fileprivate static func processPath(pid: Int32) -> String? {
        var nameBytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let pathLen = proc_pidpath(pid, &nameBytes, UInt32(nameBytes.count))
        guard pathLen > 0 else { return nil }
        return String(bytes: nameBytes.prefix(Int(pathLen)), encoding: .utf8)
    }
}

extension RuntimeObservation {
    static func mappedPaths(_ pid: Int32) async -> [URL] {
        let arguments = ["-nP", "-a", "-p", String(pid), "-d", "txt", "-Fn"]
        guard pid > 0, !Task.isCancelled,
              let result = try? await ProcessRunner.run(executable: URL(filePath: "/usr/sbin/lsof"),
                                                        arguments: arguments, timeout: .seconds(3)) else { return [] }
        return result.standardOutputString.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("n/") else { return nil }
            return URL(filePath: String(line.dropFirst())).standardizedFileURL
        }
    }

    mutating func inspect(_ urls: [URL], snapshot: RuntimeSnapshot, root: URL, prefix: URL) {
        let library = root.resolvingSymlinksInPath().path + "/"
        let windows = prefix.appending(path: "drive_c/windows").resolvingSymlinksInPath().path + "/"
        let known: Set<String> = ["d3dmetal", "wined3d.dll", "d3d9.dll", "d3d11.dll", "d3d12.dll",
                                  "d3d12core.dll", "dxgi.dll", "winevulkan.dll", "libmoltenvk.dylib"]
        var names = Set(modules)
        var found = Set(mappedBackends ?? [])
        for url in urls {
            let name = url.lastPathComponent.lowercased()
            guard known.contains(name) else { continue }
            let file = url.resolvingSymlinksInPath()
            guard file.path.hasPrefix(library) || file.path.hasPrefix(windows) else { continue }
            names.insert(name)
            guard let backend = Self.identify(name: name, file: file, snapshot: snapshot, root: library) else {
                continue
            }
            found.insert(backend)
        }
        modules = names.sorted()
        mappedBackends = found.sorted { $0.rawValue < $1.rawValue }
        graphics = found.count == 1 ? found.first : nil
    }

    private static func identify(name: String, file: URL, snapshot: RuntimeSnapshot, root: String) -> GraphicsBackend? {
        if name == "dxgi.dll" { return nil }
        let options = snapshot.components.filter { $0.key.lowercased().hasSuffix("/" + name) }
        guard let digest = RuntimeSnapshot.moduleDigest(file) else { return nil }
        if ["d3d11.dll", "d3d9.dll"].contains(name) {
            let bits = snapshot.route.program == .x32 ? "x32" : "x64"
            let candidates: [GraphicsBackend] = [.dxmt, .dxvk]
            let matches = candidates.filter { backend in
                let base = URL(filePath: root).appending(path: backend.rawValue).appending(path: bits)
                return RuntimeSnapshot.moduleDigest(base.appending(path: name)) == digest
            }
            if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
        }
        if name == "d3d12core.dll" || name == "d3d12.dll" {
            let candidate = URL(filePath: root).appending(path: "VKD3D/x64/" + name)
            if RuntimeSnapshot.moduleDigest(candidate) == digest { return .vkd3d }
        }
        guard let match = options.first(where: { $0.value == digest }) else { return nil }
        let key = match.key.lowercased()
        if key.hasPrefix("dxmt/") { return .dxmt }
        if key.hasPrefix("dxvk/") { return .dxvk }
        if key.hasPrefix("vkd3d/") { return .vkd3d }
        guard file.path.hasPrefix(root) else { return nil }
        if name == "libmoltenvk.dylib", snapshot.route.graphics == .moltenvk { return .moltenvk }
        if name == "d3dmetal" { return .d3dmetal }
        if name == "wined3d.dll" { return .wined3d }
        if name == "d3d12core.dll" && snapshot.route.graphics == .builtinD3D12 { return .builtinD3D12 }
        return nil
    }

    static func observeWine(_ process: Process, snapshot: RuntimeSnapshot, root: URL, prefix: URL,
                            game: GameWindowTracker? = nil) async -> Self? {
        let window = await game?.observe(process, prefix: prefix)
        guard game == nil || window != nil else { return nil }
        let pid = window?.sampledPID ?? process.processIdentifier
        var evidence = window ?? Self(processID: pid, differences: nil, scope: nil)
        for delay in [1, 3, 8, 18, 35] {
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
            guard process.isRunning else { break }
            let paths = await mappedPaths(pid)
            guard process.isRunning else { break }
            evidence.inspect(paths, snapshot: snapshot, root: root, prefix: prefix)
            if let game, evidence.graphics != nil || evidence.ambiguousMapping {
                let result = evidence
                await ProgramRunLogStore.shared.updateRunning(game.id) { $0.observation = result }
            }
            if evidence.graphics != nil || evidence.ambiguousMapping { break }
        }
        return evidence.modules.isEmpty && window == nil ? nil : evidence
    }
}

struct GameWindowTracker: Sendable {
    let id: UUID
    let url: URL
    let started: Date
    let existing: Set<Int32>
    let targets: Set<String>

    init(_ record: ProgramRunRecord) {
        id = record.id
        url = URL(filePath: record.programPath)
        started = record.startedAt
        existing = Self.owners()
        if case .unreal(let game) = GameLayout.detect(url) {
            targets = [game.resolvingSymlinksInPath().path]
        } else {
            targets = [url.resolvingSymlinksInPath().path]
        }
    }

    private static func owners() -> Set<Int32> {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(windows.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double,
                  width >= 128, height >= 96, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else {
                return nil
            }
            return info[kCGWindowOwnerPID as String] as? Int32
        })
    }

    func matches(_ paths: [URL], prefix: URL) -> Bool {
        let drive = prefix.resolvingSymlinksInPath().path + "/drive_c/"
        let paths = paths.map(\.path)
        return paths.contains(where: targets.contains) && paths.contains(where: { $0.hasPrefix(drive) })
    }

    private func stage(_ detail: String) async {
        await ProgramLaunchCoordinator.shared.updateGameStage(url: url, detail: detail)
    }

    @MainActor
    private func report(_ value: RuntimeObservation) {
        ProgramRunLogStore.shared.updateRunning(id) { $0.observation = value }
        if value.stableGameWindow == true {
            ProgramLaunchCoordinator.shared.observedProcess(programURL: url)
        } else {
            ProgramLaunchCoordinator.shared.updateGameStage(url: url, detail: String(localized: "open.window.check"))
        }
    }

    func observe(_ process: Process, prefix: URL) async -> RuntimeObservation? {
        var candidates = WindowCandidates(excluding: existing)
        var pending: RuntimeObservation?
        var last: RuntimeObservation?
        let began = ProcessInfo.processInfo.systemUptime
        var tick = 0
        var delayed = false
        var slow = false
        while ProcessInfo.processInfo.systemUptime - began < Double(GameStartupEvidence.timeout) {
            tick += 1
            let interval = tick <= 40 || pending != nil ? 300 : 1000
            do { try await Task.sleep(for: .milliseconds(interval)) } catch { return last }
            guard process.isRunning else { return last }
            let visible = Self.owners()
            let elapsed = max(0, Date().timeIntervalSince(started))
            if var window = pending, let pid = window.sampledPID, let first = window.firstWindowSeconds {
                if visible.contains(pid) {
                    guard elapsed - first >= 1.5 else { continue }
                    window.stableGameWindow = true
                    await report(window)
                    return window
                }
                pending = nil
                await stage(String(localized: "open.window.wait"))
            }
            if elapsed >= 60, !slow {
                slow = true
                await stage(String(localized: "open.window.slow"))
            } else if elapsed >= 10, !delayed {
                delayed = true
                await stage(String(localized: "open.window.wait"))
            }
            for pid in candidates.pending(visible, tick: tick) {
                guard let path = BottleForceStop.processPath(pid: pid),
                      URL(filePath: path).lastPathComponent.lowercased().hasPrefix("wine") else { continue }
                let paths = await RuntimeObservation.mappedPaths(pid)
                guard matches(paths, prefix: prefix), process.isRunning, !Task.isCancelled else { continue }
                var window = RuntimeObservation(processID: pid, differences: nil, scope: nil)
                window.firstWindowSeconds = elapsed
                window.stableGameWindow = false
                pending = window
                last = window
                await report(window)
                break
            }
        }
        await stage(String(localized: "open.window.unconfirmed"))
        return last
    }
}

struct GameStartupEvidence: Sendable {
    static let timeout = 120
    let observation: RuntimeObservation?
    let samples: Int

    var noWindow: Bool { observation?.firstWindowSeconds == nil && samples == 0 }

    func canRetry(after duration: TimeInterval, hint: LaunchFailureHint) -> Bool {
        guard (0...Double(Self.timeout)).contains(duration), samples < 3 else { return false }
        if observation?.deviceFailure != nil, observation?.stableGameWindow == true { return false }
        guard let window = observation?.firstWindowSeconds else {
            return duration <= 30 || (noWindow && [.dependency, .graphics, .serverMismatch].contains(hint))
        }
        return (0...6).contains(duration - window)
    }
}

struct WindowCandidates {
    private var attempts: [Int32: Int] = [:]
    private var nextCheck: [Int32: Int] = [:]
    private let existing: Set<Int32>

    init(excluding existing: Set<Int32>) {
        self.existing = existing
    }

    mutating func pending(_ visible: Set<Int32>, tick: Int) -> [Int32] {
        let pending = visible.subtracting(existing).filter { tick >= nextCheck[$0, default: 0] }
        for pid in pending {
            let count = attempts[pid, default: 0]
            attempts[pid] = count + 1
            nextCheck[pid] = count < 3 ? tick + (1 << count) : Int.max
        }
        return pending.sorted()
    }
}
