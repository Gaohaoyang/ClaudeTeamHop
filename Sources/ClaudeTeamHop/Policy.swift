import Foundation

struct Policy {
    var fiveHourSwitchAt: Double
    var weeklySwitchAt: Double
    var targetFiveHourMax: Double
    var targetWeeklyMax: Double
    /// How long an automatic switch that is due waits for running turns to end (0: no waiting).
    var idleWaitMax: TimeInterval = 600
    /// It stops waiting once either usage window reaches this percent.
    var noWaitAt: Double = 97

    var waitSummary: String {
        idleWaitMax > 0 ? "自动切换时有会话在跑就先等它这一轮跑完，最多等 \(mmss(idleWaitMax))；用量到 \(Int(noWaitAt))% 就不再等；停在权限确认或提问上的会话不算在跑"
                        : "自动切换不等正在跑的会话"
    }

    enum IdleVerdict: Equatable {
        /// Switch now. `note` says how the wait ended, when there was one or when turns are cut.
        case go(note: String?)
        case wait
    }

    /// An org change cuts every running turn: the work in flight is thrown away, queued messages
    /// are lost, and the session has to be woken by the relay. Most turns end within a few
    /// minutes, so a due automatic switch holds on until none is running, within these limits.
    /// `titles` are the running sessions'; a note about turns that are cut names them.
    func idleVerdict(running titles: [String], waited: TimeInterval, usage: OrgUsage?) -> IdleVerdict {
        let running = titles.count
        if running == 0 { return .go(note: waited > 0 ? "等了 \(mmss(waited))，会话都跑完了" : nil) }
        if idleWaitMax <= 0 { return .go(note: "还有 \(running) 个会话在跑（没开等待）：\(Policy.names(titles))") }
        if let u = usage, u.error == nil, u.peak >= noWaitAt {
            return .go(note: "用量到 \(Int(u.peak.rounded()))%，不再等，还有 \(running) 个会话在跑：\(Policy.names(titles))")
        }
        if waited >= idleWaitMax { return .go(note: "等满 \(mmss(idleWaitMax))，还有 \(running) 个会话在跑：\(Policy.names(titles))") }
        return .wait
    }

    /// The notification when a due switch starts to wait.
    func waitNotice(running titles: [String], team: String) -> String {
        "\(titles.count) 个会话还在跑：\(Policy.names(titles))。等这一轮跑完再切到 \(team)（最多等 \(mmss(idleWaitMax))）。要现在就切或取消，点菜单栏的 ClaudeTeamHop。"
    }

    /// "「A」「B」"
    static func names(_ titles: [String]) -> String { titles.map { "「\($0)」" }.joined() }

    var summary: String {
        "5 小时到 \(Int(fiveHourSwitchAt))% 或周用量（整周或单个模型如 Fable 的周限额）到 \(Int(weeklySwitchAt))% 时切走；只切到 5 小时 < \(Int(targetFiveHourMax))%、周 < \(Int(targetWeeklyMax))% 的 team；先选周用量最少的，相差不到 \(Int(Policy.evenWithin)) 个百分点时选缺 connector 最少的"
    }

    /// Why the current team should be left, or nil.
    func leaveReason(_ u: OrgUsage) -> String? {
        if let w = u.fiveHour, w.utilization >= fiveHourSwitchAt { return L("5 小时用量", "5h usage") + " \(Int(w.utilization.rounded()))%" }
        if let w = u.sevenDay, w.utilization >= weeklySwitchAt { return L("周用量", "week usage") + " \(Int(w.utilization.rounded()))%" }
        if let m = u.modelPeak, m.utilization >= weeklySwitchAt { return "\(m.name) " + L("周用量", "week usage") + " \(Int(m.utilization.rounded()))%" }
        return nil
    }

    /// The same for a model that only the 5 hours and the whole week hold (Opus 5.6): a model's
    /// own week (Fable's) is left out.
    func sharedLeaveReason(_ u: OrgUsage) -> String? {
        var shared = u
        shared.models = nil
        return leaveReason(shared)
    }

