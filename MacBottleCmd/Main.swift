//
//  Main.swift
//  MacBottleCmd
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
import MacBottleKit
import SwiftyTextTable
import Progress
import SemanticVersion
import ArgumentParser

@main
struct MacBottle: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "A CLI interface for MacBottle.",
        subcommands: [List.self,
                      Create.self,
                      Add.self,
//                      Export.self,
                      Delete.self,
                      Remove.self,
                      Run.self,
                      MetalFrames.self,
                      Trial.self,
                      Shellenv.self
                      /*Install.self,
                      Uninstall.self*/])
}

enum TrialBackend: String, ExpressibleByArgument { case dxmt, dxvk, vkd3d, d3dmetal }

extension MacBottle {
    struct MetalFrames: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Summarize Metal On Display intervals from Instruments."
        )

        @Argument var path: String

        func run() async throws {
            let layers = try await MetalFrameTrace.load(URL(filePath: path))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(layers)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([10]))
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List existing bottles.")

        @MainActor func run() async throws {
            var bottlesList = BottleData()
            let bottles = bottlesList.loadBottles()

            let nameCol = TextTableColumn(header: "Name")
            let winVerCol = TextTableColumn(header: "Windows Version")
            let pathCol = TextTableColumn(header: "Path")

            var table = TextTable(columns: [nameCol, winVerCol, pathCol])
            for bottle in bottles {
                table.addRow(values: [bottle.settings.name,
                                      bottle.settings.windowsVersion.pretty(),
                                      bottle.url.prettyPath()])
            }

            print(table.render())
        }
    }

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Create a new bottle.")

        @Argument var name: String

        @MainActor func run() async throws {
            let bottleURL = BottleData.defaultBottleDir.appending(path: UUID().uuidString)

            do {
                try FileManager.default.createDirectory(atPath: bottleURL.path(percentEncoded: false),
                                                        withIntermediateDirectories: true)
                let bottle = Bottle(bottleUrl: bottleURL, inFlight: true)
                // Should allow customisation
                bottle.settings.windowsVersion = .win10
                bottle.settings.name = name
//                    try await Wine.changeWinVersion(bottle: bottle, win: winVersion)
//                    let wineVer = try await Wine.wineVersion()
                bottle.settings.wineVersion = SemanticVersion(0, 0, 0)

                var bottlesList = BottleData()
                bottlesList.paths.append(bottleURL)
                print("Created new bottle \"\(name)\".")
            } catch {
                throw ValidationError("\(error)")
            }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add an existing bottle.")

        @Argument var path: String

        @MainActor func run() async throws {
            // Should be sanitised
            let bottleURL = URL(filePath: path)
            let metadata = bottleURL.appending(path: "Metadata.plist")
            guard FileManager.default.fileExists(atPath: metadata.path) else {
                throw ValidationError("The selected directory does not contain a MacBottle bottle.")
            }
            let settings = try BottleSettings.decode(from: metadata)
            var bottlesList = BottleData()
            bottlesList.paths.append(bottleURL)
            print("Bottle \"\(settings.name)\" added.")
        }
    }

    struct Export: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Export an existing bottle.")

        mutating func run() throws {
//            print("Create a bottle")
        }
    }

    struct Delete: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete an existing bottle from disk.")

        @Argument var name: String

        @MainActor func run() async throws {
            var bottlesList = BottleData()
            let bottles = bottlesList.loadBottles()

            // Should ask for confirmation
            let bottleToRemove = bottles.first(where: { $0.settings.name == name })
            if let bottleToRemove = bottleToRemove {
                bottlesList.paths.removeAll(where: { $0 == bottleToRemove.url })
                do {
                    try FileManager.default.removeItem(at: bottleToRemove.url)
                    print("Deleted \"\(name)\".")
                } catch {
                    print(error)
                }
            } else {
                throw ValidationError("No bottle called \"\(name)\" found.")
            }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove an existing bottle from MacBottle.",
                                                        discussion: "This will not remove the bottle from disk.")

        @Argument var name: String

        @MainActor func run() async throws {
            var bottlesList = BottleData()
            let bottles = bottlesList.loadBottles()

            let bottleToRemove = bottles.first(where: { $0.settings.name == name })
            if let bottleToRemove = bottleToRemove {
                bottlesList.paths.removeAll(where: { $0 == bottleToRemove.url })
                print("Removed \"\(name)\".")
            } else {
                throw ValidationError("No bottle called \"\(name)\" found.")
            }
        }
    }

    struct Run: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Run a program with MacBottle.")

        @Flag(help: "Identify the bottle by its directory path.") var byPath = false
        @Argument var bottleName: String
        @Argument var path: String
        @Argument(parsing: .captureForPassthrough) var args: [String] = []

        @MainActor func run() async throws {
            let bottle: Bottle
            if byPath {
                let directory = URL(filePath: bottleName)
                guard FileManager.default.fileExists(atPath: directory.appending(path: "Metadata.plist").path) else {
                    throw ValidationError("The selected directory does not contain a MacBottle bottle.")
                }
                bottle = Bottle(bottleUrl: directory)
            } else {
                var data = BottleData()
                guard let found = data.loadBottles().first(where: { $0.settings.name == bottleName }) else {
                    throw ValidationError("A bottle with that name doesn't exist.")
                }
                bottle = found
            }
            let program = Program(url: URL(filePath: path), bottle: bottle)
            program.markLaunched()
            let forwarded = args.first == "--" ? Array(args.dropFirst()) : args
            let status = try await program.launchAndWait(extraArguments: forwarded)
            if status != 0 { throw ExitCode(status < 0 ? 1 : status) }
        }
    }

    struct Trial: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Run a Windows program in an ARM64/FEX trial.")

        @Option(help: "Path to the ARM64 MetalSharp-Wine app bundle.") var engineApp: String
        @Option(help: "New trial directory or a matching existing trial.") var workspace: String
        @Option(help: "Graphics backend.") var backend: TrialBackend = .dxmt
        @Flag(help: "Allow DXVK to skip draws while a shader pipeline compiles.") var dxvkAsync = false
        @Option(help: "Maximum DXVK frame queue depth. Zero keeps the game default.") var dxvkQueue = 0
        @Option(help: "Limit the DXVK frame rate.") var dxvkFps: Int?
        @Flag(help: "Disable DXVK caches for this run.") var noDxvkCache = false
        @Option(help: "MoltenVK policy: driver, shaderControlled, or synchronous.") var mvkMode: String?
        @Flag(help: "Request CrossArchitecture for an x86-64 game on macOS 27 or newer.") var crossArchitecture = false
        @Argument(help: "Windows executable to run.") var executable: String
        @Argument(parsing: .remaining) var arguments: [String] = []

        private func validatedGraphicsMode() throws -> MoltenVKMode? {
            guard (0...3).contains(dxvkQueue), (1...360).contains(dxvkFps ?? 60) else {
                throw ValidationError("DXVK queue depth must be 0–3 and the frame rate must be 1–360.")
            }
            if backend != .dxvk && (dxvkAsync || dxvkQueue != 0 || dxvkFps != nil || noDxvkCache) {
                throw ValidationError("DXVK options require --backend dxvk.")
            }
            let mode = mvkMode.flatMap(MoltenVKMode.init(rawValue:))
            if mvkMode != nil && (mode == nil || (backend != .dxvk && backend != .vkd3d)) {
                throw ValidationError("Use driver, shaderControlled or synchronous with dxvk or vkd3d.")
            }
            return mode
        }

        private func validatedArchitecture(of target: URL, fex: URL) throws -> Architecture {
            guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw ValidationError("Windows executable unavailable: \(target.path)")
            }
            let cpu = try PEFile(url: target).architecture
            guard cpu != .unknown else { throw ValidationError("Unsupported Windows CPU architecture.") }
            if cpu == .x32 {
                let wow = fex.deletingLastPathComponent().appending(path: "libwow64fex.dll")
                guard #available(macOS 26.4, *), FileManager.default.fileExists(atPath: wow.path) else {
                    throw ValidationError("32-bit x86 requires macOS 26.4 or newer and the WoW64 FEX module.")
                }
                guard backend != .d3dmetal else { throw ValidationError("D3DMetal needs a 64-bit program.") }
            }
            return cpu
        }

        func run() throws {
            guard #available(macOS 15, *) else { throw ValidationError("ARM64/FEX requires macOS 15 or newer.") }
            #if !arch(arm64)
            throw ValidationError("Run the arm64 MacBottleCmd on Apple Silicon.")
            #else
            let mode = try validatedGraphicsMode()
            let files = FileManager.default
            let app = URL(filePath: engineApp).standardizedFileURL
            let wine = app.appending(path: "Contents/MacOS/wine")
            let fex = app.appending(path: "Contents/lib/wine/aarch64-windows/libarm64ecfex.dll")
            guard Bundle(url: app)?.bundleIdentifier == "com.metalsharp.wine",
                  files.isExecutableFile(atPath: wine.path), files.fileExists(atPath: fex.path),
                  let version = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            else { throw ValidationError("Select an ARM64 MetalSharp-Wine app bundle with FEX installed.") }
            let target = URL(filePath: executable).standardizedFileURL
            let cpu = try validatedArchitecture(of: target, fex: fex)
            let system = ProcessInfo.processInfo.operatingSystemVersion
            if let minimum = Bundle(url: app)?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String,
               minimum.compare("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                               options: .numeric) == .orderedDescending {
                throw ValidationError("MetalSharp Wine \(version) requires macOS \(minimum) or newer.")
            }
            guard RuntimeRoute.architectures(of: wine).contains(.aarch64),
                  let renderer = RecipeRenderer(rawValue: backend.rawValue) else {
                throw ValidationError("The trial requires an arm64 Wine executable.")
            }
            let route = RuntimeRoute.trial(program: cpu, backend: renderer, crossArchitecture: crossArchitecture,
                                           api: PEImportScanner.scan(url: target)?.requiredGraphicsAPI,
                                           metalSharpMajor: version.split(separator: ".").first.flatMap { Int($0) })
            let runtime = app.appending(path: "Contents/share/metalsharp/runtime")
            if crossArchitecture || backend == .d3dmetal {
                guard system.majorVersion >= 27 else {
                    throw ValidationError("This ARM64 graphics or translation option requires macOS 27 or newer.")
                }
                if crossArchitecture && cpu != .x64 {
                    throw ValidationError("CrossArchitecture requires an x86-64 program.")
                }
                var required: [String] = []
                if crossArchitecture { required.append("CrossArchitecture") }
                if backend == .d3dmetal { required.append("D3DMetal") }
                let paths = try files.contentsOfDirectory(at: runtime, includingPropertiesForKeys: nil)
                guard paths.contains(where: { path in
                    required.allSatisfy { component in
                        let file = path.appending(path: "external/\(component).framework/\(component)")
                        return files.fileExists(atPath: file.path)
                    }
                }) else { throw ValidationError("Missing runtime components: " + required.joined(separator: ", ")) }
            }
            let directory = URL(filePath: workspace).standardizedFileURL
            let marker = directory.appending(path: ".macbottle-fex-trial.json")
            var identity = ["bundle": app.resolvingSymlinksInPath().path,
                            "version": version, "backend": backend.rawValue]
            if crossArchitecture { identity["translator"] = "CrossArchitecture" }
            if !files.fileExists(atPath: directory.path) {
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
                try JSONEncoder().encode(identity).write(to: marker, options: .atomic)
            }
            let saved = try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: marker))
            guard saved == identity else {
                throw ValidationError("Choose a new trial directory or one created for this engine build and backend.")
            }
            let lock = try FileHandle(forReadingFrom: marker)
            defer { try? lock.close() }
            guard flock(lock.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
                throw ValidationError("This trial is running. Wait for it to finish before starting another program.")
            }
            let prefix = directory.appending(path: "prefix")
            let ready = directory.appending(path: ".initialized")
            let keys = ["HOME", "PATH", "TMPDIR", "LANG", "LC_ALL", "USER", "LOGNAME", "DISPLAY", "TERM"]
            var environment = ProcessInfo.processInfo.environment.filter { keys.contains($0.key) }
            environment["WINEPREFIX"] = prefix.path
            environment["GRAPHICS_BACKEND"] = backend.rawValue
            if crossArchitecture { environment["METALSHARP_CROSSARCHITECTURE"] = "1" }
            let requested = route.translator.rawValue
            func report(_ message: String) {
                FileHandle.standardError.write(Data(("MacBottle trial " + message + "\n").utf8))
            }
            report("engine=\(version) cpu=\(cpu) backend=\(backend.rawValue) requested=\(requested)")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let routeData = try encoder.encode(route)
            if let json = String(data: routeData, encoding: .utf8) { report("route=" + json) }
            try routeData.write(to: directory.appending(path: "route.json"), options: .atomic)
            let invoke: ([String], URL) throws -> Int32 = { args, cwd in
                let process = Process()
                process.executableURL = wine
                process.arguments = args
                process.currentDirectoryURL = cwd
                process.environment = environment
                try process.run()
                process.waitUntilExit()
                return process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus
            }
            print("MetalSharp \(version) · \(backend.rawValue) · \(prefix.path)")
            let registry = prefix.appending(path: "system.reg")
            func registryWritten() -> Bool {
                ((try? registry.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
            }
            if !files.fileExists(atPath: ready.path) || !registryWritten() {
                report("stage=wineboot")
                let status = try invoke(["wineboot", "-i"], directory)
                guard status == 0 else {
                    let reason = "wineboot failed (\(status)) before the program started.\n"
                    FileHandle.standardError.write(Data(reason.utf8))
                    throw ExitCode(status)
                }
                let deadline = ContinuousClock.now + .seconds(15)
                while !registryWritten(), ContinuousClock.now < deadline {
                    Thread.sleep(forTimeInterval: 0.1)
                }
                guard registryWritten() else {
                    throw ValidationError("Wine returned without creating the trial registry. See the wineboot output.")
                }
                try Data().write(to: ready, options: .atomic)
            }
            if backend == .dxvk {
                try DXVKGameConf.configureTrial(prefix: prefix, executable: target, asynchronous: dxvkAsync,
                                                queue: dxvkQueue, frameLimit: dxvkFps, disableCache: noDxvkCache,
                                                environment: &environment)
                report("dxvkAsync=\(dxvkAsync) queue=\(dxvkQueue) fps=\(dxvkFps ?? 0)")
            }
            if let mode {
                MoltenVKConfiguration(mode: mode, environment: [:], inherited: [:]).apply(to: &environment)
                report("mvkMode=\(mode.rawValue)")
            }
            report("stage=program")
            let status = try invoke([target.path] + arguments, target.deletingLastPathComponent())
            if status != 0 { throw ExitCode(status) }
            #endif
        }
    }

    struct Shellenv: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Prints export statements for a Bottle for eval.")

        @Argument var bottleName: String

        @MainActor func run() async throws {
            var bottlesList = BottleData()
            let bottles = bottlesList.loadBottles()

            guard let bottle = bottles.first(where: { $0.settings.name == bottleName }) else {
                throw ValidationError("A bottle with that name doesn't exist.")
            }

            let envCmd = Wine.generateTerminalEnvironmentCommand(bottle: bottle)
            print(envCmd)
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Install the Wine engine.")

        mutating func run() throws {

        }
    }

    struct Uninstall: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Uninstall the Wine engine.")

        @Flag(name: [.long, .short], help: "Uninstall the Wine engine") var engine = false

        mutating func run() throws {

        }
    }
}
