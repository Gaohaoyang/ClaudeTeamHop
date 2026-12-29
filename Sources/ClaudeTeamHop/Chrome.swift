import AppKit

/// Claude in Chrome follows the org of claude.ai in the same Chrome profile once its
/// follow-site mode is on. ClaudeTeamHop turns that mode on once (the `followOnFor` key) and then
/// moves claude.ai in Chrome to the target org; the extension re-authorizes itself silently.
/// It does so at the switch, or later when Desktop's connection to the extension is still
/// signed in to the team it left (`Switcher.ChromeStep`). The fallback rewrites `tokenOrg`
/// with Chrome quit.
enum Chrome {
    static let bundleID = "com.google.Chrome"
    static let binary = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    /// Never a real org, so the extension never clears it (it drops `followOnFor` only when the
    /// value equals "<its current org>/<account>").
    static let followSeedOrg = "00000000-0000-4000-8000-000000000000"

    /// The user's own Chrome, nil when only other ones run. Automation tools start extra Chrome
    /// processes with the same bundle id; those must not be driven or quit.
    static var app: NSRunningApplication? {
        let all = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
        let commands = all.map { run("/bin/ps", ["-ww", "-o", "command=", "-p", "\($0.processIdentifier)"], timeout: 5).out }
        return usersIndex(among: commands).map { all[$0] }
    }

    static func usersIndex(among commands: [String]) -> Int? { commands.firstIndex(where: isUsers) }

    /// An automated Chrome is headless, takes a debugger or has a data folder of its own.
    static func isUsers(command: String) -> Bool {
        !["--user-data-dir", "--remote-debugging", "--headless"].contains { command.contains($0) }
    }

    /// `-n`: without it `open` takes any running Chrome, an automated one too, for the app being
    /// open already, drops the arguments and starts nothing. With the user's own Chrome running,
    /// the new process hands over to it and exits.
    static func openArguments(_ more: [String], profile: String) -> [String] {
        ["-n", "-a", "Google Chrome", "--args", "--profile-directory=\(profile)"] + more
    }

    struct ExtensionState {
        var accountUuid: String?
        var tokenOrg: String?
        var followOnFor: String?
        var siteFollowOrg: String?
        var followEnabled: Bool { followOnFor != nil }
    }

    static func extensionState(_ cfg: Config) -> ExtensionState? {
        let folder = Paths.extensionStorage(profile: cfg.profile)
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        guard let v = Helper.read(cfg, folder: folder, keys: ["accountUuid", "tokenOrg", "followOnFor", "siteFollow"]) else { return nil }
        return ExtensionState(
            accountUuid: v["accountUuid"] as? String,
            tokenOrg: (v["tokenOrg"] as? [String: Any])?["uuid"] as? String,
            followOnFor: v["followOnFor"] as? String,
            siteFollowOrg: (v["siteFollow"] as? [String: Any])?["orgUuid"] as? String)
    }

    static func waitForExtension(org: String, cfg: Config, timeout: TimeInterval) -> Bool {
        waitFor(timeout, every: 2) { extensionState(cfg)?.tokenOrg == org ? true : nil } ?? false
    }

    // MARK: claude.ai in Chrome

    /// Opens `url` in a new window of the extension's profile, on the current desktop (the
    /// accessibility API only sees windows on the current Space).
    static func openWindow(_ url: String, cfg: Config) {
        if app != nil {
            // A second launch hands the URL to the running Chrome and exits.
            run(binary, ["--profile-directory=\(cfg.profile)", "--new-window", url], timeout: 20)
        } else {
            run("/usr/bin/open", openArguments(["--new-window", url], profile: cfg.profile), timeout: 20)
        }
    }

    static func claudeWindow(_ ax: AXUIElement, excluding: [AXUIElement]) -> AXUIElement? {
        AX.windows(ax).first { w in
            let t = AX.str(w, kAXTitleAttribute)
            return t.contains("Claude") && !t.contains("Incognito") && !excluding.contains { CFEqual($0, w) }
        }
    }

