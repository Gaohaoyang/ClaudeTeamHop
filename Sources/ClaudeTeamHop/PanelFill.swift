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
    var lastStatus = ""
    var chromeHeld: String?
    var loginOn = false
    var refreshing = false
}

enum PanelFill {
    static let horizon: TimeInterval = 24 * 3600
    /// How many changes the timetable lists; the rest are counted in its last line.
    static let maxSteps = 7

    static func fill(_ m: PanelModel, _ s: PanelState, cfg: Config, now: Date = Date()) {
        let policy = cfg.policy
        let snap = s.snap
        let short: (String?) -> String = { org in
            guard let org else { return "–" }
            return cfg.shortName(snap?.usages.first { $0.orgUuid == org }?.name ?? cfg.name(of: org))
        }
        var shorts: [String: String] = [:]
        for u in snap?.usages ?? [] { shorts[u.orgUuid] = cfg.shortName(u.name) }

        let cur = snap?.currentUsage
        let measured = cur.flatMap { Race.rate(s.samples, org: $0.orgUuid, now: now) }
        let rate = measured ?? cur.flatMap { $0.error == nil ? Race.windowRate($0, now: now) : nil }
        let auto = cfg.autoSwitch ?? true
        let forecast: Forecast? = {
            guard let snap, let current = snap.current, let rate, cur?.error == nil else { return nil }
            return Race.forecast(snap.usages, current: current, rate: rate, policy: policy, missing: snap.missing, pagesHere: snap.pagesHere,
                                 useFreeReset: cfg.useFreeReset ?? true, now: now, horizon: horizon)
        }()
        let first = forecast?.legs.first
        let second = forecast?.legs.dropFirst().first
        // The team the timetable switches to first. The list marks it as the next one; with a
        // switch due or the threshold reached, the next one is the app's pick of the moment.
        let taker: Leg? = auto && s.pending == nil && !s.busy && snap?.leaveReason == nil
            ? forecast?.legs.dropFirst().first { $0.how == .switched || $0.how == .switchedAndReset } : nil
        let lineup = snap.map { Race.lineup($0, policy: policy, order: cfg.teams.compactMap(\.orgUuid), now: now, next: taker?.org) } ?? []
        func time(_ d: Date) -> String { Race.time(d, now: now) }
        func away(_ d: Date) -> String { "\(Race.until(d.timeIntervalSince(now)))后" }

        // Once no team is left for a model with a week of its own (Fable): another model, which
        // only the shared limits hold, and how long it lasts at this pace.
        let other = cfg.fallbackModel ?? "Opus 5.5"
        var limited: [String] = []
        for u in snap?.usages ?? [] where u.error == nil {
            for m in u.models ?? [] where !limited.contains(m.name) { limited.append(m.name) }
        }
        let down: Downgrade? = {
            guard auto, !limited.isEmpty, forecast?.runsOutAt != nil, let rate, let cur, let snap, let current = snap.current else { return nil }
            return Race.downgrade(snap.usages, current: current, rate: rate, other: Race.sharedRate(rate, cur), policy: policy,
                                  missing: snap.missing, pagesHere: snap.pagesHere, useFreeReset: cfg.useFreeReset ?? true,
                                  now: now, horizon: horizon)
        }()
        // For the headline: "；改用 Opus 5.5 能撑到 19:55".
        let downShort: String = {
            guard let down, !down.stretches.isEmpty else { return "" }
            return down.runsOutAt.map { "；改用 \(other) 能撑到 \(time($0))" } ?? "；改用 \(other) 24 小时内都够用"
        }()

        // Headline: what happens next and when.
        var head = "正在读取用量…", sub = ""
        if s.busy {
            if s.resetting {
                head = "正在用免费重置…"
            } else if let to = s.handoffTo {
                head = "正在切到 \(short(to))…"
            } else {
                head = "正在处理…"
            }
            sub = s.step ?? ""
        } else if let p = s.pending, let since = p.waitingSince {
            head = "等 \(p.running.count) 个会话结束再切换"
            sub = "然后切到 \(p.team)（\(p.reason)）· 已等 \(mmss(now.timeIntervalSince(since)))，最多等 \(mmss(policy.idleWaitMax))"
        } else if let p = s.pending {
            let left = max(0, Int(p.fireAt.timeIntervalSince(now)))
            if p.reset {
                head = "\(left) 秒后用免费重置"
                sub = "\(p.team) \(p.reason)；重置后继续用这个 team"
            } else {
                head = "\(left) 秒后切到 \(cfg.shortName(p.team))"
                sub = "\(p.reason)" + (p.resetThere ? "；切过去后马上用它的免费重置" : "")
            }
        } else if let snap, let cur {
            if let e = cur.error {
                head = "读不到 \(cur.name) 的用量"
                sub = e
            } else if let reason = snap.leaveReason {
                head = auto ? "已到切换阈值，但没有可切换的 team" : "已到切换阈值"
                sub = auto ? "\(reason)；\(snap.nextText)" + (snap.next == nil && snap.resetFallback == nil ? downShort : "") : "\(reason)；自动切换已关"
            } else if let first, let why = first.why {
                let who = short(cur.orgUuid)
                if !auto {
                    head = "\(away(first.end))到切换阈值"
                    sub = "\(who) \(why)"
                } else if let second {
                    switch second.how {
                    case .stuck:
                        head = "\(away(first.end))没有可切换的 team"
                        sub = "\(who) \(why) 时要等额度恢复，"
                            + (second.end < now.addingTimeInterval(horizon) ? "预计 \(time(second.end)) 有 team 可用" : "24 小时内都没有 team 可用")
                            + downShort
                    case .reset:
                        head = "\(away(first.end))用免费重置"
                        sub = "\(who) \(why) 时先重置，不切 team"
                    case .switchedAndReset:
                        head = "\(away(first.end))切换"
                        sub = "\(who) \(why) 时切到 \(short(second.org))，并用它的免费重置"
                    default:
                        head = "\(away(first.end))切换"
                        sub = "\(who) \(why) 时切到 \(short(second.org))"
                    }
                }
            } else {
                // Nothing is coming within the day, or there is no speed to go by yet.
                head = first != nil ? "24 小时内不用切换" : "正在估算用量速度…"
                func pct(_ v: Double?) -> String { v.map { "\(Int(min(100, $0).rounded()))%" } ?? "–" }
                sub = "\(cur.name) 已用：5 小时 \(pct(cur.fiveHour?.utilization)) · 周 \(pct(cur.sevenDay?.utilization))"
                    + (cur.models ?? []).map { " · \($0.name) 周 \(pct($0.utilization))" }.joined()
            }
            if !auto, snap.leaveReason == nil { sub += sub.isEmpty ? "自动切换已关" : " · 自动切换已关" }
        } else if snap != nil {
            head = "Desktop 不在任何已知 team 上"
        }
        m.headline = head
        m.subline = sub

        // Banner with the buttons for a switch or reset that is due.
        if let p = s.pending, !s.busy {
            if let since = p.waitingSince {
                let names = p.running.map { "「\($0)」" }.joined()
                m.banner = Banner(text: "等会话结束再切到 \(p.team)（已等 \(mmss(now.timeIntervalSince(since)))）", detail: names, switchNow: true)
            } else {
                let left = max(0, Int(p.fireAt.timeIntervalSince(now)))
                let what = p.reset ? "用掉 \(p.team) 的一次免费重置" : p.resetThere ? "切到 \(p.team) 并用掉它的免费重置" : "切到 \(p.team)"
                m.banner = Banner(text: "\(left) 秒后\(what)", detail: p.reason + "；取消后 30 分钟内不再自动切", switchNow: false)
            }
        } else {
            m.banner = nil
        }

        // Status line.
        var status = s.lastStatus
        if let held = s.chromeHeld { status = "Chrome 扩展先留在 \(cfg.name(of: held))，Desktop 重连 Chrome 后自动跟过来" + (status.isEmpty ? "" : "｜\(status)") }
        if status.isEmpty, s.refreshing { status = "正在刷新用量…" }
        m.status = status
        m.updated = snap.map { Log.stamp($0.at).suffix(8).prefix(5) + " 更新" } ?? ""

        // The timetable for the next 24 hours.
        var steps: [PlanStep] = []
        var planNote = "", planEnd = "", planGap = false
        let until = time(now.addingTimeInterval(horizon))
        if let forecast, let first, let cur, let rate {
            steps.append(PlanStep(id: 0, kind: .now, time: "现在", text: "在用 \(cur.name)", away: "", why: ""))
            let later = Array(forecast.legs.dropFirst())
            if !auto {
                if let why = first.why {
                    steps.append(PlanStep(id: 1, kind: .alert, time: time(first.end), text: "\(why)，自动切换已关，不会自动切",
                                          away: away(first.end), why: ""))
                } else {
                    planEnd = "到 \(until) 都不到切换阈值"
                }
            } else {
                for (i, leg) in later.prefix(maxSteps).enumerated() {
                    let before = forecast.legs[i]
                    var kind = PlanStep.Kind.change
                    let text: String
                    switch leg.how {
                    case .reset: text = "用免费重置，继续用 \(leg.name)"; kind = .reset
                    case .resumed: text = "\(leg.name) 的额度恢复，继续用"; kind = .reset
                    case .stuck: text = "没有可切换的 team，要等额度恢复"; kind = .alert
                    case .switchedAndReset: text = "切到 \(leg.name)，并用它的免费重置"
                    default: text = "切到 \(leg.name)"
                    }
                    let why = before.how == .stuck ? "\(leg.name) 的额度恢复" : "\(before.name) \(before.why ?? "")"
                    steps.append(PlanStep(id: i + 1, kind: kind, time: time(leg.start), text: text, away: away(leg.start), why: why))
                }
                let rest = later.dropFirst(maxSteps)
                let more = rest.filter { $0.how == .switched || $0.how == .switchedAndReset }.count
                if let gap = rest.first(where: { $0.how == .stuck }) {
                    let span = gap.end < now.addingTimeInterval(horizon) ? "\(Race.span(gap.start, gap.end, now: now)) 没有可切换的 team"
                                                                        : "\(time(gap.start)) 起没有可切换的 team"
                    planEnd = (more > 0 ? "之后还会再切换 \(more) 次；" : "之后 ") + span
                    planGap = true
                } else if !rest.isEmpty {
                    planEnd = (more > 0 ? "之后还会再切换 \(more) 次，" : "之后") + "到 \(until) 额度都够用"
                } else if later.last?.how != .stuck {
                    planEnd = later.isEmpty ? "到 \(until) 都不用切换" : "之后到 \(until) 额度都够用"
                }
            }
            if rate.five < 0.5 {
                planNote = "最近没有用量"
            } else {
                planNote = (measured != nil ? "按最近的速度估算：5 小时额度每小时用 " : "按这个 5 小时窗口的平均速度估算：每小时用 ") + "\(Int(rate.five.rounded()))%"
            }
        } else if cur != nil {
            planNote = "还没有足够的用量数据，过几分钟就能估出来"
        }
        m.steps = steps
        if let down {
            let fable = limited.joined(separator: "、")
            func name(_ org: String) -> String { snap?.usages.first { $0.orgUuid == org }?.name ?? cfg.name(of: org) }
            if down.stretches.isEmpty {
                m.fallback = "\(time(down.runsOutAt ?? down.start)) 起改用 \(other) 也没有 team 可用：各 team 的 5 小时或整周额度也不够"
                m.fallbackDetail = ""
            } else {
                m.fallback = "\(fable) 用完时改用 \(other)："
                    + (down.runsOutAt.map { "能撑到 \(time($0))，还有 \(Race.until($0.timeIntervalSince(now)))" } ?? "24 小时内都够用")
                m.fallbackDetail = "要用 \(other) 的时段："
                    + down.stretches.map { "\(Race.span($0.start, $0.end, now: now)) " + $0.teams.map(name).joined(separator: "、") }.joined(separator: "；")
            }
            m.fallbackHelp = "\(fable) 的周限额只管 \(fable)；\(other) 只受 5 小时和整周额度限制。按现在的速度估算：5 小时额度每小时用得和现在一样多，"
                + "整周额度按整周和 \(fable) 周的比例折算；有 team 能用 \(fable) 时先用 \(fable)。自动切换只看 \(fable)，不会替你换模型，也不会为 \(other) 切 team：到阈值时要自己在面板里点 team 切换。"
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
                if let first, let why = first.why {
                    parts.append("\(why)还有 \(Race.until(first.end.timeIntervalSince(now)))")
                    if auto, second?.how == .reset { parts.append("到时先重置") }
                }
                else if first != nil { parts.append("24 小时内不到阈值") }
                else if let why = r.why { parts.append(why) }
            case .next:
                if let taker, taker.org == r.orgUuid {
                    parts.append("预计 \(time(taker.start)) 切到这里" + (taker.how == .switchedAndReset ? "，并用它的免费重置" : ""))
                    if let back = r.back, back > now { parts.append("\(Race.until(back.timeIntervalSince(now)))后恢复") }
                } else if snap?.next == nil {
                    parts.append("备选：切过去后用它的免费重置")
                } else if auto, cfg.useFreeReset ?? true, s.pending == nil, let cur, case .use = policy.resetVerdict(cur) {
                    parts.append("免费重置用过后，再到阈值时切到这里")
                } else {
                    parts.append("到阈值时切到这里")
                }
            case .ready:
                parts.append("可以切换")
            case .bench:
                if let back = r.back { parts.append("\(Race.until(back.timeIntervalSince(now)))后恢复") }
                if let why = r.why { parts.append(why) }
            }
            let resetSaid = r.role == .running && auto && second?.how == .reset && first?.why != nil
            if r.freeResets > 0, !resetSaid, r.role != .bench || r.why != "读不到用量" { parts.append("免费重置 \(r.freeResets) 次") }
            if let mi = snap?.missing[r.orgUuid], !mi.isEmpty { parts.append("缺 " + Snapshot.label(mi, blocked: snap?.blocked[r.orgUuid])) }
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
            guard let used else { return PanelBar(label: label, used: nil, resets: "", help: "\(what)用量未知") }
            var help = "\(what)额度已用 \(Int(used.rounded()))%", resets = ""
            if let resetsAt {
                resets = Race.resetTime(resetsAt, now: now)
                help += resetsAt > now ? "，\(Race.clock(resetsAt, now: now)) 重置（还有 \(Race.until(resetsAt.timeIntervalSince(now)))）" : "，已经重置，等下一次刷新"
            } else if let notStarted, used < 0.5 {
                resets = "未开始"
                help += "；\(notStarted)"
            }
            return PanelBar(label: label, used: used, resets: resets, help: help)
        }
        var out = [bar("5 小时", "5 小时", r.fiveUsed, r.fiveResetsAt, notStarted: "这个 5 小时窗口还没开始，用的时候才开始计时"),
                   bar("周", "周", r.weekUsed, r.weekResetsAt)]
        // A team whose usage could not be read has no models either: two empty bars.
        for m in r.models { out.append(bar(m.name, "\(m.name) 周", m.utilization, m.resetsAt)) }
        return out
    }

    /// How much of a team is used, in percent: the fuller of its 5 hours and its week, where a
    /// model's own week counts as the week.
    private static func used(_ u: OrgUsage) -> Double? {
        let five = u.fiveHour.map { min(100, $0.utilization) }
        let week = u.sevenDay == nil && u.modelPeak == nil ? nil : min(100, u.weeklyPeak)
        return [five, week].compactMap { $0 }.max()
    }

    /// What the menu bar icon's ring shows: how much of the team Desktop is on is used. Nil while
    /// a switch or reset runs and when the team's usage could not be read.
    static func used(_ s: PanelState) -> Double? {
        guard !s.busy, let u = s.snap?.currentUsage, u.error == nil else { return nil }
        return used(u)
    }

    /// The menu bar title: the team Desktop is on and how much of it is used.
    static func title(_ s: PanelState, cfg: Config) -> (String, String) {
        if s.busy { return (s.resetting ? " 重置中…" : " 切换中…", "") }
        if let p = s.pending { return (p.reset ? " ↻ 重置" : " → \(cfg.shortName(p.team))", "") }
        guard let u = s.snap?.currentUsage else { return ("", "") }
        guard u.error == nil else { return (" \(cfg.shortName(u.name)) ?", "\(u.name)：\(u.error ?? "")") }
        func pct(_ v: Double?) -> String { v.map { "\(Int(min(100, $0).rounded()))%" } ?? "–" }
        let text = " \(cfg.shortName(u.name)) " + pct(used(u))
        let models = (u.models ?? []).map { "，\($0.name) 本周 \(pct($0.utilization))" }.joined()
        return (text, "\(u.name) 已用：5 小时 \(pct(u.fiveHour?.utilization))，本周 \(pct(u.sevenDay?.utilization))" + models)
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
        st.lastStatus = "✓ 刚用掉 Ember 的免费重置：5 小时 96% → 0%"
        st.loginOn = true
        return (st, cfg)
    }
}
