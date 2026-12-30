import Foundation

/// What the panel shows of a switch or reset that is due.
struct PendingView {
    var team: String
    var org: String?
    var fireAt: Date
    var reason: String
    var waitingSince: Date?
    var running: [String] = []
    var reset = false
    var resetThere = false
    /// A switch for this other model (Opus 5.6): no team has room for Fable.
    var otherModel: String? = nil
}

/// What the app is doing right now, as far as the panel is concerned.
struct PanelState {
    var snap: Snapshot?
    var samples: [UsageSample] = []
    var pending: PendingView?
    var busy = false
    var resetting = false
    var handoffTo: String?
    var step: String?
    /// The last thing done, in both languages (text from a switch or a reset, which comes from
    /// the log, has only the Chinese).
    var lastStatus: Words = ""
    var chromeHeld: String?
    var loginOn = false
    var refreshing = false
}

enum PanelFill {
    static let horizon: TimeInterval = 24 * 3600
    /// How many changes the timetable lists; the rest are counted in its last line.
    static let maxSteps = 7

    static func fill(_ m: PanelModel, _ s: PanelState, cfg: Config, now: Date = Date()) {
        m.english = cfg.english
        Lang.speaking(cfg) { fillIn(m, s, cfg: cfg, now: now) }
    }

    private static func fillIn(_ m: PanelModel, _ s: PanelState, cfg: Config, now: Date) {
        let policy = cfg.policy
        let snap = s.snap
        let short: (String?) -> String = { org in
            guard let org else { return "–" }
            return cfg.shortName(snap?.usages.first { $0.orgUuid == org }?.name ?? cfg.name(of: org))
        }
        var shorts: [String: String] = [:]
        for u in snap?.usages ?? [] { shorts[u.orgUuid] = cfg.shortName(u.name) }
        let and = L("、", ", ")

        let cur = snap?.currentUsage
        let measured = cur.flatMap { Race.rate(s.samples, org: $0.orgUuid, now: now) }
        let average = measured == nil ? cur.flatMap { $0.error == nil ? Race.windowRate($0, now: now) : nil } : nil
        // In the first minutes after a 5-hour reset or a switch to a team whose 5 hours had not
        // started there is neither, and the pace measured just before goes on (the panel used to
        // be blank for those 10 minutes).
        let carried = measured == nil && average == nil ? cur.flatMap { Race.carried(s.samples, org: $0.orgUuid, now: now) } : nil
        let rate = measured ?? average ?? carried
        let auto = cfg.autoSwitch ?? true
        // Why the team in use is to be left, worded in the panel's language (the snapshot's was
        // worded when it was read).
        let leaveReason = snap?.leaveReason.map { r in cur.flatMap { policy.leaveReason($0) } ?? r }
        // The models with a week of their own (Fable), and the other model that goes on once no
        // team has room for them (Opus 5.6).
        let other = cfg.otherModelName
        var limited: [String] = []
        for u in snap?.usages ?? [] where u.error == nil {
            for m in u.models ?? [] where !limited.contains(m.name) { limited.append(m.name) }
        }
        // With the first model alone.
        let firstOnly: Forecast? = {
            guard let snap, let current = snap.current, let rate, cur?.error == nil else { return nil }
            return Race.forecast(snap.usages, current: current, rate: rate, policy: policy, missing: snap.missing, pagesHere: snap.pagesHere,
                                 useFreeReset: cfg.useFreeReset ?? true, now: now, horizon: horizon)
        }()
        // The timetable: what the app does. With automatic switching on it goes on with the other
        // model once no team has room for the first one (12-17), so that is counted in.
        let withOther = auto && !limited.isEmpty
        let forecast: Forecast? = {
            guard withOther, let snap, let current = snap.current, let rate, let cur, cur.error == nil else { return firstOnly }
            return Race.forecast(snap.usages, current: current, rate: rate, policy: policy, missing: snap.missing, pagesHere: snap.pagesHere,
                                 useFreeReset: cfg.useFreeReset ?? true, other: Race.sharedRate(rate, cur), now: now, horizon: horizon)
        }()
        // On the other model already: Fable's week is used up on the team in use.
        let nowOther = withOther && (cur.map { onOther($0, policy: policy) } ?? false)
        let first = forecast?.legs.first
        let second = forecast?.legs.dropFirst().first
        // The team the timetable switches to first. The list marks it as the next one; with a
        // switch due or the threshold reached, the next one is the app's pick of the moment.
        let taker: Leg? = auto && s.pending == nil && !s.busy && snap?.leaveReason == nil
            ? forecast?.legs.dropFirst().first { $0.how == .switched || $0.how == .switchedAndReset || ($0.how == .other && $0.org != cur?.orgUuid) } : nil
        let lineup = snap.map { Race.lineup($0, policy: policy, order: cfg.teams.compactMap(\.orgUuid), now: now, next: taker?.org) } ?? []
        func time(_ d: Date) -> String { Race.time(d, now: now) }
        func away(_ d: Date) -> String { Race.away(d.timeIntervalSince(now)) }
        func pct(_ v: Double?) -> String { v.map { "\(Int(min(100, $0).rounded()))%" } ?? "–" }

        // Once no team is left for a model with a week of its own (Fable): another model, which
        // only the shared limits hold, and how long it lasts at this pace.
        let down: Downgrade? = {
            guard withOther, firstOnly?.runsOutAt != nil, let rate, let cur, let snap, let current = snap.current else { return nil }
            return Race.downgrade(snap.usages, current: current, rate: rate, other: Race.sharedRate(rate, cur), policy: policy,
                                  missing: snap.missing, pagesHere: snap.pagesHere, useFreeReset: cfg.useFreeReset ?? true,
                                  now: now, horizon: horizon)
        }()
        let fableName = limited.joined(separator: L("、", " and "))
        // For the headline: "；改用 Opus 5.6 能撑到 19:55".
        let downShort: String = {
            guard let down, !down.stretches.isEmpty else { return "" }
            return down.runsOutAt.map { L("；改用 \(other) 能撑到 \(time($0))", "; with \(other) it lasts until \(time($0))") }
                ?? L("；改用 \(other) 24 小时内都够用", "; with \(other) it lasts past 24 hours")
        }()

        // Headline: what happens next and when. What the forecast expects says so (预计): it
        // goes by the pace of the last hour.
        var head = L("正在读取用量…", "Reading usage…"), sub = ""
        if s.busy {
            if s.resetting {
                head = L("正在用免费重置…", "Using the free reset…")
            } else if let to = s.handoffTo {
                head = L("正在切到 \(short(to))…", "Switching to \(short(to))…")
            } else {
                head = L("正在处理…", "Working…")
            }
            // The steps are the log's lines, which are in Chinese.
            sub = L(s.step ?? "", "")
        } else if let p = s.pending, let since = p.waitingSince {
            let n = p.running.count
            let reason = cur.flatMap { policy.leaveReason($0) } ?? p.reason
            head = L("等 \(n) 个会话结束再切换", "Waiting for \(n) \(n == 1 ? "session" : "sessions") to finish before switching")
            sub = L("然后切到 \(p.team)（\(reason)）· 已等 \(mmss(now.timeIntervalSince(since)))，最多等 \(mmss(policy.idleWaitMax))",
                    "Then switch to \(p.team) (\(reason)) · waited \(mmss(now.timeIntervalSince(since))) of up to \(mmss(policy.idleWaitMax))")
        } else if let p = s.pending {
            let left = max(0, Int(p.fireAt.timeIntervalSince(now)))
            let reason = cur.flatMap { policy.leaveReason($0) } ?? p.reason
            if p.reset {
                head = L("\(left) 秒后用免费重置", "Free reset in \(left)s")
                sub = L("\(p.team) \(reason)；重置后继续用这个 team", "\(p.team) \(reason); this team stays in use after the reset")
            } else {
                head = L("\(left) 秒后切到 \(cfg.shortName(p.team))", "Switching to \(cfg.shortName(p.team)) in \(left)s")
                sub = reason + (p.resetThere ? L("；切过去后马上用它的免费重置", "; its free reset is used right after the switch") : "")
                    + (p.otherModel.map { L("；所有 team 的 \(fableName) 都用完了，会话改用 \($0)", "; \(fableName) is used up on every team, sessions move to \($0)") } ?? "")
            }
        } else if let snap, let cur {
            if let e = cur.error {
                head = L("读不到 \(cur.name) 的用量", "Can't read \(cur.name)'s usage")
                sub = e
            } else if let reason = leaveReason, auto, let step = snap.otherStep(policy) {
                head = (cur.modelPeak?.utilization ?? 0) >= 100
                    ? L("没有 team 能用 \(fableName)，现在用 \(other)", "No team has \(fableName) left: on \(other) now")
                    : L("没有别的 team 能用 \(fableName)，接下来改用 \(other)", "No other team has \(fableName) left: on to \(other) next")
                switch step {
                case .stay:
                    sub = L("\(reason)；不切 team，被 \(fableName) 挡住的会话换成 \(other) 后继续", "\(reason); no switch, sessions \(fableName) stopped move to \(other) and go on")
                case .switchTo(let org):
                    sub = L("\(reason)；切到 \(short(org))，会话改用 \(other)", "\(reason); switch to \(short(org)), sessions move to \(other)")
                }
            } else if let reason = leaveReason {
                head = auto ? L("已到切换阈值，但没有可切换的 team", "At the switch threshold, but no team to switch to") : L("已到切换阈值", "At the switch threshold")
                sub = auto ? "\(reason)\(L("；", "; "))\(snap.nextText)" + (snap.next == nil && snap.resetFallback == nil ? downShort : "")
                           : reason + L("；自动切换已关", "; automatic switching is off")
            } else if let first, let why = first.why {
                let who = short(cur.orgUuid)
                if !auto {
                    head = L("预计 \(away(first.end))到切换阈值", "Expected to reach the switch threshold \(away(first.end))")
                    sub = "\(who) \(why)"
                } else if let second {
                    switch second.how {
                    case .other:
                        head = second.org == cur.orgUuid
                            ? L("预计 \(away(first.end)) \(fableName) 用完，改用 \(other)", "\(fableName) expected to run out \(away(first.end)): on to \(other)")
                            : L("预计 \(away(first.end))切到 \(short(second.org))，改用 \(other)", "Expected switch to \(short(second.org)) \(away(first.end)), moving to \(other)")
                        sub = L("\(who) \(why) 时没有能用 \(fableName) 的 team", "\(who) \(why) with no team left for \(fableName)") + downShort
                    case .stuck:
                        head = L("预计 \(away(first.end))没有可切换的 team", "Expected to run out of teams \(away(first.end))")
                        let back = second.end < now.addingTimeInterval(horizon)
                        sub = L("\(who) \(why) 时要等额度恢复，" + (back ? "预计 \(time(second.end)) 有 team 可用" : "24 小时内都没有 team 可用"),
                                "\(who) \(why): wait for limits to reset; " + (back ? "a team is expected to be free at \(time(second.end))" : "no team is free within 24 hours"))
                            + downShort
                    case .reset:
                        head = L("预计 \(away(first.end))用免费重置", "Expected free reset \(away(first.end))")
                        sub = L("\(who) \(why) 时先重置，不切 team", "\(who) \(why): reset first, no switch")
                    case .switchedAndReset:
                        head = L("预计 \(away(first.end))切换", "Expected switch \(away(first.end))")
                        sub = L("\(who) \(why) 时切到 \(short(second.org))，并用它的免费重置", "\(who) \(why): switch to \(short(second.org)) and use its free reset")
                    default:
                        head = L("预计 \(away(first.end))切换", "Expected switch \(away(first.end))")
                        sub = L("\(who) \(why) 时切到 \(short(second.org))", "\(who) \(why): switch to \(short(second.org))")
                    }
                }
            } else {
                // Nothing is coming within the day, or there is no speed to go by yet.
                head = first != nil ? L("预计 24 小时内不用切换", "No switch expected within 24 hours") : L("正在估算用量速度…", "Estimating the usage pace…")
                sub = L("\(cur.name) 已用：5 小时 \(pct(cur.fiveHour?.utilization)) · 周 \(pct(cur.sevenDay?.utilization))",
                        "\(cur.name) used: 5h \(pct(cur.fiveHour?.utilization)) · week \(pct(cur.sevenDay?.utilization))")
                    + (cur.models ?? []).map { " · \($0.name) " + L("周", "week") + " \(pct($0.utilization))" }.joined()
            }
            if !auto, leaveReason == nil {
                let off = L("自动切换已关", "automatic switching is off")
                sub += sub.isEmpty ? off : " · " + off
            }
        } else if snap != nil {
            head = L("Desktop 不在任何已知 team 上", "Desktop is not on any known team")
        }
        m.headline = head
        m.subline = sub

        // Banner with the buttons for a switch or reset that is due.
        if let p = s.pending, !s.busy {
            let reason = cur.flatMap { policy.leaveReason($0) } ?? p.reason
            if let since = p.waitingSince {
                m.banner = Banner(text: L("等会话结束再切到 \(p.team)（已等 \(mmss(now.timeIntervalSince(since)))）",
                                          "Waiting for sessions to finish, then switching to \(p.team) (waited \(mmss(now.timeIntervalSince(since))))"),
                                  sessions: p.running, switchNow: true)
            } else {
                let left = max(0, Int(p.fireAt.timeIntervalSince(now)))
                let what = p.reset ? L("用掉 \(p.team) 的一次免费重置", "use \(p.team)'s free reset")
                    : p.resetThere ? L("切到 \(p.team) 并用掉它的免费重置", "switch to \(p.team) and use its free reset")
                    : p.otherModel.map { L("切到 \(p.team) 并改用 \($0)", "switch to \(p.team) and move to \($0)") } ?? L("切到 \(p.team)", "switch to \(p.team)")
                m.banner = Banner(text: L("\(left) 秒后\(what)", "In \(left)s: \(what)"),
                                  detail: reason + L("；取消后 30 分钟内不再自动切", "; cancel to stop automatic switching for 30 minutes"), switchNow: false)
            }
        } else {
            m.banner = nil
        }

        // Status line.
        var status = s.lastStatus.text
        if let held = s.chromeHeld {
            status = L("Chrome 扩展先留在 \(cfg.name(of: held))，Desktop 重连 Chrome 后自动跟过来",
                       "The Chrome extension stays on \(cfg.name(of: held)) for now and follows once Desktop reconnects to Chrome")
                + (status.isEmpty ? "" : L("｜", " | ") + status)
        }
        if status.isEmpty, s.refreshing { status = L("正在刷新用量…", "Refreshing usage…") }
        m.status = status
        (m.statusTitle, m.statusItems) = StatusText.parse(status)
        m.updated = snap.map { L("\(Log.stamp($0.at).suffix(8).prefix(5)) 更新", "updated \(Log.stamp($0.at).suffix(8).prefix(5))") } ?? ""

        // The timetable for the next 24 hours.
        var steps: [PlanStep] = []
        var planNote = "", planEnd = "", planGap = false
        let until = time(now.addingTimeInterval(horizon))
        if let forecast, let first, let cur, let rate {
            let fablePct = cur.modelPeak.map { "\($0.name) " + L("本周", "this week") + " \(pct($0.utilization))" } ?? ""
            steps.append(PlanStep(id: 0, kind: .now, time: L("现在", "Now"),
                                  text: nowOther ? L("在用 \(cur.name) · \(other)（\(fablePct)）", "Using \(cur.name) · \(other) (\(fablePct))") : L("在用 \(cur.name)", "Using \(cur.name)"),
                                  away: "", why: ""))
            let later = Array(forecast.legs.dropFirst())
            if !auto {
                if let why = first.why {
                    steps.append(PlanStep(id: 1, kind: .alert, time: time(first.end),
                                          text: L("\(why)，自动切换已关，不会自动切", "\(why); automatic switching is off, so no switch"),
                                          away: away(first.end), why: ""))
                } else {
                    planEnd = L("到 \(until) 都不到切换阈值", "Below the switch threshold until \(until)")
                }
            } else {
                for (i, leg) in later.prefix(maxSteps).enumerated() {
                    let before = forecast.legs[i]
                    // Already on the other model here: the forecast's first step says so again.
                    if nowOther, i == 0, leg.how == .other, leg.org == before.org { continue }
                    let wasOther = before.how == .other || (i == 0 && nowOther)
                    var kind = PlanStep.Kind.change
                    let text: String
                    switch leg.how {
                    case .reset: text = L("用免费重置，继续用 \(leg.name)", "Free reset, \(leg.name) stays in use"); kind = .reset
                    case .resumed where wasOther:
                        text = L("\(leg.name) 的 \(fableName) 恢复，换回 \(fableName)", "\(leg.name)'s \(fableName) is back: back to \(fableName)"); kind = .reset
                    case .resumed: text = L("\(leg.name) 的额度恢复，继续用", "\(leg.name)'s limits reset, it stays in use"); kind = .reset
                    case .other where leg.org == before.org:
                        text = L("没有能用 \(fableName) 的 team：改用 \(other)", "No team left for \(fableName): on to \(other)")
                    case .other:
                        text = wasOther ? L("切到 \(leg.name)，继续用 \(other)", "Switch to \(leg.name), still on \(other)")
                                        : L("切到 \(leg.name)，改用 \(other)", "Switch to \(leg.name) and move to \(other)")
                    case .stuck: text = L("没有可切换的 team，要等额度恢复", "No team to switch to: wait for limits to reset"); kind = .alert
                    case .switchedAndReset: text = L("切到 \(leg.name)，并用它的免费重置", "Switch to \(leg.name) and use its free reset")
                    case .switched where wasOther: text = L("切到 \(leg.name)，换回 \(fableName)", "Switch to \(leg.name), back to \(fableName)")
                    default: text = L("切到 \(leg.name)", "Switch to \(leg.name)")
                    }
                    let why = before.how == .stuck ? L("\(leg.name) 的额度恢复", "\(leg.name)'s limits reset")
                        : leg.how == .resumed && wasOther ? L("\(fableName) 周用量低于 \(Int(policy.targetWeeklyMax))%", "\(fableName) week under \(Int(policy.targetWeeklyMax))%")
                        : "\(before.name) \(before.why ?? "")"
                    steps.append(PlanStep(id: i + 1, kind: kind, time: time(leg.start), text: text, away: away(leg.start), why: why))
                }
                let rest = later.dropFirst(maxSteps)
                let more = zip(forecast.legs.dropFirst(maxSteps), rest).filter { $0.org != $1.org }.count
                let then = L("之后还会再切换 \(more) 次", "Then \(more) more \(more == 1 ? "switch" : "switches")")
                if let gap = rest.first(where: { $0.how == .stuck }) {
                    let span = gap.end < now.addingTimeInterval(horizon)
                        ? L("\(Race.span(gap.start, gap.end, now: now)) 没有可切换的 team", "no team to switch to \(Race.span(gap.start, gap.end, now: now))")
                        : L("\(time(gap.start)) 起没有可切换的 team", "no team to switch to from \(time(gap.start))")
                    planEnd = (more > 0 ? then + L("；", "; ") : L("之后 ", "Then ")) + span
                    planGap = true
                } else if !rest.isEmpty {
                    planEnd = more > 0 ? then + L("，到 \(until) 额度都够用", "; enough left until \(until)") : L("之后到 \(until) 额度都够用", "Then enough left until \(until)")
                } else if later.last?.how != .stuck {
                    planEnd = later.isEmpty ? L("到 \(until) 都不用切换", "No switch needed until \(until)") : L("之后到 \(until) 额度都够用", "Then enough left until \(until)")
                }
            }
            let per = Int(rate.five.rounded())
            if rate.five < 0.5 {
                planNote = L("最近没有用量", "No recent usage")
            } else if measured != nil {
                planNote = L("按最近的速度估算：5 小时额度每小时用 \(per)%", "Estimated from the recent pace: \(per)% of the 5-hour limit per hour")
            } else if carried != nil {
                planNote = L("按重置或切换前的速度估算：5 小时额度每小时用 \(per)%",
                             "Estimated from the pace before the reset or switch: \(per)% of the 5-hour limit per hour")
            } else {
                planNote = L("按这个 5 小时窗口的平均速度估算：每小时用 \(per)%", "Estimated from this 5-hour window's average: \(per)% per hour")
            }
        } else if cur != nil {
            planNote = L("还没有足够的用量数据，过几分钟就能估出来", "Not enough usage data yet; an estimate comes in a few minutes")
        }
        m.steps = steps
        if let down {
            let fable = limited.joined(separator: and)
            func name(_ org: String) -> String { snap?.usages.first { $0.orgUuid == org }?.name ?? cfg.name(of: org) }
            if down.stretches.isEmpty {
                let t = time(down.runsOutAt ?? down.start)
                m.fallback = L("\(t) 起改用 \(other) 也没有 team 可用：各 team 的 5 小时或整周额度也不够",
                               "From \(t), no team has room for \(other) either: every team's 5-hour or weekly limit is used up too")
                m.fallbackDetail = ""
            } else {
                m.fallback = down.runsOutAt.map { end in
                    L("\(fable) 用完时改用 \(other)：能撑到 \(time(end))，还有 \(Race.until(end.timeIntervalSince(now)))",
                      "When \(fable) runs out, use \(other): it lasts until \(time(end)), \(Race.until(end.timeIntervalSince(now))) from now")
                } ?? L("\(fable) 用完时改用 \(other)：24 小时内都够用", "When \(fable) runs out, use \(other): it lasts past 24 hours")
                m.fallbackDetail = L("要用 \(other) 的时段：", "Stretches on \(other): ")
                    + down.stretches.map { "\(Race.span($0.start, $0.end, now: now)) " + $0.teams.map(name).joined(separator: and) }.joined(separator: L("；", "; "))
            }
            m.fallbackHelp = L("\(fable) 的周限额只管 \(fable)；\(other) 只受 5 小时和整周额度限制。按现在的速度估算：5 小时额度每小时用得和现在一样多，"
                + "整周额度按整周和 \(fable) 周的比例折算；有 team 能用 \(fable) 时先用 \(fable)。所有 team 的 \(fable) 都用完时，自动切换改按 5 小时和整周额度选 team，"
                + "把被 \(fable) 挡住或切换时打断的会话换成 \(other) 后让它们继续；当前 team 的 5 小时和整周还够时不切 team。之后切到 \(fable) 还有额度的 team，或当前 team 的 \(fable) 周用量回到 \(Int(policy.targetWeeklyMax))% 以下时，再把这些会话换回原来的模型；只换本 app 换过的，你自己换的不动。",
                "\(fable)'s weekly limit holds \(fable) alone; \(other) is held only by the 5-hour and weekly limits. Estimated at the current pace: the 5-hour limit fills as fast as now, "
                + "the weekly limit at its share of the \(fable) week; \(fable) is used whenever a team has it. Once \(fable) is used up on every team, automatic switching picks teams by the 5-hour and weekly limits, "
                + "and moves the sessions \(fable) stopped, or the switch cut off, to \(other) before they go on; with room left in the current team's 5 hours and week it stays. A later switch to a team with \(fable) left, or the current team's \(fable) week going back under \(Int(policy.targetWeeklyMax))%, moves them back; only the ones this app moved, never ones you moved yourself.")
        } else {
            m.fallback = ""
            m.fallbackDetail = ""
            m.fallbackHelp = ""
        }
        m.planNote = planNote
        m.planEnd = planEnd
        m.planEndAlert = planGap

        // The list.
        m.rows = lineup.map { r in
            var parts: [String] = []
            switch r.role {
            case .running:
                // On the other model here: what ends its run is the 5 hours or the week, not Fable.
                let run = nowOther && second?.how == .other && second?.org == first?.org ? second : first
                if let first = run, let why = first.why {
                    parts.append(L("\(why)还有 \(Race.until(first.end.timeIntervalSince(now)))", "\(why) in \(Race.until(first.end.timeIntervalSince(now)))"))
                    if auto, second?.how == .reset { parts.append(L("到时先重置", "free reset then")) }
                }
                else if first != nil { parts.append(L("24 小时内不到阈值", "below the threshold for 24 hours")) }
                else if let why = r.why { parts.append(why) }
            case .next:
                if let taker, taker.org == r.orgUuid {
                    parts.append(L("预计 \(time(taker.start)) 切到这里", "switch here expected at \(time(taker.start))")
                                 + (taker.how == .switchedAndReset ? L("，并用它的免费重置", ", with its free reset") : ""))
                    if let back = r.back, back > now { parts.append(L("\(Race.until(back.timeIntervalSince(now)))后恢复", "back in \(Race.until(back.timeIntervalSince(now)))")) }
                } else if snap?.next == nil {
                    parts.append(L("备选：切过去后用它的免费重置", "fallback: switch here and use its free reset"))
                } else if auto, cfg.useFreeReset ?? true, s.pending == nil, let cur, case .use = policy.resetVerdict(cur) {
                    parts.append(L("免费重置用过后，再到阈值时切到这里", "after the free reset, the next switch comes here"))
                } else {
                    parts.append(L("到阈值时切到这里", "switch here at the threshold"))
                }
            case .ready:
                parts.append(L("可以切换", "can be switched to"))
            case .bench:
                if let back = r.back { parts.append(L("\(Race.until(back.timeIntervalSince(now)))后恢复", "back in \(Race.until(back.timeIntervalSince(now)))")) }
                if let why = r.why { parts.append(why) }
            }
            let resetSaid = r.role == .running && auto && second?.how == .reset && first?.why != nil
            if r.freeResets > 0, !resetSaid, r.role != .bench || r.why != Race.unreadable {
                parts.append(L("免费重置 \(r.freeResets) 次", "\(r.freeResets) free \(r.freeResets == 1 ? "reset" : "resets")"))
            }
            if let mi = snap?.missing[r.orgUuid], !mi.isEmpty { parts.append(L("缺 ", "missing ") + Snapshot.label(mi, blocked: snap?.blocked[r.orgUuid])) }
            if let p = snap?.pagesLabel(r.orgUuid) { parts.append(p) }
            return PanelRow(org: r.orgUuid, name: r.name, short: shorts[r.orgUuid] ?? r.name, role: r.role,
                            bars: bars(r, now: now), detail: parts.joined(separator: " · "))
        }
        m.busy = s.busy
        m.autoOn = auto
        m.loginOn = s.loginOn
        m.tone = s.busy ? .busy : (cur?.error != nil || snap?.leaveReason != nil || snap.map { $0.current == nil } == true) ? .alert : .normal
    }