    /// Opens claude.ai in its own window of the extension's profile, switches its org through
    /// the page menu, and closes that window.
    static func switchClaudeAi(to team: Team, cfg: Config) -> MenuOutcome {
        let before: [AXUIElement] = app.map { AX.windows(AX.appElement($0)) } ?? []
        openWindow("https://claude.ai/new", cfg: cfg)
        guard let app = waitFor(15, { Chrome.app }) else { return .failed("Chrome 没有启动") }
        let ax = AX.appElement(app, enhanced: true)
        defer { AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        guard let window = waitFor(20, every: 0.5, { claudeWindow(ax, excluding: before) }) else {
            return .failed("没等到 claude.ai 窗口")
        }
        let outcome = OrgMenu.switchTo(team.name, names: cfg.names, app: ax, pid: app.processIdentifier,
                                       roots: { [window] }, waitForButton: 25)
        if outcome == .switched { Thread.sleep(forTimeInterval: 3) }  // the page writes the cookie and reloads
        closeWindow(window)
        return outcome
    }

    /// Reads the org list from claude.ai's menu in Chrome without switching (a self-test).
    static func probe(_ cfg: Config) -> [String]? {
        let before: [AXUIElement] = app.map { AX.windows(AX.appElement($0)) } ?? []
        openWindow("https://claude.ai/new", cfg: cfg)
        guard let app = waitFor(15, { Chrome.app }) else { return nil }
        let ax = AX.appElement(app, enhanced: true)
        defer { AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        guard let window = waitFor(20, every: 0.5, { claudeWindow(ax, excluding: before) }) else { return nil }
        let names = OrgMenu.discover(names: cfg.names, app: ax, pid: app.processIdentifier, roots: { [window] })
        closeWindow(window)
        return names
    }

    /// Closes the window ClaudeTeamHop opened with its close button.
    static func closeWindow(_ window: AXUIElement) {
        if let b = AX.attr(window, kAXCloseButtonAttribute) {
            _ = AX.press(b as! AXUIElement)
        } else {
            Log.info("claude.ai 窗口没有关闭按钮，留着没关")
        }
    }

    // MARK: Chrome restarts (one-time setup and the fallback)

    static func quit() -> Bool {
        guard let app else { return true }
        app.terminate()
        let gone = waitFor(90, every: 0.5) { app.isTerminated ? true : nil } ?? false
        if !gone { return false }
        // Wait for the extension database lock to go.
        Thread.sleep(forTimeInterval: 1.5)
        return true
    }

    static func relaunch(_ cfg: Config) {
        run("/usr/bin/open", openArguments(["--restore-last-session"], profile: cfg.profile), timeout: 20)
    }

    static func backupStorage(_ cfg: Config) {
        let src = Paths.extensionStorage(profile: cfg.profile)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let dst = Paths.backupDir.appendingPathComponent("ext-\(f.string(from: Date()))")
        try? FileManager.default.createDirectory(at: Paths.backupDir, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: src, to: dst)
        Log.info("扩展存储已备份到 \(dst.path)")
    }

    /// Quits Chrome, edits the extension storage, relaunches Chrome restoring its tabs.
    static func editWithChromeQuit(_ cfg: Config, set: [String: Any], delete: [String]) -> Bool {
        guard quit() else { Log.info("Chrome 没有退出（可能有下载或弹窗挡住），已放弃"); return false }
        backupStorage(cfg)
        let ok = Helper.write(cfg, folder: Paths.extensionStorage(profile: cfg.profile), set: set, delete: delete)
        relaunch(cfg)
        if waitFor(20, { app }) == nil { Log.info("Chrome 退出后没有重新打开，请手动打开它") }
        return ok
    }

    /// One-time: turn on the extension's follow-claude.ai mode.
    static func enableFollow(_ cfg: Config) -> Bool {
        guard let state = extensionState(cfg), let account = state.accountUuid else {
            Log.info("读不到扩展的登录信息（扩展没登录？）"); return false
        }
        if state.followEnabled { return true }
        return editWithChromeQuit(cfg, set: ["followOnFor": "\(followSeedOrg)/\(account)"], delete: [])
    }

    /// Fallback: point the extension at the target org; it re-authorizes into it on launch.
    static func forceOrg(_ orgUuid: String, cfg: Config) -> Bool {
        editWithChromeQuit(cfg, set: ["tokenOrg": ["hybrid": false, "uuid": orgUuid]],
                           delete: ["diskRefreshToken", "siteFollow"])
    }
}
