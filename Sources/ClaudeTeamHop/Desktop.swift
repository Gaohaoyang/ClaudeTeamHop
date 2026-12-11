import AppKit

/// Claude Desktop: switches its org through its own account menu (no restart), with a
/// relaunch into the target org as the fallback.
enum Desktop {
    static let bundleID = "com.anthropic.claudefordesktop"

    static var app: NSRunningApplication? { AX.runningApp(bundleID) }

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
