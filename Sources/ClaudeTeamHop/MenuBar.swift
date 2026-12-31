import AppKit
import ServiceManagement
import SwiftUI

final class MenuBarApp: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var item: NSStatusItem!
    private let panel = PanelModel()
    private var popover: NSPopover!
    /// The percent the menu bar icon's ring shows now.
    private var iconUsed: Int?
    /// Ticks once a second while the panel is open, for its countdowns.
    private var panelTick: Timer?
    /// The current team's usage over the last hours, to measure how fast it is used.
    private var samples: [UsageSample] = []
    /// The latest step of a switch or reset that is running.
    private var step: String?
    /// The team a running switch goes to.
    private var handoffOrg: String?
    static let samplesFile = Paths.supportDir.appendingPathComponent("usage-samples.json")
    private var busy = false
    /// The last thing done, as the panel's status line says it.
    private var lastStatus: Words = ""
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
        /// A switch for the other model (Opus 5.6): no team has room for these models (Fable),
        /// and the relay moves the sessions on them to it.
        var otherModel: [String]? = nil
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
    /// The team's usage as read right after a free reset, until a snapshot taken after it is in.
    private var afterReset: OrgUsage?
    /// Teams whose free reset was tried without success, and until when it is left alone.
    private var resetHold: [String: Date] = [:]
    /// Sessions moved to the other model where they stood (no switch), and when: a session is
    /// not tried again for half an hour.
    private var otherTried: [String: Date] = [:]
    private var otherChecking = false
    private var backTried: [String: Date] = [:]
    private var backChecking = false

    /// Runs while the last switch has left Chrome on the team Desktop's connection to it still
    /// carries: looks for Desktop to dial that connection again, then moves Chrome over.
    private var followTimer: Timer?
    private var followChecking = false
    private var followTries = 0
    private var followNotBefore: Date?
    static let followEvery: TimeInterval = 20
    /// How long to leave Chrome alone after each failed try to move it; then it gives up.
    static let followRetry: [TimeInterval] = [60, 300, 900]

    /// Runs while a relay is held (`HeldRelay`): until the user approves Desktop on the new team,
    /// or for sessions whose prompt box holds text.
    private var heldTimer: Timer?
    private var heldChecking = false
    static let heldEvery: TimeInterval = 10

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
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        setUpPanel()
        samples = Self.loadSamples()
        Log.onLine = { [weak self] line in
            DispatchQueue.main.async {
                guard let self, self.busy else { return }
                self.step = line
                self.updatePanel()
            }
        }
        updateTitle()
        if !AX.trusted { AX.promptForTrust() }
        let cfg = Config.load()
        if cfg.launchAtLogin ?? true { setLaunchAtLogin(true) }
        refresh()
        armFollow()
        armHeld()
    }

    // MARK: a relay held until the approval, or until a prompt box is empty

    private func armHeld() {
        if HeldRelay.load() == nil {
            heldTimer?.invalidate()
            heldTimer = nil
        } else if heldTimer == nil {
            heldTimer = Timer.scheduledTimer(withTimeInterval: Self.heldEvery, repeats: true) { [weak self] _ in self?.checkHeld() }
        }
    }

    private func checkHeld() {
        guard !busy, pending == nil, !heldChecking, Desktop.app != nil, !screenLocked() else { return }
        heldChecking = true
        DispatchQueue.global(qos: .utility).async {
            let held = HeldRelay.load()
            if let held, !held.waitsForApproval { self.checkBoxes(held); return }
            let step = held.map { $0.step(currentOrg: DesktopLog.currentOrg(), lines: Approval.log(since: $0.since)) }
            DispatchQueue.main.async {
                self.heldChecking = false
                guard let held, let step else { self.armHeld(); return }
                guard step != .wait, !self.busy, self.pending == nil else { return }
                HeldRelay.clear()  // before anything is sent: a message lost is better than one sent twice
                self.armHeld()
                if step == .deliver { self.deliverHeld(held) } else { self.dropHeld(held) }
            }
        }
    }

    /// A session kept because of the text in its box goes on once the user has it in front with
    /// the box empty. It is not brought to the front for a look. Runs off the main thread.
    private func checkBoxes(_ held: HeldRelay) {
        let front = Relay.focusedSession()
        let text = front.flatMap { held.ids.contains($0) ? Relay.boxText() : nil }
        let step = held.boxStep(currentOrg: DesktopLog.currentOrg(), front: front, text: text, idle: Typing.idle())
        // One that the user has continued already needs nothing.
        let mine = step == .deliver ? front.flatMap { held.only([$0]) } : nil
        let plan = mine?.leftNow()
        let due = plan.map { !$0.sessions.isEmpty || $0.models?.isEmpty == false } ?? false
        DispatchQueue.main.async {
            self.heldChecking = false
            guard step != .wait, !self.busy, self.pending == nil else { return }
            if step == .drop {
                HeldRelay.clear()
                self.armHeld()
                self.dropHeld(held)
                return
            }
            guard let front, let plan else { return }
            HeldRelay.forget([front])  // before it is sent, as above
            self.armHeld()
            guard due else { return }
            let title = plan.sessions.first?.title ?? plan.models?.first?.title ?? front
            self.background("让会话继续") {
                Log.info("「\(title)」的输入框空了，让它继续")
                let r = Relay.deliver(plan)
                Log.info("输入框空了之后的接力：\(r)")
                return Words("「\(title)」的输入框空了：\(r)", "“\(title)” was told to go on now that its prompt box is empty")
            }
        }
    }

    private func deliverHeld(_ held: HeldRelay) {
        background("让被打断的会话继续") {
            let plan = held.leftNow()
            guard !plan.sessions.isEmpty || plan.models?.isEmpty == false else {
                Log.info("确认已点；被打断的会话都已经在继续了，不用再发")
                return Words("你点了确认；被打断的会话都已经在继续了", "Approved in Desktop; the interrupted sessions had already gone on")
            }
            Log.info("确认已点，让留着的 \(plan.sessions.count) 个会话继续")
            Thread.sleep(forTimeInterval: 3)  // let Desktop finish loading its sessions
            let r = Relay.deliver(plan)
            Log.info("确认后的接力：\(r)")
            return Words("你点了确认，被打断的会话：\(r)", "Approved in Desktop: the interrupted sessions were told to go on (the log has the details)")
        }
    }

    private func dropHeld(_ held: HeldRelay) {
        let titles = held.plan.sessions.map { "「\($0.title)」" }.joined()
        Log.info("Desktop 已经不在 \(held.plan.to)，留着的接力不发了：\(titles)")
        lastStatus = Words("Desktop 换了 team，这些会话没有自动继续：\(titles)", "Desktop changed team: \(held.plan.sessions.count) interrupted sessions were not told to go on")
        notify("ClaudeTeamHop · 有会话没有自动继续", String("Desktop 换了 team。要继续就在会话里说一声：\(titles)".prefix(220)))
        updateTitle()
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
                    self.lastStatus = Words("Chrome：\(text)", "Chrome followed Desktop to its team")
                    notify("ClaudeTeamHop · Chrome 跟过来了", String(text.prefix(220)))
                case .failed(let why):
                    self.followTries += 1
                    if self.followTries > Self.followRetry.count {
                        Switcher.giveUpChromeFollow(why)
                        self.lastStatus = Words("Chrome 扩展没跟到 Desktop 的 team：\(why)", "The Chrome extension did not follow Desktop's team (the log says why)")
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
            var snap = Snapshot.take(&cfg)
            DispatchQueue.main.async {
                // A refresh that was under way when a free reset happened read the team before
                // it: the reading taken after the reset stays.
                if let after = self.afterReset {
                    snap.adopt(after, policy: cfg.policy)
                    self.afterReset = nil
                }
                self.snapshot = snap
                self.refreshing = false
                self.record(snap.currentUsage)
                self.updateTitle()
                self.evaluate(cfg)
                self.schedulePoll()
                self.armFollow()  // a switch run from the command line may have left Chrome waiting
                self.armHeld()
            }
        }
    }

    private func evaluate(_ cfg: Config) {
        guard cfg.autoSwitch ?? true, !busy, pending == nil, let snap = snapshot else { return }
        guard let reason = snap.leaveReason else {
            if Models.backHere(snap.currentUsage, leaving: false, policy: cfg.policy) { moveBackHere(cfg, snap: snap) }
            return
        }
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
            // No team for the model with a week of its own (Fable): go on with the other one
            // (the user chose this on 12-17), where Desktop is or on the best team for it.
            let names = snap.modelNames
            let otherName = cfg.otherModelName
            switch snap.otherStep(cfg.policy) {
            case .stay:
                continueOnOther(cfg, names: names)
                return
            case .switchTo(let org):
                guard let team = cfg.team(uuid: org) else { break }
                var p = Pending(team: team, fireAt: Date().addingTimeInterval(Self.grace), reason: reason, from: snap.current, usage: snap.currentUsage)
                p.otherModel = names
                pending = p
                let fable = names.joined(separator: "、")
                let wait = cfg.policy.idleWaitMax > 0 ? "；有会话在跑就等它这一轮跑完（最多 \(mmss(cfg.policy.idleWaitMax))）" : ""
                let plan = "所有 team 的 \(fable) 都用完了，\(Int(Self.grace)) 秒后切到 \(team.name)（按 5 小时和整周额度选的），把会话换成 \(otherName) 后让它们继续"
                Log.info("到切换阈值：\(cfg.name(of: snap.current)) \(reason)，\(plan)\(wait)\(noReset)")
                notify("ClaudeTeamHop · 即将切换并改用 \(otherName)",
                       "\(cfg.name(of: snap.current)) \(reason)，\(plan)\(wait)。Desktop 里没发出的草稿会被删掉，要取消，点菜单栏的 ClaudeTeamHop。")
                armPending(after: Self.grace)
                updateTitle()
                return
            case nil:
                break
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
                    self.dropPending(Words("Desktop 已经不在 \(cfg.name(of: from)) 了，这次自动切换取消",
                                           "Desktop is no longer on \(cfg.name(of: from)): this automatic switch is called off"))
                    return
                }
                if p.otherModel != nil, let u = usage, cfg.policy.sharedLeaveReason(u) == nil {
                    self.dropPending(Words("\(u.name) 的 5 小时和整周用量回到阈值以下了，不切 team",
                                           "\(u.name)'s 5-hour and weekly usage is back under the threshold: no switch"))
                    return
                }
                if let u = usage, cfg.policy.leaveReason(u) == nil {
                    self.dropPending(Words("\(u.name) 的用量回到阈值以下了，这次自动切换取消",
                                           "\(u.name)'s usage is back under the threshold: this automatic switch is called off"))
                    return
                }
                let waited = p.waitingSince.map { Date().timeIntervalSince($0) } ?? 0
                let waitFor = now.waitFor
                switch cfg.policy.idleVerdict(running: waitFor.map(\.title), waited: waited, usage: usage) {
                case .go(let note):
                    self.pending = nil
                    // What the decision rested on, so that a wrong one can be traced afterwards.
                    Log.info("判断依据：\(now.evidence)")
                    if !now.asking.isEmpty {
                        Log.info("不等这些会话，它们\(now.asking.count == 1 ? "" : "都")停在等你确认或回答上：" + now.asking.map { "「\($0.title)」\($0.askText)" }.joined(separator: "、"))
                    }
                    self.doSwitch(p.team, label: "自动切换（\(p.reason)）",
                                  trigger: "自动：\(p.reason)，到了切换阈值" + (p.resetThere ? "；没有直接能切的 team，切过去后用它的免费重置" : "")
                                      + (p.otherModel.map { "；所有 team 的 \($0.joined(separator: "、")) 都用完了，改用 \(cfg.otherModelName)" } ?? "")
                                      + (note.map { "；\($0)" } ?? ""),
                                  resetThere: p.resetThere, otherModel: p.otherModel)
                case .wait:
                    let titles = waitFor.map(\.title), names = Policy.names(titles)
                    if p.waitingSince == nil {
                        p.waitingSince = Date()
                        Log.info("自动切换先等一等：\(waitFor.count) 个会话还在跑（\(names)），等这一轮跑完再切到 \(p.team.name)，最多等 \(mmss(cfg.policy.idleWaitMax))")
                        notify("ClaudeTeamHop · 先不切", cfg.policy.waitNotice(running: titles, team: p.team.name))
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
                self.step = nil
                self.lastStatus = Words(report.text, Self.english(report, team: p.team.name))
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
                // Show the usage read after the reset at once: the full refresh that follows
                // takes a while, and until it is back the snapshot is the one from before.
                if let after = report.after {
                    self.afterReset = after
                    self.snapshot?.adopt(after, policy: cfg.policy)
                    self.record(after)
                }
                self.updateTitle()
                self.refresh()
            }
        }
    }

    /// No team has room for the model with a week of its own (Fable), and the team in use has
    /// room in its 5 hours and whole week: no switch. The sessions that model's week stopped
    /// are moved to the other model (Opus 5.6) and continued. Each is tried once in half an hour.
    private func continueOnOther(_ cfg: Config, names: [String]) {
        guard !otherChecking, !busy else { return }
        otherChecking = true
        let now = Date()
        let tried = Set(otherTried.filter { now.timeIntervalSince($0.value) < 30 * 60 }.keys)
        let other = Models.id(cfg.otherModelName), otherName = cfg.otherModelName
        DispatchQueue.global(qos: .utility).async {
            let org = DesktopLog.currentOrg()
            let ids = DesktopLog.limitBlocked().filter { DesktopLog.byModel($0.message, models: names) && !tried.contains($0.id) }.map(\.id)
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let plan = Models.stayPlan(ids, org: org, here: cfg.name(of: org), other: other, names: names, relayID: "model-\(f.string(from: now))")
            DispatchQueue.main.async {
                self.otherChecking = false
                guard !plan.sessions.isEmpty, !self.busy, self.pending == nil else { return }
                for s in plan.sessions { self.otherTried[s.sessionId] = now }
                let fable = names.joined(separator: "、"), n = plan.sessions.count
                if Reset.rehearsal {
                    self.lastStatus = Words("演练：本来会把 \(n) 个被 \(fable) 挡住的会话换成 \(otherName) 并让它们继续",
                                            "Rehearsal: \(n) sessions stopped by \(fable) would have moved to \(otherName)")
                    Log.info(self.lastStatus.zh + "：" + plan.sessions.map { "「\($0.title)」" }.joined())
                    self.updateTitle()
                    return
                }
                Log.info("所有 team 的 \(fable) 都用完了，\(cfg.name(of: org)) 的 5 小时和整周还有额度：不切 team，把 \(n) 个被 \(fable) 挡住的会话换成 \(otherName) 后让它们继续："
                         + plan.sessions.map { "「\($0.title)」" }.joined())
                writeJSON(plan, to: Paths.logDir.appendingPathComponent("relay-\(plan.sessions[0].marker.split(separator: " ").last ?? "model").json"))
                self.background("改用 \(otherName)") {
                    let r = Relay.deliver(plan)
                    Log.info("换模型接力：\(r)")
                    return Words("所有 team 的 \(fable) 都用完了，被挡住的会话改用 \(otherName)：\(r)",
                                 "\(fable) is used up on every team: stopped sessions moved to \(otherName) (the log has the details)")
                }
            }
        }
    }

    /// Fable has room again on the team in use: the sessions this app moved to the other model
    /// (and only those: `moved-models.json`) go back to the model they were on, with no switch.
    /// Sessions mid-turn or at a prompt wait for a later look, and nothing is typed while the
    /// user is at the keyboard or mouse (Desktop's window has to come forward for it).
    private func moveBackHere(_ cfg: Config, snap: Snapshot) {
        guard !backChecking, !busy, let org = snap.current, !Models.moved().isEmpty, Self.idleSeconds() >= 60 else { return }
        backChecking = true
        let now = Date()
        let tried = Set(backTried.filter { now.timeIntervalSince($0.value) < 30 * 60 }.keys)
        let other = Models.id(cfg.otherModelName), otherName = cfg.otherModelName
        let here = cfg.name(of: org)
        let fable = snap.currentUsage?.modelPeak.map { "\($0.name) 本周 \(Int($0.utilization.rounded()))%" } ?? ""
        DispatchQueue.global(qos: .utility).async {
            let reading = Sessions.runningNow()
            let running = Set((reading.working + reading.asking).map(\.id))
            let changes = Models.readyToMoveBack(Models.backChanges(org: org, other: other), running: running, tried: tried)
            DispatchQueue.main.async {
                self.backChecking = false
                guard !changes.isEmpty, !self.busy, self.pending == nil, DesktopLog.currentOrg() == org else { return }
                for c in changes { self.backTried[c.sessionId] = now }
                let titles = changes.map { "「\($0.title)」" }.joined()
                if Reset.rehearsal {
                    self.lastStatus = Words("演练：本来会把 \(changes.count) 个换到 \(otherName) 的会话换回原来的模型",
                                            "Rehearsal: \(changes.count) sessions moved to \(otherName) would have gone back")
                    Log.info(self.lastStatus.zh + "：" + titles)
                    self.updateTitle()
                    return
                }
                Log.info("\(here) 的 Fable 又有额度了（\(fable)），不切 team：把 \(changes.count) 个由本 app 换到 \(otherName) 的会话换回原来的模型：" + titles)
                self.background("换回 Fable") {
                    guard let app = Desktop.app else { return Words("Desktop 没在运行，会话没换回", "Desktop is not running: nothing moved back") }
                    let ax = AX.appElement(app)
                    let before = Relay.focusedSession()
                    let r = Models.apply(changes, ax: ax)
                    if let before, changes.contains(where: { $0.sessionId == before }) == false { _ = Relay.open(before, ax: ax) }
                    let text = r.text ?? "换模型 0/\(changes.count)"
                    Log.info("换回模型：\(text)")
                    return Words("\(here) 的 Fable 又有额度了：由本 app 换到 \(otherName) 的会话已换回｜结果：\(text)",
                                 "Fable has room again on \(here): sessions this app had moved to \(otherName) went back (\(r.done.count)/\(changes.count))")
                }
            }
        }
    }

    /// Seconds since the last key press, click or mouse move.
    static func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// What came of a free reset, in English for the panel (the report itself is the log's line).
    static func english(_ report: Reset.Report, team: String) -> String {
        switch report.outcome {
        case .done:
            return "✓ \(team)'s free reset was used" + (report.after?.fiveHour.map { ": 5h now \(Int($0.utilization.rounded()))%" } ?? "")
        case .notNeeded: return "Free reset called off: Desktop is no longer on \(team)"
        case .notUsed, .failed: return "\(team)'s free reset did not go through (the log says why); a switch comes next as usual"
        case .rehearsed: return "Rehearsal: no reset button was pressed"
        }
    }

    /// Ends a pending switch that no longer applies (no snooze: the next poll may start another).
    private func dropPending(_ status: Words) {
        pendingTimer?.invalidate()
        pending = nil
        lastStatus = status
        Log.info(status.zh)
        updateTitle()
    }

    @objc private func cancelPending() {
        pendingTimer?.invalidate()
        let wasReset = pending?.reset != nil
        pending = nil
        snoozeUntil = Date().addingTimeInterval(30 * 60)
        lastStatus = wasReset ? Words("已取消这次免费重置，30 分钟内不再自动重置或切换", "Free reset cancelled: no automatic reset or switch for 30 minutes")
                              : Words("已取消自动切换，30 分钟内不再自动切", "Automatic switch cancelled: none for 30 minutes")
        Log.info(lastStatus.zh)
        updateTitle()
    }

    @objc private func switchPendingNow() {
        guard let p = pending else { return }
        pendingTimer?.invalidate()
        pending = nil
        let waited = p.waitingSince.map { "；等了 \(mmss(Date().timeIntervalSince($0)))，在菜单里点了现在就切" } ?? ""
        doSwitch(p.team, label: "自动切换（\(p.reason)）", trigger: "自动：\(p.reason)，到了切换阈值\(waited)", resetThere: p.resetThere,
                 otherModel: p.otherModel)
    }

    private func doSwitch(_ team: Team, label: String, trigger: String, resetThere: Bool = false, otherModel: [String]? = nil) {
        if Reset.rehearsal {
            lastStatus = Words("演练，没有真的切 team：本来会切到 \(team.name)（\(trigger)）", "Rehearsal, no team was switched: it would have switched to \(team.name)")
            Log.info(lastStatus.zh)
            return
        }
        let cfg = Config.load()
        var options = SwitchOptions()
        options.trigger = trigger
        options.resetThere = resetThere
        if let names = otherModel {
            options.otherModel = Models.id(cfg.otherModelName)
            options.modelNames = names
        }
        handoffOrg = team.orgUuid
        step = nil
        background(label) {
            let r = Switcher.run(to: team, cfg: cfg, options: options)
            let quiet = Switcher.autoCooldown(desktopOk: r.desktopOk)
            if !r.desktopOk { Log.info("这次没切成，\(mmss(quiet)) 后如果还在阈值上会再自动试一次") }
            DispatchQueue.main.async { self.noAutoSwitchBefore = Date().addingTimeInterval(quiet) }
            if r.desktopOk && !r.chromeOk, let uuid = r.toOrg, r.chrome.contains("没跟上") || r.chrome.contains("没切成") {
                // Before restarting Chrome, the menu once more: what failed in it is often over
                // by now (12-17 14:19: the list of teams did not open; the same step worked later),
                // and a restart can fail too (a dialog keeps Chrome from quitting).
                if Chrome.extensionState(cfg)?.followEnabled == true {
                    let again = Chrome.switchClaudeAi(to: team, cfg: cfg)
                    Log.info("扩展没跟上，在 Chrome 的 claude.ai 菜单里再试一次：\(again.text)")
                    if !again.isFailure, Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 40) {
                        Log.info("Chrome：扩展已跟到 \(team.name)（菜单第二次切换，未重启 Chrome）")
                        return Words(r.summary + "｜Chrome 菜单再试一次后扩展已切好", "Switched to \(team.name) (Chrome followed on a second try)")
                    }
                }
                Log.info("扩展没跟上，重启 Chrome 强制切换")
                let ok = Chrome.forceOrg(uuid, cfg: cfg) && Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 60)
                return Words(r.summary + (ok ? "｜重启 Chrome 后扩展已切好" : "｜重启 Chrome 后扩展仍未切好"),
                             ok ? "Switched to \(team.name) (Chrome restarted to follow)" : "Desktop is on \(team.name); Chrome did not follow even after a restart (the log says why)")
            }
            return Words(r.summary, HeldRelay.load()?.waitsForApproval == true ? "On \(team.name): press Approve in Desktop, then the interrupted sessions go on"
                         : r.desktopOk && r.chromeOk ? "Switched to \(team.name)"
                         : r.desktopOk ? "Desktop is on \(team.name); Chrome has not followed yet (the log says why)"
                         : "The switch to \(team.name) did not finish (the log says why)")
        }
    }

    // MARK: panel

    private func setUpPanel() {
        var a = PanelActions()
        a.switchTo = { [weak self] name in self?.switchTo(name) }
        a.cancelPending = { [weak self] in self?.cancelPending() }
        a.switchNow = { [weak self] in self?.switchPendingNow() }
        a.toggleAuto = { [weak self] in self?.toggleAuto() }
        a.refresh = { [weak self] in self?.refreshNow() }
        a.refreshTeams = { [weak self] in self?.closePanel(); self?.refreshTeams() }
        a.status = { [weak self] in self?.closePanel(); self?.showStatus() }
        a.setup = { [weak self] in self?.setupClicked() }
        a.forceChrome = { [weak self] in self?.forceChromeClicked() }
        a.toggleLogin = { [weak self] in self?.toggleLogin() }
        a.openLogs = { [weak self] in self?.closePanel(); self?.openLogs() }
        a.openConfig = { [weak self] in self?.closePanel(); self?.openConfig() }
        a.quit = { [weak self] in self?.quit() }
        a.setEnglish = { [weak self] on in self?.setEnglish(on) }
        panel.actions = a
        let host = NSHostingController(rootView: PanelView(model: panel))
        host.sizingOptions = .preferredContentSize
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = host
        popover.delegate = self
    }

    @objc private func togglePanel() {
        if popover.isShown { closePanel(); return }
        guard let button = item.button else { return }
        updatePanel()
        // The panel hangs from the menu bar: as tall as the screen below it at most (the
        // popover's arrow and a margin taken off), and it scrolls past that.
        panel.maxHeight = (button.window?.screen ?? NSScreen.main).map { $0.visibleFrame.height - 28 }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        PaperView.back(popover)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func closePanel() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverDidShow(_ notification: Notification) {
        panel.active = true
        panelTick?.invalidate()
        panelTick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updatePanel() }
    }

    func popoverDidClose(_ notification: Notification) {
        panel.active = false
        panelTick?.invalidate()
        panelTick = nil
    }

    private var panelState: PanelState {
        var st = PanelState()
        st.snap = snapshot
        st.samples = samples
        st.pending = pending.map { p in
            PendingView(team: p.team.name, org: p.team.orgUuid, fireAt: p.fireAt, reason: p.reason, waitingSince: p.waitingSince,
                        running: p.running.map(\.title), reset: p.reset != nil, resetThere: p.resetThere,
                        otherModel: p.otherModel == nil ? nil : Config.load().otherModelName)
        }
        st.busy = busy
        st.resetting = resetting
        st.handoffTo = handoffOrg
        st.step = step
        st.lastStatus = lastStatus
        st.chromeHeld = Switcher.chromeHeld()
        st.loginOn = SMAppService.mainApp.status == .enabled
        st.refreshing = refreshing
        return st
    }

    private func updatePanel() {
        PanelFill.fill(panel, panelState, cfg: Config.load())
    }

    private func updateTitle() {
        let state = panelState
        let cfg = Config.load()
        let (title, tip) = PanelFill.title(state, cfg: cfg)
        let used = PanelFill.used(state, policy: cfg.policy).map { Int($0.rounded()) }
        if item.button?.image == nil || used != iconUsed {
            iconUsed = used
            let icon = StatusIcon.image(used: used.map(Double.init))
            icon.accessibilityDescription = "ClaudeTeamHop"
            item.button?.image = icon
        }
        item.button?.title = title
        item.button?.toolTip = tip.isEmpty ? nil : tip
        updatePanel()
    }

    // MARK: usage samples

    /// Keeps the current team's reading, to measure how fast it is used.
    private func record(_ u: OrgUsage?) {
        guard let u, u.error == nil, let five = u.fiveHour else { return }
        let s = UsageSample(at: u.fetchedAt, org: u.orgUuid, five: five.utilization, week: u.weeklyPeak)
        if samples.last == s { return }
        samples = Race.keep(samples + [s], now: Date())
        if let data = try? JSONEncoder().encode(samples) {
            try? FileManager.default.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)
            try? data.write(to: Self.samplesFile)
        }
    }

    static func loadSamples() -> [UsageSample] {
        guard let data = try? Data(contentsOf: samplesFile), let s = try? JSONDecoder().decode([UsageSample].self, from: data) else { return [] }
        return Race.keep(s, now: Date())
    }

    /// Text for the dialogs the panel opens, in the panel's language.
    private func say(_ zh: String, _ en: String) -> String { Config.load().english ? en : zh }

    private func confirm(_ title: String, _ text: String, ok: String? = nil) -> Bool {
        closePanel()
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: ok ?? say("继续", "Continue"))
        a.addButton(withTitle: say("取消", "Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Runs `work` off the main thread; what it returns is the status line (and, in Chinese, a notification).
    private func background(_ label: String, _ work: @escaping () -> Words) {
        busy = true
        updateTitle()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = work()
            DispatchQueue.main.async {
                self.busy = false
                self.handoffOrg = nil
                self.step = nil
                self.lastStatus = result
                self.updateTitle()
                notify("ClaudeTeamHop · \(label)", String(result.zh.prefix(220)))
                self.refresh()
                self.armFollow()
                self.armHeld()
            }
        }
    }

    // MARK: actions

    private func switchTo(_ name: String) {
        let cfg = Config.load()
        guard !busy, let team = cfg.teams.first(where: { $0.name == name }) else { return }
        guard AX.trusted else {
            AX.promptForTrust()
            _ = confirm(say("需要辅助功能权限", "Accessibility permission needed"),
                        say("请在 系统设置 → 隐私与安全性 → 辅助功能 里打开 ClaudeTeamHop，然后再点一次。",
                            "Turn on ClaudeTeamHop in System Settings → Privacy & Security → Accessibility, then click again."), ok: say("好", "OK"))
            return
        }
        guard confirm(say("切到 \(team.name)？", "Switch to \(team.name)?"),
                      say("Desktop 里正在跑的本地会话会被中断，切完后 ClaudeTeamHop 会自动让它们继续，并检查 artifact 和 connector。\nChrome 里会短暂打开一个 claude.ai 窗口让扩展跟上，完成后自动关闭。",
                          "Local sessions running in Desktop are interrupted; after the switch ClaudeTeamHop has them go on, and checks artifacts and connectors.\nChrome briefly opens a claude.ai window so that the extension follows, and closes it when done."),
                      ok: say("切换", "Switch")) else { return }
        pendingTimer?.invalidate()
        pending = nil
        doSwitch(team, label: "切换", trigger: "手动：在菜单里点的")
    }

    @objc private func toggleAuto() {
        var cfg = Config.load()
        cfg.autoSwitch = !(cfg.autoSwitch ?? true)
        cfg.save()
        if cfg.autoSwitch == false { pendingTimer?.invalidate(); pending = nil }
        lastStatus = cfg.autoSwitch == true ? Words("自动切换已打开", "Automatic switching is on") : Words("自动切换已关闭", "Automatic switching is off")
        updateTitle()
        if cfg.autoSwitch == true { evaluate(cfg) }
    }

    @objc private func refreshNow() { refresh() }

    /// The panel's 中 / EN switch: the panel and the menu bar title change at once.
    private func setEnglish(_ on: Bool) {
        var cfg = Config.load()
        guard cfg.english != on else { return }
        cfg.language = on ? "en" : "zh"
        cfg.save()
        updateTitle()
    }

    @objc private func refreshTeams() {
        background("刷新 team") {
            var cfg = Config.load()
            guard let names = Switcher.discoverTeams(&cfg) else { return Words("读不到 Desktop 的 team 菜单", "Can't read Desktop's team menu") }
            return Words("共 \(cfg.teams.count) 个：\(cfg.names.joined(separator: "、"))（读到 \(names.count) 个）",
                         "\(cfg.teams.count) teams: \(cfg.names.joined(separator: ", ")) (\(names.count) read)")
        }
    }

    @objc private func showStatus() {
        background("状态") {
            var cfg = Config.load()
            // A report of everything, as the command line prints it: in Chinese only.
            let text = Switcher.status(cfg) + "\n" + Snapshot.take(&cfg).describe(cfg)
            return Words(text, text)
        }
    }

    @objc private func setupClicked() {
        let cfg = Config.load()
        if !AX.trusted { AX.promptForTrust() }
        guard confirm(say("一次性准备", "One-time setup"),
                      say("会做三件事：\n1. 检查辅助功能权限\n2. 安装读写扩展存储的小脚本\n3. 退出并重开 Chrome 一次（自动恢复标签页），打开扩展的「跟随 claude.ai」模式。\n\n请先保存 Chrome 里没提交的表单。",
                          "Three things:\n1. Check the accessibility permission\n2. Install the small helper that reads and writes the extension's storage\n3. Quit and reopen Chrome once (tabs come back) to turn on the extension's \"follow claude.ai\" mode.\n\nSave any unsent forms in Chrome first.")) else { return }
        background("一次性准备") {
            guard Helper.install(cfg) else { return Words("辅助脚本安装失败，看日志", "The helper did not install (the log says why)") }
            if Chrome.extensionState(cfg)?.followEnabled == true { return Words("已经准备好了", "Already set up") }
            let ok = Chrome.enableFollow(cfg)
            Thread.sleep(forTimeInterval: 6)
            return ok && Chrome.extensionState(cfg)?.followEnabled == true ? Words("准备完成：扩展跟随已开启", "Setup done: the extension follows claude.ai")
                                                                           : Words("准备未完成，看日志", "Setup did not finish (the log says why)")
        }
    }

    @objc private func forceChromeClicked() {
        let cfg = Config.load()
        guard let uuid = DesktopLog.currentOrg() else { return }
        let team = cfg.name(of: uuid)
        guard confirm(say("重启 Chrome？", "Restart Chrome?"),
                      say("会退出并重开 Chrome（恢复标签页），把扩展切到 \(team)。", "Chrome quits and reopens (tabs come back) with the extension on \(team).")) else { return }
        background("强制切 Chrome") {
            let ok = Chrome.forceOrg(uuid, cfg: cfg) && Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 60)
            return ok ? Words("扩展已切到 \(team)", "The extension is on \(team)") : Words("扩展仍未切到 \(team)，看日志", "The extension is still not on \(team) (the log says why)")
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
