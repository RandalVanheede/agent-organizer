import Foundation

/// Thin wrapper over one-shot `tmux` invocations against this app's own
/// socket. The tmux *server* is a separate long-lived process tmux itself
/// spawns on first use — it is not something this app manages directly, and
/// it survives this app quitting.
///
/// Immutable, so it is `Sendable`: periodic queries run on background tasks
/// (each call blocks its caller until tmux exits).
final class TmuxController: Sendable {
    let socketPath: String
    let tmuxBinary: String
    let confPath: String?

    /// nil when tmux isn't installed / can't be located — callers show onboarding.
    init?() {
        guard let binary = TmuxPaths.resolveTmuxBinary() else { return nil }
        self.tmuxBinary = binary
        self.socketPath = TmuxPaths.socketPath()
        self.confPath = Bundle.main.path(forResource: "tmux", ofType: "conf")
    }

    /// For every tmux client we start. -N: a client never starts the server
    /// itself (new-session and attach-session otherwise do); see `ensureServer`.
    var baseArgs: [String] { ["-N", "-S", socketPath] + (confPath.map { ["-f", $0] } ?? []) }

    @discardableResult
    private func run(_ args: [String]) -> (status: Int32, output: String) {
        Self.exec(tmuxBinary, baseArgs + args)
    }

