# Agent Organizer — Plan

macOS desktop app. Sidebar of **folders** (A‑Z). Per folder, N **agents** (interactive CLI sessions: `claude`, `opencode`, plain shell, custom). Sessions survive app quit.

## 1. Principles

- Native, minimal footprint. No Electron / Tauri / WebView. Target: idle CPU 0%, baseline RSS < 50 MB, ~3–6 MB per attached agent.
- Sessions live **outside** the app process. Quitting the app never kills an agent unless explicitly asked.
- Folder‑first. A folder may be a git repo, a container of repos, or neither. The app never assumes "1 folder = 1 repo".
- Prefer reading files over spawning processes (e.g. `.git/HEAD` for branch, not `git`).
- Xcode not required. Builds with Command Line Tools only (current machine: CLT + Swift 6.3, no Xcode.app).

## 2. Tech stack (exact)

| Concern | Choice | Why |
|---|---|---|
| Language | Swift 6, strict concurrency | native, single binary |
| UI shell | SwiftUI (`NavigationSplitView`, `List`, `@Observable`) | small code, native look |
| Terminal hosting | AppKit `NSView` via `NSViewRepresentable` | keep terminal views alive across selection changes |
| Terminal emulator | [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (`LocalProcessTerminalView`), MIT, pure Swift | mature VT emulator, pty spawn built in, no C deps |
| Session persistence | **tmux 3.7c, bundled** (static build, Homebrew fallback), dedicated server: `tmux -S "~/Library/Application Support/Agent Organizer/tmux.sock" -f <bundled tmux.conf>` | detach/attach for free, battle‑tested; own socket + config = zero interference with user's tmux |
| Status/events | tmux **control mode** (`tmux -C attach`) — one long‑lived client, push events, no polling | how iTerm2 does it |
| Persistence | Codable JSON at `~/Library/Application Support/Agent Organizer/state.json` | trivial, no SwiftData/CoreData overhead |
| Filesystem watch | `DispatchSource.makeFileSystemObjectSource` on folder + `.git/HEAD` | cheap, no FSEvents stream needed |
| Build | SwiftPM `Package.swift` + `Makefile` that assembles `.app` (Info.plist, `.icns` via `iconutil`, ad‑hoc `codesign`) | works without Xcode |
| Min macOS | 14 (Sonoma) | `@Observable`, modern SwiftUI |
| Sandbox | **off** | must exec arbitrary PATH tools + unix socket; distribute outside App Store |

Rejected: Electron/Tauri (weight), own PTY daemon via LaunchAgent + XPC (weeks of work to re‑invent tmux), libghostty (embedding API still maturing — revisit later as SwiftTerm replacement), `abduco`/`dtach` (lighter than tmux but no control mode, unmaintained).

## 3. Architecture

```
┌──────────────────────── Agent Organizer.app ────────────────────────┐
│ SwiftUI shell                                                       │
│  ├─ Sidebar (folders A‑Z → agents)                                  │
│  └─ Detail: TerminalHost (cached SwiftTerm NSView per agent)        │
│        └─ child process: tmux -S <sock> attach -t <session>  ──┐    │
│ TmuxController                                                 │    │
│  ├─ control‑mode client: tmux -S <sock> -C attach  ────────────┼─┐  │
│  └─ one‑shot cmds: new‑session / send‑keys / kill‑session      │ │  │
│ Store (state.json)   FolderScanner   GitWatcher                │ │  │
└────────────────────────────────────────────────────────────────┼─┼──┘
                                                                 ▼ ▼
                        tmux server (own socket, survives app quit)
                          session ao_<folder>_<id>  → zsh -l → claude
                          session ao_<folder>_<id2> → zsh -l → opencode
```

- **Quit app** → SwiftTerm children (tmux clients) get SIGHUP → server keeps sessions. Relaunch → reconcile `list-sessions` with `state.json`, reattach lazily on selection.
- **Kill agent** (explicit, ⌘⇧W) → `kill-session`.
- **Agent process exits** (user types `exit`, claude quits) → pane shell remains (we start the tool *inside* a login shell), agent shows "idle shell". Optional "Restart" → re‑sends command (`claude --continue` for claude).

### Launch sequence for a new agent
```
tmux -S $SOCK -f $CONF new-session -d -s $NAME -c $CWD -x 200 -y 50
tmux -S $SOCK send-keys -t $NAME -- '<command>' Enter
```
`default-command` in bundled conf = `$SHELL -l` so `.zprofile`/`.zshrc` load and PATH (nvm, ~/.local/bin, homebrew) is correct inside the pane. The **app** only needs to locate `tmux` itself: resolve once at startup via `$SHELL -lc 'command -v tmux'`, fall back to `/opt/homebrew/bin/tmux`, `/usr/local/bin/tmux`.

### Bundled `tmux.conf`
```
set -g default-terminal "xterm-256color"
set -sa terminal-overrides ",xterm-256color:RGB"
set -g default-command "$SHELL -l"
set -g status off
set -g mouse on
# + WheelUpPane/WheelDownPane send Up/Down in alternate-screen apps without mouse mode (nano, less)
set -g history-limit 50000
set -sg escape-time 0
set -g focus-events on
set -g set-clipboard on
set -g allow-passthrough on
set -g extended-keys on
set -sa terminal-features "xterm-256color:extkeys"
set -g detach-on-destroy on
set -g remain-on-exit off
set -g set-titles on
```

## 4. Domain model

```swift
struct Folder: Identifiable, Codable {
  let id: UUID
  var path: URL                 // absolute
  var displayName: String       // default: last path component
  var kind: FolderKind          // .repo | .container(repos: [SubRepo]) | .plain (derived, cached)
  var scanDepth: Int = 1        // for containers
}
struct SubRepo: Codable { var relativePath: String; var branch: String? }

struct Agent: Identifiable, Codable {
  let id: UUID
  var folderID: UUID
  var relativeCwd: String       // "" = folder root, else e.g. "web" or "services/api"
  var preset: AgentPreset.ID    // claude | opencode | shell | custom…
  var title: String?            // user rename; else live pane title
  var tmuxSession: String       // "ao_<slug>_<8hex>"
  var createdAt: Date
  // runtime only (not persisted): status (.running/.idle/.exited/.detached), lastActivity
}

struct AgentPreset: Identifiable, Codable {
  let id: String
  var name: String              // "Claude Code"
  var command: String           // "claude"
  var resumeCommand: String?    // "claude --continue"
  var icon: String              // SF Symbol
}
```
Default presets: Claude Code (`claude` / `claude --continue`), OpenCode (`opencode`), Shell (none). User‑editable in Preferences (Codex, Gemini, aider, …).

## 5. Folder semantics (the nuance)

On add (`NSOpenPanel`, `allowsMultipleSelection = true`, directories only):

1. `.git` exists at root (dir **or** file → worktree) → `kind = .repo`.
2. Else scan children to `scanDepth` (default 1, max 3), skipping `node_modules`, `vendor`, `.build`, hidden dirs; any child with `.git` → `kind = .container(repos)`.
3. Else `.plain`.

Sidebar shows one **section per folder**, A‑Z (case‑insensitive, `localizedStandardCompare`). Under it: agents. Each agent row: preset icon, title, status dot, and a `cwd` badge when `relativeCwd != ""` (e.g. `services/api`). Container folders show discovered repos + branch in a collapsible "Repos" disclosure (informational + "New agent here" on click).

"New agent" (⌘N) in a folder opens a small popover: preset picker + cwd picker (root, each discovered repo, "Other…"). Same‑cwd duplicates allowed.

Folder re‑scan: on `DispatchSource` write event on the folder dir (debounced 500 ms) and on manual refresh. Removing a folder from the sidebar asks: *Keep agents running in tmux* (default) / *Kill agents*.

## 6. UI (revised after first real use)

- `NavigationSplitView`. **Sidebar = folders only, A‑Z, acting as vertical tabs** (`List(selection:)`, one row per folder, no nested agents). Row shows kind icon, name, branch badge (repo folders), agent‑count badge, red dot if any agent's session has exited. Right‑click: New Agent, Rescan, Reveal in Finder, Kill All Agents (one undo toast for all), Remove Folder. "Unmanaged Sessions" section at the bottom when orphaned tmux sessions exist. Segmented toggle at the sidebar bottom: *Show all* / *Open agents only* (hides folders with no agents; persisted as `sidebarOpenAgentsOnly`).
- Sidebar collapsed (`columnVisibility == .detailOnly`) → a folder dropdown (`FolderSwitcherMenu`) appears in the title bar listing only folders with open agents (agent count, bell icon when attention is flagged).
- **Canvas (detail) = horizontal agent tabs across the top + the active agent's terminal below.** Tabs show status dot, tool icon, title (custom → live tmux title → tool name), and `cwd · branch` subtitle when not at folder root. Trailing `+` creates an agent. Right‑click a tab: Restart, Rename, Open Side‑by‑Side, Move Left/Right, Kill; tabs also reorder by dragging (live, `TabDropDelegate`). Each folder remembers its active tab; folder + tab selection persist across launches.
- `TerminalHostView` (`NSViewRepresentable`) swaps in a **cached** `LocalProcessTerminalView` per agent from `TerminalCache`. Attach happens on first display; views stay alive for the app's lifetime. Never auto‑detached.
- New Agent is a **single `.sheet` at the window root** (`MainSplitView`), driven by `newAgentPopoverFolderID`. Per‑row popovers in List headers were unreliable (wrong anchor / failed to present once a row was selected) — that was the first real bug report.
- Side‑by‑side: `HSplitView` of two `TerminalHostView`s from the same folder.
- Empty states: no folders → drop zone / "Add folder"; tmux missing → onboarding card with `brew install tmux` and Recheck.
- Shortcuts: ⌘⇧O add folder · ⌘N new agent (in selected folder) · ⌘⇧W kill agent · Agent menu: Restart.
- Window close ≠ quit; ⌘Q leaves sessions running. Preference "Kill all agents on quit" (off). Preferences also: terminal font size (live), Tools tab to add/edit/remove presets.

## 7. Status & metadata (phase 2)

- **Control mode**: single `tmux -C attach` process; parse `%output`, `%session-changed`, `%window-renamed`, `%pane-mode-changed`, `%sessions-changed`, `%exit`. Gives live titles (Claude sets pane title), activity, and death detection without polling.
- **Git branch**: read `.git/HEAD` (follow `gitdir:` for worktrees), watch file for changes. Show in folder header / repo rows.
- **Notifications** (phase 3): Claude Code hooks (`Notification`, `Stop`) → tiny `ao-notify` CLI shipped in the bundle → app Unix socket → dock badge / `UNUserNotification` "Agent X waiting for input". Same pattern for OpenCode if it exposes hooks.

## 8. Files & layout

```
agent-organizer/
├─ Package.swift                    # executable target + SwiftTerm dep
├─ Makefile                         # build, bundle, sign, run
├─ Sources/AgentOrganizer/
│  ├─ App/            AgentOrganizerApp.swift, AppDelegate.swift, Commands.swift
│  ├─ Model/          Folder.swift, Agent.swift, AgentPreset.swift, Store.swift
│  ├─ Tmux/           TmuxPaths.swift, TmuxController.swift, ControlModeClient.swift
│  ├─ Scan/           FolderScanner.swift, GitWatcher.swift
│  ├─ Terminal/       TerminalHostView.swift, TerminalCache.swift
│  └─ UI/             Sidebar/, Detail/, Onboarding/, Preferences/
├─ Resources/         tmux.conf, Info.plist, AppIcon.iconset/
└─ PLAN.md
```

Runtime dir: `~/Library/Application Support/Agent Organizer/{state.json, tmux.sock}`.

## 9. Build & distribution

```
swift build -c release
make bundle   # → build/Agent Organizer.app  (copy binary, Info.plist, Resources, iconutil, codesign -s -)
make run
```
Info.plist essentials: `CFBundleIdentifier`, `CFBundleExecutable`, `LSMinimumSystemVersion 14.0`, `NSPrincipalClass NSApplication`, `NSHighResolutionCapable`, `CFBundleURLTypes` (`agent-organizer://` for phase 3). No entitlements (no sandbox). Hardened runtime + notarization only if shared with others. Install: `make install` → `/Applications`.

Dependency: `brew install tmux` (app detects and guides). Later option: bundle a static tmux to remove the requirement.

## 10. Milestones

| # | Scope | Status |
|---|---|---|
| M0 | SwiftPM skeleton, Makefile, `.app` launches | ✅ |
| M1 | Folders: add (multi), remove, A‑Z sidebar, JSON persistence, kind detection | ✅ |
| M2 | Agents: SwiftTerm + tmux attach, presets, new/kill, reconcile on launch, onboarding | ✅ sessions survive app quit |
| M3 | Sub‑repo scan, cwd picker, badges, folder watch/rescan | ✅ |
| M4 | Control mode: death detection, live titles, **three‑way status** (running / waiting / idle) via a `refresh-client -B` format subscription over `#{S:…}` (all sessions, pushed on change) | ✅ |
| M5 | Polish: shortcuts, rename, reorder, branch display, preferences (font, tools, quit behaviour) | ✅ |
| M6 | Split view · orphan sessions · **Claude Code hook notifications + Dock badge** · **bundled static tmux** · **app icon** · ⌘W kills agent | ✅ (detach‑to‑window not built — no one asked) |

### Status model (M4)
Folder rows show one orb summarising their agents with the same palette as the tabs (exited > waiting > running > idle; none when the folder has no agents).

`exited` = session gone · `idle` = pane runs only a shell · `running` = tool output in last 2.5 s · `waiting` = tool up but quiet, or a Claude hook (`Notification`/`Stop`) flagged it until the tab is viewed. A Claude agent with background sub-agents still working (`SubagentStart`/`SubagentStop` hooks, keyed by `agent_id`) stays `running` and its `Stop` raises no attention. Snapshot comes from the control client's subscription (`session|pane_id|pane_current_command|window_activity|pane_title`); the tab title prefers the tool's own `pane_title` (Claude Code's topic summary, status glyph stripped) over the window name (= process name), never for shell panes or tmux's default host-name title; a 1 s in‑memory recompute decays running→waiting. Claude Code reports its *version* as `pane_current_command` (e.g. `2.1.278`) — anything not in the shell list counts as a tool.

### Hooks (M6)
**System notifications need an Apple‑issued signature.** `UNUserNotificationCenter` answers "Notifications are not allowed for this application" for ad‑hoc *and* self‑signed builds (confirmed via `hooks.log`; only Developer ID / Apple Development identities are accepted). Without Xcode on this machine there is no such identity, so the app falls back automatically to **in‑app toasts**: floating non‑activating `NSPanel`s in the top‑right (click → jump to the agent, auto‑dismiss 8 s) plus Dock badge + Dock bounce. If a proper identity is ever available, the system path is used unchanged. Diagnostics: `~/Library/Application Support/Agent Organizer/hooks.log`.

Builds are signed with a stable self‑signed identity "Agent Organizer Dev" (`scripts/make-signing-identity.sh`, `make identity`) so macOS permissions tied to the code signature survive rebuilds; ad‑hoc fallback otherwise.

**Claude Code snapshots hooks at startup** — sessions that were already running when hooks were installed must be restarted (tab › Restart) before they fire.

### Attention sound
Preferences › Notifications has a system-sound picker (`Store.attentionSound`, default "Glass"; empty = silent) with a Play button. Two triggers, both routed through `AppState.playAttentionSound()`: (1) a Claude hook firing `Notification`/`Stop`; (2) tool-agnostic — `recomputeStatuses` arms a per-agent timer the moment a `running → waiting` transition happens, and dings once if it's still `waiting` after `quietBeforeDing` (4s) and the tab isn't the one on screen in the frontmost app. This covers tools with no hook support (OpenCode, custom presets). A recent hook event (`lastHookAt`, 10s) suppresses the heuristic so Claude agents don't double-ding. Both the hook path and the heuristic gate on the same `isBeingWatched(_:)`: app frontmost, its *main* window (not e.g. Preferences) key, and that agent's tab the active one — sound, toast/notification and the attention dot all stay silent while the user is actually looking at that tab. Each quiet episode dings at most once; a fresh `running` observation resets it.

Preferences › Notifications › Install writes `~/Library/Application Support/Agent Organizer/bin/ao-hook` and merges `Notification`/`Stop`/`UserPromptSubmit`/`SubagentStart`/`SubagentStop` entries into `~/.claude/settings.json` (backup kept; an older partial install is topped up on launch). The script no‑ops unless `$TMUX` is our socket, then drops a JSON file in `…/events/`; `HookEventWatcher` (DispatchSource) maps `TMUX_PANE` → session → agent, flags attention (orange dot, Dock badge count), posts a `UNUserNotification` (click → jumps to the tab). Viewing the tab or a new prompt clears it.

### Claude Code plugin (mods)
settings.json hooks stay the base for every Claude Code version. With a Claude Code that has mods (function-hook modules, early access; probe: `claude plugin validate --json` lists `turn.complete` among the module's hooks), Install also adds the `agent-organizer` plugin (`Resources/claude-plugin`, folder marketplace in App Support/`claude-plugin/`). `HookInstaller.refresh()` at launch tops both up; Claude Code runs the copy made at install time, so a changed plugin is uninstalled and reinstalled (bump `plugin.json` `version` too). If `claude` can't be run the plugin is left as it was; a plugin the user disabled in `/plugin` is left disabled. Install/uninstall/refresh run one at a time (`Gate`).

Lessons that shaped the module (verified with `claude -p --plugin-dir` against a logging hook):
- A mod's `classic.*` hooks (Stop, UserPromptSubmit, SubagentStart/Stop, PreToolUse, PostToolUse, SessionStart) and `tool.check` are skipped by the CLI's built-in `cc-plugin-sec-default`, which every user has. Hence the settings hooks stay, and the module uses native events: `turn.start`, `turn.complete`, `session.append`, `session.start`, and `tool.run` matched on its own tool.
- Any `tool.call`/`tool.run` hook that may match a tool (even a pass-through) turns off that tool's move to the background and its live output — in every session, since the plugin is user-wide. Never add a catch-all one.
- A mod hook the built-in plugin skips posts a notice into the conversation, in installed sessions too (not only `--plugin-dir`). Keep the module to hooks that are never skipped (`turn.*`, `session.start`, its own `tool.run`).
- `$.process.run` is refused ahead of a call's permission check, so the notify tool is served at `tool.run`, not `tool.call`.

What it sends: `TurnEnd` for turns that end without an answer (`aborted` on Esc → done at once, attention cleared; `error` → "Stopped on an error"); `AONotify` from `mcp__agent-organizer__notify` (one per 30 s per agent). It probes once per load and does nothing outside the app's panes. A running-tool label in the status bar (from `session.append` tool_use/tool_result rows, v1.4.0) was dropped in v1.4.1: the built-in plugin skips that hook now and then and every skip posts "hook was skipped" into the user's conversation, in all sessions with the plugin.

Remote folders: no settings hooks there (the remote settings.json is never touched), so the remote module also sends `UserPromptSubmit` (main `turn.start`) and `Stop` (answer/refusal). The plugin plus a remote `ao-hook` go over ssh stdin into a private, owner-checked `~/.cache/agent-organizer/` once per app run per host (retried when a remote agent starts after a failed attempt); installed only if that Claude Code has mods, reinstalled when the content hash in `plugin-installed` differs. The remote script sends events as private OSC 7732 (`<opener token>;<base64 JSON>`) through the pane, like the URL opener, so only tabs opened this run receive them; Notification (needs you) isn't available remotely. Tokens: one per purpose (`open:`/`hook:` HMACs), written to a 0600 file on the remote over ssh stdin, not argv (`/proc/<pid>/cmdline` is world-readable on Linux); env fallback only for hosts without key auth. Panes from before this change switch over once the app delivers their token file and new scripts at launch.

### Pi agents
Pi (pi.dev, `@earendil-works/pi-coding-agent`) has no hooks but an extension API: TypeScript files in `~/.pi/agent/extensions/` are auto-loaded. `Resources/pi-extension/agent-organizer.ts` maps its run lifecycle onto the event names the app already handles, through the same `ao-hook` (Mac event file / remote OSC 7732): `agent_start` → `UserPromptSubmit` (may repeat per prompt: retries, queued work); `agent_settled` (the final idle signal) → `TurnEnd(aborted)` when `aborted`, `TurnEnd(error)` when the preceding `agent_before_settle.outcome` was `error` (aborted runs skip that event), else `Stop`; `ui_prompt_start` (confirm/select/input/editor dialogs that block) → `Notification` with `notification_type: permission_prompt` = needs you. Same probe as the Claude plugin, so it's inert outside the app's panes. Installed with the Claude Code integration (local and remote), only where `~/.pi/agent` exists; Uninstall removes it. Verified against Pi 1.6.0 with a fake OpenAI-compatible endpoint (print mode: answer, provider error; RPC mode: abort, dialog). Pi tabs without the extension keep the output-quiet heuristic.

### Configurable shortcuts
Preferences › Shortcuts rebinds every app command (Add Folder, New Agent/Shell, Close Window, Restart/Kill Agent, Next/Previous Tab/Folder) and the in-terminal keys (word back/forward, line start/end, Claude newline). `ShortcutAction` (Model/Shortcuts.swift) holds titles, defaults (= the old hardcoded bindings) and terminal bytes; `Store.shortcutOverrides` persists only changed ones. Menus, `AOTerminalView.performKeyEquivalent` and the kill-agent monitor all read `Store.shortcut(_:)`. A combo belongs to one action: binding it unbinds the previous holder (terminal keys would otherwise shadow menu items). ⌘1–9 (tabs) and ⌃1–9 (Nth sidebar item: agents when `sidebarShowAgents` is on, else folders, in `sidebarFolders` order) stay fixed. The recorder refuses combos owned by anything else (`ShortcutConflicts`): any item in the live main menu that isn't one of our actions (Quit, Hide, Copy, ⌘1–9 tabs, ⌃1–9 sidebar…), plus a hardcoded list of macOS system-wide defaults (Spotlight, ⌘Tab, screenshots, Lock Screen, Spaces/Mission Control). Putting Next/Previous Tab on ⌘→/⌘← is a user choice (default keeps line end/start there).

### Bundled tmux (M6)
`scripts/build-tmux.sh` builds tmux 3.7c with static libevent + macOS system ncurses → `Resources/bin/tmux` (deps: libSystem, libncurses, libresolv — all `/usr/lib`). Not Homebrew's static ncursesw: it hardcodes `/opt/homebrew/…/terminfo` and fails with "can't find terminfo database" on machines without it. `TmuxPaths` prefers it over Homebrew. Same version as brew's, so an already‑running server is compatible.

### Remote folders (HBY-13)
"Add Remote Folder…" (File menu / hold the sidebar + button) takes an ssh host (`user@host` or `~/.ssh/config` alias) + absolute remote path; stored as `Folder.host`. A remote agent is still a local tmux session, but it runs `sh -c 'ssh -t host …'` attached to a same-named session on the remote's `tmux -L agent-organizer` server (`RemoteSession`), so the tool survives the Mac sleeping; ssh exit 255 → reconnect loop. Kill also kills the remote session (one-shot ssh, BatchMode). Not covered: folder scanning/branches, Claude hooks unless the remote's Claude Code has mods (then the plugin, see Claude Code plugin; otherwise attention comes from the quiet-after-running heuristic), live titles, orphan detection on the remote; remote panes never show "idle".

### Attention & navigation pass
- **Needs you vs Finished**: `waiting` now means blocked on the user (permission prompt / question); a quiet tool whose turn ended is `done` (green ✓). Sidebar section "Needs you" (until answered), oldest first; the "Finished" section was later removed (user feedback: kept re-appearing). ⌘J (`nextWaitingAgent`, "Next Agent to Check") cycles needs-you then finished.
- **Status shapes**: running = slow teal spinning arc (teal, not blue: blue is the accent/selection colour; static with Reduce Motion), waiting = orange !, done = green ✓, idle = hollow ring, exited = ×, unknown = dashed ring — readable without colour. Running tabs get a 2 pt teal line under them: a sliding segment by default, static when "Animate running tabs" is off (Preferences › Appearance) or under Reduce Motion.
- **Sidebar status style** (Preferences › Appearance, `Store.sidebarStatusStyle`): Icons (default) / Colours / Both. Colours = faint 15 % `listRowBackground` tint on folder and "Needs you" rows (running/waiting/done/exited only); native selection is kept and draws over it.
- **Tab subtitle** shows path/branch only; CPU/memory moved to the tooltip and appear on the tab (orange) only when ≥ 50 % CPU or ≥ 1 GB.
- **Undoable kill** (8 s toast) and a **Session ended** card (Restart / Close Tab) for dead panes.
- **Filter** ("folders with agents only") is a toggle in the Folders section header; the selected folder always stays listed.
- **Type to filter**: typing while the folder list has focus filters it by folder name (`QuickOpenRanking.score`, name matches only) across *all* folders, including ones the agents filter hides; a bar above the list shows the text, ⌫ edits, Esc or its × clears, ↩ clears it (the selected folder stays open) and focuses its agent's terminal. Arrowing through the list (filtered or not) keeps focus in the sidebar: the selection setter records `AppState.sidebarKeyboardNav` from `NSApp.currentEvent`, and `TerminalHostView` (whose `updateNSView` runs on every status redraw) skips its focus grab while that is set and the table is first responder; a click, ↩ or `selectAgent` clears it. View-local, not persisted.
- **Quick Open** (⌘P, `quickOpen`; replaces the unused Print item): fuzzy folder search over *all* folders regardless of the filter. Ranking in `QuickOpenRanking` (name prefix > substring > letters-in-order > path), self-checked in debug builds.

### Agent Huddle
Optional floating panel (`UI/AgentHuddle.swift`, Preferences › Notifications, **off by default**): a non-activating `NSPanel` starting in a chosen screen corner (default bottom-right), draggable by its header, listing the same Needs you / Working / Done agents as the sidebar Agents panel, in `Chrome` colours with `FolderAvatar` + `StatusOrb`. Shown only while the app is inactive (`didResignActive`/`didBecomeActive` + `withObservationTracking` on statuses); clicking a row jumps to the agent (activating the app hides the panel); × hides it until the next deactivation. No progress bars — we have no progress data.

## 11. Risks / open points

- **Shift+Enter / modifier keys in Claude Code** through tmux need `extended-keys on` + SwiftTerm's kitty/CSI‑u support. Verify early in M2; fallback: Option+Enter or `claude /terminal-setup`‑style keybinding.
- **Clipboard/OSC 52** via tmux `set-clipboard on` — confirm SwiftTerm passes it.
- SwiftTerm is CPU‑rendered (CoreText). Fine for TUIs; if heavy output ever hurts, swap in libghostty behind the same `TerminalHostView` interface.
- GUI apps inherit a minimal PATH — only the tmux binary lookup is affected (handled in §3). Everything else runs in the login shell.
- tmux mouse mode intercepts wheel for copy‑mode; acceptable, matches other tmux UIs. Preference to disable.
- Homebrew tmux requirement until static bundling.

## 12. Decisions to confirm

1. App name/bundle id: `Agent Organizer`, `be.dynamate.agent-organizer` vs personal domain.
2. Default scan depth for container folders: 1.
3. Sidebar: flat "folder → agents" with cwd badges (proposed) vs nested "folder → repo → agents".
4. Hidden agents stay attached (default) vs auto‑detach after N min.


## tmux server deaths (fixed, Dec 2026)

Symptom: every agent gone at once, "[server exited]" in all tabs, a few times a week. Cause: the server was a daemon forked by the app's first tmux client, so it sat in that app instance's macOS coalition. After the app was relaunched or updated the coalition had no application left; the next app an agent started in a pane (headless Chrome from a test or screenshot) became its application in loginwindow's eyes, and ~30 s after that Chrome exited loginwindow force-quit its "subordinate processes", SIGTERMing the server. Fix: the server is its own launchd job (`tmux -D`), clients run with `-N`. Details in CLAUDE.md › Server lifetime. A server started by an older build keeps the old behaviour until it next stops.