    /// A team's limits as the list draws them: its 5 hours, its week, and the week of each model
    /// that has one, each with how much is used and when it resets.
    static func bars(_ r: Runner, now: Date) -> [PanelBar] {
        func bar(_ label: String, _ what: String, _ used: Double?, _ resetsAt: Date?, notStarted: String? = nil) -> PanelBar {
            guard let used else { return PanelBar(label: label, used: nil, resets: "", help: L("\(what)用量未知", "\(what) usage unknown")) }
            var help = L("\(what)额度已用 \(Int(used.rounded()))%", "\(what) limit: \(Int(used.rounded()))% used"), resets = ""
            if let resetsAt {
                resets = Race.resetTime(resetsAt, now: now)
                help += resetsAt > now ? L("，\(Race.clock(resetsAt, now: now)) 重置（还有 \(Race.until(resetsAt.timeIntervalSince(now)))）",
                                           ", resets \(Race.clock(resetsAt, now: now)) (in \(Race.until(resetsAt.timeIntervalSince(now))))")
                                       : L("，已经重置，等下一次刷新", ", already reset; waiting for the next refresh")
            } else if let notStarted, used < 0.5 {
                resets = L("未开始", "not started")
                help += L("；", "; ") + notStarted
            }
            return PanelBar(label: label, used: used, resets: resets, help: help)
        }
        var out = [bar(L("5 小时", "5h"), L("5 小时", "5-hour"), r.fiveUsed, r.fiveResetsAt,
                       notStarted: L("这个 5 小时窗口还没开始，用的时候才开始计时", "this 5-hour window has not started; it starts with the next use")),
                   bar(L("周", "Week"), L("周", "Weekly"), r.weekUsed, r.weekResetsAt)]
        // A team whose usage could not be read has no models either: two empty bars.
        for m in r.models { out.append(bar(m.name, L("\(m.name) 周", "\(m.name) weekly"), m.utilization, m.resetsAt)) }
        return out
    }

