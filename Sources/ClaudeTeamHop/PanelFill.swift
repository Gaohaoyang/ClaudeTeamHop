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

    static func fill(_ m: PanelModel, _ s: PanelState, cfg: Config, now: Date = Date()) {
        let policy = cfg.policy
        let snap = s.snap
        let short: (String?) -> String = { org in
            guard let org else { return "–" }
            return cfg.shortName(snap?.usages.first { $0.orgUuid == org }?.name ?? cfg.name(of: org))
        }
        var shorts: [String: String] = [:]
        for u in snap?.usages ?? [] { shorts[u.orgUuid] = cfg.shortName(u.name) }

        let lineup = snap.map { Race.lineup($0, policy: policy, order: cfg.teams.compactMap(\.orgUuid), now: now) } ?? []
        let cur = snap?.currentUsage
        let measured = cur.flatMap { Race.rate(s.samples, org: $0.orgUuid, now: now) }
        let rate = measured ?? cur.flatMap { $0.error == nil ? Race.windowRate($0, now: now) : nil }
        let forecast: Forecast? = {
            guard let snap, let current = snap.current, let rate, cur?.error == nil else { return nil }
            return Race.forecast(snap.usages, current: current, rate: rate, policy: policy, missing: snap.missing, now: now, horizon: horizon)
        }()
        let first = forecast?.legs.first
        let auto = cfg.autoSwitch ?? true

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
                sub = auto ? "\(reason)；\(snap.nextText)" : "\(reason)；自动切换已关"
            } else if let first, let why = first.why {
                head = "\(Race.until(first.end.timeIntervalSince(now)))后切换"
                let who = short(cur.orgUuid)
                if case .use = policy.resetVerdict(cur), cfg.useFreeReset ?? true {
                    sub = "\(who) \(why) 时先用它的免费重置"
                } else if let taker = forecast?.legs.dropFirst().first {
                    sub = "\(who) \(why) 时切到 \(short(taker.org))"
                } else {
                    sub = "\(who) \(why) 时没有可切换的 team"
                }
            } else if first != nil {
                head = "24 小时内不用切换"
                sub = rate.map { "按当前速度：5 小时用量每小时 +\(Int($0.five.rounded()))%" } ?? ""
            } else {
                head = "正在估算用量速度…"
                let five = cur.fiveHour.map { "5 小时 \(Int(max(0, 100 - $0.utilization).rounded()))%" } ?? "5 小时 –"
                sub = "\(cur.name) 剩余：\(five) · 周 \(Int(max(0, 100 - cur.weeklyPeak).rounded()))%"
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

        // Forecast strip over the next 24 hours.
        var bars: [LegBar] = []
        if let forecast {
            let roles = Dictionary(lineup.map { ($0.orgUuid, $0.role) }, uniquingKeysWith: { a, _ in a })
            for (i, leg) in forecast.legs.enumerated() {
                let f = leg.end.timeIntervalSince(leg.start) / horizon
                let range = "\(short(leg.org)) \(Race.clock(leg.start, now: now)) – \(Race.clock(leg.end, now: now))" + (leg.why.map { "，\($0)" } ?? "")
                bars.append(LegBar(id: i, short: short(leg.org), fraction: f, shade: Palette.shade(roles[leg.org] ?? .ready), range: range))
            }
            if let out = forecast.runsOutAt {
                bars.append(LegBar(id: bars.count, short: "无可用", fraction: now.addingTimeInterval(horizon).timeIntervalSince(out) / horizon,
                                   shade: 0, range: "\(Race.clock(out, now: now)) 起没有可用的 team", idle: true))
                m.forecastText = "按当前速度，额度可用到 \(Race.clock(out, now: now))"
            } else {
                m.forecastText = "按当前速度，24 小时内额度都够用"
            }
            if measured == nil { m.forecastText += "（按窗口平均速度估）" }
        } else {
            m.forecastText = cur == nil ? "切换预测" : "切换预测：还没有足够的用量数据"
        }
        m.legs = bars
        m.forecastEnd = Race.clock(now.addingTimeInterval(horizon), now: now)

        // The list.
        m.rows = lineup.map { r in
            var parts: [String] = []
            switch r.role {
            case .running:
                if let first, let why = first.why { parts.append("\(why)还有 \(Race.until(first.end.timeIntervalSince(now)))") }
                else if first != nil { parts.append("24 小时内不到阈值") }
                else if let why = r.why { parts.append(why) }
            case .next:
                parts.append(snap?.next == nil ? "备选：切过去后用它的免费重置" : "到阈值时切到这里")
            case .ready:
                parts.append("可以切换")
            case .bench:
                if let back = r.back { parts.append("\(Race.until(back.timeIntervalSince(now)))后恢复") }
                if let why = r.why { parts.append(why) }
            }
            if r.freeResets > 0, r.role != .bench || r.why != "读不到用量" { parts.append("免费重置 \(r.freeResets) 次") }
            if let mi = snap?.missing[r.orgUuid], !mi.isEmpty { parts.append("缺 " + Snapshot.label(mi, blocked: snap?.blocked[r.orgUuid])) }
            if let p = snap?.pagesLabel(r.orgUuid) { parts.append(p) }
            return PanelRow(org: r.orgUuid, name: r.name, short: shorts[r.orgUuid] ?? r.name, role: r.role,
                            fiveLeft: r.fiveLeft, weekLeft: r.weekLeft, detail: parts.joined(separator: " · "))
        }
        m.busy = s.busy
        m.autoOn = auto
        m.loginOn = s.loginOn
        m.tone = s.busy ? .busy : (cur?.error != nil || snap?.leaveReason != nil || snap.map { $0.current == nil } == true) ? .alert : .normal
    }

    /// What is left of a team, in percent: the smaller of its 5 hours and its week, where a model's
    /// own week counts as the week.
    private static func left(_ u: OrgUsage) -> Double? {
        let five = u.fiveHour.map { max(0, 100 - $0.utilization) }
        let week = u.sevenDay == nil && u.modelPeak == nil ? nil : max(0, 100 - u.weeklyPeak)
        return [five, week].compactMap { $0 }.min()
    }

    /// What the menu bar icon's ring shows: what is left of the team Desktop is on. Nil while a
    /// switch or reset runs and when the team's usage could not be read.
    static func left(_ s: PanelState) -> Double? {
        guard !s.busy, let u = s.snap?.currentUsage, u.error == nil else { return nil }
        return left(u)
    }

    /// The menu bar title: the team Desktop is on and what is left of it.
    static func title(_ s: PanelState, cfg: Config) -> (String, String) {
        if s.busy { return (s.resetting ? " 重置中…" : " 切换中…", "") }
        if let p = s.pending { return (p.reset ? " ↻ 重置" : " → \(cfg.shortName(p.team))", "") }
        guard let u = s.snap?.currentUsage else { return ("", "") }
        guard u.error == nil else { return (" \(cfg.shortName(u.name)) ?", "\(u.name)：\(u.error ?? "")") }
        let five = u.fiveHour.map { max(0, 100 - $0.utilization) }
        let left = left(u)
        let text = " \(cfg.shortName(u.name)) " + (left.map { "\(Int($0.rounded()))%" } ?? "–")
        func pct(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "–" }
        let models = (u.models ?? []).map { "，\($0.name) 本周剩 \(Int(max(0, 100 - $0.utilization).rounded()))%" }.joined()
        return (text, "\(u.name) 剩余额度：5 小时 \(pct(five))，本周 \(pct(u.sevenDay.map { max(0, 100 - $0.utilization) }))" + models)
    }
}

