//
//  WineInterface.swift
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

extension Wine {
    @discardableResult
    /// Run a `wine` command with the given arguments and return the output result
    public static func runWine(
        _ args: [String], bottle: Bottle?, environment: [String: String] = [:],
        engine: (any WineEngine)? = nil
    ) async throws -> String {
        try await runWineCommand(args, bottle: bottle, environment: environment, engine: engine).output
    }

    static func runWineCommand(
        _ args: [String], bottle: Bottle?, environment: [String: String], engine: (any WineEngine)? = nil
    ) async throws -> (output: String, status: Int32) {
        var status: Int32 = -1
        let engine = engine ?? selection?.engine
        var result: [String] = []
        let fileHandle = try makeFileHandle()
        fileHandle.writeApplicationInfo()
        var environment = environment

        if let bottle = bottle {
            fileHandle.writeInfo(for: bottle)
            environment = constructWineEnvironment(
                for: bottle,
                environment: environment,
                engine: engine
            )
        }

        let launchArgs: [String]
        if let executable = args.first, bottle != nil {
            launchArgs = [executable] + JavaGameTuner.arguments(for: executable, arguments: Array(args.dropFirst()),
                                                                environment: environment)
        } else {
            launchArgs = args
        }
        let stream: AsyncStream<ProcessOutput>
        do {
            stream = try runWineProcess(
                args: launchArgs,
                environment: environment,
                fileHandle: fileHandle,
                engine: engine
            )
        } catch {
            try? fileHandle.close()
            throw error
        }
        for await output in stream {
            switch output {
            case .started: break
            case .terminated(let process): status = process.terminationStatus
            case .message(let message), .error(let message):
                result.append(message)
            }
        }

        return (result.joined(), status)
    }

