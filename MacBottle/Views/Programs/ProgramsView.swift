//
//  ProgramsView.swift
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
import AppKit
import MacBottleKit

struct ProgramBrowserOptions {
    var pane: ProgramsPane = .library
    var filter: ProgramFilter = .all
    var sort: ProgramSort = .pinnedFirst
    var layout: ProgramLayout = .flat
    var searchText = ""
    var hideSystemNoise = true
}

struct ProgramsView: View {
    @Bindable var bottle: Bottle
    @Binding var path: NavigationPath
    var browsePrograms: () -> Void = {}

    @Binding var browser: ProgramBrowserOptions
    @State private var programs: [Program] = []
    @State private var blocklist: [URL] = []
    @State private var selectedPrograms = Set<Program.ID>()
    @State private var selectedBlockitems = Set<URL>()
    @State private var isRefreshing = false
    @State private var expandedFolders: Set<String> = []

    private var query: ProgramListQuery {
        ProgramListQuery(
            filter: browser.filter,
            sort: browser.sort,
            searchText: browser.searchText,
            hideSystemNoise: browser.hideSystemNoise
        )
    }

    private var filteredPrograms: [Program] {
        query.filtered(from: programs)
    }

    private var recentPrograms: [Program] {
        query.recent(from: programs)
    }

    private var folderGroups: [ProgramFolderGroup] {
        query.folderGroups(from: filteredPrograms, bottle: bottle)
    }

    private var selectedProgramObjects: [Program] {
        let pool = browser.pane == .recent ? recentPrograms : filteredPrograms
        return pool.filter { selectedPrograms.contains($0.id) }
    }

