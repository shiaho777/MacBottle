//
//  ProgramSettings.swift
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

public enum Locales: String, Codable, CaseIterable, Sendable {
    case auto = ""
    case german = "de_DE.UTF-8"
    case english = "en_US"
    case spanish = "es_ES.UTF-8"
    case french = "fr_FR.UTF-8"
    case italian = "it_IT.UTF-8"
    case japanese = "ja_JP.UTF-8"
    case korean = "ko_KR.UTF-8"
    case russian = "ru_RU.UTF-8"
    case ukranian = "uk_UA.UTF-8"
    case thai = "th_TH.UTF-8"
    case chineseSimplified = "zh_CN.UTF-8"
    case chineseTraditional = "zh_TW.UTF-8"

    public func pretty() -> String {
        switch self {
        case .auto:
            return String(localized: "locale.auto")
        case .german:
            return "Deutsch"
        case .english:
            return "English"
        case .spanish:
            return "Español"
        case .french:
            return "Français"
        case .italian:
            return "Italiano"
        case .japanese:
            return "日本語"
        case .korean:
            return "한국어"
        case .russian:
            return "Русский"
        case .ukranian:
            return "Українська"
        case .thai:
            return "ไทย"
        case .chineseSimplified:
            return "简体中文"
        case .chineseTraditional:
            return "繁體中文"
        }
    }
}

public enum LaunchMode: String, Codable, Sendable {
    case file
    case command
}

public enum LearningGoal: String, Codable, CaseIterable, Sendable {
    case balanced, smooth, throughput, stability, disabled
}

public struct ProgramSettings: Codable, Sendable, Equatable {
    public var locale: Locales = .auto
    public var environment: [String: String] = [:]
    public var arguments: String = ""
    public var dxvkFrameLimit: Int?
    public var dxvkFrameQueueLimit = 0
    public var dxvkAsync: Bool?
    public var moltenVKMode: MoltenVKMode?
    public var disableDXVKCache: Bool?
    public var learningGoal: LearningGoal?
    public var learningSince: Date?
    public var workload: String?
    public var useNativeJava = false
    public var captureWindowsOutput = false
    public var allowEngineDefault = false
    public var automaticCompatibility = true
    public var engineID: String?
    public var metalSharp: MetalSharpSelection?
    public var recipeID: String?
    public var lastLaunchedAt: Date?
    public var launchMode: LaunchMode = .file
    public var launchCommand: String = ""

    public var nativeJavaHome: String?
    public var reclaimIdleJavaHeap = false
    public var limitJavaGCWorkers = false
    public var recordJavaGCPauses = false
    public var cacheJavaStartup = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case locale, environment, arguments, metalSharp, recipeID, lastLaunchedAt, moltenVKMode, disableDXVKCache
        case launchMode, launchCommand, nativeJavaHome, engineID, dxvkFrameLimit, useNativeJava, captureWindowsOutput
        case reclaimIdleJavaHeap, cacheJavaStartup, dxvkAsync, dxvkFrameQueueLimit
        case limitJavaGCWorkers, recordJavaGCPauses, allowEngineDefault
        case learningGoal, learningSince, workload, automaticCompatibility
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.locale = try container.decodeIfPresent(Locales.self, forKey: .locale) ?? .auto
        self.environment = try container.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        self.arguments = try container.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        self.captureWindowsOutput = try container.decodeIfPresent(Bool.self, forKey: .captureWindowsOutput) ?? false
        self.useNativeJava = try container.decodeIfPresent(Bool.self, forKey: .useNativeJava) ?? false
        self.dxvkFrameLimit = try container.decodeIfPresent(Int.self, forKey: .dxvkFrameLimit)
        let queue = try container.decodeIfPresent(Int.self, forKey: .dxvkFrameQueueLimit)
        self.dxvkFrameQueueLimit = DXVKGameConf.normalizedFrameQueueLimit(queue)
        self.dxvkAsync = try container.decodeIfPresent(Bool.self, forKey: .dxvkAsync)
        self.moltenVKMode = try container.decodeIfPresent(MoltenVKMode.self, forKey: .moltenVKMode)
        self.disableDXVKCache = try container.decodeIfPresent(Bool.self, forKey: .disableDXVKCache)
        learningGoal = try container.decodeIfPresent(LearningGoal.self, forKey: .learningGoal)
        learningSince = try container.decodeIfPresent(Date.self, forKey: .learningSince)
        workload = try container.decodeIfPresent(String.self, forKey: .workload)
        self.allowEngineDefault = try container.decodeIfPresent(Bool.self, forKey: .allowEngineDefault) ?? false
        automaticCompatibility = try container.decodeIfPresent(Bool.self, forKey: .automaticCompatibility) ?? true
        metalSharp = try container.decodeIfPresent(MetalSharpSelection.self, forKey: .metalSharp)
        self.engineID = try container.decodeIfPresent(String.self, forKey: .engineID)
        self.recipeID = try container.decodeIfPresent(String.self, forKey: .recipeID)
        self.lastLaunchedAt = try container.decodeIfPresent(Date.self, forKey: .lastLaunchedAt)
        self.launchMode = try container.decodeIfPresent(LaunchMode.self, forKey: .launchMode) ?? .file
        self.launchCommand = try container.decodeIfPresent(String.self, forKey: .launchCommand) ?? ""
        self.nativeJavaHome = try container.decodeIfPresent(String.self, forKey: .nativeJavaHome)
        self.reclaimIdleJavaHeap = try container.decodeIfPresent(Bool.self, forKey: .reclaimIdleJavaHeap) ?? false
        self.limitJavaGCWorkers = try container.decodeIfPresent(Bool.self, forKey: .limitJavaGCWorkers) ?? false
        self.recordJavaGCPauses = try container.decodeIfPresent(Bool.self, forKey: .recordJavaGCPauses) ?? false
        self.cacheJavaStartup = try container.decodeIfPresent(Bool.self, forKey: .cacheJavaStartup) ?? false
    }

    static func identity(for program: URL, bottle: URL) -> String {
        let path = program.standardizedFileURL.path
        let prefix = bottle.standardizedFileURL.path + "/"
        return path.hasPrefix(prefix) ? "bottle/" + String(path.dropFirst(prefix.count)) : "external/" + path
    }

    static func settingsURL(for program: URL, bottle: URL) -> URL {
        let identity = identity(for: program, bottle: bottle)
        return bottle.appending(path: "Program Settings/ByPath")
            .appending(path: ProgramRunLogStore.stableKey(for: identity)).appendingPathExtension("plist")
    }

    public static func saved(for program: URL, bottle: URL) throws -> Self? {
        let current = settingsURL(for: program, bottle: bottle)
        let legacy = bottle.appending(path: "Program Settings").appending(path: program.lastPathComponent)
            .appendingPathExtension("plist")
        guard let file = [current, legacy].first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return nil
        }
        return try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    static func decode(from settingsURL: URL) throws -> ProgramSettings {
        guard FileManager.default.fileExists(atPath: settingsURL.path(percentEncoded: false)) else {
            let settings = ProgramSettings()
            try settings.encode(to: settingsURL)
            return settings
        }

        let data = try Data(contentsOf: settingsURL)
        return try PropertyListDecoder().decode(ProgramSettings.self, from: data)
    }

    func encode(to settingsURL: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let data = try encoder.encode(self)
        try data.write(to: settingsURL, options: .atomic)
    }
}