    public static func wineVersion() async throws -> String {
        var output = try await runWine(["--version"], bottle: nil)
        output.replace("wine-", with: "")

        // Deal with WineCX version names
        if let index = output.firstIndex(where: { $0.isWhitespace }) {
            return String(output.prefix(upTo: index))
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    public static func runBatchFile(url: URL, bottle: Bottle) async throws -> String {
        return try await runWine(["cmd", "/c", url.path(percentEncoded: false)], bottle: bottle)
    }

    public static func killBottle(bottle: Bottle) async throws {
        BottleForceStop.forceStop(bottle: bottle, reason: "killBottle")
    }

    public static func enableDXVK(bottle: Bottle, engine: (any WineEngine)? = nil) throws {
        let engine = engine ?? WineEngineRegistry.shared.current
        _ = try RendererDeployment(prefix: bottle.url).activate(renderer: .dxvk, engine: engine)
    }

    public static func enableDXMT(bottle: Bottle, engine: any WineEngine) throws {
        _ = try RendererDeployment(prefix: bottle.url).activate(renderer: .dxmt, engine: engine)
    }

    public static func enableVKD3D(bottle: Bottle, engine: any WineEngine) throws {
        _ = try RendererDeployment(prefix: bottle.url).activate(renderer: .vkd3d, engine: engine)
    }

    public static func disableDXVK(bottle: Bottle) throws {
        _ = try RendererDeployment(prefix: bottle.url).activate(
            renderer: nil, engine: WineEngineRegistry.shared.current, removing: .dxvk
        )
    }

    public static func disableDXMT(bottle: Bottle) throws {
        _ = try RendererDeployment(prefix: bottle.url).activate(
            renderer: nil, engine: WineEngineRegistry.shared.current, removing: .dxmt
        )
    }

    public static func disableVKD3D(bottle: Bottle) throws {
        _ = try RendererDeployment(prefix: bottle.url).activate(
            renderer: nil, engine: WineEngineRegistry.shared.current, removing: .vkd3d
        )
    }

    public static func disableAllRendererPayloads(bottle: Bottle) {
        do {
            let engine = WineEngineRegistry.shared.current
            _ = try RendererDeployment(prefix: bottle.url).activate(renderer: nil, engine: engine)
        } catch {
            Logger.wineKit.error("Cannot restore renderer: \(error.localizedDescription)")
        }
    }

}

extension Wine {
    /// Run a `wineserver` command with the given arguments and return the output result
    private static func runWineserver(_ args: [String], bottle: Bottle) async throws -> String {
        var result: [ProcessOutput] = []

        for await output in try Self.runWineserverProcess(args: args, bottle: bottle, environment: [:]) {
            result.append(output)
        }

        return result.compactMap { output -> String? in
            switch output {
            case .started, .terminated:
                return nil
            case .message(let message), .error(let message):
                return message
            }
        }.joined()
    }

    static func baseHostEnvironment(engine: (any WineEngine)? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let stripKeys = [
            "DYLD_INSERT_LIBRARIES",
            "DYLD_LIBRARY_PATH",
            "DYLD_FRAMEWORK_PATH",
            "DYLD_FALLBACK_LIBRARY_PATH",
            "DYLD_VERSIONED_LIBRARY_PATH",
            "DYLD_VERSIONED_FRAMEWORK_PATH",
            "LD_LIBRARY_PATH",
            "LD_PRELOAD"
        ]
        for key in stripKeys {
            env.removeValue(forKey: key)
        }
        for key in Array(env.keys) where key.hasPrefix("DYLD_") {
            env.removeValue(forKey: key)
        }

        let wineBin = engine?.wineBinary.deletingLastPathComponent().path
            ?? EngineInstaller.binFolder.path
        let pathParts = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        if pathParts.contains(wineBin) {
            env["PATH"] = pathParts.joined(separator: ":")
        } else if pathParts.isEmpty {
            env["PATH"] = "\(wineBin):/usr/bin:/bin:/usr/sbin:/sbin"
        } else {
            env["PATH"] = ([wineBin] + pathParts).joined(separator: ":")
        }

        if env["HOME"]?.isEmpty != false {
            env["HOME"] = NSHomeDirectory()
        }
        if env["TMPDIR"]?.isEmpty != false {
            env["TMPDIR"] = FileManager.default.temporaryDirectory.path
        }
        if env["USER"]?.isEmpty != false {
            env["USER"] = NSUserName()
        }
        if env["LOGNAME"]?.isEmpty != false {
            env["LOGNAME"] = NSUserName()
        }
        if env["SHELL"]?.isEmpty != false {
            env["SHELL"] = "/bin/zsh"
        }
        return env
    }

    /// Construct an environment merging the bottle values with the given values
    static func constructWineEnvironment(
        for bottle: Bottle,
        environment: [String: String] = [:],
        executableURL: URL? = nil,
        engine: (any WineEngine)? = nil,
        useBottleDXVK: Bool = true,
        renderer: RecipeRenderer? = nil,
        moltenVK: MoltenVKConfiguration? = nil
    ) -> [String: String] {
        var result = baseHostEnvironment(engine: engine)
        result["WINEPREFIX"] = bottle.url.path
        result["WINEDEBUG"] = "-all"
        result["GST_DEBUG"] = "0"
        var settings = bottle.settingsSnapshot
        let dxvkAvailable = renderer.map { $0 == .dxvk } ?? (useBottleDXVK && (engine?.supportsDXVK ?? true))
        if renderer == .dxvk { settings.dxvk = true }
        settings.environmentVariables(wineEnv: &result, dxvkAvailable: dxvkAvailable)
        let profile = RuntimeLaunchOptimizer.profile(forExecutableAt: executableURL)
        result = RuntimeLaunchOptimizer.environment(
            profile: profile,
            bottleDXVKEnabled: settings.dxvk && dxvkAvailable,
            base: result,
            d3dMetalStatus: renderer == .d3dmetal ? engine.map { D3DMetalCapability.probe(libraryRoot: $0.libraryRoot) }
                : nil, renderer: renderer
        )
        if !environment.isEmpty {
            result.merge(environment, uniquingKeysWith: { $1 })
        }
        moltenVK?.apply(to: &result)
        if !prefixBootComplete(bottle: bottle) {
            result["WINEDLLOVERRIDES"] = RendererEnvironment.mergingOverride(
                "winemac.drv=d",
                into: result["WINEDLLOVERRIDES"]
            )
        }
        return result
    }

    /// A prefix that has finished its first `wineboot` carries a
    /// `.update-timestamp`. Until then the macOS driver must stay disabled:
    /// on macOS 26 `winemac` drives the bootstrap into a Cocoa main-loop
    /// deadlock (see issue #197). Once boot-complete, normal launches use
    /// the mac driver again.
    static func prefixBootComplete(bottle: Bottle) -> Bool {
        FileManager.default.fileExists(
            atPath: bottle.url.appending(path: ".update-timestamp").path(percentEncoded: false)
        )
    }

    static func constructWineServerEnvironment(
        for bottle: Bottle,
        environment: [String: String] = [:],
        engine: (any WineEngine)? = nil
    ) -> [String: String] {
        var result = baseHostEnvironment(engine: engine)
        result["WINEPREFIX"] = bottle.url.path
        result["WINEDEBUG"] = "-all"
        result["GST_DEBUG"] = "0"
        bottle.settingsSnapshot.applySync(to: &result)
        guard !environment.isEmpty else { return result }
        result.merge(environment, uniquingKeysWith: { $1 })
        return result
    }
}

extension Wine {
    public static func generateRunCommand(
        at url: URL, bottle: Bottle, args: String, environment: [String: String]
    ) -> String {
        let profile = RuntimeLaunchOptimizer.profile(forExecutableAt: url)
        let extra = ShellArgumentParser.parse(args)
        let startBits = RuntimeLaunchOptimizer.startArguments(
            profile: profile,
            executable: url,
            extraArgs: extra
        )
        let startCmd = startBits.map { $0.posixQuoted }.joined(separator: " ")
        var wineCmd = "\(wineBinary.path.posixQuoted) \(startCmd)"
        let env = constructWineEnvironment(
            for: bottle,
            environment: environment,
            executableURL: url
        )
        for environment in env {
            guard let key = sanitizedEnvKey(environment.key) else { continue }
            wineCmd = "\(key)=\(environment.value.posixQuoted) " + wineCmd
        }

        return wineCmd
    }

    /// Shell `KEY=value` prefixes need valid identifiers; user-entered
    /// variable names may contain anything.
    private static func sanitizedEnvKey(_ key: String) -> String? {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
        var scalars = String.UnicodeScalarView()
        for scalar in key.unicodeScalars {
            scalars.append(allowed.contains(scalar) ? scalar : "_")
        }
        var sanitized = String(scalars)
        if let first = sanitized.first, first.isNumber {
            sanitized = "_" + sanitized
        }
        return sanitized.count > 1 ? sanitized : nil
    }

    public static func generateTerminalEnvironmentCommand(bottle: Bottle) -> String {
        let wineName = wineBinary.lastPathComponent
        var cmd = """
        export PATH=\"\(EngineInstaller.binFolder.path):$PATH\"
        export WINE=\"\(wineName)\"
        """

        let env = constructWineEnvironment(for: bottle)
        for environment in env {
            cmd += "\nexport \(environment.key)=\"\(environment.value)\""
        }

        let driveC = bottle.url.appending(path: "drive_c").path
        cmd += """

        cd "\(driveC)"
        clear
        echo "MacBottle bottle: \(bottle.settingsSnapshot.name)"
        echo "Wine: $($WINE --version 2>/dev/null)"
        echo "WINEPREFIX: $WINEPREFIX"
        echo "Commands: wine, winecfg, wineboot, regedit"
        """

        return cmd
    }

}
