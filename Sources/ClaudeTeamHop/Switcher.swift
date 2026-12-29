import Foundation

struct SwitchOptions {
    var relay = true
    /// Relaunch Desktop into the target org when its menu cannot be driven (needs the org id).
    var restartFallback = false
    /// Restart Chrome and rewrite the extension's org when it does not follow.
    var forceChromeFallback = false
    /// What started the switch; written to the log and the report.
    var trigger = "命令行"
    /// Use the target team's free reset as soon as Desktop is on it (the fallback when no team
    /// could be switched to as it was; see `Policy.resetFallback`).
    var resetThere = false
    /// Go on with this model ("claude-opus-5-6") on the target team: no team has room for the
    /// models named in `modelNames` (Fable). The relay moves the sessions on one of them, or
    /// stopped by its week, to it first.
    var otherModel: String?
    var modelNames: [String] = []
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
    /// Set while the extension is left on this org on purpose, waiting for Desktop to dial its
    /// connection to Chrome again (see `Switcher.ChromeStep`); nil once it has followed.
    var chromeHeldOn: String? = nil
    var affected: [String]
    var limitBlocked: [String]
    var relay: String
    var relayPlan: String?
    var connectors: String
    var sessionSync: String
    var seconds: Int
    var summary: String
    /// What came of the target's free reset, when the switch was to use it.
    var reset: String? = nil

    /// Ends a hold: records what became of Chrome, in the summary too.
    mutating func closeHold(chrome text: String, ok: Bool) {
        summary = summary.replacingOccurrences(of: "Chrome：\(chrome)", with: "Chrome：\(text)")
        chrome = text
        chromeOk = ok
        chromeHeldOn = nil
    }
}

enum Switcher {
    // MARK: - Chrome and Desktop's connection to it

    /// What a switch does with Chrome.
    enum ChromeStep: Equatable {
        /// Move claude.ai in Chrome, and so the extension, to the target now.
        case move
        /// Leave the extension on `org`: Desktop's connection to the relay was made before the
        /// switch and still carries that org, so that is where Desktop's sessions reach the
        /// extension. Moving it now would cut them off from Chrome until Desktop dials again.
        case hold(org: String)
    }

    static func chromeStep(target: String, bridge: DesktopLog.Bridge, extensionOrg: String?) -> ChromeStep {
        if let held = bridge.org, held != target, extensionOrg == held { return .hold(org: held) }
        return .move
    }

    /// Whether Desktop should be restarted once it is on `target`, so that its sessions reach
    /// Chrome there at once: its connection to Chrome is signed in on another org, and Desktop
    /// dials again only when the relay drops that connection (every 40 min to 4 h) or after a
    /// restart, at the first use of Chrome.
    /// Whether to use the target's free reset now: asked for, and Desktop is on that team. It
    /// comes before the relay, which would otherwise wake sessions into the limit again.
    static func usesResetThere(_ options: SwitchOptions, desktopOk: Bool, desktopOn: String?, target: String?) -> Bool {
        options.resetThere && desktopOk && desktopOn != nil && desktopOn == target
    }

    static func restartForChrome(target: String, bridge: DesktopLog.Bridge) -> Bool {
        bridge.org.map { $0 != target } ?? false
    }

    /// How long after a switch the next automatic one may start: long enough for the usage of the
    /// new team to be read, short enough to act before it runs out. A team can be used up within
    /// 20 minutes of being switched to (12-15: 0% to its 5-hour limit in 16 minutes), so this is
    /// no longer a 20-minute rest after a switch that worked. One that failed is tried again too.
    static func autoCooldown(desktopOk: Bool) -> TimeInterval { 2 * 60 }

    /// Whether a Chrome left on `held` can follow now: Desktop no longer has the connection
    /// that carried that org (it dialed again, or none is up), or Desktop is back on `held`.
    static func followDue(held: String, bridge: DesktopLog.Bridge, desktopOrg: String?) -> Bool {
        bridge.org != held || desktopOrg == held
    }