    /// How much of a team is used, in percent: the fuller of its 5 hours and its week, where a
    /// model's own week counts as the week.
    /// A model's own week (Fable's) is used up on this team: its sessions here run on the other
    /// model (Opus 5.6), which only the 5 hours and the whole week hold.
    static func onOther(_ u: OrgUsage, policy: Policy) -> Bool {
        (u.modelPeak?.utilization ?? 0) >= policy.weeklySwitchAt
    }

    private static func used(_ u: OrgUsage, s: PanelState, policy: Policy, now: Date) -> Double? {
        if onOther(u, policy: policy) {
            let fiveRate = Race.rate(s.samples, org: u.orgUuid, now: now)?.five
            return min(100, Race.firstShared(u, fiveRate: fiveRate, policy: policy, now: now).used)
        }
        let five = u.fiveHour.map { min(100, $0.utilization) }
        let week = u.sevenDay == nil && u.modelPeak == nil ? nil : min(100, u.weeklyPeak)
        return [five, week].compactMap { $0 }.max()
    }

    /// What the menu bar icon's ring shows: how much of the team Desktop is on is used. Nil while
    /// a switch or reset runs and when the team's usage could not be read. Once Fable is used up
    /// there, the limit of the model in use (Opus 5.6) that comes first, not Fable's 100%.
    static func used(_ s: PanelState, policy: Policy = Config.defaults.policy, now: Date = Date()) -> Double? {
        guard !s.busy, let u = s.snap?.currentUsage, u.error == nil else { return nil }
        return used(u, s: s, policy: policy, now: now)
    }

