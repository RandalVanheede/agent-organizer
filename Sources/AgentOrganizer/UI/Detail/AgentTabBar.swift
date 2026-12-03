import SwiftUI

/// Horizontal tabs along the top of a folder's canvas — one per agent (each
/// with an X that kills it instantly), plus one "+ <tool>" button per preset
/// on the right. Mirrors the sidebar's vertical tabs.
struct AgentTabBar: View {
    @Environment(AppState.self) private var appState
    let folder: Folder
    @Binding var columnVisibility: NavigationSplitViewVisibility

    private var agents: [Agent] { appState.store.agents(in: folder.id) }
    /// The tab being dragged; tabs reorder live as it passes over them.
    @State private var draggingID: Agent.ID?

    var body: some View {
        HStack(spacing: 0) {
            if columnVisibility == .detailOnly {
                // Sidebar hidden: this row is the window's top-left, so clear the traffic lights.
                SidebarToggleButton(columnVisibility: $columnVisibility)
                    .padding(.leading, 76)
                FolderSwitcherMenu()
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 6)
                Divider().frame(height: 18)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(agents) { agent in
                            AgentTabView(agent: agent, isActive: appState.selectedAgent?.id == agent.id)
                                .id(agent.id)
                                .onDrag {
                                    draggingID = agent.id
                                    return NSItemProvider(object: agent.id.uuidString as NSString)
                                }
                                .onDrop(of: [.text], delegate: TabDropDelegate(target: agent, draggingID: $draggingID, appState: appState))
                        }
                    }
                    // As wide as the edge fades, so a fully scrolled tab isn't faded.
                    .padding(.leading, 8)
                    .padding(.trailing, 16)
                }
                // ⌘J, the Agents panel and the huddle can select a tab that's scrolled off.
                .onChange(of: appState.selectedAgent?.id, initial: true) { old, id in
                    guard let id else { return }
                    if old == nil { proxy.scrollTo(id) } else { withAnimation { proxy.scrollTo(id) } }
                }
            }
            // Fade the edges so tabs cut off by the bar read as "more this way".
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 8)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 16)
                }
            }
            Divider().frame(height: 18).padding(.horizontal, 4)
            HStack(spacing: 4) {
                ForEach(appState.store.presets) { preset in
                    NewAgentButton(folder: folder, preset: preset)
                }
            }
            .padding(.trailing, 8)
        }
        .frame(height: 34)
        .background(Chrome.background)
        .overlay(alignment: .bottom) { Chrome.hairline.frame(height: 1) }
    }
}

/// Live reorder: entering another tab moves the dragged one into its slot.
@MainActor
private struct TabDropDelegate: DropDelegate {
    let target: Agent
    @Binding var draggingID: Agent.ID?
    let appState: AppState

    func validateDrop(info: DropInfo) -> Bool { draggingID != nil }