    /// Desktop's connection to Claude in Chrome as its log shows it; none while Desktop is not running.
    static func bridgeNow(currentOrg: String? = DesktopLog.currentOrg()) -> DesktopLog.Bridge {
        Desktop.app == nil ? DesktopLog.Bridge() : DesktopLog.bridge(currentOrg: currentOrg)
    }

    static func describe(_ bridge: DesktopLog.Bridge, _ cfg: Config) -> String {
        guard let at = bridge.dialedAt else { return "现在没连着，下次用 Chrome 时按 Desktop 当时的 team 连" }
        return "\(Log.stamp(at)) 建的，登录在 \(cfg.name(of: bridge.org))，" + (bridge.extensionOn ? "连着扩展" : "没连着扩展")
    }

    /// Once the extension is on `org`: what Desktop's own log says about reaching it there.
    static func reach(_ org: String, _ cfg: Config) -> String {
        var bridge = bridgeNow()
        guard let on = bridge.org else { return "Desktop 现在没连 Chrome，下次用时会连上" }
        guard on == org else {
            return "但 Desktop 连 Chrome 的那条连接还登录在 \(cfg.name(of: on))，等它重连（通常几小时内）会话才用得了 Chrome"
        }
        if !bridge.extensionOn {
            bridge = waitFor(20, every: 2) { () -> DesktopLog.Bridge? in
                let b = bridgeNow()
                return b.extensionOn || b.org != org ? b : nil
            } ?? bridge
        }
        return bridge.extensionOn ? "Desktop 已连上扩展" : "但 Desktop 的日志里 20 秒内没看到扩展连上"
    }

    static let reportFile = Paths.logDir.appendingPathComponent("last-switch.json")

    static func lastReport() -> SwitchReport? {
        (try? Data(contentsOf: reportFile)).flatMap { try? JSONDecoder().decode(SwitchReport.self, from: $0) }
    }

    /// The org the last switch left Chrome on, while Chrome still waits to follow.
    static func chromeHeld() -> String? { lastReport()?.chromeHeldOn }

    /// nil when no switch has left Chrome behind; otherwise whether it can follow now.
    static func chromeFollowDue() -> Bool? {
        guard let held = chromeHeld() else { return nil }
        let org = DesktopLog.currentOrg()
        return followDue(held: held, bridge: bridgeNow(currentOrg: org), desktopOrg: org)
    }

    enum ChromeFollow: Equatable {
        /// No switch has left Chrome behind.
        case nothing
        /// Not yet, and why.
        case waiting(String)
        case done(String)
        case failed(String)

        var text: String {
            switch self {
            case .nothing: return "没有等着跟过去的 Chrome"
            case .waiting(let why): return "还不能跟：\(why)"
            case .done(let what): return what
            case .failed(let why): return "没跟过去：\(why)"
            }
        }
    }