    /// The models whose own week alone is out on a team (Fable), with room in its 5 hours and its
    /// whole week: another model can go on there.
    func modelsOutAlone(_ u: OrgUsage) -> [String] {
        guard u.error == nil, sharedLeaveReason(u) == nil else { return [] }
        return (u.models ?? []).filter { $0.utilization >= weeklySwitchAt }.map(\.name)
    }

    /// Best team for such a model, once no team can be used with the one that has a week of its
    /// own: picked as `best` picks, with model weeks not counted.
    func bestShared(_ usages: [OrgUsage], current: String?, missing: [String: [String]], pagesHere: [String: Int] = [:]) -> OrgUsage? {
        let shared = usages.map { u -> OrgUsage in
            var u = u
            u.models = nil
            return u
        }
        guard let pick = best(shared, current: current, missing: missing, pagesHere: pagesHere) else { return nil }
        return usages.first { $0.orgUuid == pick.orgUuid }
    }

    func eligible(_ u: OrgUsage) -> Bool {
        u.error == nil && (u.fiveHour?.utilization ?? 0) < targetFiveHourMax && u.weeklyPeak < targetWeeklyMax
    }

    /// Teams whose weeks are used within this many points of each other count as used evenly.
    static let evenWithin: Double = 20

    /// Best team to move to. The teams are to be used evenly, so the week comes first (the
    /// tighter of the whole week and a model's own): only the teams within `evenWithin` points of
    /// the least used one are in question. Among them: core connectors signed in, then the week,
    /// then 5-hour usage, then the earlier 5-hour reset.
    /// Among teams about as good as that one (same connectors, weekly within 10 points, 5-hour
    /// within 15), the one that already holds more of the pages in use wins: sessions there can
    /// go on updating their pages instead of publishing new copies.
    func best(_ usages: [OrgUsage], current: String?, missing: [String: [String]], pagesHere: [String: Int] = [:]) -> OrgUsage? {
        func better(_ a: OrgUsage, _ b: OrgUsage) -> Bool {
            let ma = missing[a.orgUuid]?.count ?? 0, mb = missing[b.orgUuid]?.count ?? 0
            if ma != mb { return ma < mb }
            let wa = a.weeklyPeak, wb = b.weeklyPeak
            if abs(wa - wb) > 1 { return wa < wb }
            let fa = a.fiveHour?.utilization ?? 0, fb = b.fiveHour?.utilization ?? 0
            if abs(fa - fb) > 1 { return fa < fb }
            return (a.fiveHour?.resetsAt ?? .distantFuture) < (b.fiveHour?.resetsAt ?? .distantFuture)
        }
        let usable = usages.filter { $0.orgUuid != current && eligible($0) }
        let least = usable.map(\.weeklyPeak).min() ?? 0
        let candidates = usable.filter { $0.weeklyPeak < least + Policy.evenWithin }.sorted(by: better)
        guard let top = candidates.first else { return nil }
        let close = candidates.filter { c in
            (missing[c.orgUuid]?.count ?? 0) == (missing[top.orgUuid]?.count ?? 0)
                && c.weeklyPeak <= top.weeklyPeak + 10
                && (c.fiveHour?.utilization ?? 0) <= (top.fiveHour?.utilization ?? 0) + 15
        }
        let most = close.map { pagesHere[$0.orgUuid] ?? 0 }.max() ?? 0
        return close.first { (pagesHere[$0.orgUuid] ?? 0) == most } ?? top
    }
}

/// One snapshot of every team: usage, missing connectors, and the pick.
struct Snapshot {
    var at: Date
    var current: String?
    var usages: [OrgUsage]
    var missing: [String: [String]]     // orgUuid → core connectors not signed in
    var reconnect: [String: [String]]   // orgUuid → connectors that need reconnecting
    var blocked: [String: [String]]     // orgUuid → missing core connectors the org does not allow
    var next: OrgUsage?
    var leaveReason: String?
    /// Pages the active sessions work on, and how many of them each org already holds.
    var pagesInUse = 0
    var pagesHere: [String: Int] = [:]
    /// With no team to switch to as it is: the one to switch to and use its free reset there.
    var resetFallback: ResetFallback? = nil
    /// With neither: the team to go on with the other model (Opus 5.6) on, picked by the 5 hours
    /// and the whole week alone; set only when some team's model week (Fable's) is why there is none.
    var otherNext: OrgUsage? = nil