    /// The menu bar title: the team Desktop is on and how much of it is used.
    static func title(_ s: PanelState, cfg: Config, now: Date = Date()) -> (String, String) {
        Lang.speaking(cfg) {
            if s.busy { return (s.resetting ? L(" 重置中…", " Resetting…") : L(" 切换中…", " Switching…"), "") }
            if let p = s.pending { return (p.reset ? L(" ↻ 重置", " ↻ Reset") : " → \(cfg.shortName(p.team))", "") }
            guard let u = s.snap?.currentUsage else { return ("", "") }
            guard u.error == nil else { return (" \(cfg.shortName(u.name)) ?", "\(u.name)：\(u.error ?? "")") }
            func pct(_ v: Double?) -> String { v.map { "\(Int(min(100, $0).rounded()))%" } ?? "–" }
            let text = " \(cfg.shortName(u.name)) " + pct(used(u, s: s, policy: cfg.policy, now: now))
            let models = (u.models ?? []).map { L("，\($0.name) 本周 \(pct($0.utilization))", ", \($0.name) this week \(pct($0.utilization))") }.joined()
            var other = ""
            if onOther(u, policy: cfg.policy), let m = u.modelPeak {
                let fiveRate = Race.rate(s.samples, org: u.orgUuid, now: now)?.five
                let week = Race.firstShared(u, fiveRate: fiveRate, policy: cfg.policy, now: now).week
                let model = cfg.otherModelName
                other = L("；\(m.name) 在这里用完了，会话用 \(model)，图标显示\(week ? "本周" : " 5 小时")的用量",
                          "; \(m.name) is used up here, so sessions run on \(model); the icon shows the \(week ? "week" : "5 hours")")
            }
            return (text, L("\(u.name) 已用：5 小时 \(pct(u.fiveHour?.utilization))，本周 \(pct(u.sevenDay?.utilization))",
                            "\(u.name) used: 5h \(pct(u.fiveHour?.utilization)), this week \(pct(u.sevenDay?.utilization))") + models + other)
        }
    }
}