    /// The Chrome half of a switch that held the extension back: once Desktop has dialed its
    /// connection to Chrome again, moves claude.ai in Chrome to the org Desktop is on.
    /// `willMove` runs right before Chrome's menu is driven.
    static func followChrome(_ cfg: Config, willMove: () -> Void = {}) -> ChromeFollow {
        guard var report = lastReport(), let marked = report.chromeHeldOn else { return .nothing }
        guard let org = DesktopLog.currentOrg() else { return .waiting("读不到 Desktop 在哪个 team") }
        guard let ext = Chrome.extensionState(cfg) else { return .waiting("读不到扩展的状态") }
        let name = cfg.name(of: org)
        func close(_ text: String) -> ChromeFollow {
            report.closeHold(chrome: text, ok: true)
            writeJSON(report, to: reportFile)
            Log.info("Chrome：\(text)")
            return .done(text)
        }
        if ext.tokenOrg == org { return close("扩展已在 \(name)；" + reach(org, cfg)) }
        let bridge = bridgeNow(currentOrg: org)
        if case .hold(let held) = chromeStep(target: org, bridge: bridge, extensionOrg: ext.tokenOrg) {
            if held != marked { report.chromeHeldOn = held; writeJSON(report, to: reportFile) }
            return .waiting("Desktop 连 Chrome 的那条连接还登录在 \(cfg.name(of: held))")
        }
        if screenLocked() { return .waiting("屏幕锁着，解锁后再切 Chrome") }
        guard let team = cfg.team(uuid: org) else { return .failed("配置里没有 Desktop 现在的 team（\(name)）") }
        guard ext.followEnabled else { return .failed("扩展的跟随模式没开") }
        Log.info("Desktop 连 Chrome 的连接：\(describe(bridge, cfg))；把留在 \(cfg.name(of: ext.tokenOrg)) 的扩展跟到 \(name)")
        willMove()
        let outcome = Chrome.switchClaudeAi(to: team, cfg: cfg)
        Log.info("Chrome claude.ai 菜单：\(outcome.text)")
        guard !outcome.isFailure else { return .failed("Chrome 里没切成：\(outcome.text)") }
        guard Chrome.waitForExtension(org: org, cfg: cfg, timeout: 40) else { return .failed("40 秒内扩展没跟上") }
        return close("扩展已跟到 \(name)（Desktop 重连后补切，未重启 Chrome）；" + reach(org, cfg))
    }

    /// Stops waiting for Chrome to follow after it failed too often, and records why.
    static func giveUpChromeFollow(_ why: String) {
        guard var report = lastReport(), report.chromeHeldOn != nil else { return }
        let text = "扩展没跟到 Desktop 的 team：\(why)"
        report.closeHold(chrome: text, ok: false)
        writeJSON(report, to: reportFile)
        Log.info("Chrome：\(text)")
    }