    func dropEntered(info: DropInfo) {
        guard let draggingID, draggingID != target.id else { return }
        let agents = appState.store.agents(in: target.folderID)
        guard let from = agents.firstIndex(where: { $0.id == draggingID }),
              let to = agents.firstIndex(where: { $0.id == target.id }) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            appState.moveAgents(in: target.folderID, fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}

/// Shows / hides the sidebar (the title bar, and its built-in toggle, is gone).
struct SidebarToggleButton: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility

    var body: some View {
        Button {
            withAnimation { columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly }
        } label: {
            Image(systemName: "sidebar.left")
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(columnVisibility == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
        .accessibilityLabel(columnVisibility == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
    }
}

/// One button per tool. Plain folders create an agent at the root
/// instantly; folders with sub-repos offer root + each sub-repo in a menu.
struct NewAgentButton: View {
    @Environment(AppState.self) private var appState
    let folder: Folder
    let preset: AgentPreset
    /// Bigger, filled label for the empty-folder placeholder.
    var large = false

    var body: some View {
        if folder.subRepos.isEmpty {
            Button {
                appState.createAgent(folder: folder, preset: preset, relativeCwd: "")
            } label: {
                label
            }
            .buttonStyle(.plain)
            .help("New \(preset.name) agent")
        } else {
            Menu {
                Button("in \(folder.displayName)") {
                    appState.createAgent(folder: folder, preset: preset, relativeCwd: "")
                }
                Divider()
                ForEach(folder.subRepos) { repo in
                    Button(repo.branch.map { "\(repo.relativePath) · \($0)" } ?? repo.relativePath) {
                        appState.createAgent(folder: folder, preset: preset, relativeCwd: repo.relativePath)
                    }
                }
            } label: {
                label
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New \(preset.name) agent…")
        }
    }

    private var label: some View {
        HStack(spacing: large ? 6 : 4) {
            Image(systemName: "plus")
                .font(large ? .callout.weight(.semibold) : .caption2.weight(.semibold))
            Image(systemName: preset.icon)
                .font(large ? .body : .caption)
            Text(preset.name)
                .font(large ? .body : .caption)
                .lineLimit(1)
        }
        .padding(.horizontal, large ? 12 : 8)
        .padding(.vertical, large ? 7 : 4)
        .foregroundStyle(large ? .primary : .secondary)
        .background {
            if large { RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)) }
        }
        .contentShape(Rectangle())
    }
}

private struct AgentTabView: View {
    @Environment(AppState.self) private var appState
    let agent: Agent
    let isActive: Bool

    @State private var isHovering = false
    @State private var closeHovering = false
    @State private var renameRequested = false
    @State private var renameText = ""

    private var preset: AgentPreset { appState.store.preset(for: agent.presetID) }
    private var status: AgentStatus { appState.agentStatuses[agent.id] ?? .unknown }
    private var resourceUsage: ResourceUsage? { appState.resourceUsage(for: agent) }
    private var displayTitle: String { appState.displayTitle(for: agent) }
    private var subtitle: String? {
        guard !agent.relativeCwd.isEmpty else { return nil }
        let branch = appState.store.folder(agent.folderID)?
            .subRepos.first { $0.relativePath == agent.relativeCwd }?.branch
        return branch.map { "\(agent.relativeCwd) · \($0)" } ?? agent.relativeCwd
    }
    /// Only unusual load earns space on the tab; the rest is in the tooltip.
    private var hotUsage: ResourceUsage? { resourceUsage.flatMap { $0.isHot ? $0 : nil } }
    /// Where it runs and what it uses first; the tmux session name last, for debugging.
    private var tooltip: String {
        var lines: [String] = []
        if let folder = appState.store.folder(agent.folderID) {
            let path = agent.resolvedCwd(folderPath: folder.path).path
            lines.append(folder.isRemote ? "\(folder.host ?? ""):\(path)" : (path as NSString).abbreviatingWithTildeInPath)
        }
        if let usage = resourceUsage {
            lines.append("CPU \(usage.cpuLabel), memory \(usage.memoryLabel), \(usage.processCount) processes")
        }
        lines.append(agent.tmuxSession)
        return lines.joined(separator: "\n")
    }

    var body: some View {
        // Not a Button: on macOS a Button swallows the mouse drag, so `.onDrag` never starts.
        HStack(spacing: 6) {
            StatusOrb(status: status)
            Image(systemName: preset.icon)
                .font(.caption)
            VStack(alignment: .leading, spacing: 0) {
                Text(displayTitle)
                    .font(.callout)
                    .lineLimit(1)
                // One line, so the 34 pt bar never grows a third row.
                if subtitle != nil || hotUsage != nil {
                    HStack(spacing: 6) {
                        if let subtitle {
                            Text(subtitle).foregroundStyle(.secondary)
                        }
                        if let hot = hotUsage {
                            // Not orange: that means "needs you".
                            Label("CPU \(hot.cpuLabel), \(hot.memoryLabel)", systemImage: "speedometer")
                                .labelStyle(.titleAndIcon)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption2)
                    .lineLimit(1)
                }
            }
            // Close = kill, instantly, no confirmation (user's call).
            Button {
                appState.killAgent(agent)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(closeHovering ? 0.15 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { closeHovering = $0 }
            .opacity(isActive || isHovering ? 1 : 0)
            .help("Kill agent")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .frame(minWidth: 90, maxWidth: 240, minHeight: 26)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isActive ? Color.primary.opacity(0.08) : (isHovering ? Color.primary.opacity(0.05) : .clear))
        )
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isActive ? Chrome.cardBorder : .clear))
        .overlay(alignment: .bottom) {
            if status == .running {
                let animated = appState.store.animateRunningTabs
                RunningIndicator(animated: animated).id(animated) // fresh onAppear when toggled
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { appState.selectAgent(agent) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { appState.selectAgent(agent) }
        .foregroundStyle(isActive ? .primary : .secondary)
        .onHover { isHovering = $0 }
        .help(tooltip)
        .contextMenu {
            Button("Restart") { appState.restartAgent(agent) }
            Button("Rename…") {
                renameText = agent.title ?? preset.name
                renameRequested = true
            }
            if let primary = appState.selectedAgent, primary.id != agent.id {
                Button(appState.splitAgentID == agent.id ? "Close Split View" : "Open Side-by-Side") {
                    appState.toggleSplit(with: agent)
                }
            }
            Divider()
            Button("Move Left") { appState.moveAgent(agent, by: -1) }
                .disabled(!appState.canMoveAgent(agent, by: -1))
            Button("Move Right") { appState.moveAgent(agent, by: 1) }
                .disabled(!appState.canMoveAgent(agent, by: 1))
            Divider()
            Button("Kill Agent", role: .destructive) { appState.killAgent(agent) }
        }
        .alert("Rename Agent", isPresented: $renameRequested) {
            TextField("Name", text: $renameText)
            Button("Save") { appState.store.renameAgent(agent, to: renameText) }
            Button("Cancel", role: .cancel) {}
        }
    }

}

/// A line under a tab whose tool is working: a short segment sliding back
/// and forth (Preferences › Appearance), or static when that's off or under
/// Reduce Motion.
private struct RunningIndicator: View {
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var atEnd = false

    var body: some View {
        let moving = animated && !reduceMotion
        GeometryReader { geo in
            let segment = geo.size.width * 0.3
            ZStack(alignment: .leading) {
                Capsule().fill(AgentStatus.running.color.opacity(moving ? 0.25 : 0.7))
                if moving {
                    Capsule()
                        .fill(AgentStatus.running.color)
                        .frame(width: segment)
                        .offset(x: atEnd ? geo.size.width - segment : 0)
                }
            }
        }
        .frame(height: 2)
        .padding(.horizontal, 8)
        .clipped()
        .accessibilityHidden(true)
        .onAppear {
            guard moving else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { atEnd = true }
        }
    }
}