    var currentUsage: OrgUsage? { usages.first { $0.orgUuid == current } }

    /// The models with a week of their own (Fable), as the usage names them.
    var modelNames: [String] {
        var names: [String] = []
        for u in usages where u.error == nil {
            for m in u.models ?? [] where !names.contains(m.name) { names.append(m.name) }
        }
        return names
    }

    /// What happens at the switch threshold once no team can be used with the model that has a
    /// week of its own (Fable) as it is, nor through a free reset: go on with the other model.
    enum OtherStep: Equatable {
        /// The team in use has room in its 5 hours and whole week: stay, and move the sessions
        /// the model's week stopped to the other model.
        case stay
        /// Switch to this team for the other model.
        case switchTo(String)
    }

    /// Nil when there is a team for the first model (or its fallback), when the current team is
    /// not at the threshold, and when the other model has no team either.
    func otherStep(_ policy: Policy) -> OtherStep? {
        guard leaveReason != nil, next == nil, resetFallback == nil, let u = currentUsage, u.error == nil else { return nil }
        // At the threshold by the model's week alone.
        if policy.sharedLeaveReason(u) == nil { return .stay }
        return otherNext.map { .switchTo($0.orgUuid) }
    }

    /// Puts a reading of one team that is newer than the snapshot's into it, and judges again
    /// whether to leave when it is the team Desktop is on. A free reset empties a team's limits
    /// in a moment, and the next snapshot of every team is seconds to most of a minute away.
    /// An older reading, or one that failed, changes nothing.
    mutating func adopt(_ u: OrgUsage, policy: Policy) {
        guard u.error == nil, let i = usages.firstIndex(where: { $0.orgUuid == u.orgUuid }), usages[i].fetchedAt < u.fetchedAt else { return }
        usages[i] = u
        if u.orgUuid == current { leaveReason = policy.leaveReason(u) }
    }

    static func take(_ cfg: inout Config) -> Snapshot {
        let current = Reset.rehearseAs ?? DesktopLog.currentOrg()
        let usages = Usage.all(&cfg)
        var states: [String: [ConnectorState]] = [:]
        let lock = NSLock()
        let ids = usages.map(\.orgUuid)
        DispatchQueue.concurrentPerform(iterations: ids.count) { i in
            if let l = Connectors.list(orgUuid: ids[i]) { lock.lock(); states[ids[i]] = l; lock.unlock() }
        }
        if cfg.coreConnectors == nil, let cur = current, let l = states[cur] {
            cfg.coreConnectors = l.filter { $0.status == "connected" }.map(\.name)
            cfg.save()
        }
        let core = Set(cfg.coreConnectors ?? [])
        var missing: [String: [String]] = [:], reconnect: [String: [String]] = [:], blocked: [String: [String]] = [:]
        for (org, l) in states {
            let connected = Set(l.filter { $0.status == "connected" }.map(\.name))
            missing[org] = core.subtracting(connected).sorted()
            let notAllowed = Set(l.filter { !$0.canConnect }.map(\.name))
            blocked[org] = missing[org]?.filter { notAllowed.contains($0) }
            reconnect[org] = l.filter { $0.status == "needs_reconnect" }.map(\.name)
        }
        let policy = cfg.policy
        let cu = usages.first { $0.orgUuid == current }
        let pages = Artifacts.coverage(orgs: ids)
        let next = policy.best(usages, current: current, missing: missing, pagesHere: pages.have)
        let fallback = next == nil && (cfg.useFreeReset ?? true) ? policy.resetFallback(usages, current: current, missing: missing) : nil
        return Snapshot(at: Date(), current: current, usages: usages, missing: missing, reconnect: reconnect, blocked: blocked,
                        next: next,
                        leaveReason: cu.flatMap { policy.leaveReason($0) },
                        pagesInUse: pages.total, pagesHere: pages.have,
                        resetFallback: fallback,
                        otherNext: next == nil && fallback == nil
                            ? policy.bestShared(usages, current: current, missing: missing, pagesHere: pages.have) : nil)
    }

