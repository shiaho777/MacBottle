//
//  ProgramLaunchCoordinator.swift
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
import Observation

public enum ProgramLaunchPhase: Equatable, Sendable {
    case idle
    case warming(bottleName: String)
    case provisioning(programName: String, detail: String)
    case launching(programName: String, bottleName: String)
    case launched(programName: String)
    case failed(programName: String, message: String)

    public var isActive: Bool {
        switch self {
        case .idle, .launched, .failed:
            return false
        case .warming, .provisioning, .launching:
            return true
        }
    }
}

@MainActor
@Observable
public final class ProgramLaunchCoordinator {
    public static let shared = ProgramLaunchCoordinator()

    public private(set) var phase: ProgramLaunchPhase = .idle
    public private(set) var activeProgramURL: URL?
    public private(set) var activeBottleURL: URL?
    public private(set) var lastErrorMessage: String?

    private var launchingKeys = Set<String>()
    private var automaticGames = [String: UUID]()
    private var warmBottleKeys = Set<String>()
    private var warmingBottleKeys = Set<String>()
    private var dxvkReadyKeys = Set<String>()
    private var clearTask: Task<Void, Never>?

    private init() {}

    public func isWarm(bottle: Bottle, engineID: String) -> Bool {
        warmBottleKeys.contains(Self.warmKey(bottle: bottle, engineID: engineID))
    }

    public func isWarming(bottle: Bottle, engineID: String) -> Bool {
        warmingBottleKeys.contains(Self.warmKey(bottle: bottle, engineID: engineID))
    }

    public func isDXVKReady(bottle: Bottle, engineID: String) -> Bool {
        dxvkReadyKeys.contains(Self.warmKey(bottle: bottle, engineID: engineID))
    }

    public func markDXVKReady(bottle: Bottle, engineID: String) {
        dxvkReadyKeys.insert(Self.warmKey(bottle: bottle, engineID: engineID))
    }

    public func clearDXVK(bottle: Bottle) {
        let prefix = Self.bottleKey(bottle) + "|"
        dxvkReadyKeys = dxvkReadyKeys.filter { !$0.hasPrefix(prefix) }
    }

    /// Drop every piece of state that is only valid for the engine that
    /// produced it. Called when the user switches engines: a prefix warmed
    /// by CrossOver is not warm under GPTK, and DXVK DLLs copied from one
    /// engine must not be reused under another.
    public func invalidateEngineBoundState() {
        warmBottleKeys.removeAll()
        warmingBottleKeys.removeAll()
        dxvkReadyKeys.removeAll()
        if case .warming = phase {
            phase = .idle
        }
    }

    /// Drop engine-bound state for one bottle (delete, rename, force stop).
    public func invalidate(bottle: Bottle) {
        let prefix = Self.bottleKey(bottle) + "|"
        warmBottleKeys = warmBottleKeys.filter { !$0.hasPrefix(prefix) }
        warmingBottleKeys = warmingBottleKeys.filter { !$0.hasPrefix(prefix) }
        dxvkReadyKeys = dxvkReadyKeys.filter { !$0.hasPrefix(prefix) }
    }

    public func isLaunching(programURL: URL) -> Bool {
        launchingKeys.contains(Self.programKey(programURL))
    }

    public func noteAlreadyLaunching(programName: String) {
        lastErrorMessage = String(format: String(localized: "launch.alreadyLaunching %@"), programName)
        phase = .failed(programName: programName, message: lastErrorMessage ?? "")
        scheduleClear(after: 2.5)
    }

    public func canStart(programURL: URL) -> Bool {
        !launchingKeys.contains(Self.programKey(programURL))
    }

    nonisolated public static func silentExitFailureMessage(
        secondsToExit: TimeInterval,
        processOutputByteCount: UInt64,
        quietWindow: TimeInterval = 5
    ) -> String? {
        guard processOutputByteCount == 0,
              secondsToExit >= 0,
              secondsToExit < quietWindow else {
            return nil
        }
        return String(
            format: String(localized: "bottle.launch.silentExit %lld"),
            Int(secondsToExit.rounded())
        )
    }

