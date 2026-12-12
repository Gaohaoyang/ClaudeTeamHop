import Foundation

struct SwitchOptions {
    var relay = true
    /// Relaunch Desktop into the target org when its menu cannot be driven (needs the org id).
    var restartFallback = false
    /// Restart Chrome and rewrite the extension's org when it does not follow.
    var forceChromeFallback = false
    /// What started the switch; written to the log and the report.
    var trigger = "命令行"
}

struct SwitchReport: Codable {
    var startedAt: String
    var trigger: String?
    var from: String
    var to: String
    var toOrg: String?
    var desktop: String
    var desktopOk: Bool
    var chrome: String
    var chromeOk: Bool
    var affected: [String]
    var limitBlocked: [String]
    var relay: String
    var relayPlan: String?
    var connectors: String
    var sessionSync: String
    var seconds: Int
    var summary: String
}

enum Switcher {
    /// Every session an org change hurt: the ones Desktop's log names, plus the ones whose
    /// record still shows a turn that was open when the change landed.
    static func affected(since: Date, cutAt: Date, from: String?, to: String?, logBytes: Int = 6_000_000) -> [(id: String, reason: String)] {
        var out = DesktopLog.affectedSessions(since: since, bytes: logBytes)
        for id in Sessions.openTurns(from: from, to: to, at: cutAt.addingTimeInterval(1)) {
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].reason = "interrupted" }
            else { out.append((id, "interrupted")) }
        }
        return out
    }

    static func status(_ cfg: Config) -> String {
        let desktopOrg = DesktopLog.currentOrg()
        let ext = Chrome.extensionState(cfg)
        var lines = [
            "Desktop：\(cfg.name(of: desktopOrg))",
            "Chrome 扩展：\(ext.map { cfg.name(of: $0.tokenOrg) } ?? "读不到")" + (ext?.followEnabled == true ? "（跟随已开）" : "（跟随未开，需做一次性准备）"),
            "辅助功能权限：\(AX.trusted ? "有" : "没有")",
            "LevelDB 辅助脚本：\(Helper.installed ? "已装" : "未装")",
            "已知 team：\(cfg.teams.map { $0.name + ($0.orgUuid == nil ? "（ID 待学习）" : "") }.joined(separator: "、"))",
        ]
        let blocked = DesktopLog.limitBlockedSessions()
        if !blocked.isEmpty { lines.append("卡在额度上的会话：\(blocked.count) 个") }
        return lines.joined(separator: "\n")
    }

    /// Reads the org list from Desktop's account menu and saves it to the config.
    static func discoverTeams(_ cfg: inout Config) -> [String]? {
        guard let app = Desktop.app else { return nil }
        let ax = AX.appElement(app)
        Thread.sleep(forTimeInterval: 0.4)
        var names = OrgMenu.discover(names: cfg.names, app: ax, pid: app.processIdentifier, roots: { AX.windows(ax) })
        if names == nil {
            Thread.sleep(forTimeInterval: 1)
            names = OrgMenu.discover(names: cfg.names, app: ax, pid: app.processIdentifier, roots: { AX.windows(ax) })
        }
        guard let names else { return nil }
        cfg.merge(discovered: names)
        return names
    }

    /// Desktop first, then Chrome, then the relay. Every step is checked against Desktop's log
    /// or the extension's storage; a failed step is reported, never skipped silently.
    static func run(to target: Team, cfg inCfg: Config, options: SwitchOptions = SwitchOptions()) -> SwitchReport {
        var cfg = inCfg
        var team = target
        let t0 = Date()
        let fromOrg = DesktopLog.currentOrg()
        let fromName = cfg.name(of: fromOrg)
        Log.info("开始切换：\(fromName) → \(team.name)｜原因：\(options.trigger)")
        let limited = DesktopLog.limitBlockedSessions()
        var switched = false
        var sessionSync = "未同步"

        // 1. Desktop
        var desktop = ""
        var desktopOk = false
        if let uuid = team.orgUuid, fromOrg == uuid {
            desktop = "已经在 \(team.name)"
            desktopOk = true
        } else {
            // Desktop loads only the target org's session folder when it switches, so bring the
            // current team's sessions over first.
            if let from = fromOrg, let to = team.orgUuid {
                let r = Sessions.sync(from: from, to: to)
                sessionSync = r.text
                Log.info("会话同步到 \(team.name)：\(r.text)")
            }
            let outcome = Desktop.switchViaMenu(to: team, cfg: cfg)
            Log.info("Desktop 菜单：\(outcome.text)")
            if outcome == .alreadyThere {
                desktopOk = true; desktop = "已经在 \(team.name)"
                if team.orgUuid == nil, let cur = fromOrg { cfg.learn(name: team.name, uuid: cur); team.orgUuid = cur }
            } else if outcome == .switched, let landed = DesktopLog.waitForOrgChange(since: t0, timeout: 25) {
                switched = true
                if team.orgUuid == nil || team.orgUuid == landed {
                    if team.orgUuid == nil {
                        cfg.learn(name: team.name, uuid: landed); team.orgUuid = landed
                        if let from = fromOrg { sessionSync = Sessions.sync(from: from, to: landed).text + "（切换后补同步，需重开 Desktop 才显示）" }
                    }
                    desktopOk = true; desktop = "已切到 \(team.name)（未重启）"
                } else {
                    desktop = "Desktop 切到了 \(cfg.name(of: landed))，不是 \(team.name)"
                }
            } else if options.restartFallback, let uuid = team.orgUuid {
                Log.info("菜单方式没成功，改用重启 Desktop")
                let restartAt = Date()
                if Desktop.switchViaRestart(to: uuid),
                   DesktopLog.waitForOrgChange(since: restartAt, timeout: 90) == uuid || DesktopLog.currentOrg() == uuid {
                    desktopOk = true; switched = true; desktop = "已切到 \(team.name)（重启 Desktop）"
                } else {
                    desktop = "重启 Desktop 后仍未切到 \(team.name)"
                }
            } else {
                desktop = outcome == .switched ? "点了切换，但 25 秒内日志没出现 Org changed" : outcome.text
            }
        }
        Log.info("Desktop：\(desktop)")

        // 2. Chrome extension
        var chrome = ""
        var chromeOk = false
        if desktopOk, let uuid = team.orgUuid {
            let ext = Chrome.extensionState(cfg)
            if ext?.tokenOrg == uuid {
                chromeOk = true; chrome = "扩展已在 \(team.name)"
            } else if ext?.followEnabled != true && !options.forceChromeFallback {
                chrome = "扩展的跟随模式没开，先在菜单里做一次性准备"
            } else {
                var outcome = MenuOutcome.failed("跳过")
                if ext?.followEnabled == true {
                    outcome = Chrome.switchClaudeAi(to: team, cfg: cfg)
                    Log.info("Chrome claude.ai 菜单：\(outcome.text)")
                    if !outcome.isFailure, Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 40) {
                        chromeOk = true; chrome = "扩展已跟到 \(team.name)（未重启 Chrome）"
                    }
                }
                if !chromeOk && options.forceChromeFallback {
                    Log.info("扩展没跟上，改用重启 Chrome 强制切换")
                    if Chrome.forceOrg(uuid, cfg: cfg), Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 60) {
                        chromeOk = true; chrome = "扩展已切到 \(team.name)（重启了 Chrome）"
                    } else {
                        chrome = "重启 Chrome 后扩展仍不在 \(team.name)"
                    }
                } else if !chromeOk {
                    chrome = outcome.isFailure ? "Chrome 里没切成：\(outcome.text)" : "40 秒内扩展没跟上"
                }
            }
        } else {
            chrome = "Desktop 没切成，Chrome 不动"
        }
        Log.info("Chrome：\(chrome)")

        // 2b. A team Desktop has not used for a while may need a fresh sign-in before Claude Code
        // can run there ("Sign in again to continue"; main.log: session_stale_relogin). Point the
        // user at it and hold the relay until the sign-in is done, so the messages are not typed
        // into sessions that cannot start yet.
        var signIn = "不需要"
        if switched, let org = team.orgUuid {
            let stale = waitFor(6, every: 1) {
                DesktopLog.lines(since: t0).contains { $0.contains("session_stale_relogin") } ? true : nil
            }
            if stale != nil {
                let signedIn = { DesktopLog.lines(since: t0).contains { $0.contains("obtained new token for orgId=\(org)") } }
                if !signedIn() {
                    notify("ClaudeTeamHop · 需要重新登录",
                           "\(team.name) 要你重新登录一次：点 Desktop 里的「Sign in again」。登录后我再让被打断的会话继续。")
                    Desktop.app?.activate(options: [.activateAllWindows])
                    let t = Date()
                    let ok = waitFor(600, every: 2) { signedIn() ? true : nil } != nil
                    let secs = Int(Date().timeIntervalSince(t))
                    signIn = ok ? "等你重新登录（\(secs / 60)m\(secs % 60)s）" : "10 分钟内没登录，Desktop 会在你登录后补发卡住的消息"
                } else {
                    signIn = "已重新登录"
                }
                Log.info("登录：\(signIn)")
            }
        }

        // 3. Relay to sessions the switch hurt, and to sessions stuck on a usage limit
        var affected: [(id: String, reason: String)] = []
        var relay = "无需接力"
        var planPath: String?
        if switched {
            Thread.sleep(forTimeInterval: 2)
            let cutAt = DesktopLog.lastOrgChange().map(\.at).flatMap { $0 >= t0.addingTimeInterval(-1) ? $0 : nil } ?? Date()
            affected = Switcher.affected(since: t0, cutAt: cutAt, from: fromOrg, to: team.orgUuid)
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let plan = Relay.makePlan(to: team, affected: affected, limited: desktopOk ? limited : [], fromName: fromName,
                                      relayID: f.string(from: t0), cutAt: cutAt)
            if !plan.sessions.isEmpty && options.relay && (cfg.relayEnabled ?? true) {
                let file = Paths.logDir.appendingPathComponent("relay-\(f.string(from: t0)).json")
                writeJSON(plan, to: file)
                planPath = file.path
                Thread.sleep(forTimeInterval: 3)  // let Desktop finish reloading its sessions
                relay = Relay.deliver(plan)
            } else if !plan.sessions.isEmpty {
                relay = "接力已关闭（\(plan.sessions.count) 个会话待继续）"
            }
        }
        Log.info("接力：\(relay)")

        // 4. Connectors: they are signed in per org; point out what the new team is missing.
        var connectors = "未检查"
        if desktopOk, let uuid = team.orgUuid, let list = Connectors.list(orgUuid: uuid) {
            let connected = Set(list.filter { $0.status == "connected" }.map(\.name))
            let missing = (cfg.coreConnectors ?? []).filter { !connected.contains($0) }
            let broken = list.filter { $0.status == "needs_reconnect" && (cfg.coreConnectors ?? []).contains($0.name) }.map(\.name)
            let need = missing + broken.filter { !missing.contains($0) }
            let notAllowed = Set(list.filter { !$0.canConnect }.map(\.name))
            let fixable = need.filter { !notAllowed.contains($0) }
            let blocked = need.filter { notAllowed.contains($0) }
            if need.isEmpty {
                connectors = "常用 connector 都已连好"
            } else {
                var parts: [String] = []
                if !fixable.isEmpty {
                    var p = "\(team.name) 里还要连：\(fixable.joined(separator: "、"))"
                    if chromeOk {
                        Chrome.openWindow("https://claude.ai/settings/connectors", cfg: cfg)
                        Chrome.app?.activate()  // the relay leaves Desktop in front; bring the page up
                        p += "（已在 Chrome 打开 connector 设置页并放到最前面：点它们旁边的 Connect 授权一次，以后切回来就不用再连）"
                    }
                    parts.append(p)
                }
                if !blocked.isEmpty {
                    parts.append("\(team.name) 没开放 \(blocked.joined(separator: "、"))，你自己连不了，要 team 管理员开")
                }
                connectors = parts.joined(separator: "；")
                notify("ClaudeTeamHop · connector", connectors)
            }
        }
        Log.info("Connector：\(connectors)")

        let secs = Int(Date().timeIntervalSince(t0))
        let summary = (desktopOk && chromeOk ? "已切到 \(team.name)" : "切换未完成") + "｜原因：\(options.trigger)｜会话：\(sessionSync)｜Desktop：\(desktop)｜Chrome：\(chrome)｜登录：\(signIn)｜接力：\(relay)｜Connector：\(connectors)"
        let report = SwitchReport(startedAt: Log.stamp(t0), trigger: options.trigger, from: fromName, to: team.name, toOrg: team.orgUuid,
                                  desktop: desktop, desktopOk: desktopOk, chrome: chrome, chromeOk: chromeOk,
                                  affected: affected.map { "\($0.id) (\($0.reason))" }, limitBlocked: limited,
                                  relay: relay, relayPlan: planPath, connectors: connectors, sessionSync: sessionSync, seconds: secs, summary: summary)
        writeJSON(report, to: Paths.logDir.appendingPathComponent("last-switch.json"))
        Log.info("完成（\(secs / 60)m\(secs % 60)s）：\(summary)")
        return report
    }
}