    /// "Google Drive（team 未开放）、Hex": marks the ones the user cannot connect themselves.
    static func label(_ missing: [String], blocked: [String]?) -> String {
        missing.map { (blocked ?? []).contains($0) ? $0 + L("（team 未开放）", " (not enabled for the team)") : $0 }.joined(separator: L("、", ", "))
    }

    /// What the current team's turn at the switch threshold would be: its free reset, or a switch.
    static func atThreshold(_ u: OrgUsage, next: OrgUsage?, fallback: ResetFallback? = nil, _ cfg: Config) -> String {
        let leave = next.map { "切到 \($0.name)" } ?? "没有符合条件的 team 可以切"
        switch cfg.policy.resetVerdict(u) {
        case .skip(let why) where next == nil && (cfg.useFreeReset ?? true):
            guard let fb = fallback else { return leave + "（不用免费重置：\(why)）" }
            return "\(fallbackText(fb))；\(u.name) 自己不用免费重置：\(why)"
        case .use(_, let five, let weekly):
            let after = "预计重置后 5 小时 \(Int(five.rounded()))%、周 \(Int(weekly.rounded()))%"
            return cfg.useFreeReset ?? true ? "先用 \(u.name) 的免费重置（\(after)），不切 team"
                                             : leave + "；这个 team 还有免费重置，在 Claude 的 Settings → Usage 点 Reset for free 就不用切（\(after)）"
        case .skip(let why):
            return cfg.useFreeReset ?? true ? leave + "（不用免费重置：\(why)）" : leave
        }
    }

    /// "Team B，切过去后马上用掉它的免费重置（…）": what a switch to the fallback does.
    static func fallbackText(_ fb: ResetFallback) -> String {
        L("切到 \(fb.name)，切过去后马上用掉它的免费重置（预计重置后 5 小时 \(Int(fb.fiveHourAfter.rounded()))%、周 \(Int(fb.weeklyAfter.rounded()))%）",
          "switch to \(fb.name) and use its free reset right away (expected after the reset: 5h \(Int(fb.fiveHourAfter.rounded()))%, week \(Int(fb.weeklyAfter.rounded()))%)")
    }

    /// The next pick, or the fallback when there is none.
    var nextText: String {
        if let next { return next.name }
        return resetFallback.map { L("没有直接能切的 team；备选：", "no team to switch to as it is; fallback: ") + Snapshot.fallbackText($0) }
            ?? L("没有符合条件的 team", "no team qualifies")
    }

    /// "页面 3/5": of the 5 pages in use, 3 already have a copy in this org.
    func pagesLabel(_ org: String) -> String? {
        pagesInUse > 0 ? L("页面", "pages") + " \(pagesHere[org] ?? 0)/\(pagesInUse)" : nil
    }

    func describe(_ cfg: Config) -> String {
        var lines: [String] = []
        for u in usages {
            let pick = u.orgUuid == (next?.orgUuid ?? resetFallback?.orgUuid)
            var l = (u.orgUuid == current ? "▶ " : pick ? "→ " : "  ") + u.name + "：" + u.line
            if let p = pagesLabel(u.orgUuid) { l += "｜" + p }
            if let m = missing[u.orgUuid], !m.isEmpty { l += "｜缺 " + Snapshot.label(m, blocked: blocked[u.orgUuid]) }
            lines.append(l)
        }
        lines.append("下一个：" + nextText)
        if let r = leaveReason { lines.append("当前 team 该切了：\(r)") }
        if let u = currentUsage, u.error == nil { lines.append("到阈值时：" + Snapshot.atThreshold(u, next: next, fallback: resetFallback, cfg)) }
        lines.append("规则：" + cfg.policy.summary)
        lines.append("等待：" + cfg.policy.waitSummary)
        return lines.joined(separator: "\n")
    }
}
