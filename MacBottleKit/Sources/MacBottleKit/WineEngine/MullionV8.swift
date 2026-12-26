import Foundation

public enum MullionV8 {
    public static let identifier = "mullion-v8"

    public static var app: URL {
        CrossOverEngine.applicationFolder.appending(path: "ARM64Engines")
            .appending(path: identifier).appending(path: "MetalSharp-Wine.app", directoryHint: .isDirectory)
    }

    public static var available: Bool {
        #if arch(arm64)
        guard #available(macOS 26, *) else { return false }
        let root = app.appending(path: "Contents")
        let files = FileManager.default
        return files.isExecutableFile(atPath: root.appending(path: "MacOS/wine").path)
            && files.fileExists(atPath: root.appending(path: RuntimeSnapshot.ChunkBuild.fused.receipt).path)
        #else
        return false
        #endif
    }

    public static func selection() async throws -> MetalSharpSelection {
        try await Task.detached(priority: .userInitiated) {
            let selection = MetalSharpSelection(app: app, backend: "dxmt", mullionMode: .v8)
            guard available, let version = selection.version else { throw unavailable }
            let route = RuntimeRoute.trial(program: .x64, backend: .dxmt, crossArchitecture: false)
            return try selection.resolved(route: route, version: version, environment: [:])
        }.value
    }

    static var unavailable: MetalSharpError {
        MetalSharpError(String(localized: "runtime.v8Unavailable",
            defaultValue: "Mullion v8 requires the matching experimental engine, Apple silicon, macOS 26 or later and an x64 Windows program."))
    }

    static func configure(_ environment: inout [String: String]) {
        for flag in ["CHUNKS", "COMPACT", "STREAM", "PLAN", "FUSE"] {
            environment["MACBOTTLE_MULLION_ICB_" + flag] = "1"
        }
        environment["MACBOTTLE_MULLION_ICB_ADAPTIVE"] = nil
        environment["MACBOTTLE_MULLION_ICB_BATCH"] = nil
    }
}
