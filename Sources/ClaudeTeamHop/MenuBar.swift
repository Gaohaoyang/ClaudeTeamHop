import AppKit
import ServiceManagement

final class MenuBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var busy = false
    private var lastStatus = ""
    private var snapshot: Snapshot?
    private var refreshing = false
    /// An automatic switch that is due: first a notice that can be cancelled, then, while
    /// sessions are still mid-turn, a wait for them to finish.
    private struct Pending {
        let id = UUID()
        var team: Team
        var fireAt: Date
        var reason: String
        /// The org it leaves. If Desktop is no longer on it, the switch is dropped.
        var from: String?
        var usage: OrgUsage?
        /// Set once the notice is over and turns are still running.
        var waitingSince: Date?
        /// The sessions the last look decided to wait for.
        var running: [Sessions.Running] = []
        /// Those of them kept only because nothing showed their turn had ended.
        var quiet: Set<String> = []
        /// Set when what is due is a free limit reset of the current team (`team`), not a switch.
        var reset: ResetGrant?
        /// A switch to the fallback team, whose free reset is used as soon as Desktop is on it.
        var resetThere = false
    }
    private var pending: Pending?
    private var checking = false
    private var pendingTimer: Timer?
    private var pollTimer: Timer?
    /// No automatic switch starts before this (see `Switcher.autoCooldown`).
    private var noAutoSwitchBefore: Date?
    private var snoozeUntil: Date?
    private var lastNoTargetNotice: Date?
    private var resetting = false
    /// Teams whose free reset was tried without success, and until when it is left alone.
    private var resetHold: [String: Date] = [:]

    /// Runs while the last switch has left Chrome on the team Desktop's connection to it still
    /// carries: looks for Desktop to dial that connection again, then moves Chrome over.
    private var followTimer: Timer?
    private var followChecking = false
    private var followTries = 0
    private var followNotBefore: Date?
    static let followEvery: TimeInterval = 20
    /// How long to leave Chrome alone after each failed try to move it; then it gives up.
    static let followRetry: [TimeInterval] = [60, 300, 900]

    static let grace: TimeInterval = 60
    /// How often a waiting switch looks again at what is running.
    static let recheck: TimeInterval = 15

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.echo = false
        if Reset.rehearsal { Log.info("演练模式：不点重置按钮，不切 team") }
        // New menu bar items start at the far left, which is the first place the notch hides on a
        // crowded menu bar. Start at the right instead (next to the system items); once the user
        // ⌘-drags it, macOS saves the new spot under the same name and it stays there.
        let autosave = "ClaudeTeamHop"
        let positionKey = "NSStatusItem Preferred Position \(autosave)"
        if UserDefaults.standard.object(forKey: positionKey) == nil {
            UserDefaults.standard.set(0, forKey: positionKey)
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = autosave
        item.button?.image = NSImage(systemSymbolName: "person.2.circle", accessibilityDescription: "ClaudeTeamHop")
        item.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        updateTitle()
        if !AX.trusted { AX.promptForTrust() }
        let cfg = Config.load()
        if cfg.launchAtLogin ?? true { setLaunchAtLogin(true) }
        refresh()
        armFollow()
    }

    // MARK: Chrome following a switch later

    /// Keeps the timer going exactly while a switch has left Chrome waiting to follow.
    private func armFollow() {
        if Switcher.chromeHeld() == nil {
            followTimer?.invalidate()
            followTimer = nil
            followTries = 0
            followNotBefore = nil
        } else if followTimer == nil {
            followTimer = Timer.scheduledTimer(withTimeInterval: Self.followEvery, repeats: true) { [weak self] _ in self?.checkFollow() }
        }
    }

    private func checkFollow() {
        // Chrome's menu cannot be driven behind the lock screen: look again once it is unlocked.
        guard !busy, !followChecking, Date() >= (followNotBefore ?? .distantPast), !screenLocked() else { return }
        followChecking = true
        DispatchQueue.global(qos: .utility).async {
            let due = Switcher.chromeFollowDue()
            DispatchQueue.main.async {
                self.followChecking = false
                guard let due else { self.armFollow(); return }  // nothing is held any more
                if due, !self.busy { self.follow() }
            }
        }
    }

    private func follow() {
        busy = true  // no switch while Chrome's menu is being driven
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Switcher.followChrome(Config.load(), willMove: { DispatchQueue.main.async { self.updateTitle() } })
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .done(let text):
                    self.lastStatus = "Chrome：\(text)"
                    notify("ClaudeTeamHop · Chrome 跟过来了", String(text.prefix(220)))
                case .failed(let why):
                    self.followTries += 1
                    if self.followTries > Self.followRetry.count {
                        Switcher.giveUpChromeFollow(why)
                        self.lastStatus = "Chrome 扩展没跟到 Desktop 的 team：\(why)"
                        notify("ClaudeTeamHop · Chrome 没跟过来", "\(why)。可以在菜单里点「强制把 Chrome 扩展切到 Desktop 的 team」。")
                    } else {
                        let delay = Self.followRetry[self.followTries - 1]
                        self.followNotBefore = Date().addingTimeInterval(delay)
                        Log.info("Chrome 没跟过去（第 \(self.followTries) 次）：\(why)；\(mmss(delay)) 后再试")
                    }
                case .waiting, .nothing:
                    break
                }
                self.updateTitle()
                self.armFollow()
            }
        }
    }

    // MARK: polling and auto-switch

    private func schedulePoll() {
        pollTimer?.invalidate()
        let hot = snapshot?.currentUsage.map { max($0.peak, $0.weeklyPeak) >= 75 } ?? false
        pollTimer = Timer.scheduledTimer(withTimeInterval: hot ? 120 : 300, repeats: false) { [weak self] _ in self?.refresh() }
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async {
            var cfg = Config.load()
            let snap = Snapshot.take(&cfg)
            DispatchQueue.main.async {
                self.snapshot = snap
                self.refreshing = false
                self.updateTitle()
                self.evaluate(cfg)
                self.schedulePoll()
                self.armFollow()  // a switch run from the command line may have left Chrome waiting
            }
        }
    }

    private func evaluate(_ cfg: Config) {
        guard cfg.autoSwitch ?? true, !busy, pending == nil, let snap = snapshot, let reason = snap.leaveReason else { return }
        if let t = noAutoSwitchBefore, Date() < t { return }
        if let s = snoozeUntil, Date() < s { return }
        // A free reset of this team comes first: it interrupts no session and moves nothing.
        // With that turned off in the config, the notice says that there is one, and using it
        // by hand in time calls the switch off.
        var noReset = "", hint = ""
        if let org = snap.current, let u = snap.currentUsage, u.error == nil, let here = cfg.team(uuid: org) {
            if !(cfg.useFreeReset ?? true) {
                if case .use(_, let five, let weekly) = cfg.policy.resetVerdict(u) {
                    hint = "\(here.name) 还有免费重置：在 Claude 的 Settings → Usage 点 Reset for free（预计重置后 5 小时 \(Int(five.rounded()))%、周 \(Int(weekly.rounded()))%），就不用切 team"
                }
            } else if let hold = resetHold[org], Date() < hold {
                noReset = "；不用免费重置：这个 team 刚用过或刚试过"
            } else {
                switch cfg.policy.resetVerdict(u) {
                case .use(let grant, let five, let weekly):
                    var p = Pending(team: here, fireAt: Date().addingTimeInterval(Self.grace), reason: reason, from: org, usage: u)
                    p.reset = grant
                    pending = p
                    let plan = "\(Int(Self.grace)) 秒后用掉它的一次免费重置（预计重置后 5 小时 \(Int(five.rounded()))%、周 \(Int(weekly.rounded()))%），不切 team"
                    Log.info("到切换阈值：\(here.name) \(reason)，\(plan)")
                    notify("ClaudeTeamHop · 即将用免费重置", "\(here.name) \(reason)，\(plan)，会话不受影响。到时 Desktop 会自己打开 Settings → Usage 点一下再关上。要取消，点菜单栏的 ClaudeTeamHop。")
                    armPending(after: Self.grace)
                    updateTitle()
                    return
                case .skip(let why):
                    noReset = "；不用免费重置：\(why)"
                }
            }
        }
        guard let next = snap.next, let team = cfg.team(uuid: next.orgUuid) else {
            // No team can be switched to as it is: one at its limit that still holds a free reset
            // can, once that reset is used there (the user chose this fallback on 12-16).
            if let fb = snap.resetFallback, let team = cfg.team(uuid: fb.orgUuid), !(resetHold[fb.orgUuid].map { Date() < $0 } ?? false) {
                var p = Pending(team: team, fireAt: Date().addingTimeInterval(Self.grace), reason: reason, from: snap.current, usage: snap.currentUsage)
                p.resetThere = true
                pending = p
                let wait = cfg.policy.idleWaitMax > 0 ? "；有会话在跑就等它这一轮跑完（最多 \(mmss(cfg.policy.idleWaitMax))）" : ""
                let plan = "别的 team 都不够用，\(Int(Self.grace)) 秒后" + Snapshot.fallbackText(fb)
                Log.info("到切换阈值：\(cfg.name(of: snap.current)) \(reason)，\(plan)\(wait)\(noReset)")
                notify("ClaudeTeamHop · 即将切换并用免费重置",
                       "\(cfg.name(of: snap.current)) \(reason)，\(plan)\(wait)。Desktop 里没发出的草稿会被删掉，要取消，点菜单栏的 ClaudeTeamHop。")
                armPending(after: Self.grace)
                updateTitle()
                return
            }
            if lastNoTargetNotice.map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
                Log.info("到切换阈值：\(cfg.name(of: snap.current)) \(reason)，但没有符合条件的 team 可以切\(noReset)" + (hint.isEmpty ? "" : "；\(hint)"))
                notify("ClaudeTeamHop", "\(cfg.name(of: snap.current)) \(reason)，但没有符合条件的 team 可以切" + (hint.isEmpty ? "" : "。\(hint)"))
                lastNoTargetNotice = Date()
            }
            return
        }
        pending = Pending(team: team, fireAt: Date().addingTimeInterval(Self.grace), reason: reason, from: snap.current, usage: snap.currentUsage)
        let wait = cfg.policy.idleWaitMax > 0 ? "；有会话在跑就等它这一轮跑完（最多 \(mmss(cfg.policy.idleWaitMax))）" : ""
        Log.info("到切换阈值：\(cfg.name(of: snap.current)) \(reason)，\(Int(Self.grace)) 秒后自动切到 \(team.name)\(wait)\(noReset)" + (hint.isEmpty ? "" : "；\(hint)"))
        notify("ClaudeTeamHop · 即将自动切换", "\(cfg.name(of: snap.current)) \(reason)，\(Int(Self.grace)) 秒后切到 \(team.name)\(wait)。Desktop 里没发出的草稿会被删掉，要取消，点菜单栏的 ClaudeTeamHop。")
        // Its own notice, so that it is not lost at the end of a long one.
        if !hint.isEmpty { notify("ClaudeTeamHop · 可以不切：用免费重置", "\(hint)。用量降下来后，这次切换会自己取消。") }
        armPending(after: Self.grace)
        updateTitle()
    }

    private func armPending(after delay: TimeInterval) {
        pendingTimer?.invalidate()
        pendingTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.firePending() }
    }

    /// The notice is over, or a waiting switch looks again: switch when no session is mid-turn
    /// (or the wait has run out), otherwise look again in a moment.
    private func firePending() {
        guard let p = pending, !checking else { return }
        if busy { armPending(after: Self.recheck); return }
        if p.reset != nil { fireReset(p); return }
        checking = true
        let p0 = p.id
        // The regular poll may have read the usage more recently than this switch did.
        let known = [p.usage, snapshot?.currentUsage].compactMap { $0 }
            .filter { $0.orgUuid == p.from && $0.error == nil }.max { $0.fetchedAt < $1.fetchedAt }
        DispatchQueue.global(qos: .utility).async {
            let cfg = Config.load()
            let now = Sessions.runningNow(previous: p.running)
            var usage = known
            // The usage moves while the notice runs and while the switch waits (it climbs, or a
            // limit reset empties it): read the current team's again once the reading is a minute old.
            if let org = now.org, Date().timeIntervalSince(usage?.fetchedAt ?? .distantPast) >= 60 {
                let fresh = Usage.usage(orgUuid: org, name: cfg.name(of: org))
                if fresh.error == nil { usage = fresh }
            }
            DispatchQueue.main.async {
                self.checking = false
                // Cancelled or replaced while this check ran.
                guard var p = self.pending, p.id == p0 else { return }
                if let org = now.org, let from = p.from, org != from {
                    self.dropPending("Desktop 已经不在 \(cfg.name(of: from)) 了，这次自动切换取消")
                    return
                }
                if let u = usage, cfg.policy.leaveReason(u) == nil {
                    self.dropPending("\(u.name) 的用量回到阈值以下了，这次自动切换取消")
                    return
                }
                let waited = p.waitingSince.map { Date().timeIntervalSince($0) } ?? 0
                let waitFor = now.waitFor
                switch cfg.policy.idleVerdict(running: waitFor.count, waited: waited, usage: usage) {
                case .go(let note):
                    self.pending = nil
                    // What the decision rested on, so that a wrong one can be traced afterwards.
                    Log.info("判断依据：\(now.evidence)")
                    if !now.asking.isEmpty {
                        Log.info("不等这些会话，它们\(now.asking.count == 1 ? "" : "都")停在等你确认或回答上：" + now.asking.map { "「\($0.title)」\($0.askText)" }.joined(separator: "、"))
                    }
                    self.doSwitch(p.team, label: "自动切换（\(p.reason)）",
                                  trigger: "自动：\(p.reason)，到了切换阈值" + (p.resetThere ? "；没有直接能切的 team，切过去后用它的免费重置" : "")
                                      + (note.map { "；\($0)" } ?? ""),
                                  resetThere: p.resetThere)
                case .wait:
                    let names = waitFor.map { "「\($0.title)」" }.joined()
                    if p.waitingSince == nil {
                        p.waitingSince = Date()
                        Log.info("自动切换先等一等：\(waitFor.count) 个会话还在跑（\(names)），等这一轮跑完再切到 \(p.team.name)，最多等 \(mmss(cfg.policy.idleWaitMax))")
                        notify("ClaudeTeamHop · 先不切", "\(waitFor.count) 个会话还在跑，等这一轮跑完再切到 \(p.team.name)（最多等 \(mmss(cfg.policy.idleWaitMax))）。要现在就切或取消，点菜单栏的 ClaudeTeamHop。")
                    } else if Set(waitFor.map(\.id)) != Set(p.running.map(\.id)) {
                        Log.info("还在等（已等 \(mmss(waited))）：\(waitFor.count) 个会话在跑（\(names)）")
                    }
                    // Say so once when a session is kept only because nothing shows its turn ended.
                    let quiet = Set(now.unconfirmed.map(\.id))
                    if !quiet.isEmpty, quiet != p.quiet { Log.info("判断依据：\(now.evidence)") }
                    p.quiet = quiet
                    p.running = waitFor
                    p.usage = usage
                    self.pending = p
                    self.armPending(after: Self.recheck)
                    self.updateTitle()
                }
            }
        }
    }

    /// The notice is over: use the team's free reset. If that does not work out, the reset is
    /// left alone for a while and the next look starts a switch as before.
    private func fireReset(_ p: Pending) {
        pending = nil
        busy = true
        resetting = true
        updateTitle()
        DispatchQueue.global(qos: .userInitiated).async {
            let cfg = Config.load()
            let report: Reset.Report
            if let from = p.from, let org = Reset.rehearseAs ?? DesktopLog.currentOrg(), org == from {
                report = Reset.run(org: from, name: p.team.name, policy: cfg.policy)
            } else {
                report = Reset.Report(outcome: .notNeeded, text: "Desktop 已经不在 \(p.team.name) 了，这次免费重置取消")
            }
            Log.info(report.text)
            DispatchQueue.main.async {
                self.busy = false
                self.resetting = false
                self.lastStatus = report.text
                // Whatever came of it, this team's reset is not tried again for a while: if the
                // usage is still over the threshold, the next look switches team.
                if report.outcome != .notNeeded, let from = p.from { self.resetHold[from] = Date().addingTimeInterval(30 * 60) }
                switch report.outcome {
                case .done:
                    notify("ClaudeTeamHop · 已用免费重置", String(report.text.prefix(220)))
                case .notNeeded:
                    break
                case .notUsed, .failed:
                    notify("ClaudeTeamHop · 免费重置没成", String(report.text.prefix(180)) + "。改为按原来的方式切 team。")
                case .rehearsed:
                    // A rehearsal must not go on to switch either.
                    self.snoozeUntil = Date().addingTimeInterval(30 * 60)
                }
                self.updateTitle()
                self.refresh()
            }
        }
    }

    /// Ends a pending switch that no longer applies (no snooze: the next poll may start another).
    private func dropPending(_ status: String) {
        pendingTimer?.invalidate()
        pending = nil
        lastStatus = status
        Log.info(status)
        updateTitle()
    }

    @objc private func cancelPending() {
        pendingTimer?.invalidate()
        let wasReset = pending?.reset != nil
        pending = nil
        snoozeUntil = Date().addingTimeInterval(30 * 60)
        lastStatus = wasReset ? "已取消这次免费重置，30 分钟内不再自动重置或切换" : "已取消自动切换，30 分钟内不再自动切"
        Log.info(lastStatus)
        updateTitle()
    }

    @objc private func switchPendingNow() {
        guard let p = pending else { return }
        pendingTimer?.invalidate()
        pending = nil
        let waited = p.waitingSince.map { "；等了 \(mmss(Date().timeIntervalSince($0)))，在菜单里点了现在就切" } ?? ""
        doSwitch(p.team, label: "自动切换（\(p.reason)）", trigger: "自动：\(p.reason)，到了切换阈值\(waited)", resetThere: p.resetThere)
    }

    private func doSwitch(_ team: Team, label: String, trigger: String, resetThere: Bool = false) {
        if Reset.rehearsal {
            lastStatus = "演练，没有真的切 team：本来会切到 \(team.name)（\(trigger)）"
            Log.info(lastStatus)
            return
        }
        let cfg = Config.load()
        var options = SwitchOptions()
        options.trigger = trigger
        options.resetThere = resetThere
        background(label) {
            let r = Switcher.run(to: team, cfg: cfg, options: options)
            let quiet = Switcher.autoCooldown(desktopOk: r.desktopOk)
            if !r.desktopOk { Log.info("这次没切成，\(mmss(quiet)) 后如果还在阈值上会再自动试一次") }
            DispatchQueue.main.async { self.noAutoSwitchBefore = Date().addingTimeInterval(quiet) }
            if r.desktopOk && !r.chromeOk, let uuid = r.toOrg, r.chrome.contains("没跟上") || r.chrome.contains("没切成") {
                Log.info("扩展没跟上，重启 Chrome 强制切换")
                let ok = Chrome.forceOrg(uuid, cfg: cfg) && Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 60)
                return r.summary + (ok ? "｜重启 Chrome 后扩展已切好" : "｜重启 Chrome 后扩展仍未切好")
            }
            return r.summary
        }
    }

    // MARK: menu

    private func updateTitle() {
        if busy { item.button?.title = resetting ? " 重置中…" : " 切换中…"; return }
        let cfg = Config.load()
        if let p = pending { item.button?.title = p.reset != nil ? " ⏳ 重置" : " ⏳ \(cfg.shortName(p.team.name))"; return }
        guard let u = snapshot?.currentUsage else { item.button?.title = ""; return }
        func pct(_ w: UsageWindow?) -> String { w.map { "\(Int($0.utilization.rounded()))" } ?? "–" }
        // The second number is the tighter week: the whole week, or a model's own (Fable's).
        let week = u.sevenDay == nil && u.modelPeak == nil ? "–" : "\(Int(u.weeklyPeak.rounded()))"
        item.button?.title = " \(cfg.shortName(u.name)) \(pct(u.fiveHour))%·\(week)%"
        let models = (u.models ?? []).map { "，\($0.name) 本周 \(Int($0.utilization.rounded()))%" }.joined()
        item.button?.toolTip = "\(u.name)：5 小时 \(pct(u.fiveHour))%，本周 \(pct(u.sevenDay))%" + models
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = Config.load()
        let snap = snapshot
        let current = snap?.current ?? DesktopLog.currentOrg()

        if let p = pending, let since = p.waitingSince {
            let shown = p.running.prefix(3).map { "「\($0.title.prefix(20))」" }.joined() + (p.running.count > 3 ? "等" : "")
            info(menu, "⏳ 等 \(p.running.count) 个会话这一轮跑完，再自动切到 \(p.team.name)（\(p.reason)）")
            info(menu, "　已等 \(mmss(Date().timeIntervalSince(since)))，最多等 \(mmss(cfg.policy.idleWaitMax))：\(shown)")
            add(menu, "不等了，现在就切", #selector(switchPendingNow))
            add(menu, "取消这次自动切换（30 分钟内不再自动切）", #selector(cancelPending))
            menu.addItem(.separator())
        } else if let p = pending {
            let left = max(0, Int(p.fireAt.timeIntervalSinceNow))
            let what = p.reset != nil ? "用掉 \(p.team.name) 的一次免费重置，不切 team"
                : p.resetThere ? "自动切到 \(p.team.name) 并用掉它的免费重置" : "自动切到 \(p.team.name)"
            let mi = NSMenuItem(title: "⏳ \(left) 秒后\(what)（\(p.reason)）— 点此取消", action: #selector(cancelPending), keyEquivalent: "")
            mi.target = self
            menu.addItem(mi)
            menu.addItem(.separator())
        }
        info(menu, busy ? (resetting ? "正在用免费重置，请稍候…" : "正在切换，请稍候…") : "当前：\(cfg.name(of: current))" + (snap?.currentUsage.map { "　" + $0.line } ?? ""))
        if let snap {
            info(menu, "下一个：" + (snap.next.map { "\($0.name)（\($0.line)）" } ?? snap.nextText))
            if let r = snap.leaveReason { info(menu, "当前 team 已到阈值：\(r)") }
            if let u = snap.currentUsage, u.error == nil { info(menu, "到阈值时：" + Snapshot.atThreshold(u, next: snap.next, fallback: snap.resetFallback, cfg)) }
            info(menu, "用量更新于 \(Log.stamp(snap.at).suffix(8))")
        } else {
            info(menu, refreshing ? "正在读取用量…" : "还没有用量数据")
        }
        if !lastStatus.isEmpty { info(menu, String(lastStatus.prefix(140))) }
        if let held = Switcher.chromeHeld() {
            info(menu, "Chrome 扩展先留在 \(cfg.name(of: held))，Desktop 重连 Chrome 后自动跟过来")
        }
        menu.addItem(.separator())

        let usages = Dictionary(uniqueKeysWithValues: (snap?.usages ?? []).map { ($0.orgUuid, $0) })
        for team in cfg.teams {
            var title = team.name
            if let id = team.orgUuid, let u = usages[id] { title += "　" + u.line }
            if let id = team.orgUuid, let p = snap?.pagesLabel(id) { title += "｜" + p }
            if let id = team.orgUuid, let m = snap?.missing[id], !m.isEmpty { title += "｜缺 " + Snapshot.label(m, blocked: snap?.blocked[id]) }
            if let id = team.orgUuid, id == (snap?.next?.orgUuid ?? snap?.resetFallback?.orgUuid) { title = "→ " + title }
            let mi = NSMenuItem(title: title, action: #selector(switchClicked(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = team.name
            mi.state = team.orgUuid != nil && team.orgUuid == current ? .on : .off
            mi.isEnabled = !busy
            menu.addItem(mi)
        }
        menu.addItem(.separator())

        let auto = NSMenuItem(title: "到阈值自动切换（\(cfg.policy.summary)）", action: #selector(toggleAuto), keyEquivalent: "")
        auto.target = self
        auto.state = (cfg.autoSwitch ?? true) ? .on : .off
        menu.addItem(auto)
        add(menu, "立即刷新用量", #selector(refreshNow))
        add(menu, "刷新 team 列表（读 Desktop 菜单）", #selector(refreshTeams))
        add(menu, "查看状态", #selector(showStatus))
        add(menu, "一次性准备（会重启 Chrome 一次）…", #selector(setupClicked))
        add(menu, "强制把 Chrome 扩展切到 Desktop 的 team（重启 Chrome）", #selector(forceChromeClicked))
        let login = NSMenuItem(title: "登录时启动", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        add(menu, "打开日志文件夹", #selector(openLogs))
        add(menu, "编辑配置", #selector(openConfig))
        menu.addItem(.separator())
        add(menu, "退出 ClaudeTeamHop", #selector(quit), enabledWhileBusy: true)
    }

    private func info(_ menu: NSMenu, _ title: String) {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        menu.addItem(mi)
    }

    private func add(_ menu: NSMenu, _ title: String, _ sel: Selector, enabledWhileBusy: Bool = false) {
        let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        mi.target = self
        mi.isEnabled = enabledWhileBusy || !busy
        menu.addItem(mi)
    }

    private func confirm(_ title: String, _ text: String, ok: String = "继续") -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "取消")
        return a.runModal() == .alertFirstButtonReturn
    }

    private func background(_ label: String, _ work: @escaping () -> String) {
        busy = true
        updateTitle()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = work()
            DispatchQueue.main.async {
                self.busy = false
                self.lastStatus = result
                self.updateTitle()
                notify("ClaudeTeamHop · \(label)", String(result.prefix(220)))
                self.refresh()
                self.armFollow()
            }
        }
    }

    // MARK: actions

    @objc private func switchClicked(_ sender: NSMenuItem) {
        let cfg = Config.load()
        guard let name = sender.representedObject as? String, let team = cfg.teams.first(where: { $0.name == name }) else { return }
        guard AX.trusted else {
            AX.promptForTrust()
            _ = confirm("需要辅助功能权限", "请在 系统设置 → 隐私与安全性 → 辅助功能 里打开 ClaudeTeamHop，然后再点一次。", ok: "好")
            return
        }
        guard confirm("切到 \(team.name)？",
                      "Desktop 里正在跑的本地会话会被中断，切完后 ClaudeTeamHop 会自动让它们继续，并检查 artifact 和 connector。\nChrome 里会短暂打开一个 claude.ai 窗口让扩展跟上，完成后自动关闭。",
                      ok: "切换") else { return }
        pendingTimer?.invalidate()
        pending = nil
        doSwitch(team, label: "切换", trigger: "手动：在菜单里点的")
    }

    @objc private func toggleAuto() {
        var cfg = Config.load()
        cfg.autoSwitch = !(cfg.autoSwitch ?? true)
        cfg.save()
        if cfg.autoSwitch == false { pendingTimer?.invalidate(); pending = nil }
        lastStatus = cfg.autoSwitch == true ? "自动切换已打开" : "自动切换已关闭"
        updateTitle()
        if cfg.autoSwitch == true { evaluate(cfg) }
    }

    @objc private func refreshNow() { refresh() }

    @objc private func refreshTeams() {
        background("刷新 team") {
            var cfg = Config.load()
            guard let names = Switcher.discoverTeams(&cfg) else { return "读不到 Desktop 的 team 菜单" }
            return "共 \(cfg.teams.count) 个：\(cfg.names.joined(separator: "、"))（读到 \(names.count) 个）"
        }
    }

    @objc private func showStatus() {
        background("状态") {
            var cfg = Config.load()
            return Switcher.status(cfg) + "\n" + Snapshot.take(&cfg).describe(cfg)
        }
    }

    @objc private func setupClicked() {
        let cfg = Config.load()
        if !AX.trusted { AX.promptForTrust() }
        guard confirm("一次性准备", "会做三件事：\n1. 检查辅助功能权限\n2. 安装读写扩展存储的小脚本\n3. 退出并重开 Chrome 一次（自动恢复标签页），打开扩展的「跟随 claude.ai」模式。\n\n请先保存 Chrome 里没提交的表单。") else { return }
        background("一次性准备") {
            guard Helper.install(cfg) else { return "辅助脚本安装失败，看日志" }
            if Chrome.extensionState(cfg)?.followEnabled == true { return "已经准备好了" }
            let ok = Chrome.enableFollow(cfg)
            Thread.sleep(forTimeInterval: 6)
            return ok && Chrome.extensionState(cfg)?.followEnabled == true ? "准备完成：扩展跟随已开启" : "准备未完成，看日志"
        }
    }

    @objc private func forceChromeClicked() {
        let cfg = Config.load()
        guard let uuid = DesktopLog.currentOrg() else { return }
        let team = cfg.name(of: uuid)
        guard confirm("重启 Chrome？", "会退出并重开 Chrome（恢复标签页），把扩展切到 \(team)。") else { return }
        background("强制切 Chrome") {
            let ok = Chrome.forceOrg(uuid, cfg: cfg) && Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 60)
            return ok ? "扩展已切到 \(team)" : "扩展仍未切到 \(team)，看日志"
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.info("登录时启动设置失败：\(error)")
        }
    }

    @objc private func toggleLogin() {
        var cfg = Config.load()
        let on = SMAppService.mainApp.status != .enabled
        setLaunchAtLogin(on)
        cfg.launchAtLogin = on
        cfg.save()
    }

    @objc private func openLogs() { NSWorkspace.shared.open(Paths.logDir) }
    @objc private func openConfig() { _ = Config.load(); NSWorkspace.shared.open(Paths.configFile) }
    @objc private func quit() { NSApp.terminate(nil) }
}