    /// Starts the server as its own launchd job (`tmux -D`) when none is running.
    ///
    /// A server forked by one of our clients lives in this app instance's
    /// coalition. Once the instance is gone (relaunch, update), loginwindow
    /// takes any app started in a pane (an agent's headless Chrome) for that
    /// coalition's application, and ~30 s after it exits force-quits its
    /// "subordinate processes": the server and every agent. Reproduced on a
    /// scratch socket; `log show` has "quitOrKillSubordinateProcesses" at each
    /// death. As the leader of its own coalition the server outlives all that.
    func ensureServer() {
        let probe = run(["list-sessions"])
        // Only when there is none: a wedged one still owns the socket (recoverIfWedged).
        guard probe.status != 0, probe.output.contains("no server running") || probe.output.contains("error connecting") else { return }
        let label = (Bundle.main.bundleIdentifier ?? "randalv.agent-organizer") + ".tmux"
        let domain = "gui/\(getuid())"
        let plistURL = Store.appSupportDirectory().appendingPathComponent("tmux-server.plist")
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": [tmuxBinary] + baseArgs.dropFirst() + ["-D"],
            // What a forked server would have inherited: panes start from it.
            "EnvironmentVariables": Self.environment,
            "RunAtLoad": true,
            "ProcessType": "Interactive", // not throttled like a background job
        ]
        var started = false
        if let data = try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0),
           FileManager.default.createFile(atPath: plistURL.path, contents: data, attributes: [.posixPermissions: 0o600]) {
            Self.exec("/bin/launchctl", ["bootout", "\(domain)/\(label)"]) // a dead job keeps its label
            for _ in 0..<15 where !started { // bootout finishes on its own time; so does the socket
                if Self.exec("/bin/launchctl", ["print", "\(domain)/\(label)"]).status != 0 {
                    Self.exec("/bin/launchctl", ["bootstrap", domain, plistURL.path])
                }
                Thread.sleep(forTimeInterval: 0.2)
                started = run(["list-sessions"]).status == 0
            }
            // launchd has read it; it holds a copy of our environment.
            try? FileManager.default.removeItem(at: plistURL)
        }
        HookLog.write("tmux server \(started ? "started as launchd job \(label)" : "could not start under launchd, forking it instead")")
        // exit-empty is off in tmux.conf, so this one stays up too.
        if !started { Self.exec(tmuxBinary, Array(baseArgs.dropFirst()) + ["start-server"]) }
    }

    /// The server takes default-shell (the `$SHELL` in tmux.conf's default-command) from this.
    private static var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["SHELL": TmuxPaths.loginShell()]) { _, new in new }
    }

    @discardableResult
    private static func exec(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = environment

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = outPipe
        // Not `waitUntilExit()`: it spins the run loop, which re-enters
        // SwiftUI when called from inside a view update (crashed the app).
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return (-1, "")
        }
        // A hung server must not park the caller's thread forever.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
            if process.isRunning { process.terminate() }
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// A server whose last session died while a client stayed attached (our
    /// control client, orphaned when an earlier app run died) waits for that
    /// client forever and drops every new connection: "server exited
    /// unexpectedly". It has no sessions left, so kill every process on our
    /// socket; the next tmux command starts a fresh server. Checked twice so
    /// a server that is merely restarting is left alone.
    @discardableResult
    func recoverIfWedged() -> Bool {
        func wedged() -> Bool {
            let (status, output) = run(["list-sessions"])
            return status != 0 && output.contains("server exited unexpectedly")
        }
        guard wedged() else { return false }
        // Usually enough on its own: the server finishes exiting once they're gone.
        killOrphanedControlClients(session: TmuxControlModeClient.hiddenSessionName)
        // Three checks over ~2 s: the pkill below also matches the server's own
        // argv, so a false positive kills every agent at once.
        for delay in [0.3, 1.5] {
            Thread.sleep(forTimeInterval: delay)
            guard wedged() else { return false }
        }
        HookLog.write("recoverIfWedged: server wedged 3x, killing every process on our socket")
        Self.exec("/usr/bin/pkill", ["-f", "--", "-S " + NSRegularExpression.escapedPattern(for: socketPath) + "( |$)"])
        Thread.sleep(forTimeInterval: 0.3)
        return true
    }

    /// Terminates control-mode clients on `session` whose app is gone (they
    /// were reparented to launchd) — left behind when an earlier run died.
    /// A live app instance's client is left alone.
    /// Matches on the process table, not `list-clients`, so it also works on
    /// a wedged server that refuses connections.
    func killOrphanedControlClients(session: String) {
        let pattern = "-S " + NSRegularExpression.escapedPattern(for: socketPath)
            + " .*-C attach-session -t " + NSRegularExpression.escapedPattern(for: session) + "$"
        Self.exec("/usr/bin/pkill", ["-P", "1", "-f", "--", pattern])
    }

    func setGlobalOption(_ name: String, _ value: String) {
        run(["set-option", "-g", name, value])
    }

    func sourceFile(_ path: String) {
        let (status, output) = run(["source-file", path])
        if status != 0 { HookLog.write("tmux source-file \(path) failed: \(output)") }
    }

    func sessionExists(_ name: String) -> Bool {
        run(["has-session", "-t", name]).status == 0
    }

    func listSessions() -> Set<String> {
        let (status, output) = run(["list-sessions", "-F", "#{session_name}"])
        guard status == 0 else { return [] }
        return Set(output.split(separator: "\n").map(String.init))
    }

    /// Creates the session detached if it doesn't already exist, then types
    /// the launch command into it. Safe to call for an already-running
    /// session (no-op) so reconciliation on launch can call this freely.
    @discardableResult
    /// `paneCommand` replaces the login shell as the pane's process instead of
    /// being typed into it (typed text can lose its Enter while a slow shell
    /// starts up).
    func ensureSession(name: String, cwd: URL, command: String?, paneCommand: String? = nil) -> Bool {
        if sessionExists(name) { return true }
        ensureServer()
        let (status, _) = run(["new-session", "-d", "-s", name, "-c", cwd.path, "-x", "200", "-y", "50"] + (paneCommand.map { [$0] } ?? []))
        guard status == 0 else { return false }
        if let command, !command.isEmpty {
            sendKeys(to: name, text: command)
        }
        return true
    }

    func sendKeys(to session: String, text: String) {
        run(["send-keys", "-t", session, "--", text, "Enter"])
    }

    /// Kills whatever is running in the session's pane (the shell and its
    /// children) and respawns a fresh login shell in `cwd`, then types
    /// `command` into it. Used by "Restart" so e.g. `claude --continue` is
    /// never typed *into* a still-running claude.
    func respawn(session: String, cwd: URL, command: String?, paneCommand: String? = nil) {
        run(["respawn-pane", "-k", "-c", cwd.path, "-t", session] + (paneCommand.map { [$0] } ?? []))
        if let command, !command.isEmpty {
            sendKeys(to: session, text: command)
        }
    }

    /// ⌘C with no SwiftTerm selection: tmux pipes its mouse selection to
    /// pbcopy (not show-buffer, which returns the newest buffer and a pane
    /// can add its own, e.g. via OSC 52). No-op without a selection.
    func copySelection(session: String) {
        run(["if-shell", "-F", "-t", session, "#{selection_present}", "send-keys -X copy-pipe-and-cancel pbcopy"])
    }

    /// Typing after a mouse selection: leave copy mode so the key reaches the app.
    func cancelCopyMode(session: String) {
        run(["if-shell", "-F", "-t", session, "#{pane_in_mode}", "send-keys -X cancel"])
    }

    func killSession(_ name: String) {
        run(["kill-session", "-t", name])
    }

    /// Window id ("@N") -> owning session name, across the whole server.
    /// Used to resolve `%window-renamed`/`%unlinked-window-renamed` control
    /// mode events (which only carry a window id) back to a session.
    func windowSessionMap() -> [String: String] {
        let (status, output) = run(["list-windows", "-a", "-F", "#{window_id} #{session_name}"])
        guard status == 0 else { return [:] }
        var map: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count == 2 else { continue }
            map[String(parts[0])] = String(parts[1])
        }
        return map
    }

    /// Session owning a pane id such as "%7" (a hook's `TMUX_PANE`).
    func sessionName(forPane paneID: String) -> String? {
        let (status, output) = run(["display-message", "-p", "-t", paneID, "#{session_name}"])
        guard status == 0 else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The working directory a session's active pane currently sits in.
    /// Used to guess which folder an untracked ("orphan") session belongs to.
    func paneCurrentPath(session: String) -> String? {
        let (status, output) = run(["display-message", "-p", "-t", session, "#{pane_current_path}"])
        guard status == 0 else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
