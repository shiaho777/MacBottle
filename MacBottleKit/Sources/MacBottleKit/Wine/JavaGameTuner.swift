//
//  JavaGameTuner.swift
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

public enum JavaGameTuner {
    static let idleHeapReclaimFlag = "-XX:G1PeriodicGCInterval=5000"
    static let gcWorkerLimitFlags = ["-XX:ParallelGCThreads=4", "-XX:ConcGCThreads=1"]
    static let gcPauseLoggingFlag = "-Xlog:gc=info,gc+phases=info:stderr:timemillis,level,tags"
    private static let externalOptionKeys: Set<String> = [
        "_JAVA_OPTIONS", "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "IBM_JAVA_OPTIONS", "OPENJ9_JAVA_OPTIONS"
    ]

    static let jvmExecutableNames: Set<String> = [
        "java.exe", "javaw.exe", "java", "javaw"
    ]

    /// launch4j wrappers load `jvm.dll` with `LoadLibrary`, so the PE
    /// import table never names it and the executable is not `java.exe`.
    /// HMCL and the common Minecraft launchers all fall in that hole.
    static let launcherNameHints: [String] = [
        "hmcl", "prismlauncher", "multimc", "pcl2", "modrinth"
    ]

    static let jvmArgMarkers: Set<String> = [
        "-jar", "-xmx", "-xms", "-xss", "-xx", "nogui"
    ]

    public enum Detection: Sendable, Equatable {
        case executableName
        case peImport
        case commandLine
        case none
    }

    /// Decide whether this launch is a JVM game launch.
    public static func detect(
        executable: URL,
        importProfile: PEImportProfile?,
        args: [String]
    ) -> Detection {
        let name = executable.lastPathComponent.lowercased()
        if jvmExecutableNames.contains(name)
            || launcherNameHints.contains(where: name.contains) {
            return .executableName
        }
        let lowered = args.map { $0.lowercased() }
        if lowered.contains(where: { arg in
            jvmArgMarkers.contains(where: arg.hasPrefix)
        }) {
            return .commandLine
        }
        if importProfile?.importedDLLs.contains("jvm.dll") == true {
            return .peImport
        }
        return .none
    }

    public static func recommendedHeapMegabytes(physicalMemoryBytes: UInt64) -> Int {
        let quarter = Int(clamping: physicalMemoryBytes / 4 / 1_000_000)
        return min(max(quarter, 2048), 4096)
    }

    public static func startupArguments(
        arguments: [String],
        environment: [String: String],
        reclaimIdleHeap: Bool = false,
        limitGCWorkers: Bool = false
    ) -> [String] {
        let prefixes = ["@", "-X", "-ms", "-mx", "-agent", "-javaagent:"]
        guard !hasExternalOptions(environment),
              !arguments.contains(where: { argument in prefixes.contains(where: argument.hasPrefix) }) else {
            return []
        }
        let initialHeap = ["-Xms64M"]
        guard environment["JDK_ALTERNATE_VM"] == nil, reclaimIdleHeap || limitGCWorkers else { return initialHeap }
        return initialHeap + ["-XX:+UseG1GC"]
            + (reclaimIdleHeap ? [idleHeapReclaimFlag] : [])
            + (limitGCWorkers ? gcWorkerLimitFlags : [])
    }

    static func hasExternalOptions(_ environment: [String: String]) -> Bool {
        environment.keys.contains { externalOptionKeys.contains($0.uppercased()) }
    }

    static func canRecordGCPauses(_ environment: [String: String]) -> Bool {
        guard environment["JDK_ALTERNATE_VM"] == nil else { return false }
        let loggingOptions = ["-Xlog", "-verbose", "-XX:+PrintGC", "-XX:-PrintGC", "-XX:VMOptionsFile"]
        return environment.allSatisfy { key, value in
            guard externalOptionKeys.contains(key.uppercased()) else { return true }
            return !loggingOptions.contains(where: value.contains)
                && !value.split(whereSeparator: \.isWhitespace).contains {
                    $0.drop(while: { $0 == "\"" || $0 == "'" }).hasPrefix("@")
                }
        }
    }

    static func arguments(for executable: String, arguments: [String], environment: [String: String]) -> [String] {
        let name = executable.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last?.lowercased() ?? ""
        guard jvmExecutableNames.contains(name) else { return arguments }
        let inherited = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        return startupArguments(arguments: arguments, environment: inherited) + arguments
    }

    public static func recommendedJVMTarget(heapMegabytes: Int) -> String {
        let maximum = max(1, heapMegabytes)
        return "-Xms\(min(64, maximum))M -Xmx\(maximum)M"
    }

    public static func hostQualityOfService() -> QualityOfService { .userInitiated }

    public static func environmentPosture(
        existingJavaOptions: String?,
        heapMegabytes: Int
    ) -> [String: String] {
        var env: [String: String] = [:]
        if let existing = existingJavaOptions, !existing.isEmpty {
            env["_JAVA_OPTIONS"] = existing
        } else {
            env["_JAVA_OPTIONS"] = recommendedJVMTarget(heapMegabytes: heapMegabytes)
        }
        return env
    }
}