/// Made-up teams for pictures of the panel (the README's), so that no real team shows.
enum PanelDemo {
    static func state(now: Date = Date()) -> (PanelState, Config) {
        let names = ["Atlas", "Borealis", "Cirrus", "Delta", "Ember", "Fjord"]
        var cfg = Config.defaults
        cfg.teams = names.map { Team(name: "\($0) Team", orgUuid: "demo-\($0)", short: $0) }
        func team(_ n: String, five: Double, week: Double, fable: Double = 0, fiveIn: Double? = nil, weekIn: Double = 4 * 24,
                  fableIn: Double = 3 * 24, resets: Int = 0) -> OrgUsage {
            let offer = resets > 0 ? ResetOffer(grants: [ResetGrant(id: "g", label: nil, resetsLeft: resets, endsAt: nil, clears: ["five_hour"],
                                                                    givesBackWeekly: false)], usableId: "g", cooldownUntil: nil, weeklyGivenBack: nil) : nil
            return OrgUsage(orgUuid: "demo-\(n)", name: "\(n) Team",
                            fiveHour: UsageWindow(utilization: five, resetsAt: fiveIn.map { now.addingTimeInterval($0 * 3600) }),
                            sevenDay: UsageWindow(utilization: week, resetsAt: now.addingTimeInterval(weekIn * 3600)), error: nil, fetchedAt: now,
                            reset: offer, models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: now.addingTimeInterval(fableIn * 3600))])
        }
        let usages = [team("Atlas", five: 62, week: 35, fable: 30, fiveIn: 2.2),
                      team("Borealis", five: 4, week: 22, fable: 18, fiveIn: 4.8),
                      team("Cirrus", five: 0, week: 41, fable: 40, resets: 1),
                      team("Delta", five: 0, week: 51, fable: 88, fableIn: 27),
                      team("Ember", five: 96, week: 60, fable: 52, fiveIn: 1.7),
                      team("Fjord", five: 12, week: 55, fable: 47, fiveIn: 3.5)]
        let policy = cfg.policy
        var snap = Snapshot(at: now, current: "demo-Atlas", usages: usages, missing: ["demo-Fjord": ["Google Drive"]], reconnect: [:], blocked: [:],
                            next: nil, leaveReason: nil)
        snap.next = policy.best(usages, current: "demo-Atlas", missing: snap.missing)
        var st = PanelState()
        st.snap = snap
        st.samples = [UsageSample(at: now.addingTimeInterval(-50 * 60), org: "demo-Atlas", five: 47, week: 33),
                      UsageSample(at: now.addingTimeInterval(-25 * 60), org: "demo-Atlas", five: 54, week: 34),
                      UsageSample(at: now, org: "demo-Atlas", five: 62, week: 35)]
        st.lastStatus = "✓ 刚用掉 Ember 的免费重置：5 小时 96% → 0%"
        st.loginOn = true
        return (st, cfg)
    }
}