    private var statsLine: String {
        switch browser.pane {
        case .library:
            return String(
                format: String(localized: "programs.stats.library %lld %lld %lld"),
                programs.count,
                programs.filter(\.pinned).count,
                filteredPrograms.count
            )
        case .recent:
            return String(format: String(localized: "programs.stats.recent %lld"), recentPrograms.count)
        case .blocklist:
            return String(format: String(localized: "programs.stats.blocklist %lld"), blocklist.count)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().padding(.horizontal, AppSpacing.page)
            switch browser.pane {
            case .library:
                libraryContent
            case .recent:
                recentContent
            case .blocklist:
                blocklistContent
            }
        }
        .background(AppColor.canvas)
        .searchable(text: $browser.searchText, prompt: "programs.search")
        .toolbar { toolbarContent }
        .onAppear {
            reload(rescan: false)
            if expandedFolders.isEmpty {
                expandedFolders = Set(folderGroups.prefix(8).map(\.id))
            }
        }
        .onChange(of: bottle.settings.pins) { _, _ in
            reload(rescan: false)
        }
        .onChange(of: bottle.programs.map(\.id)) { _, _ in
            reload(rescan: false)
        }
        .onChange(of: bottle.settings.blocklist) { _, _ in
            blocklist = bottle.settings.blocklist
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("programs.pane.library", selection: $browser.pane) {
                    ForEach(ProgramsPane.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)

                Spacer()

                Text(statsLine)
                    .font(.callout.monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.secondary)
            }

            if browser.pane == .library || browser.pane == .recent {
                HStack(spacing: AppSpacing.small) {
                    if browser.pane == .library {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppSpacing.small) {
                                ForEach(ProgramFilter.allCases) { item in
                                    AppFilterChip(title: item.title, isSelected: browser.filter == item) {
                                        browser.filter = item
                                    }
                                }
                            }
                            .fixedSize()
                            Picker("programs.pane.library", selection: $browser.filter) {
                                ForEach(ProgramFilter.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        Spacer(minLength: 0)
                    } else {
                        Spacer()
                    }

                    HStack(spacing: 2) {
                        Button(action: refreshPrograms) {
                            Group {
                                if isRefreshing {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                        }
                        .help("programs.refresh")
                        .accessibilityLabel("programs.refresh")
                        .disabled(isRefreshing)

                        Button(action: browsePrograms) {
                            Image(systemName: "plus")
                                .frame(width: 30, height: 30)
                                .contentShape(Circle())
                        }
                        .help("bottle.bar.browsePrograms")
                        .accessibilityLabel("bottle.bar.browsePrograms")
                    }
                    .buttonStyle(BounceButtonStyle())
                    .padding(2)
                    .appControlBar()

                    viewMenu
                }
            }
        }
        .padding(.horizontal, AppSpacing.page)
        .padding(.vertical, AppSpacing.medium)
    }

    private var viewMenu: some View {
        Menu {
            if browser.pane == .library {
                Section("programs.layout.section") {
                    Picker("programs.layout.flat", selection: $browser.layout) {
                        ForEach(ProgramLayout.allCases) { item in
                            Label(item.title, systemImage: item.systemImage).tag(item)
                        }
                    }
                }
                Section("programs.sort.section") {
                    Picker("programs.sort.name", selection: $browser.sort) {
                        ForEach(ProgramSort.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                }
            }
            Section {
                Toggle("programs.hideNoise", isOn: $browser.hideSystemNoise)
                    .help("programs.hideNoise.help")
            }
        } label: {
            Label("programs.view", systemImage: "slider.horizontal.3")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("programs.view.help")
        .accessibilityLabel(Text("programs.view"))
    }

    @ViewBuilder
    private var libraryContent: some View {
        if filteredPrograms.isEmpty, !programs.isEmpty {
            noMatchingPrograms
        } else if filteredPrograms.isEmpty {
            EmptyStateCard(
                systemImage: "shippingbox",
                title: "programs.empty.title",
                message: "programs.empty.message",
                actionTitle: "bottle.bar.browsePrograms",
                action: browsePrograms
            )
        } else if browser.layout == .folders {
            folderLibraryList
        } else {
            flatLibraryList(filteredPrograms)
        }
    }

    @ViewBuilder
    private var recentContent: some View {
        if recentPrograms.isEmpty, programs.contains(where: { $0.settings.lastLaunchedAt != nil }) {
            noMatchingPrograms
        } else if recentPrograms.isEmpty {
            EmptyStateCard(
                systemImage: "clock.arrow.circlepath",
                title: "programs.recent.empty.title",
                message: "programs.recent.empty.message"
            )
        } else {
            flatLibraryList(recentPrograms, showRecentTime: true)
        }
    }

    private func flatLibraryList(_ items: [Program], showRecentTime: Bool = false) -> some View {
        List(selection: $selectedPrograms) {
            ForEach(items, id: \.id) { program in
                ProgramLibraryRow(
                    program: program,
                    bottle: bottle,
                    showRecentTime: showRecentTime || browser.sort == .recent
                )
                .tag(program.id)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    program.run()
                    reload(rescan: false)
                }
                .contextMenu {
                    programContextMenu(for: program)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
    }

    private var folderLibraryList: some View {
        List(selection: $selectedPrograms) {
            ForEach(folderGroups) { group in
                Section {
                    if expandedFolders.contains(group.id) {
                        ForEach(group.programs, id: \.id) { program in
                            ProgramLibraryRow(
                                program: program,
                                bottle: bottle,
                                showRecentTime: browser.sort == .recent
                            )
                            .tag(program.id)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                program.run()
                                reload(rescan: false)
                            }
                            .contextMenu {
                                programContextMenu(for: program)
                            }
                        }
                    }
                } header: {
                    Button {
                        if expandedFolders.contains(group.id) {
                            expandedFolders.remove(group.id)
                        } else {
                            expandedFolders.insert(group.id)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: expandedFolders.contains(group.id) ? "folder.fill" : "folder")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(group.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(group.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Text("\(group.programs.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: expandedFolders.contains(group.id) ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(BounceButtonStyle())
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
    }

    @ViewBuilder
    private var blocklistContent: some View {
        if blocklist.isEmpty {
            EmptyStateCard(
                systemImage: "hand.raised",
                title: "programs.blocklist.empty.title",
                message: "programs.blocklist.empty.message"
            )
        } else if filteredBlocklist.isEmpty {
            noMatchingPrograms
        } else {
            List(selection: $selectedBlockitems) {
                ForEach(filteredBlocklist, id: \.self) { url in
                    HStack(spacing: 12) {
                        Image(systemName: "hand.raised.fill")
                            .foregroundStyle(AppColor.symbol)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url.lastPathComponent)
                                .font(.body.weight(.medium))
                            Text(url.prettyPath(bottle))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("programs.blocklist.remove") {
                            removeFromBlocklist([url])
                        }
                        .buttonStyle(.borderless)
                        .tint(AppColor.ink)
                    }
                    .tag(url)
                    .contextMenu {
                        Button("programs.blocklist.unblock", systemImage: "hand.raised.slash") {
                            removeFromBlocklist(
                                selectedBlockitems.isEmpty ? [url] : Array(selectedBlockitems)
                            )
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
        }
    }

    private var noMatchingPrograms: some View {
        EmptyStateCard(
            systemImage: "magnifyingglass",
            title: "programs.empty.search.title",
            message: "programs.empty.search.message",
            actionTitle: "library.empty.filtered.reset"
        ) {
            browser.searchText = ""
            if browser.pane == .library {
                browser.filter = .all
            }
            if browser.pane != .blocklist && (browser.pane == .recent ? recentPrograms : filteredPrograms).isEmpty {
                browser.hideSystemNoise = false
            }
        }
    }

    private var filteredBlocklist: [URL] {
        let items: [URL]
        if browser.searchText.isEmpty {
            items = blocklist
        } else {
            items = blocklist.filter {
                $0.lastPathComponent.localizedCaseInsensitiveContains(browser.searchText)
                    || $0.path(percentEncoded: false).localizedCaseInsensitiveContains(browser.searchText)
            }
        }
        return items.sorted {
            $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if browser.pane == .blocklist {
                Button {
                    removeFromBlocklist(Array(selectedBlockitems))
                } label: {
                    Label("programs.blocklist.unblock", systemImage: "hand.raised.slash")
                }
                .disabled(selectedBlockitems.isEmpty)
            } else {
                Button {
                    runSelectedOrFirst()
                } label: {
                    Label("programs.run", systemImage: "play.fill")
                }
                .disabled(selectedProgramObjects.isEmpty && currentList.isEmpty)
                .keyboardShortcut("r", modifiers: .command)
            }

            Menu {
                if browser.pane != .blocklist {
                    Button("programs.pin", systemImage: "pin") {
                        togglePinSelected()
                    }
                    .disabled(selectedProgramObjects.isEmpty)

                    Button("programs.config", systemImage: "gearshape") {
                        openConfigSelected()
                    }
                    .disabled(selectedProgramObjects.count != 1)

                    Button("programs.block", systemImage: "hand.raised") {
                        blockSelected()
                    }
                    .disabled(selectedProgramObjects.isEmpty)

                    Button("programs.showInFinder", systemImage: "folder") {
                        revealSelected()
                    }
                    .disabled(selectedProgramObjects.isEmpty)

                    if browser.pane == .recent {
                        Button("programs.clearHistory", systemImage: "clock.badge.xmark") {
                            clearRecentSelected()
                        }
                        .disabled(selectedProgramObjects.isEmpty && recentPrograms.isEmpty)
                        .help("programs.clearHistory.help")
                    }

                    if browser.pane == .library, browser.layout == .folders {
                        Divider()
                        Button("programs.expandAll", systemImage: "rectangle.expand.vertical") {
                            expandedFolders = Set(folderGroups.map(\.id))
                        }
                        Button("programs.collapseAll", systemImage: "rectangle.compress.vertical") {
                            expandedFolders.removeAll()
                        }
                    }
                    Divider()
                }

                Button("programs.refresh", systemImage: "arrow.clockwise") {
                    refreshPrograms()
                }
                .disabled(isRefreshing)
            } label: {
                Label("programs.actions", systemImage: "checklist")
                    .labelStyle(.iconOnly)
            }
            .help("programs.actions")
            .accessibilityLabel(Text("programs.actions"))
        }
    }

    private var currentList: [Program] {
        switch browser.pane {
        case .library: return filteredPrograms
        case .recent: return recentPrograms
        case .blocklist: return []
        }
    }

    @ViewBuilder
    private func programContextMenu(for program: Program) -> some View {
        let targets = selectedProgramObjects.contains(program) && selectedProgramObjects.count > 1
            ? selectedProgramObjects
            : [program]

        Button("programs.run", systemImage: "play.fill") {
            targets.forEach { $0.run() }
            reload(rescan: false)
        }
        Button(program.pinned ? "programs.unpin" : "programs.pinToHome", systemImage: "pin") {
            targets.forEach { $0.pinned.toggle() }
            reload(rescan: false)
        }
        Button("programs.programConfig", systemImage: "gearshape") {
            path.append(program)
        }
        .disabled(targets.count != 1)
        Divider()
        Button("programs.showInFinder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.url))
        }
        Button("programs.addToBlocklist", systemImage: "hand.raised") {
            addToBlocklist(targets.map(\.url))
        }
        if targets.contains(where: { $0.settings.lastLaunchedAt != nil }) {
            Button("programs.clearRunHistory", systemImage: "clock.badge.xmark") {
                targets.forEach {
                    $0.settings.lastLaunchedAt = nil
                }
                reload(rescan: false)
            }
        }
    }

    /// Copy the scanned list into view state.
    private func applySnapshot() {
        programs = bottle.programs.filter {
            FileManager.default.fileExists(atPath: $0.url.path(percentEncoded: false))
        }
        blocklist = bottle.settings.blocklist.filter {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }
        selectedPrograms = selectedPrograms.intersection(Set(programs.map(\.id)))
    }

    /// `rescan` awaits the prefix scan before refreshing; the previous
    /// fire-and-forget version copied the old list and never updated
    /// again, so "Refresh" looked like a no-op.
    private func reload(rescan: Bool) {
        if rescan {
            Task { @MainActor in
                await bottle.refreshInstalledPrograms()
                applySnapshot()
            }
        } else {
            applySnapshot()
        }
    }

    private func refreshPrograms() {
        isRefreshing = true
        Task { @MainActor in
            await bottle.refreshInstalledPrograms()
            applySnapshot()
            isRefreshing = false
        }
    }

    private func runSelectedOrFirst() {
        if !selectedProgramObjects.isEmpty {
            selectedProgramObjects.forEach { $0.run() }
        } else {
            currentList.first?.run()
        }
        reload(rescan: false)
    }

    private func togglePinSelected() {
        selectedProgramObjects.forEach { $0.pinned.toggle() }
        reload(rescan: false)
    }

    private func openConfigSelected() {
        guard let program = selectedProgramObjects.first, selectedProgramObjects.count == 1 else { return }
        path.append(program)
    }

    private func blockSelected() {
        addToBlocklist(selectedProgramObjects.map(\.url))
    }

    private func revealSelected() {
        NSWorkspace.shared.activateFileViewerSelecting(selectedProgramObjects.map(\.url))
    }

    private func clearRecentSelected() {
        let targets = selectedProgramObjects.isEmpty ? recentPrograms : selectedProgramObjects
        targets.forEach { $0.settings.lastLaunchedAt = nil }
        reload(rescan: false)
    }

    private func addToBlocklist(_ urls: [URL]) {
        var list = bottle.settings.blocklist
        for url in urls where !list.contains(url) {
            list.append(url)
        }
        bottle.settings.blocklist = list
        blocklist = list
        selectedPrograms.removeAll()
        reload(rescan: true)
    }

    private func removeFromBlocklist(_ urls: [URL]) {
        bottle.settings.blocklist.removeAll { urls.contains($0) }
        blocklist = bottle.settings.blocklist
        selectedBlockitems.removeAll()
        reload(rescan: true)
    }

}

private struct ProgramLibraryRow: View {
    @Bindable var program: Program
    @Bindable var bottle: Bottle
    var showRecentTime: Bool = false

    @State private var icon: Image?
    @State private var hovering = false

    private var relativePath: String {
        program.url.prettyPath(bottle)
    }

    private var folderName: String {
        program.url.deletingLastPathComponent().lastPathComponent
    }

    private var recentText: String? {
        guard let date = program.settings.lastLaunchedAt else { return nil }
        return Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.locale = .autoupdatingCurrent
        return formatter
    }()

    var body: some View {
        HStack(spacing: 12) {
            iconView

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(program.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if program.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(AppColor.symbol)
                    }
                }

                Text(relativePath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    if let arch = program.peFile?.architecture.toString() {
                        Label(arch, systemImage: arch.contains("64") ? "cpu" : "cpu.fill")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if let recentText, showRecentTime {
                        Label(recentText, systemImage: "clock")
                            .font(.caption2)
                            .foregroundStyle(AppColor.symbol)
                    }
                    Label(folderName, systemImage: "folder")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button {
                program.pinned.toggle()
            } label: {
                Image(systemName: program.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(program.pinned ? AppColor.symbol : Color.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(BounceButtonStyle())
            .opacity(program.pinned || hovering ? 1 : 0.5)
            .help(program.pinned ? "programs.unpin" : "programs.pin")
            .accessibilityLabel(Text(program.pinned ? "programs.unpin" : "programs.pin"))

            Button {
                program.run()
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(hovering ? AppColor.onAccent : AppColor.symbol)
                    .frame(width: 28, height: 28)
                    .background(
                        hovering
                            ? AppColor.accent
                            : AppColor.tint,
                        in: Circle()
                    )
            }
            .buttonStyle(BounceButtonStyle())
            .help("programs.run")
            .accessibilityLabel(Text("programs.run"))
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hovering ? AppColor.accent.opacity(0.07) : Color.clear)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(AppMotion.quick, value: hovering)
        .listRowSeparator(.hidden)
        .task(id: program.url) {
            guard let peFile = program.peFile else {
                icon = nil
                return
            }
            icon = await Task.detached {
                guard let nsImage = peFile.bestIcon() else { return nil as Image? }
                return Image(nsImage: nsImage)
            }.value
        }
    }

    private var iconView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppRadius.small, style: .continuous)
                .fill(AppColor.tint)
            if let icon {
                icon
                    .resizable()
                    .interpolation(.high)
                    .padding(5)
            } else {
                Image(systemName: "app.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(AppColor.symbol)
            }
        }
        .frame(width: 42, height: 42)
    }
}

extension MullionMode {
    var title: String {
        switch self {
        case .standard: return String(localized: "runtime.icbStandard")
        case .compat: return String(localized: "runtime.icbCompat")
        case .pool: return String(localized: "runtime.icbPool")
        case .version8: return String(localized: "runtime.v8Title")
        }
    }
}
