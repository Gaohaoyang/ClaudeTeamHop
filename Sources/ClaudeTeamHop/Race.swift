import Foundation

/// A team's place in the relay the panel shows.
enum RaceRole: Equatable {
    /// Desktop is on it.
    case running
    /// The pick for the next switch (or the fallback whose free reset would be used there).
    case next
    /// Could be switched to.
    case ready
    /// Cannot be switched to until a limit resets.
    case bench
}

struct Runner: Equatable {
    var orgUuid: String
    var name: String
    var role: RaceRole
    /// What is left of the 5-hour window and of the tighter week, in percent (nil: not known).
    var fiveLeft: Double?
    var weekLeft: Double?
    /// On the bench: what holds it, and when it can be switched to again.
    var why: String?
    var back: Date?
    var freeResets: Int = 0

    /// The tighter of the two: what decides how long it can still run.
    var stamina: Double? {
        switch (fiveLeft, weekLeft) {
        case let (f?, w?): return min(f, w)
        case let (f?, nil): return f
        case let (nil, w?): return w
        default: return nil
        }
    }
}

/// One sample of the current team's usage, kept to measure how fast it is used.
struct UsageSample: Codable, Equatable {
    var at: Date
    var org: String
    var five: Double
    var week: Double
}

/// One stretch of the forecast: a team holding the baton from `start` to `end`.
struct Leg: Equatable {
    var org: String
    var name: String
    var start: Date
    var end: Date
    /// The limit that ends it ("5 小时到 90%"); nil when the forecast stops before it is reached.
    var why: String? = nil
}

struct Forecast: Equatable {
    var legs: [Leg]
    /// When no team is left to take the baton (nil: not within the horizon).
    var runsOutAt: Date?
}

enum Race {
    // MARK: lineup

    static func lineup(_ snap: Snapshot, policy: Policy, order: [String], now: Date = Date()) -> [Runner] {
        let next = snap.next?.orgUuid ?? snap.resetFallback?.orgUuid
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = snap.usages.enumerated().sorted { a, b in
            (rank[a.element.orgUuid] ?? order.count + a.offset) < (rank[b.element.orgUuid] ?? order.count + b.offset)
        }.map(\.element)
        return sorted.map { u in
            var r = Runner(orgUuid: u.orgUuid, name: u.name, role: .bench, freeResets: u.reset?.left ?? 0)
            if u.error != nil {
                r.why = "读不到用量"
                r.role = u.orgUuid == snap.current ? .running : .bench
                return r
            }
            r.fiveLeft = u.fiveHour.map { max(0, 100 - $0.utilization) }
            r.weekLeft = u.sevenDay == nil && u.modelPeak == nil ? nil : max(0, 100 - u.weeklyPeak)
            if u.orgUuid == snap.current { r.role = .running }
            else if u.orgUuid == next { r.role = .next }
            else if policy.eligible(u) { r.role = .ready }
            else {
                r.role = .bench
                r.why = holding(u, policy: policy)
                r.back = backAt(u, policy: policy)
            }
            return r
        }
    }

    /// The limits that keep a team from being switched to, with their reset times.
    private static func holds(_ u: OrgUsage, policy: Policy) -> [(text: String, resetsAt: Date?)] {
        var out: [(String, Date?)] = []
        if let w = u.fiveHour, w.utilization >= policy.targetFiveHourMax { out.append(("5 小时 \(Int(w.utilization.rounded()))%", w.resetsAt)) }
        if let w = u.sevenDay, w.utilization >= policy.targetWeeklyMax { out.append(("周 \(Int(w.utilization.rounded()))%", w.resetsAt)) }
        for m in u.models ?? [] where m.utilization >= policy.targetWeeklyMax {
            out.append(("\(m.name) 周 \(Int(m.utilization.rounded()))%", m.resetsAt))
        }
        return out
    }

    /// "Fable 周 87%": what keeps a team on the bench.
    static func holding(_ u: OrgUsage, policy: Policy) -> String? {
        let h = holds(u, policy: policy)
        return h.isEmpty ? nil : h.map(\.text).joined(separator: "、")
    }

    /// When every limit that keeps the team on the bench has reset (nil: one has no known time).
    static func backAt(_ u: OrgUsage, policy: Policy) -> Date? {
        let h = holds(u, policy: policy)
        guard !h.isEmpty, h.allSatisfy({ $0.resetsAt != nil }) else { return nil }
        return h.compactMap(\.resetsAt).max()
    }

    // MARK: time

    /// "2 天 1 小时", "3 小时 57 分", "29 分".
    static func until(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        if s < 60 { return "不到 1 分" }
        if s < 3600 { return "\(s / 60) 分" }
        if s < 86400 {
            let m = (s % 3600) / 60
            return "\(s / 3600) 小时" + (m > 0 ? " \(m) 分" : "")
        }
        let h = (s % 86400) / 3600
        return "\(s / 86400) 天" + (h > 0 ? " \(h) 小时" : "")
    }

    /// "今天 14:05", "明天 02:10", "12月19日 09:00".
    static func clock(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        let hm = f.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "今天 \(hm)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "明天 \(hm)" }
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }

    // MARK: burn rate