    nonisolated public static func silentExitFailureMessage(capture: ProgramRunCapture) -> String? {
        let seconds = Date().timeIntervalSince(capture.record.startedAt)
        guard seconds < 5, let outputBytes = capture.outputByteCount() else { return nil }
        return silentExitFailureMessage(
            secondsToExit: seconds,
            processOutputByteCount: outputBytes
        )
    }

    public func beginWarmup(bottle: Bottle, engineID: String) {
        let key = Self.warmKey(bottle: bottle, engineID: engineID)
        guard !warmBottleKeys.contains(key) else { return }
        warmingBottleKeys.insert(key)
        if case .launching = phase {
            return
        }
        phase = .warming(bottleName: bottle.settings.name)
        activeBottleURL = bottle.url
    }

    public func finishWarmup(bottle: Bottle, engineID: String, success: Bool) {
        let key = Self.warmKey(bottle: bottle, engineID: engineID)
        warmingBottleKeys.remove(key)
        if success {
            warmBottleKeys.insert(key)
        }
        if case .warming = phase {
            phase = .idle
        }
    }

    public func markWarm(bottle: Bottle, engineID: String) {
        let key = Self.warmKey(bottle: bottle, engineID: engineID)
        warmBottleKeys.insert(key)
        warmingBottleKeys.remove(key)
    }

    public func clearWarm(bottle: Bottle) {
        let prefix = Self.bottleKey(bottle) + "|"
        warmBottleKeys = warmBottleKeys.filter { !$0.hasPrefix(prefix) }
        warmingBottleKeys = warmingBottleKeys.filter { !$0.hasPrefix(prefix) }
    }

    public func clearAllWarm() {
        warmBottleKeys.removeAll()
        warmingBottleKeys.removeAll()
    }

    @discardableResult
    public func beginLaunch(programURL: URL, programName: String, bottle: Bottle,
                            waitForProcess: Bool = false) -> Bool {
        let key = Self.programKey(programURL)
        guard !launchingKeys.contains(key) else { return false }
        clearTask?.cancel()
        launchingKeys.insert(key)
        activeProgramURL = programURL
        activeBottleURL = bottle.url
        lastErrorMessage = nil
        phase = .launching(programName: programName, bottleName: bottle.settings.name)
        if !waitForProcess { scheduleLaunchWatchdog(programURL: programURL, programName: programName) }
        return true
    }

    func watchStandardProgram(url: URL) {
        guard isLaunching(programURL: url), automaticGames[Self.programKey(url)] == nil else { return }
        scheduleLaunchWatchdog(programURL: url, programName: url.lastPathComponent)
    }

    func showGameLaunch(url: URL, bottle: Bottle, detail: String) {
        let key = Self.programKey(url)
        let attempt = UUID()
        automaticGames[key] = attempt
        scheduleLaunchWatchdog(programURL: url, programName: url.lastPathComponent, attempt: attempt)
        guard activeProgramURL == nil || activeProgramURL == url else { return }
        clearTask?.cancel()
        activeProgramURL = url
        activeBottleURL = bottle.url
        lastErrorMessage = nil
        phase = .launching(programName: url.lastPathComponent + " · " + detail, bottleName: bottle.settings.name)
    }

    func updateGameStage(url: URL, detail: String) {
        guard automaticGames[Self.programKey(url)] != nil, activeProgramURL == url,
              case .launching(_, let bottleName) = phase else { return }
        phase = .launching(programName: url.lastPathComponent + " · " + detail, bottleName: bottleName)
    }

    func observedProcess(programURL: URL) {
        guard isLaunching(programURL: programURL), activeProgramURL == programURL else { return }
        phase = .launched(programName: programURL.lastPathComponent)
        scheduleClear(after: 2.5)
    }

