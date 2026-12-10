import SwiftUI

struct PreferencesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        TabView {
            GeneralPreferencesView()
                .tabItem { Label("General", systemImage: "gearshape") }
            NotificationsPreferencesView()
                .tabItem { Label("Notifications", systemImage: "bell.badge") }
            AppearancePreferencesView()
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
            TerminalPreferencesView()
                .tabItem { Label("Terminal", systemImage: "apple.terminal") }
            PresetsPreferencesView()
                .tabItem { Label("Tools", systemImage: "terminal") }
            ShortcutsPreferencesView()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
        }
        .frame(width: 600, height: 380)
    }
}

private struct GeneralPreferencesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let store = appState.store
        Form {
            Section("Sessions") {
                Toggle("Kill all agents when Agent Organizer quits", isOn: Binding(
                    get: { store.killAgentsOnQuit },
                    set: { store.killAgentsOnQuit = $0; store.save() }
                ))
                Text("Off by default: agents keep running in tmux after you quit, like a detached terminal tab.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Parent folders") {
                ForEach(store.autoAddParents, id: \.self) { parent in
                    HStack {
                        Text(parent.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        Spacer()
                        Button("Stop") { appState.stopAutoAdd(parent) }
                    }
                }
                Button("Add Parent Folder…") { appState.presentAddParentFolderPanel() }
                Text("Each folder inside a parent is added to the sidebar; new ones show up next time the app comes to the front. Removing one from the sidebar keeps it out. Stop leaves added folders in place.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Remote folders") {
                Toggle("Browser for remote agents", isOn: Binding(
                    get: { store.remoteBrowser },
                    set: { store.remoteBrowser = $0; store.save(); appState.syncRemoteBrowser() }
                ))
                Text("Runs Playwright MCP on this Mac (Chrome, own profile) and adds it to each remote host's Claude as \"ao-browser\" over ssh; pages load through the remote, so its localhost works. Needs Node (npx) here; restart running agents to pick it up. The forwarded port only answers requests carrying a per-host secret.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Everything that tells you an agent wants you: hooks, sound, the huddle.
private struct NotificationsPreferencesView: View {
    @Environment(AppState.self) private var appState
    private static let sounds = ["Glass", "Tink", "Pop", "Ping", "Purr", "Blow", "Bottle", "Frog", "Funk", "Hero", "Morse", "Sosumi", "Submarine"]
    @State private var hookMode = HookInstaller.installedMode()
    @State private var hookError: String?
    @State private var hookBusy = false

    private var hookStatus: String {
        switch hookMode {
        case .plugin: return "Installed: hooks + Claude Code plugin"
        case .settings: return "Installed: hooks (this Claude Code has no mods)"
        case nil: return "Claude Code integration not installed"
        }
    }

    var body: some View {
        let store = appState.store
        Form {
            Section("Claude Code hooks") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hookStatus)
                        Text("Adds hooks to ~/.claude/settings.json (a backup is kept): agents then flag the tab, badge the Dock, and post a notification when they need you. With a Claude Code that supports mods it also installs the agent-organizer plugin, which reports Esc and errors right away, shows the running tool in the status bar, works in remote folders (key-based ssh), and gives Claude a notify tool. Pi agents get the same through an extension in ~/.pi/agent/extensions/ (only where Pi is set up). Only fires for claude sessions started from this app; restart running ones.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if hookBusy { ProgressView().controlSize(.small) }
                    Button(hookMode != nil ? "Uninstall" : "Install") {
                        hookBusy = true
                        Task {
                            do {
                                if hookMode != nil {
                                    try await HookInstaller.uninstall()
                                    for host in Set(appState.store.folders.compactMap(\.host)) {
                                        RemoteSession.uninstallClaudeIntegration(host: host)
                                    }
                                } else {
                                    try await HookInstaller.install()
                                    appState.syncRemoteClaudeIntegration()
                                }
                                hookError = nil
                            } catch {
                                hookError = error.localizedDescription
                            }
                            hookMode = HookInstaller.installedMode()
                            hookBusy = false
                        }
                    }
                    .disabled(hookBusy)
                }
                if let hookError {
                    Text(hookError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Sound") {
                HStack {
                    Picker("Attention sound", selection: Binding(
                        get: { store.attentionSound },
                        set: { store.setAttentionSound($0) }
                    )) {
                        Text("None").tag("")
                        Divider()
                        ForEach(Self.sounds, id: \.self) { Text($0).tag($0) }
                    }
                    Button("Play") { appState.playAttentionSound() }
                        .disabled(store.attentionSound.isEmpty)
                }
                Text("Plays when a Claude hook fires, or when any tool stops producing output for a few seconds while its tab isn't on screen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Agent Huddle") {
                Toggle("Show while Agent Organizer is in the background", isOn: Binding(
                    get: { store.agentHuddle },
                    set: { store.agentHuddle = $0; store.save() }
                ))
                Picker("Position", selection: Binding(
                    get: { store.huddleCorner },
                    set: { store.huddleCorner = $0; store.save() }
                )) {
                    ForEach(HuddleCorner.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .disabled(!store.agentHuddle)
                Text("A small floating panel listing agents that need you, are working or just finished. Only shown while Agent Organizer isn't the active app; click an agent to jump to it, drag the header to move it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct TerminalPreferencesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let store = appState.store
        Form {
            Section("Font") {
                Stepper(value: Binding(
                    get: { store.terminalFontSize },
                    set: { appState.setTerminalFontSize($0) }
                ), in: 9...24, step: 1) {
                    Text("Font size: \(Int(store.terminalFontSize)) pt")
                }
                Picker("Font", selection: Binding(
                    get: { store.terminalFontFamily },
                    set: { family in appState.updateTerminalSettings { $0.terminalFontFamily = family } }
                )) {
                    Text("System Monospaced").tag(String?.none)
                    Divider()
                    ForEach(TerminalCache.monospacedFamilies, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                LabeledContent("Line spacing") {
                    HStack {
                        Slider(value: Binding(
                            get: { store.terminalLineSpacing },
                            set: { v in appState.updateTerminalSettings { $0.terminalLineSpacing = (v * 50).rounded() / 50 } }
                        ), in: 1.0...1.6)
                        Text(store.terminalLineSpacing, format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                            .frame(width: 36, alignment: .trailing)
                    }
                }
            }
            Section("Cursor") {
                Picker("Cursor", selection: Binding(
                    get: { Self.cursorShape(store.terminalCursorStyle) },
                    set: { shape in appState.updateTerminalSettings {
                        $0.terminalCursorStyle = Self.cursorTag(shape: shape, blink: $0.terminalCursorStyle.hasPrefix("blink"))
                    } }
                )) {
                    Text("Block").tag("Block")
                    Text("Bar").tag("Bar")
                    Text("Underline").tag("Underline")
                }
                .pickerStyle(.segmented)
                Toggle("Blinking cursor", isOn: Binding(
                    get: { store.terminalCursorStyle.hasPrefix("blink") },
                    set: { blink in appState.updateTerminalSettings {
                        $0.terminalCursorStyle = Self.cursorTag(shape: Self.cursorShape($0.terminalCursorStyle), blink: blink)
                    } }
                ))
            }
            Section("Keyboard") {
                Toggle("Use Option as Meta key", isOn: Binding(
                    get: { store.optionAsMeta },
                    set: { on in appState.updateTerminalSettings { $0.optionAsMeta = on } }
                ))
                Text("Off lets Option type characters such as { } [ ] | (AZERTY and other layouts); on sends Alt/Meta shortcuts to the tool instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("tmux") {
                TextField("Scrollback lines", value: Binding(
                    get: { store.scrollbackLines },
                    set: { n in
                        store.scrollbackLines = min(max(n, 1_000), 1_000_000)
                        store.save()
                        appState.applyTmuxSettings()
                    }
                ), format: .number)
                Text("Applies to agents started from now on. For anything else, put tmux commands in ~/.config/agent-organizer/tmux.conf: it is loaded each time Agent Organizer starts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// "blinkBar" -> "Bar"
    static func cursorShape(_ tag: String) -> String {
        tag.replacingOccurrences(of: "blink", with: "").replacingOccurrences(of: "steady", with: "")
    }

    static func cursorTag(shape: String, blink: Bool) -> String {
        (blink ? "blink" : "steady") + shape
    }
}

/// Master–detail: tool list on the left with +/− underneath, editor on the right.
private struct PresetsPreferencesView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedPresetID: String?
    @State private var removalBlocked = false

    private var selectedPreset: AgentPreset? {
        appState.store.presets.first { $0.id == selectedPresetID }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(appState.store.presets, selection: $selectedPresetID) { preset in
                    Label(preset.name, systemImage: preset.icon).tag(preset.id)
                }
                .listStyle(.inset)
                Divider()
                HStack(spacing: 0) {
                    Button {
                        let preset = appState.store.addPreset(name: "New Tool", command: "", resumeCommand: nil, icon: "terminal")
                        selectedPresetID = preset.id
                    } label: {
                        Image(systemName: "plus").frame(width: 24, height: 22)
                    }
                    .help("Add tool")
                    Divider().frame(height: 16)
                    Button {
                        guard let preset = selectedPreset else { return }
                        if appState.store.removePreset(preset) {
                            selectedPresetID = nil
                        } else {
                            removalBlocked = true
                        }
                    } label: {
                        Image(systemName: "minus").frame(width: 24, height: 22)
                    }
                    .disabled(selectedPreset == nil)
                    .help("Remove tool")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
            }
            .frame(width: 190)

            Divider()

            if let preset = selectedPreset {
                PresetEditorView(preset: preset)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "terminal")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("Select a tool to edit it")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if selectedPresetID == nil { selectedPresetID = appState.store.presets.first?.id }
        }
        .alert("Tool is in use", isPresented: $removalBlocked) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("One or more agents were created with this tool. Kill those agents first, then remove it.")
        }
    }
}

private struct PresetEditorView: View {
    @Environment(AppState.self) private var appState
    let preset: AgentPreset

    @State private var name: String = ""
    @State private var command: String = ""
    @State private var resumeCommand: String = ""

    private static let icons = [
        "sparkles", "terminal", "chevron.left.forwardslash.chevron.right",
        "brain", "cpu", "bolt", "hammer", "wand.and.stars", "cube", "leaf"
    ]

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name, prompt: Text("Claude Code"))
                Picker("Icon", selection: Binding(
                    get: { preset.icon },
                    set: { var p = preset; p.icon = $0; appState.store.updatePreset(p) }
                )) {
                    ForEach(Self.icons, id: \.self) { icon in
                        Image(systemName: icon).tag(icon)
                    }
                }
                .pickerStyle(.menu)
            }
            Section {
                TextField("Launch command", text: $command, prompt: Text("claude"))
                    .font(.body.monospaced())
                TextField("Resume command", text: $resumeCommand, prompt: Text("claude --continue"))
                    .font(.body.monospaced())
            } footer: {
                Text("Runs inside a fresh login shell in the folder. “Restart” on a tab kills the pane's process, then runs the resume command (or the launch command if empty). Leave the launch command empty for a plain shell.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { load(preset) }
        .onChange(of: preset.id) { _, _ in load(preset) }
        .onChange(of: name) { _, _ in save() }
        .onChange(of: command) { _, _ in save() }
        .onChange(of: resumeCommand) { _, _ in save() }
    }

    private func load(_ preset: AgentPreset) {
        name = preset.name
        command = preset.command
        resumeCommand = preset.resumeCommand ?? ""
    }

    private func save() {
        var updated = preset
        updated.name = name
        updated.command = command
        updated.resumeCommand = resumeCommand.isEmpty ? nil : resumeCommand
        if updated != preset { appState.store.updatePreset(updated) }
    }
}

private struct ShortcutsPreferencesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Form {
            Section("App") {
                ForEach(ShortcutAction.appActions) { row($0) }
            }
            Section {
                ForEach(ShortcutAction.terminalActions) { row($0) }
            } header: {
                Text("Terminal")
            } footer: {
                Text("Click a shortcut, then press the new keys. Esc cancels, Delete unbinds. A combination used by another action here moves to the new one; combinations owned by macOS or a fixed menu item (Quit, Copy, ⌘1–⌘9 tabs…) are refused.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Restore Defaults") { appState.store.resetShortcuts() }
                    .disabled(appState.store.shortcutOverrides.isEmpty)
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ action: ShortcutAction) -> some View {
        let store = appState.store
        return LabeledContent(action.title) {
            HStack(spacing: 6) {
                ShortcutRecorder(combo: store.shortcut(action), store: store) { store.setShortcut(action, $0) }
                Button {
                    store.setShortcut(action, action.defaultCombo == .unbound ? nil : action.defaultCombo)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless)
                .help("Restore default (\(action.defaultCombo == .unbound ? "none" : action.defaultCombo.display))")
                .opacity(store.shortcutOverrides[action.rawValue] == nil ? 0 : 1)
            }
        }
    }
}

/// Click-to-record field. While recording, a local key monitor swallows the
/// next key-down so menus and the ⌘W monitor don't fire.
struct ShortcutRecorder: View {
    @MainActor static var isRecording = false

    let combo: KeyCombo?
    let store: Store
    let onChange: (KeyCombo?) -> Void
    @State private var monitor: Any?
    @State private var conflict: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Button(monitor != nil ? "Press keys…" : (combo?.display ?? "None")) {
                monitor == nil ? start() : stop()
            }
            .frame(minWidth: 110)
            if let conflict {
                Text(conflict).font(.caption).foregroundStyle(.red)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        conflict = nil
        Self.isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                let mods = event.modifierFlags.intersection(KeyCombo.relevantFlags)
                if mods.isEmpty && event.keyCode == 53 {          // Esc
                    stop()
                } else if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) { // Delete
                    onChange(nil)
                    stop()
                } else if !mods.isEmpty, let recorded = KeyCombo(event: event) {
                    if let owner = ShortcutConflicts.owner(of: recorded, store: store) {
                        conflict = "\(recorded.display) is used by \(owner)"
                        NSSound.beep()
                    } else {
                        onChange(recorded)
                    }
                    stop()
                } else {
                    NSSound.beep()  // bare keys would break typing in the terminal
                }
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        Self.isRecording = false
    }
}

private struct AppearancePreferencesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let store = appState.store
        Form {
            Section("Window") {
                Picker("Appearance", selection: Binding(
                    get: { store.appearance },
                    set: { store.appearance = $0; store.save(); $0.apply() }
                )) {
                    Text("Follow System").tag(AppAppearance.system)
                    Text("Dark").tag(AppAppearance.dark)
                    Text("Light").tag(AppAppearance.light)
                }
                .pickerStyle(.segmented)
            }
            Section("Sidebar") {
                Picker("Show agent status as", selection: Binding(
                    get: { store.sidebarStatusStyle },
                    set: { store.sidebarStatusStyle = $0; store.save() }
                )) {
                    Text("Icons").tag(SidebarStatusStyle.icons)
                    Text("Colours").tag(SidebarStatusStyle.colors)
                    Text("Both").tag(SidebarStatusStyle.both)
                }
                Text("Colours tint folder and Agents panel rows: blue running, orange needs you, green finished, red ended. The selected row keeps the normal highlight.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Show agents under each folder", isOn: Binding(
                    get: { store.sidebarShowAgents },
                    set: { store.sidebarShowAgents = $0; store.save() }
                ))
                Toggle("Show Agents panel at the bottom", isOn: Binding(
                    get: { store.sidebarAgentsPanel },
                    set: { store.sidebarAgentsPanel = $0; store.save() }
                ))
            }
            Section("Agent tabs") {
                Toggle("Animate running tabs", isOn: Binding(
                    get: { store.animateRunningTabs },
                    set: { store.animateRunningTabs = $0; store.save() }
                ))
                Text("A segment slides along the bottom of a tab while its tool works. Off, or with Reduce Motion, it\u{2019}s a static line.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
