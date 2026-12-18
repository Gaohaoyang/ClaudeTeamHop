import AppKit

/// Claude Desktop: switches its org through its own account menu (no restart), with a
/// relaunch into the target org as the fallback.
enum Desktop {
    static let bundleID = "com.anthropic.claudefordesktop"

    static var app: NSRunningApplication? { AX.runningApp(bundleID) }

    /// Whether an element is Desktop asking to sign in again: a button that says so, or a short
    /// line that is the prompt itself (a toast), not a conversation that mentions it.
    static func isSignInPrompt(role: String, label: String, value: String) -> Bool {
        guard ["AXButton", "AXStaticText", "AXLink"].contains(role) else { return false }
        let text = (label.isEmpty ? value : label).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 60 else { return false }
        return text.range(of: #"^(sign|log) ?in again\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether Desktop's windows show such a prompt now.
    static func signInShown() -> Bool {
        guard let app else { return false }
        return !AX.all(in: AX.windows(AX.appElement(app))) { e in
            isSignInPrompt(role: AX.role(e), label: AX.label(e), value: AX.value(e))
        }.isEmpty
    }

    static func switchViaMenu(to team: Team, cfg: Config) -> MenuOutcome {
        guard let app else { return .failed("Claude Desktop 没在运行") }
        let ax = AX.appElement(app)
        Thread.sleep(forTimeInterval: 0.4)
        // Accessibility only sees windows on the current Space: bring Desktop here first.
        if AX.windows(ax).isEmpty {
            app.unhide()
            app.activate(options: [.activateAllWindows])
            if waitFor(6, every: 0.3, { AX.windows(ax).isEmpty ? nil : true }) == nil {
                run("/usr/bin/open", ["-a", "Claude"], timeout: 10)
                _ = waitFor(6, every: 0.3) { AX.windows(ax).isEmpty ? nil : true }
            }
        }
        return OrgMenu.switchTo(team.name, names: cfg.names, app: ax, pid: app.processIdentifier,
                                roots: { AX.windows(ax) })
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let p = info.kp_eproc.e_ppid
        return p > 0 ? p : nil
    }

    /// Whether `pid` was started (directly or further down) by `ancestor`.
    static func descends(from ancestor: pid_t, pid: pid_t = getpid(), parent: (pid_t) -> pid_t? = Desktop.parent(of:)) -> Bool {
        var p = pid
        for _ in 0..<64 {
            guard let q = parent(p), q > 0, q != p else { return false }
            if q == ancestor { return true }
            p = q
        }
        return false
    }

    /// The Cancel button of Desktop's own prompt that holds a quit back ("Quit anyway",
    /// maybe "Wait for Claude", "Cancel"); nil for any other set of buttons.
    /// The "Quit anyway" button of Desktop's own prompt that holds a quit back ("Quit anyway",
    /// maybe "Wait for Claude", "Cancel"); nil for any other set of buttons.
    static func quitPromptConfirm(among labels: [String]) -> Int? {
        guard labels.contains(where: { ["Cancel", "取消"].contains($0) }) else { return nil }
        return labels.firstIndex { ["Quit anyway", "仍然退出"].contains($0) }
    }

    /// Answers Desktop's quit prompt with "Quit anyway"; returns what it said, or nil when it is not up.
    static func confirmQuitPrompt(_ app: NSRunningApplication) -> String? {
        let ax = AX.appElement(app)
        for w in AX.windows(ax) {
            let buttons = AX.all(in: [w]) { AX.role($0) == "AXButton" }
            guard let i = quitPromptConfirm(among: buttons.map { AX.label($0) }) else { continue }
            let text = AX.all(in: [w]) { AX.role($0) == "AXStaticText" }.map { AX.value($0) }.filter { !$0.isEmpty }
            guard AX.press(buttons[i]) else { continue }
            return text.joined(separator: " ")
        }
        return nil
    }

    /// Quits Desktop and opens it again; it comes back on the org it was on. Returns once it is
    /// up again, or why not. Desktop stops every session on quit, so this only runs right after
    /// an org change, which has cut their turns already. When Desktop asks before quitting, the
    /// answer is "Quit anyway" (the user's choice, 12-15).
    static func restart() -> (ok: Bool, text: String) {
        guard let old = app else { return (false, "Desktop 没在运行") }
        // Run from a shell inside Desktop, this process would end with it and never open it again.
        if descends(from: old.processIdentifier) { return (false, "这次切换是从 Desktop 里面跑的，重启会连自己一起关掉") }
        let t = Date()
        old.terminate()
        if waitFor(8, every: 0.5, { old.isTerminated ? true : nil }) == nil {
            // Desktop asks before quitting while something would be lost (running sessions,
            // background commands, terminal tabs, unsaved work). The user's choice: quit anyway.
            if DesktopLog.lines(since: t).contains(where: { $0.contains("vetoed by before-quit interceptor") }) {
                guard let said = waitFor(6, every: 0.5, { confirmQuitPrompt(old) }) else {
                    return (false, "Desktop 退出前要确认，但没找到它的「Quit anyway」按钮，没重启；确认框可能还开着")
                }
                Log.info("Desktop 退出前要确认，已点「Quit anyway」：\(said.prefix(200))")
            }
            guard waitFor(40, every: 0.5, { old.isTerminated ? true : nil }) != nil else { return (false, "Desktop 40 秒内没退出") }
        }
        Thread.sleep(forTimeInterval: 1)
        guard run("/usr/bin/open", ["-a", "Claude"], timeout: 15).ok else { return (false, "Desktop 退出了，但没能重新打开") }
        // Desktop registers its Chrome tools once the signed-in account has loaded.
        let up = waitFor(90, every: 1) { () -> Bool? in
            guard app != nil else { return nil }
            return DesktopLog.lines(since: t).contains { $0.contains("[claude-in-chrome] MCP server registered") } ? true : nil
        }
        let secs = Int(Date().timeIntervalSince(t))
        return up != nil ? (true, "\(secs / 60)m\(secs % 60)s") : (false, "Desktop 重开后 90 秒内没加载完")
    }

    /// Quits Desktop and starts it with the switch it reads at boot to seed lastActiveOrg.
    static func switchViaRestart(to orgUuid: String) -> Bool {
        if let app {
            app.terminate()
            let gone = waitFor(40, every: 0.5) { app.isTerminated ? true : nil } ?? false
            if !gone { Log.info("Desktop 没在 40 秒内退出"); return false }
            Thread.sleep(forTimeInterval: 1)
        }
        let r = run("/usr/bin/open", ["-a", "Claude", "--args", "--claude-hybrid-switch-org=\(orgUuid)"])
        return r.ok
    }
}