    /// First-launch recipe provisioning can take minutes (winetricks).
    /// Surface it instead of leaving the UI on a generic "launching"
    /// spinner that looks hung.
    public func beginProvisioning(programName: String, bottleName: String, detail: String) {
        clearTask?.cancel()
        phase = .provisioning(programName: programName, detail: detail)
    }

    public func updateProvisioning(detail: String) {
        guard case .provisioning(let programName, _) = phase else { return }
        phase = .provisioning(programName: programName, detail: detail)
    }

    public func endProvisioning(programName: String, bottleName: String) {
        guard case .provisioning = phase else { return }
        phase = .launching(programName: programName, bottleName: bottleName)
    }

    public func finishLaunchSuccess(programURL: URL, programName: String) {
        automaticGames.removeValue(forKey: Self.programKey(programURL))
        launchingKeys.remove(Self.programKey(programURL))
        phase = .launched(programName: programName)
        scheduleClear(after: 2.5)
    }

    /// Called when the spawned process actually exits. `wait: false`
    /// means the spawn returning is not the launch finishing, so success
    /// must come from here rather than from `runProgram` returning.
    public func completeLaunch(programURL: URL, programName: String, exitCode: Int32?) {
        let automatic = automaticGames.removeValue(forKey: Self.programKey(programURL)) != nil
        launchingKeys.remove(Self.programKey(programURL))
        // A silent-exit failure may already have been reported by the
        // run finalizer; a later exit callback must not overwrite it.
        if case .failed = phase { return }
        if let exitCode, exitCode != 0 {
            let message = String(
                format: String(localized: "launch.exitCode %lld"),
                Int64(exitCode)
            )
            lastErrorMessage = message
            phase = .failed(programName: programName, message: message)
            scheduleClear(after: 6)
            return
        }
        if automatic {
            if activeProgramURL == programURL { dismiss() }
            return
        }
        phase = .launched(programName: programName)
        scheduleClear(after: 2.5)
    }

    public func finishLaunchFailure(programURL: URL, programName: String, message: String) {
        automaticGames.removeValue(forKey: Self.programKey(programURL))
        launchingKeys.remove(Self.programKey(programURL))
        lastErrorMessage = message
        phase = .failed(programName: programName, message: message)
        scheduleClear(after: 6)
    }

    public func reportSilentExit(programURL: URL, message: String) {
        guard isLaunching(programURL: programURL) else { return }
        finishLaunchFailure(
            programURL: programURL,
            programName: programURL.lastPathComponent,
            message: message
        )
    }

    private func scheduleLaunchWatchdog(programURL: URL, programName: String, attempt: UUID? = nil) {
        let key = Self.programKey(programURL)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(attempt == nil ? 8 : GameStartupEvidence.timeout + 12))
            guard launchingKeys.contains(key), automaticGames[key] == attempt else { return }
            if case .provisioning = phase {
                // Provisioning is legitimately long; keep watching.
                scheduleLaunchWatchdog(programURL: programURL, programName: programName, attempt: attempt)
                return
            }
            if attempt == nil { launchingKeys.remove(key) }
            if case .launching = phase, activeProgramURL == programURL {
                if attempt != nil {
                    dismiss()
                    return
                }
                phase = .launched(programName: programName)
                scheduleClear(after: 2.0)
            }
        }
    }

    public func dismiss() {
        clearTask?.cancel()
        phase = .idle
        activeProgramURL = nil
        lastErrorMessage = nil
    }

    private func scheduleClear(after seconds: Double) {
        clearTask?.cancel()
        clearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            if case .launching = phase {
                return
            }
            phase = .idle
            activeProgramURL = nil
        }
    }

    public static func bottleKey(_ bottle: Bottle) -> String {
        bottle.url.standardizedFileURL.path
    }

    static func warmKey(bottle: Bottle, engineID: String) -> String {
        "\(bottleKey(bottle))|\(engineID)"
    }

    public static func programKey(_ url: URL) -> String {
        url.standardizedFileURL.path.lowercased()
    }
}