    /// Every session an org change hurt: the ones Desktop's log names, the ones whose record
    /// still shows a turn that was open when the change landed, and the ones with a timer set.
    static func affected(since: Date, cutAt: Date, from: String?, to: String?, logBytes: Int = 6_000_000) -> [(id: String, reason: String)] {
        var out = DesktopLog.affectedSessions(since: since, bytes: logBytes)
        for id in Sessions.openTurns(from: from, to: to, at: cutAt.addingTimeInterval(1)) {
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].reason = "interrupted" }
            else { out.append((id, "interrupted")) }
        }
        let closed = DesktopLog.closedSessions(in: DesktopLog.lines(since: since, bytes: logBytes), at: cutAt)
        return adding(timersOf: closed, to: out) { id in
            let rec = Relay.sessionRecord(id, preferOrg: to ?? "")
            return !Sessions.movedOn(rec, since: cutAt.addingTimeInterval(1))
                && Timers.pending(transcript: Relay.transcriptPath(rec), at: cutAt)
        }
    }

    /// Adds the sessions the change closed that had a timer still to come (`Timers`): nothing of
    /// theirs was cut off, but the timer stands still until the session is opened again.
    static func adding(timersOf closed: [String], to found: [(id: String, reason: String)],
                       pending: (String) -> Bool) -> [(id: String, reason: String)] {
        found + closed.filter { id in !found.contains { $0.id == id } && pending(id) }.map { (id: $0, reason: "timers") }
    }

    static func status(_ cfg: Config) -> String {
        let desktopOrg = DesktopLog.currentOrg()
        let ext = Chrome.extensionState(cfg)
        let bridge = bridgeNow()
        var chromeNote = ""
        if let on = bridge.org, let extOrg = ext?.tokenOrg {
            if extOrg == on, on != desktopOrg {
                chromeNote = "\n　扩展先留在 \(cfg.name(of: on))，会话照常能用 Chrome；Desktop 重连后" + (chromeHeld() != nil ? "自动" : "要") + "跟到 \(cfg.name(of: desktopOrg))"
            } else if extOrg != on, !bridge.extensionOn {
                chromeNote = "\n　扩展不在这条连接登录的 team 上，会话现在用不了 Chrome；Desktop 重连（通常几小时内）后才连得上"
            }
        }
        var lines = [
            "Desktop：\(cfg.name(of: desktopOrg))",
            "Chrome 扩展：\(ext.map { cfg.name(of: $0.tokenOrg) } ?? "读不到")" + (ext?.followEnabled == true ? "（跟随已开）" : "（跟随未开，需做一次性准备）"),
            "Desktop 连 Chrome 的连接：\(describe(bridge, cfg))" + chromeNote,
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

    /// The model changes that go with the relay. On the other model (`options.otherModel`): the
    /// sessions it continues that are on a model with a week of its own, or that such a week
    /// stopped. Otherwise, sessions moved to the other model earlier go back to the model they
    /// were on, when the target team has room for it; idle ones too, as no turn runs after a switch.
    static func modelChanges(_ plan: Relay.Plan, options: SwitchOptions, to team: Team,
                             blocked: [(id: String, message: String)], cfg: Config) -> [Relay.ModelSet] {
        let org = team.orgUuid
        if let other = options.otherModel {
            let sessions = plan.sessions.map { item in
                (id: item.sessionId, title: item.title, model: Models.of(item.sessionId, org: org),
                 byModel: blocked.contains { $0.id == item.sessionId && DesktopLog.byModel($0.message, models: options.modelNames) })
            }
            return Models.toOther(sessions, other: other, names: options.modelNames)
        }
        let moved = Models.moved()
        guard !moved.isEmpty, let org else { return [] }
        let u = Usage.usage(orgUuid: org, name: team.name)
        guard u.error == nil, (u.modelPeak?.utilization ?? 0) < cfg.policy.targetWeeklyMax else {
            Log.info("\(team.name) 的 \(u.modelPeak?.name ?? "Fable") 周额度不够（或读不到），\(moved.count) 个换到别的模型的会话先不换回")
            return []
        }
        return Models.backChanges(org: org, other: Models.id(cfg.otherModelName))
    }

    enum SignInWait: Equatable { case none, wait, signedIn }

    /// Whether the relay waits for the user to sign in again: only while Desktop shows a prompt
    /// for it, whatever its log says, or the sign-in that prompt opened is under way.
    static func signInWait(staleInLog: Bool, signedIn: Bool, promptShown: Bool, underway: Bool) -> SignInWait {
        if signedIn { return .signedIn }
        return promptShown || underway ? .wait : .none
    }

    /// Whether Desktop is in the middle of a sign-in, by its log: at the login page or in the
    /// browser window for it, and not out of those pages yet.
    static func signInUnderway(_ lines: [String]) -> Bool {
        let last = lines.last { $0.contains("[signin] window") || $0.contains("[Auth] Starting ASWebAuth") }
        return last.map { !$0.contains("left the sign in pages") } ?? false
    }

    /// Desktop first, then Chrome, then the relay. Every step is checked against Desktop's log
    /// or the extension's storage; a failed step is reported, never skipped silently.
    static func run(to target: Team, cfg inCfg: Config, options: SwitchOptions = SwitchOptions()) -> SwitchReport {
        var cfg = inCfg
        var team = target
        var options = options
        let t0 = Date()
        let fromOrg = DesktopLog.currentOrg()
        let fromName = cfg.name(of: fromOrg)
        Log.info("开始切换：\(fromName) → \(team.name)｜原因：\(options.trigger)")
        let blocked = DesktopLog.limitBlocked()
        let limited = blocked.map(\.id)
        // Sessions an earlier switch has not continued yet: they go on where this one lands.
        let held = HeldRelay.load()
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
        // 1b. Desktop's connection to Chrome stays signed in on the org it was dialed on; Desktop
        // dials again on the new org after a restart. The org change has cut every running turn
        // already, so the restart costs a few seconds and lets Chrome follow now instead of
        // hours later.
        var restarted = false
        if switched, desktopOk, let uuid = team.orgUuid {
            let bridge = bridgeNow()
            if restartForChrome(target: uuid, bridge: bridge) {
                Log.info("Desktop 连 Chrome 的连接：\(describe(bridge, cfg))；重启 Desktop，让它按 \(team.name) 重连")
                let r = Desktop.restart()
                if r.ok, DesktopLog.currentOrg() == uuid {
                    restarted = true
                    desktop = "已切到 \(team.name)，并重启了 Desktop（\(r.text)），让它连 Chrome 时按 \(team.name) 登录"
                } else if r.ok {
                    desktop += "；重启 Desktop 后它在 \(cfg.name(of: DesktopLog.currentOrg()))，不在 \(team.name)"
                    desktopOk = false
                } else {
                    desktop += "；没重启 Desktop：\(r.text)"
                }
            }
        }
        Log.info("Desktop：\(desktop)")

        // 2. Chrome extension. It goes where Desktop's connection to it is signed in, which
        // after the switch may still be the team Desktop just left (see `ChromeStep`).
        var chrome = ""
        var chromeOk = false
        var chromeHeldOn: String?
        if desktopOk, let uuid = team.orgUuid {
            let ext = Chrome.extensionState(cfg)
            let bridge = bridgeNow()
            Log.info("Desktop 连 Chrome 的连接：\(describe(bridge, cfg))")
            if case .hold(let held) = chromeStep(target: uuid, bridge: bridge, extensionOrg: ext?.tokenOrg) {
                chromeOk = true; chromeHeldOn = held
                chrome = "扩展先留在 \(cfg.name(of: held))：Desktop 连 Chrome 的那条连接是切换前建的、还登录在那边，现在把扩展切走会话就用不了 Chrome；等 Desktop 重连（通常几小时内）后自动跟到 \(team.name)"
                    + (bridge.extensionOn ? "" : "（Desktop 的日志里，这条连接上现在没看到扩展）")
            } else if ext?.tokenOrg == uuid {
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
            // The extension being on the team is half of it: say whether Desktop reaches it there.
            if chromeOk, chromeHeldOn == nil { chrome += "；" + reach(uuid, cfg) }
        } else {
            chrome = "Desktop 没切成，Chrome 不动"
        }
        Log.info("Chrome：\(chrome)")

        // 2b. A team Desktop has not used for a while may need a fresh sign-in before Claude Code
        // can run there ("Sign in again to continue"). Point the user at it and hold the relay
        // until the sign-in is done, so the messages are not typed into sessions that cannot
        // start yet. Desktop's log calling the sign-in stale (session_stale_relogin) is not
        // enough: Desktop often goes on with another credential and shows nothing, and the
        // sessions run (12-17, 12-18: four switches waited 10 minutes for nothing). Only a
        // prompt on screen is a reason to wait.
        var signIn = "不需要"
        if switched, let org = team.orgUuid {
            let signedIn = { DesktopLog.lines(since: t0).contains { $0.contains("obtained new token for orgId=\(org)") } }
            let underway = { signInUnderway(DesktopLog.lines(since: t0)) }
            let stale = DesktopLog.lines(since: t0).contains { $0.contains("session_stale_relogin") }
            let first = waitFor(stale ? 8 : 1, every: 1) { () -> SignInWait? in
                let w = signInWait(staleInLog: stale, signedIn: signedIn(), promptShown: Desktop.signInShown(), underway: underway())
                return w == .none ? nil : w
            } ?? .none
            switch first {
            case .none:
                if stale {
                    signIn = "Desktop 日志说 \(team.name) 的登录过期了，但界面上没有要你登录的提示，会话照常能跑，不等"
                    Log.info("登录：\(signIn)")
                }
            case .signedIn:
                signIn = "已重新登录"
                Log.info("登录：\(signIn)")
            case .wait:
                notify("ClaudeTeamHop · 需要重新登录",
                       "\(team.name) 要你重新登录一次：点 Desktop 里的「Sign in again」。登录后我再让被打断的会话继续。")
                Desktop.app?.activate(options: [.activateAllWindows])
                let t = Date()
                // Until the sign-in is done, or the prompt has been gone a while with no sign-in
                // under way (a toast goes away by itself; Desktop holds typed messages until the
                // sign-in). Clicking the prompt takes it away too, and the sign-in in the browser
                // comes after that (12-21: given up on 4 seconds before it was done).
                var goneSince: Date?
                let ok = waitFor(600, every: 2) { () -> Bool? in
                    if signedIn() { return true }
                    if underway() || Desktop.signInShown() { goneSince = nil; return nil }
                    let since = goneSince ?? Date()
                    goneSince = since
                    return Date().timeIntervalSince(since) >= 20 ? false : nil
                }
                let secs = Int(Date().timeIntervalSince(t))
                signIn = ok == true ? "等你重新登录（\(secs / 60)m\(secs % 60)s）"
                    : ok == false ? "登录提示不见了，没等到重新登录（\(secs / 60)m\(secs % 60)s）；Desktop 会在你登录后补发卡住的消息"
                    : "10 分钟内没登录，Desktop 会在你登录后补发卡住的消息"
                Log.info("登录：\(signIn)")
            }
        }

        // 2b'. The approval Desktop may ask for on the new team (`Approval`). It is often over
        // within seconds (12-15: twice), so only one that stays is worth a word.
        if switched, let org = team.orgUuid {
            let given = { Approval.needed(since: t0, org: org) ? nil : true }
            if given() == nil, waitFor(10, every: 1, given) == nil {
                Log.info("确认：Desktop 在等你点「Approve Claude」窗口，点之前打不开会话；最多先等 10 分钟")
                notify("ClaudeTeamHop · 要你在 Desktop 里点一下确认",
                       "Desktop 弹出了「Approve Claude」窗口，你点了才能在 \(team.name) 里用会话。点完后我再让被打断的会话继续。")
                Desktop.app?.activate(options: [.activateAllWindows])
                let t = Date()
                let ok = waitFor(600, every: 2, given) != nil
                let text = ok ? "等你在 Desktop 里点了确认（\(mmss(Date().timeIntervalSince(t)))）" : "10 分钟内没点「Approve Claude」确认"
                signIn = signIn == "不需要" ? text : signIn + "；" + text
                Log.info("确认：\(text)")
            }
        }

        // 2c. The fallback target is at its limit: use its free reset before anyone runs there.
        var reset: String?
        if usesResetThere(options, desktopOk: desktopOk, desktopOn: DesktopLog.currentOrg(), target: team.orgUuid),
           let org = team.orgUuid {
            let r = Reset.run(org: org, name: team.name, policy: cfg.policy)
            reset = r.text
            // Without the reset, sessions told to go on with Fable there stop at once on its
            // limit. The other model can go on when only Fable's week is out.
            if r.outcome != .done, options.otherModel == nil {
                let names = cfg.policy.modelsOutAlone(Usage.usage(orgUuid: org, name: team.name))
                if !names.isEmpty {
                    options.otherModel = Models.id(cfg.otherModelName)
                    options.modelNames = names
                    Log.info("\(team.name) 的 \(names.joined(separator: "、")) 周额度用完了、又没重置成：会话换成 \(cfg.otherModelName) 后再继续")
                }
            }
        } else if options.resetThere {
            reset = "没用：Desktop 不在 \(team.name)"
        }
        if let reset { Log.info("免费重置：\(reset)") }

        // 3. Relay to sessions the switch hurt, and to sessions stuck on a usage limit
        var affected: [(id: String, reason: String)] = []
        var relay = "无需接力"
        var planPath: String?
        if switched {
            Thread.sleep(forTimeInterval: 2)
            let cutAt = DesktopLog.lastOrgChange().map(\.at).flatMap { $0 >= t0.addingTimeInterval(-1) ? $0 : nil } ?? Date()
            affected = Switcher.affected(since: t0, cutAt: cutAt, from: fromOrg, to: team.orgUuid)
            if desktopOk, let held {
                affected = Relay.adding(held.leftNow().sessions.map(\.sessionId), to: affected)
                HeldRelay.clear()
            }
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            var plan = Relay.makePlan(to: team, affected: affected, limited: desktopOk ? limited : [], fromName: fromName,
                                      relayID: f.string(from: t0), cutAt: cutAt)
            if desktopOk {
                plan = Relay.with(modelChanges(plan, options: options, to: team, blocked: blocked, cfg: cfg), plan, back: options.otherModel == nil)
            }
            if (!plan.sessions.isEmpty || plan.models != nil) && options.relay && (cfg.relayEnabled ?? true) {
                let file = Paths.logDir.appendingPathComponent("relay-\(f.string(from: t0)).json")
                writeJSON(plan, to: file)
                planPath = file.path
                if desktopOk, let org = team.orgUuid, Approval.needed(since: t0, org: org) {
                    HeldRelay(since: cutAt, org: org, plan: plan).save()
                    relay = "先留着：Desktop 还在等你点「Approve Claude」确认，点完后自动让 \(plan.sessions.count) 个会话继续"
                    notify("ClaudeTeamHop · 还在等你确认",
                           "「Approve Claude」窗口过 10 分钟会自己关掉。在 Desktop 里点 Approve 再打开它，点完后我自动让 \(plan.sessions.count) 个会话继续。")
                } else {
                    Thread.sleep(forTimeInterval: restarted ? 8 : 3)  // let Desktop finish reloading its sessions
                    relay = Relay.deliver(plan)
                }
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
                    if chromeOk, chromeHeldOn == nil {
                        Chrome.openWindow("https://claude.ai/settings/connectors", cfg: cfg)
                        Chrome.app?.activate()  // the relay leaves Desktop in front; bring the page up
                        p += "（已在 Chrome 打开 connector 设置页并放到最前面：点它们旁边的 Connect 授权一次，以后切回来就不用再连）"
                    } else if chromeHeldOn != nil {
                        // claude.ai in Chrome is still on the old team: its settings page would show that team's connectors.
                        p += "（Chrome 跟到 \(team.name) 之后，在 claude.ai 的 connector 设置页点它们旁边的 Connect 授权一次）"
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
        let summary = (desktopOk && chromeOk ? "已切到 \(team.name)" : "切换未完成") + "｜原因：\(options.trigger)｜会话：\(sessionSync)｜Desktop：\(desktop)｜Chrome：\(chrome)｜登录：\(signIn)" + (reset.map { "｜免费重置：\($0)" } ?? "") + "｜接力：\(relay)｜Connector：\(connectors)"
        let report = SwitchReport(startedAt: Log.stamp(t0), trigger: options.trigger, from: fromName, to: team.name, toOrg: team.orgUuid,
                                  desktop: desktop, desktopOk: desktopOk, chrome: chrome, chromeOk: chromeOk, chromeHeldOn: chromeHeldOn,
                                  affected: affected.map { "\($0.id) (\($0.reason))" }, limitBlocked: limited,
                                  relay: relay, relayPlan: planPath, connectors: connectors, sessionSync: sessionSync, seconds: secs, summary: summary,
                                  reset: reset)
        writeJSON(report, to: reportFile)
        Log.info("完成（\(secs / 60)m\(secs % 60)s）：\(summary)")
        return report
    }
}
