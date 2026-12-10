import SwiftUI

/// Folders only, A‑Z, behaving like vertical tabs: selecting one opens its
/// canvas (agent tabs + terminal) on the right. Agents are nested under their
/// folder only when `Store.sidebarShowAgents` is on (off by default).
struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @Binding var columnVisibility: NavigationSplitViewVisibility

    /// Type-to-filter: printable keys typed while the folder list has focus.
    @State private var typedFilter = ""

    private var visibleFolders: [Folder] {
        let q = typedFilter.lowercased()
        guard !q.isEmpty else { return appState.sidebarFolders }
        // Searches every folder, including ones the open-agents filter hides.
        // Name matches only (prefix/substring/fuzzy); path hits would match nearly everything.
        return appState.sidebarFolders(openAgentsOnly: false).filter {
            QuickOpenRanking.score(name: $0.displayName, path: "", query: q).map { $0 >= 2 } ?? false
        }
    }

    /// Folders grouped by machine; `sidebarFolders` already has the order.
    private var hostGroups: [(host: String?, folders: [Folder])] {
        var groups: [(host: String?, folders: [Folder])] = []
        for folder in visibleFolders {
            // Not `groups.last?.host`: on an empty list that's nil, equal to a local folder's host.
            if let last = groups.indices.last, groups[last].host == folder.host { groups[last].folders.append(folder) }
            else { groups.append((folder.host, [folder])) }
        }
        return groups
    }

    var body: some View {
        VStack(spacing: 0) {
            // Replaces the title bar: traffic lights on the left, actions on the right.
            HStack(spacing: 2) {
                Spacer()
                Menu {
                    Button("Add Folder…") { appState.presentAddFolderPanel() }
                    Button("Add Parent Folder…") { appState.presentAddParentFolderPanel() }
                        .help("Adds every folder inside it, and new ones as they appear")
                    Button("Add Remote Folder…") { appState.presentAddRemoteFolderPanel() }
                } label: {
                    Image(systemName: "plus")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(width: 24, height: 24)
                .help("Add Folder…")
                .accessibilityLabel("Add Folder")
                SidebarToggleButton(columnVisibility: $columnVisibility)
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            if !typedFilter.isEmpty { filterBar }
            folderList
            if appState.store.sidebarAgentsPanel { AgentsPanel() }
        }
        .background(Chrome.background)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var folderList: some View {
        List(selection: Binding(
            get: { appState.selectedFolderID },
            set: {
                // Called synchronously from the table's event handling, so currentEvent is the cause.
                appState.sidebarKeyboardNav = NSApp.currentEvent?.type == .keyDown
                appState.selectFolder($0)
            }
        )) {
            // Header is a plain (untagged, unselectable) row, not a section header:
            // sidebar section headers grow a hover collapse caret that shoves the
            // filter button left, and .collapsible(false) doesn't suppress it.
            Section {
                FoldersHeader()
                let groups = hostGroups
                ForEach(groups, id: \.host) { group in
                    if groups.count > 1 { HostHeader(host: group.host) } // same caret reason
                    ForEach(group.folders) { folder in
                        FolderRowView(folder: folder)
                            .tag(folder.id)
                            // With agents listed below, the tint moves to their rows instead of doubling up.
                            .statusTint(appState.store.sidebarShowAgents ? nil : appState.folderStatus(folder.id),
                                        style: appState.store.sidebarStatusStyle)
                        if appState.store.sidebarShowAgents {
                            ForEach(appState.store.agents(in: folder.id)) { SidebarAgentRow(agent: $0) }
                        }
                    }
                }
            }

            if !appState.orphanSessions.isEmpty {
                Section("Unmanaged Sessions") {
                    ForEach(appState.orphanSessions) { orphan in
                        OrphanSessionRowView(orphan: orphan)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .listStyle(.sidebar)
        .onKeyPress(phases: .down) { press in
            if press.key == .escape, !typedFilter.isEmpty { typedFilter = ""; return .handled }
            if press.key == .return {
                typedFilter = ""
                appState.sidebarKeyboardNav = false
                if let agent = appState.selectedAgent { appState.cache.focus(agent.id) }
                return .handled
            }
            if press.key == .delete, !typedFilter.isEmpty { typedFilter.removeLast(); return .handled }
            guard press.modifiers.isDisjoint(with: [.command, .control, .option]),
                  // Arrows/F-keys arrive as private-use scalars (U+F700…), not control characters.
                  press.characters.unicodeScalars.allSatisfy({
                      !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
                  }),
                  !press.characters.isEmpty, press.characters != " " || !typedFilter.isEmpty
            else { return .ignored }
            typedFilter += press.characters
            return .handled
        }
        // The list turns ⌫ into a delete command before onKeyPress sees it.
        .onDeleteCommand { if !typedFilter.isEmpty { typedFilter.removeLast() } }
        .overlay {
            if appState.store.folders.isEmpty {
                EmptySidebarView()
            } else if visibleFolders.isEmpty, !typedFilter.isEmpty {
                Text("No folders match \u{201C}\(typedFilter)\u{201D}.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            } else if visibleFolders.isEmpty {
                Text(appState.store.shortcut(.quickOpen).map { "No folders with open agents. Press \($0.display) to open any folder." }
                     ?? "No folders with open agents.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false) // keep the header's filter toggle clickable
            }
        }
    }

    /// Shows what's been typed; Esc or the x clears it.
    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            Text(typedFilter).lineLimit(1)
            Spacer()
            Button { typedFilter = "" } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Clear filter (Esc)")
            .accessibilityLabel("Clear filter")
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }
}

private struct EmptySidebarView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("No folders yet")
                .foregroundStyle(.secondary)
            Button("Add Folder…") {
                appState.presentAddFolderPanel()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Chrome.background) // covers the bare Folders header row
    }
}

/// Section title plus the "only folders with open agents" filter toggle.
private struct FoldersHeader: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let filtered = appState.store.sidebarOpenAgentsOnly
        HStack {
            Text(filtered ? "Folders with agents" : "Folders")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if !appState.store.folders.isEmpty {
                Button {
                    appState.store.setSidebarOpenAgentsOnly(!filtered)
                } label: {
                    Image(systemName: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundStyle(filtered ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help(filtered ? "Show all folders" : "Show only folders with open agents")
                .accessibilityLabel(filtered ? "Show all folders" : "Show only folders with open agents")
            }
        }
    }
}

/// An agent nested under its folder (optional). Untagged, so the List's
/// folder selection is untouched; a click selects the agent (and its folder).
private struct SidebarAgentRow: View {
    @Environment(AppState.self) private var appState
    let agent: Agent

    var body: some View {
        let status = appState.agentStatuses[agent.id] ?? .unknown
        let style = appState.store.sidebarStatusStyle
        let isActive = appState.selectedAgent?.id == agent.id
        Button {
            appState.selectAgent(agent)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: appState.store.preset(for: agent.presetID).icon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(appState.displayTitle(for: agent))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .fontWeight(isActive ? .medium : .regular)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if style.showsIcon { StatusOrb(status: status, size: 6) }
            }
            .font(.callout)
            .padding(.leading, 26) // under the folder name, past its avatar
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .statusTint(status, style: style)
        .help("\(status.label) — click to open")
    }
}

/// "This Mac" / remote host label above its folders.
private struct HostHeader: View {
    let host: String?

    var body: some View {
        Label(host ?? "This Mac", systemImage: host == nil ? "desktopcomputer" : "server.rack")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.top, 4)
    }
}

/// Bottom of the sidebar: every agent that isn't just sitting idle, from any
/// folder, grouped Needs you / Working / Done, with plain shell tabs in their
/// own Terminals group (nil status). Click a row to jump to it.
private struct AgentsPanel: View {
    @Environment(AppState.self) private var appState

    private static let groups: [(title: String, status: AgentStatus?)] =
        [AgentStatus.waiting, .running, .done].map { ($0.label, $0) } + [("Terminals", nil)]

    var body: some View {
        let active = appState.store.agents.filter {
            [.waiting, .running, .done].contains(appState.agentStatuses[$0.id])
        }
        let buckets = Self.groups.map { group in
            (group, active.filter { agent in
                let isTerminal = appState.store.preset(for: agent.presetID).command.isEmpty && !appState.runsClaude(agent)
                return group.status.map { !isTerminal && appState.agentStatuses[agent.id] == $0 } ?? isTerminal
            }.sorted { since($0) < since($1) })
        }.filter { !$0.1.isEmpty }
        if !buckets.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Chrome.hairline.frame(height: 1)
                Text("Agents")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(buckets, id: \.0.title) { group, agents in
                            Text("\(group.title)  \(agents.count)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(group.status?.color ?? .secondary)
                                .padding(.horizontal, 8)
                                .padding(.top, 6)
                            ForEach(agents) { agent in
                                AgentPanelRow(agent: agent, status: appState.agentStatuses[agent.id] ?? .done,
                                              since: since(agent))
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A blocked agent ages from when it asked; others from their last status change.
    private func since(_ agent: Agent) -> TimeInterval {
        appState.attention[agent.id]?.since ?? appState.statusSince[agent.id] ?? Date().timeIntervalSince1970
    }
}

/// "folder · agent title" on one line. The folder name is capped (not
/// squeezed to nothing) so the title, which tells two agents in the same
/// folder apart, keeps most of the room.
struct AgentNameLine: View {
    let folderName: String
    let title: String

    var body: some View {
        HStack(spacing: 0) {
            Text(folderName).fontWeight(.semibold).lineLimit(1)
                .frame(maxWidth: 90, alignment: .leading)
            Text(" · " + title).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct AgentPanelRow: View {
    @Environment(AppState.self) private var appState
    let agent: Agent
    let status: AgentStatus
    let since: TimeInterval

    @State private var isHovering = false

    var body: some View {
        let folder = appState.store.folder(agent.folderID)
        let style = appState.store.sidebarStatusStyle
        Button {
            appState.selectAgent(agent)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: appState.store.preset(for: agent.presetID).icon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                AgentNameLine(folderName: folder?.displayName ?? "", title: appState.displayTitle(for: agent))
                Spacer(minLength: 4)
                if let host = folder?.host {
                    Text(host).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                // Coarse on purpose: a per-second clock would redraw the sidebar constantly.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(Self.age(since: since, now: context.date))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                StatusOrb(status: status, size: 6)
                    .frame(width: 10)
                    .opacity(style.showsIcon ? 1 : 0)
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5).fill(
                    style.showsColor ? status.color.opacity(0.15)
                        : (isHovering ? Color.primary.opacity(0.06) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("\(status.label) — click to open")
    }

    static func age(since: TimeInterval, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince1970 - since) / 60
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }
}