/// Made-up teams for pictures of the panel (the README's), so that no real team shows.
enum PanelDemo {
    static func state(now: Date = Date()) -> (PanelState, Config) {
        let names = ["Atlas", "Borealis", "Cirrus", "Delta", "Ember", "Fjord"]
        var cfg = Config.defaults
        cfg.teams = names.map { Team(name: "\($0) Team", orgUuid: "demo-\($0)", short: $0) }
        // A model's week resets with its team's week, as claude.ai has it; each team's week
        // resets on a day of its own.
        func team(_ n: String, five: Double, week: Double, fable: Double = 0, fiveIn: Double? = nil, weekIn: Double,
                  resets: Int = 0) -> OrgUsage {
            let fableIn = weekIn
            let offer = resets > 0 ? ResetOffer(grants: [ResetGrant(id: "g", label: nil, resetsLeft: resets, endsAt: nil, clears: ["five_hour"],
                                                                    givesBackWeekly: false)], usableId: "g", cooldownUntil: nil, weeklyGivenBack: nil) : nil
            return OrgUsage(orgUuid: "demo-\(n)", name: "\(n) Team",
                            fiveHour: UsageWindow(utilization: five, resetsAt: fiveIn.map { now.addingTimeInterval($0 * 3600) }),
                            sevenDay: UsageWindow(utilization: week, resetsAt: now.addingTimeInterval(weekIn * 3600)), error: nil, fetchedAt: now,
                            reset: offer, models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: now.addingTimeInterval(fableIn * 3600))])
        }
        let usages = [team("Atlas", five: 62, week: 35, fable: 30, fiveIn: 2.2, weekIn: 4 * 24 + 7, resets: 1),
                      team("Borealis", five: 4, week: 22, fable: 18, fiveIn: 4.8, weekIn: 5 * 24 + 12),
                      team("Cirrus", five: 0, week: 41, fable: 40, weekIn: 2 * 24 + 7, resets: 1),
                      team("Delta", five: 0, week: 51, fable: 88, weekIn: 27),
                      team("Ember", five: 96, week: 60, fable: 52, fiveIn: 1.7, weekIn: 6 * 24 + 2),
                      team("Fjord", five: 12, week: 55, fable: 47, fiveIn: 3.5, weekIn: 3 * 24 + 12)]
        let policy = cfg.policy
        var snap = Snapshot(at: now, current: "demo-Atlas", usages: usages, missing: ["demo-Fjord": ["Google Drive"]], reconnect: [:], blocked: [:],
                            next: nil, leaveReason: nil)
        snap.next = policy.best(usages, current: "demo-Atlas", missing: snap.missing)
        var st = PanelState()
        st.snap = snap
        st.samples = [UsageSample(at: now.addingTimeInterval(-50 * 60), org: "demo-Atlas", five: 40, week: 34.6),
                      UsageSample(at: now.addingTimeInterval(-25 * 60), org: "demo-Atlas", five: 51, week: 34.8),
                      UsageSample(at: now, org: "demo-Atlas", five: 62, week: 35)]
        st.lastStatus = Words("已切到 Atlas｜原因：自动：5 小时用量 90%，到了切换阈值；等满 10m0s，还有 1 个会话在跑：「Fix the login test」"
                              + "｜会话：新增 3 个、更新 15 个｜Desktop：已切到 Atlas，并重启了 Desktop（0m5s）"
                              + "｜Chrome：扩展已跟到 Atlas（未重启 Chrome）；Desktop 现在没连 Chrome，下次用时会连上"
                              + "｜接力：已送达 1/1｜Connector：Atlas 里还要连：Hex（已在 Chrome 打开 connector 设置页：点 Connect 授权一次）；Atlas 没开放 Google Drive，要 team 管理员开",
                              "Switched to Atlas")
        st.loginOn = true
        return (st, cfg)
    }
}