    /// Points per hour of the 5-hour window and of the tighter week, measured over the latest run
    /// of samples on `org` since its 5-hour window last reset; nil with less than `minSpan` of them.
    static func rate(_ samples: [UsageSample], org: String, now: Date, minSpan: TimeInterval = 600,
                     window: TimeInterval = 3600) -> (five: Double, week: Double)? {
        var run: [UsageSample] = []
        for s in samples.sorted(by: { $0.at < $1.at }) where s.at <= now {
            if s.org != org { run = []; continue }
            if let last = run.last, s.five < last.five - 1 { run = [] }
            run.append(s)
        }
        run = run.filter { now.timeIntervalSince($0.at) <= window }
        guard let first = run.first, let last = run.last else { return nil }
        let span = last.at.timeIntervalSince(first.at)
        guard span >= minSpan else { return nil }
        let hours = span / 3600
        return (max(0, last.five - first.five) / hours, max(0, last.week - first.week) / hours)
    }

    /// The average since each window started: the rate to go by until samples have measured one.
    /// The week is the tighter one (a model's own when it is used more).
    static func windowRate(_ u: OrgUsage, now: Date) -> (five: Double, week: Double)? {
        guard let f = u.fiveHour, let r = f.resetsAt else { return nil }
        let fiveSpan = now.timeIntervalSince(r.addingTimeInterval(-5 * 3600))
        guard fiveSpan >= 600 else { return nil }
        let tight = u.modelPeak.flatMap { m in m.utilization > (u.sevenDay?.utilization ?? 0) ? (m.utilization, m.resetsAt) : nil }
            ?? (u.sevenDay?.utilization ?? 0, u.sevenDay?.resetsAt)
        var week = 0.0
        if let wr = tight.1 {
            let span = now.timeIntervalSince(wr.addingTimeInterval(-7 * 86400))
            if span >= 600 { week = tight.0 / (span / 3600) }
        }
        return (f.utilization / (fiveSpan / 3600), week)
    }

    /// The samples worth keeping: the last three hours.
    static func keep(_ samples: [UsageSample], now: Date) -> [UsageSample] {
        samples.filter { now.timeIntervalSince($0.at) <= 3 * 3600 }
    }

    // MARK: forecast

    /// Who holds the baton when, if every team is used at `rate` once it runs: each runs until its
    /// 5 hours reach the switch threshold or its week does, then the best team that could be
    /// switched to then takes over (fewer missing connectors, then more of the week left, then
    /// more of the 5 hours). Windows reset at their reset times, and a 5-hour window that starts
    /// while a team runs resets 5 hours later.
    static func forecast(_ usages: [OrgUsage], current: String, rate: (five: Double, week: Double), policy: Policy,
                         missing: [String: [String]], now: Date, horizon: TimeInterval = 24 * 3600,
                         step: TimeInterval = 60) -> Forecast {
        struct State { var name: String; var five: Double; var fiveReset: Date?; var week: Double; var weekReset: Date? }
        var st: [String: State] = [:]
        for u in usages where u.error == nil {
            let tight = u.modelPeak.flatMap { m in m.utilization > (u.sevenDay?.utilization ?? 0) ? m : nil }
            st[u.orgUuid] = State(name: u.name, five: u.fiveHour?.utilization ?? 0, fiveReset: u.fiveHour?.resetsAt,
                                  week: u.weeklyPeak, weekReset: tight?.resetsAt ?? u.sevenDay?.resetsAt)
        }
        guard st[current] != nil else { return Forecast(legs: [], runsOutAt: nil) }
        let end = now.addingTimeInterval(horizon)
        var legs: [Leg] = []
        var runner = current, start = now, t = now
        while t < end {
            t = min(end, t.addingTimeInterval(step))
            for k in st.keys {
                if let r = st[k]!.fiveReset, t >= r { st[k]!.five = 0; st[k]!.fiveReset = nil }
                if let r = st[k]!.weekReset, t >= r { st[k]!.week = 0; st[k]!.weekReset = nil }
            }
            var s = st[runner]!
            if s.fiveReset == nil && rate.five > 0 { s.fiveReset = t.addingTimeInterval(5 * 3600) }
            s.five += rate.five * step / 3600
            s.week += rate.week * step / 3600
            st[runner] = s
            guard s.five >= policy.fiveHourSwitchAt || s.week >= policy.weeklySwitchAt else { continue }
            let why = s.five >= policy.fiveHourSwitchAt ? "5 小时到 \(Int(policy.fiveHourSwitchAt))%" : "周到 \(Int(policy.weeklySwitchAt))%"
            legs.append(Leg(org: runner, name: s.name, start: start, end: t, why: why))
            let pick = st.filter { $0.key != runner && $0.value.five < policy.targetFiveHourMax && $0.value.week < policy.targetWeeklyMax }
                .min { a, b in
                    let ma = missing[a.key]?.count ?? 0, mb = missing[b.key]?.count ?? 0
                    if ma != mb { return ma < mb }
                    if abs(a.value.week - b.value.week) > 1 { return a.value.week < b.value.week }
                    return a.value.five < b.value.five
                }
            guard let pick else { return Forecast(legs: legs, runsOutAt: t) }
            runner = pick.key
            start = t
        }
        legs.append(Leg(org: runner, name: st[runner]!.name, start: start, end: end))
        return Forecast(legs: legs, runsOutAt: nil)
    }
}
