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

enum TrialMullion: String, ExpressibleByArgument {
    case standard, compat, pool
    case version8 = "v8"
    var mode: MullionMode? { MullionMode(rawValue: rawValue) }
}

enum TrialBackend: String, ExpressibleByArgument {
    case dxmt, dxvk, vkd3d, d3dmetal
    case mach9DXMT = "mach9-dxmt"
    case mach9Mullion = "mach9-mullion"
}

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
        static let configuration = CommandConfiguration(abstract: "Move an unused environment to Trash.")

        @Argument var name: String

        @MainActor func run() async throws {
            var bottlesList = BottleData()
            let bottles = bottlesList.loadBottles()

            let bottleToRemove = bottles.first(where: { $0.settings.name == name })
            if let bottleToRemove = bottleToRemove {
                guard GameStorage.canDetach(bottleToRemove, registered: bottlesList.paths),
                      GameStorage.isEnvironment(bottleToRemove.url) else {
                    throw ValidationError("This environment is in use, linked to a game or unavailable.")
                }
                try FileManager.default.trashItem(at: bottleToRemove.url, resultingItemURL: nil)
                bottlesList.paths.removeAll(where: { $0 == bottleToRemove.url })
                print("Moved \"\(name)\" to Trash.")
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
                guard GameStorage.canDetach(bottleToRemove, registered: bottlesList.paths) else {
                    throw ValidationError("This environment is in use or linked to a game.")
                }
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
        @Option(help: "Run an available engine:renderer once, for example crossover:dxvk.")
        var tryCombination: String?
        @Option(help: "Mullion mode: standard, compat, pool or v8. Use a matching app for v8.")
        var mullionMode: TrialMullion?
        @Option(help: "Run in a separate ARM64 prefix using MetalSharp-Wine.app or Mach9 wine.app.")
        var arm64App: String?
        @Option(help: "dxmt selects MetalSharp Mullion. mach9-dxmt selects independent DXMT.")
        var backend: TrialBackend?
        @Flag(help: "Use CrossArchitecture with --arm64-app.") var crossArchitecture = false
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
            let forwarded = args.first == "--" ? Array(args.dropFirst()) : args
            guard arm64App == nil || program.settings.launchMode == .file else {
                throw ValidationError("--arm64-app requires a program in file launch mode.")
            }
            guard arm64App != nil || (backend == nil && !crossArchitecture && mullionMode == nil) else {
                throw ValidationError("ARM64 options require --arm64-app.")
            }
            let selection = arm64App.map {
                MetalSharpSelection(app: URL(filePath: $0), backend: (backend ?? .dxmt).rawValue,
                                    crossArchitecture: crossArchitecture, mullionMode: mullionMode?.mode)
            }
            let alternative: CompatibilityOption?
            if let tryCombination {
                guard selection == nil else { throw ValidationError("Choose one engine override.") }
                let settings = program.settings
                let recipe = settings.recipeID.flatMap { RecipeStore.shared.recipe(id: $0) }
                let options = CompatibilityOption.alternatives(url: program.url, bottle: bottle, recipe: recipe,
                                                              settings: settings, extraArguments: forwarded)
                let pairs = options.map { $0.engineID + ":" + ($0.renderer?.rawValue ?? "default") }
                guard let index = pairs.firstIndex(of: tryCombination) else {
                    let names = pairs.joined(separator: ", ")
                    throw ValidationError("Unavailable combination. Available choices: " + names)
                }
                alternative = options[index]
            } else {
                alternative = nil
            }
            program.markLaunched()
            let status = try await program.launchAndWait(extraArguments: forwarded, metalSharp: selection,
                                                         alternative: alternative)
            if status != 0 { throw ExitCode(status < 0 ? 1 : status) }
        }
    }

    struct Trial: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Run a Windows program in an ARM64/FEX trial.")

        @Option(help: "Mullion mode: standard, compat, pool or v8. Use a matching app for v8.")
        var mullionMode: TrialMullion?
        @Option(help: "Path to MetalSharp-Wine.app or the Mach9 runtime wine.app.") var engineApp: String
        @Option(help: "New trial directory or a matching existing trial.") var workspace: String
        @Option(help: "dxmt selects MetalSharp Mullion. Use mach9-dxmt or mach9-mullion with Mach9 wine.app.")
        var backend: TrialBackend = .dxmt
        @Flag(help: "Allow DXVK to skip draws while a shader pipeline compiles.") var dxvkAsync = false
        @Option(help: "Maximum DXVK frame queue depth. Zero keeps the game default.") var dxvkQueue = 0
        @Option(help: "Limit the DXVK frame rate.") var dxvkFps: Int?
        @Flag(help: "Disable DXVK caches for this run.") var noDxvkCache = false
        @Flag(help: "Request an isolated FEX translation cache.") var fexDiskCache = false
        @Flag(help: "Use fence-only Present pacing with a --chunks-paced v8 build.")
        var presentGate = false
        @Flag(help: "Log submission timings and memory from an instrumented Mullion bridge.") var gpuTrace = false
        @Flag(help: "Request the experimental MetalSharp D3DMetal pipeline cache.") var pipelineCache = false
        @Flag(help: "Disable Mullion shader caching for this run.") var noMullionCache = false
        @Flag(help: "Disable DXVK pipeline replay only.") var noPipelineReplay = false
        @Option(help: "MoltenVK policy: driver, shaderControlled, or synchronous.") var mvkMode: String?
        @Flag(help: "Request CrossArchitecture for an x86-64 game on macOS 27 or newer.") var crossArchitecture = false
        @Argument(help: "Windows executable to run.") var executable: String
        @Argument(parsing: .remaining) var arguments: [String] = []

        func run() async throws {
            let selection = MetalSharpSelection(app: URL(filePath: engineApp), backend: backend.rawValue,
                                                crossArchitecture: crossArchitecture, mullionMode: mullionMode?.mode)
            var settings = ProgramSettings()
            settings.dxvkAsync = dxvkAsync
            settings.dxvkFrameQueueLimit = dxvkQueue
            settings.dxvkFrameLimit = dxvkFps
            settings.disableDXVKCache = noDxvkCache
            if (fexDiskCache && crossArchitecture) || (pipelineCache && backend != .d3dmetal)
                || (noMullionCache && backend != .dxmt) || (noPipelineReplay && backend != .dxvk) {
                throw ValidationError("The requested cache does not match this translator or graphics backend.")
            }
            if presentGate {
                guard backend == .dxmt, mullionMode == .version8 else {
                    throw ValidationError("Present pacing requires --backend dxmt --mullion-mode v8.")
                }
                settings.environment["MACBOTTLE_MULLION_PRESENT_GATE"] = "1"
            }
            if gpuTrace {
                guard backend == .dxmt, mullionMode == .version8 || mullionMode == .pool else {
                    throw ValidationError("GPU tracing requires --backend dxmt and --mullion-mode v8 or pool.")
                }
                settings.environment["MACBOTTLE_MULLION_GPU_TRACE"] = "1"
            }
            if fexDiskCache { settings.environment["FEX_DISKCACHE"] = "1" }
            if pipelineCache { settings.environment["METALSHARP_PIPELINE_CACHE"] = "1" }
            if noMullionCache { settings.environment["MULLION_SHADER_CACHE"] = "0" }
            if noPipelineReplay { settings.environment["DXVK_PIPELINE_REPLAY"] = "0" }
            settings.moltenVKMode = mvkMode.flatMap(MoltenVKMode.init(rawValue:))
            if mvkMode != nil && settings.moltenVKMode == nil {
                throw ValidationError("Unknown MoltenVK policy.")
            }
            let status = try await selection.trial(target: URL(filePath: executable), arguments: arguments,
                                                   directory: URL(filePath: workspace), settings: settings)
            if status != 0 { throw ExitCode(status) }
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
