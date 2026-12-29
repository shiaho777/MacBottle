//
//  GameInstaller.swift
//  MacBottle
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
import os.log

@MainActor
enum GameInstaller {
    static func installCJKFontSubstitutions(bottle: Bottle, offline: Bool = false) async {
        let fontsDir = bottle.url
            .appending(path: "drive_c")
            .appending(path: "windows")
            .appending(path: "Fonts")
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: fontsDir.path(percentEncoded: false)) {
            try? fileManager.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        }

        if let bundledFont = Bundle.main.url(forResource: "wqy-microhei", withExtension: "ttc") {
            let dest = fontsDir.appending(path: "wqy-microhei.ttc")
            if !fileManager.fileExists(atPath: dest.path(percentEncoded: false)) {
                try? fileManager.copyItem(at: bundledFont, to: dest)
            }
        }

        let substitutions: [(String, String)] = [
            ("SimSun", "STHeiti"),
            ("NSimSun", "STHeiti"),
            ("Microsoft YaHei", "STHeiti"),
            ("Microsoft YaHei UI", "STHeiti"),
            ("宋体", "STHeiti"),
            ("新宋体", "STHeiti"),
            ("MS UI Gothic", "STHeiti"),
            ("MS Gothic", "STHeiti"),
            ("Gulim", "STHeiti"),
            ("Batang", "STHeiti")
        ]

        if offline {
            do {
                try WineRegistryFile.installGameFonts(bottle: bottle, substitutions: substitutions)
                return
            } catch {
                Logger.wineKit.debug("GameInstaller: importing fonts through Wine")
            }
        }
        var reg = "Windows Registry Editor Version 5.00\n\n[HKEY_CURRENT_USER\\Software\\Wine\\Fonts\\Replacements]\n"
        for (windows, replacement) in substitutions {
            reg += "\"\(windows)\"=\"\(replacement)\"\n"
        }
        reg += "\n[HKEY_CURRENT_USER\\Software\\Wine\\Fonts]\n"
        reg += "\"WenQuanYi Micro Hei\"=\"wqy-microhei.ttc\"\n"

        let regURL = FileManager.default.temporaryDirectory
            .appending(path: "macbottle-fonts-\(UUID().uuidString).reg")
        do {
            try reg.write(to: regURL, atomically: true, encoding: .utf16)
            defer { try? FileManager.default.removeItem(at: regURL) }
            try await Wine.runWine(
                ["regedit", "/s", regURL.path(percentEncoded: false)],
                bottle: bottle
            )
        } catch {
            Logger.wineKit.debug("GameInstaller: font registration failed: \(error.localizedDescription)")
        }
    }
}

extension Notification.Name {
    static let macbottleInstalledGamesChanged = Notification.Name("app.macbottle.installedGamesChanged")
}