/// Takes a switch's report apart for the panel. The report is one line for the log and the
/// notification ("已切到 Team b｜原因：…｜会话：…｜Chrome：…；…"); read as one paragraph it was
/// too long to take in (12-17), so the panel lists it: parts without a label on top, then each
/// "label：value" part with its "；"-separated points one per line.
enum StatusText {
    /// Splits `s` at `sep`, but not inside brackets: "Hex（已在 Chrome 打开…：点…）" stays whole,
    /// and so does a session's title in 「」, whatever it holds.
    static func split(_ s: String, on sep: Character) -> [String] {
        var parts: [String] = [], cur = "", depth = 0, quoted = false
        for ch in s {
            if quoted || ch == "「" { quoted = ch != "」"; cur.append(ch); continue }
            if ch == "（" || ch == "(" { depth += 1 } else if ch == "）" || ch == ")" { depth = max(0, depth - 1) }
            if ch == sep && depth == 0 { parts.append(cur); cur = "" } else { cur.append(ch) }
        }
        parts.append(cur)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// A short name before "：" ("原因", "Desktop", "Connector") is a label; a sentence is not.
    static func isLabel(_ s: String) -> Bool {
        s.range(of: #"^([\x{4e00}-\x{9fff}]{1,4}|[A-Za-z]{1,10})$"#, options: .regularExpression) != nil
    }

    static func parse(_ status: String) -> (title: [String], items: [StatusItem]) {
        var title: [String] = [], items: [StatusItem] = []
        for part in split(status.replacingOccurrences(of: " | ", with: "｜"), on: "｜") {
            if let r = part.range(of: "："), isLabel(String(part[..<r.lowerBound])) {
                let lines = split(String(part[r.upperBound...]), on: "；")
                if !lines.isEmpty { items.append(StatusItem(label: String(part[..<r.lowerBound]), lines: lines)); continue }
            }
            title.append(part)
        }
        return (title, items)
    }
}

