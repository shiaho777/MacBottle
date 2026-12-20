//
//  ActivityCenterView.swift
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

import SwiftUI
import MacBottleKit

struct ActivityCenterView: View {
    @Binding var selection: SidebarSelection?
    @State private var coordinator = ProgramLaunchCoordinator.shared
    @State private var runningBottles: [RunningBottle] = []
    @State private var engineID = WineEngineRegistry.shared.current.identifier

    private struct RunningBottle: Identifiable {
        let bottle: Bottle
        let count: Int
        var id: URL { bottle.url }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MacBottleTheme.sectionSpacing) {
                if coordinator.phase != .idle {
                    currentActivity
                }
                metrics
                runningSection
            }
            .padding(MacBottleTheme.pagePadding)
        }
        .background(AppBackground())
        .navigationTitle("activity.title")
        .onReceive(NotificationCenter.default.publisher(for: WineEngineRegistry.engineDidChangeNotification)) { _ in
            engineID = WineEngineRegistry.shared.current.identifier
        }
        .task {
            while !Task.isCancelled {
                refreshProcesses()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func refreshProcesses() {
        runningBottles = BottleVM.shared.bottles.compactMap { bottle in
            let count = BottleProcessRegistry.shared.registeredProcesses(for: bottle).count
            return count > 0 ? RunningBottle(bottle: bottle, count: count) : nil
        }
    }

    private var runningProcessCount: Int {
        runningBottles.reduce(0) { $0 + $1.count }
    }

    private var metrics: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: AppSpacing.medium), count: 3),
            spacing: 10
        ) {
            MetricTile(
                title: "activity.metrics.bottles",
                value: "\(runningBottles.count)",
                systemImage: "shippingbox.fill"
            )
            MetricTile(
                title: "activity.metrics.processes",
                value: "\(runningProcessCount)",
                systemImage: "gearshape.2.fill"
            )
            MetricTile(
                title: "activity.metrics.engine",
                value: MacBottleTheme.engineLabel(for: engineID),
                systemImage: "cpu"
            )
        }
    }

    private var currentActivity: some View {
        SurfaceCard(padding: 16) {
            HStack(spacing: 14) {
                activityIcon
                VStack(alignment: .leading, spacing: 3) {
                    Text(activityTitle)
                        .font(.headline)
                    Text(activityMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                if coordinator.phase.isActive {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var activityIcon: some View {
        switch coordinator.phase {
        case .idle:
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(.secondary)
                .font(.title2)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AppColor.symbol)
                .font(.title2)
        default:
            Image(systemName: "play.circle.fill")
                .foregroundStyle(AppColor.symbol)
                .font(.title2)
        }
    }

    private var activityTitle: String {
        switch coordinator.phase {
        case .idle: return String(localized: "activity.idle.title")
        case .warming: return String(localized: "bottle.launch.warming")
        case .provisioning: return String(localized: "bottle.launch.provisioning")
        case .launching: return String(localized: "bottle.launch.launching")
        case .launched: return String(localized: "bottle.launch.launched")
        case .failed: return String(localized: "activity.failed.title")
        }
    }

    private var activityMessage: String {
        switch coordinator.phase {
        case .idle:
            return String(localized: "activity.idle.message")
        case .warming(let bottleName):
            return bottleName
        case .provisioning(let programName, let detail):
            return "\(programName) · \(detail)"
        case .launching(let programName, _), .launched(let programName):
            return programName
        case .failed(let programName, let message):
            return "\(programName) · \(message)"
        }
    }

    @ViewBuilder
    private var runningSection: some View {
        VStack(alignment: .leading, spacing: MacBottleTheme.rowSpacing) {
            Text("activity.running")
                .font(.headline)
            if runningBottles.isEmpty {
                SurfaceCard(padding: 18) {
                    HStack(spacing: 14) {
                        AppIconTile(systemImage: "moon.zzz.fill", size: 38)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("activity.running.empty")
                                .font(.callout.weight(.medium))
                            Text("activity.idle.message")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 8)

                        Button("activity.openLibrary") {
                            selection = .library
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                ForEach(runningBottles) { entry in
                    HStack(spacing: 12) {
                        Image(systemName: "shippingbox.fill")
                            .foregroundStyle(AppColor.symbol)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.bottle.settings.name)
                                .font(.body.weight(.medium))
                            Text(
                                String(
                                    format: String(localized: "activity.running.count %lld"),
                                    entry.count
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("activity.openBottle") {
                            selection = .bottle(entry.bottle.url)
                        }
                        .buttonStyle(.borderless)
                        .tint(AppColor.ink)
                        Button("bottle.bar.forceStop", role: .destructive) {
                            BottleForceStop.forceStop(bottle: entry.bottle, reason: "activity")
                            refreshProcesses()
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(12)
                    .appCard()
                }
            }
        }
    }
}
