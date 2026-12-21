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
    /// How much of the 5-hour window and of the week is used, in percent (nil: not known), and
    /// when each resets (nil: not known; a 5-hour window nothing was used of has not started).
    var fiveUsed: Double?
    var weekUsed: Double?
    var fiveResetsAt: Date?
    var weekResetsAt: Date?
    /// The models with a week of their own (Fable), each with how much of it is used.
    var models: [ModelLimit] = []
    /// On the bench: what holds it, and when it can be switched to again.
    var why: String?
    var back: Date?
    var freeResets: Int = 0
}

/// One sample of the current team's usage, kept to measure how fast it is used.
struct UsageSample: Codable, Equatable {
    var at: Date
    var org: String
    var five: Double
    var week: Double
}

/// How a team comes to be in use in a stretch of the forecast.
enum LegStart: Equatable {
    /// It is the team in use now.
    case now
    case switched
    /// It stays in use: its free reset is used at the threshold instead of a switch.
    case reset
    /// Switched to, and its free reset used there, as no team can be switched to as it is.
    case switchedAndReset
    /// It stays in use over the threshold: there is no team to switch to and no reset to use.
    case stuck
    /// It was left waiting like that, and its own limit has reset.
    case resumed
    /// No team can be used with the first model (Fable): it runs on another model, which only
    /// the shared limits hold. Only in a forecast asked to go on with another model.
    case other
}

/// One stretch of the forecast: a team in use from `start` to `end`.
struct Leg: Equatable {
    var org: String
    var name: String
    var start: Date
    var end: Date
    /// The limit that ends it ("5 小时到 90%"); nil when the forecast stops before it is reached.
    var why: String? = nil
    var how: LegStart = .now
}

struct Forecast: Equatable {
    var legs: [Leg]
    /// When there is first no team to switch to (nil: not within the horizon). The forecast goes
    /// on after it: the stretch is a leg that starts as `.stuck`. With another model to go on
    /// with, when there is no team for that one either.
    var runsOutAt: Date?
    /// When there is first no team for the first model, and whether a model's own week (Fable's)
    /// is part of why: some team is held by it then.
    var firstOut: Date? = nil
    var outByModel = false
}

/// Going on with another model while no team can be used with a model that has a week of its own
/// (Fable): the 5 hours and the whole week are shared by every model, that week is not.
struct Downgrade: Equatable {
    struct Stretch: Equatable {
        var start: Date
        var end: Date
        /// The teams it runs on, in the order they are used.
        var teams: [String]
    }
    /// When there is first no team for the first model.
    var start: Date
    /// The stretches on the other model (none: no team has room for it).
    var stretches: [Stretch]
    /// When no team has room for the other model either (nil: not within the forecast).
    var runsOutAt: Date?
}

enum Race {
    // MARK: lineup

    /// `next` names the team that is switched to next when the forecast knows it; without it
    /// that is the team that would be picked right now.
    static func lineup(_ snap: Snapshot, policy: Policy, order: [String], now: Date = Date(), next: String? = nil) -> [Runner] {
        let next = next ?? snap.next?.orgUuid ?? snap.resetFallback?.orgUuid
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = snap.usages.enumerated().sorted { a, b in
            (rank[a.element.orgUuid] ?? order.count + a.offset) < (rank[b.element.orgUuid] ?? order.count + b.offset)
        }.map(\.element)
        return sorted.map { u in
            var r = Runner(orgUuid: u.orgUuid, name: u.name, role: .bench, freeResets: u.reset?.left ?? 0)
            if u.error != nil {
                r.why = Race.unreadable
                r.role = u.orgUuid == snap.current ? .running : .bench
                return r
            }
            r.fiveUsed = u.fiveHour.map { min(100, $0.utilization) }
            r.weekUsed = u.sevenDay.map { min(100, $0.utilization) }
            r.fiveResetsAt = u.fiveHour?.resetsAt
            r.weekResetsAt = u.sevenDay?.resetsAt
            r.models = (u.models ?? []).map { ModelLimit(name: $0.name, utilization: min(100, $0.utilization), resetsAt: $0.resetsAt) }
            if u.orgUuid == snap.current { r.role = .running; return r }
            r.role = u.orgUuid == next ? .next : policy.eligible(u) ? .ready : .bench
            // The next team can be one that is still waiting for a limit: say what and until when.
            if !policy.eligible(u) {
                r.why = holding(u, policy: policy)
                r.back = backAt(u, policy: policy)
            }
            return r
        }
    }

    /// The limits that keep a team from being switched to, with their reset times.
    private static func holds(_ u: OrgUsage, policy: Policy) -> [(text: String, resetsAt: Date?)] {
        var out: [(String, Date?)] = []
        if let w = u.fiveHour, w.utilization >= policy.targetFiveHourMax { out.append((L("5 小时", "5h") + " \(Int(w.utilization.rounded()))%", w.resetsAt)) }
        if let w = u.sevenDay, w.utilization >= policy.targetWeeklyMax { out.append((L("周", "week") + " \(Int(w.utilization.rounded()))%", w.resetsAt)) }
        for m in u.models ?? [] where m.utilization >= policy.targetWeeklyMax {
            out.append(("\(m.name) " + L("周", "week") + " \(Int(m.utilization.rounded()))%", m.resetsAt))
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

    /// What a team whose usage could not be read is waiting for.
    static var unreadable: String { L("读不到用量", "usage unreadable") }

    /// "2 天 1 小时", "3 小时 57 分", "29 分" ("2d 1h", "3h 57m", "29m" in English).
    static func until(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        if s < 60 { return L("不到 1 分", "<1m") }
        if s < 3600 { return L("\(s / 60) 分", "\(s / 60)m") }
        if s < 86400 {
            let m = (s % 3600) / 60
            return L("\(s / 3600) 小时" + (m > 0 ? " \(m) 分" : ""), "\(s / 3600)h" + (m > 0 ? " \(m)m" : ""))
        }
        let h = (s % 86400) / 3600
        return L("\(s / 86400) 天" + (h > 0 ? " \(h) 小时" : ""), "\(s / 86400)d" + (h > 0 ? " \(h)h" : ""))
    }

    /// "13 分后" ("in 13m"): how far off a time is.
    static func away(_ seconds: TimeInterval) -> String { L("\(until(seconds))后", "in \(until(seconds))") }

    /// "今天 14:05", "明天 02:10", "12月19日 09:00" ("today 14:05", "tomorrow 02:10", "Dec 19 09:00").
    static func clock(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        let hm = f.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return L("今天", "today") + " \(hm)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return L("明天", "tomorrow") + " \(hm)" }
        f.dateFormat = L("M月d日 HH:mm", "MMM d HH:mm")
        return f.string(from: date)
    }

    /// "14:05", "明天 02:10", "12月19日 09:00": the time of day, with the day when it is not today.
    static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let text = clock(date, now: now, calendar: calendar), today = L("今天", "today") + " "
        return text.hasPrefix(today) ? String(text.dropFirst(today.count)) : text
    }

    /// When a limit resets, as short as it can be said: "14:05" today, "明天 02:10", "周五 12:00"
    /// in the days after, the date from a week on (the weekday alone would read as today), and
    /// "已重置" for a time that has passed (the reading is from before the reset).
    static func resetTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard date > now else { return L("已重置", "reset") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        guard (2...6).contains(days) else { return time(date, now: now, calendar: calendar) }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        let names = Lang.en && Thread.isMainThread ? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"] : ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let weekday = names[calendar.component(.weekday, from: date) - 1]
        return "\(weekday) \(f.string(from: date))"
    }

    /// "18:45–19:00", "明天 02:55–06:00": a stretch of time, naming its day once.
    static func span(_ from: Date, _ to: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let a = time(from, now: now, calendar: calendar), b = time(to, now: now, calendar: calendar)
        let day = a.split(separator: " ").dropLast().joined(separator: " ")
        return a + "–" + (!day.isEmpty && b.hasPrefix(day + " ") ? String(b.dropFirst(day.count + 1)) : b)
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

    /// The pace measured just before the current run began (a 5-hour reset on this team, or the
    /// switch to it), for the minutes until the current run has measured its own: the user works
    /// at the same pace across a reset or a switch. Nil once the current run has a rate, and when
    /// the run before ended more than `within` ago.
    static func carried(_ samples: [UsageSample], org: String, now: Date, minSpan: TimeInterval = 600,
                        window: TimeInterval = 3600, within: TimeInterval = 3600) -> (five: Double, week: Double)? {
        guard rate(samples, org: org, now: now, minSpan: minSpan, window: window) == nil else { return nil }
        var runs: [[UsageSample]] = []
        for s in samples.sorted(by: { $0.at < $1.at }) where s.at <= now {
            if let last = runs.last?.last, s.org == last.org, s.five >= last.five - 1 {
                runs[runs.count - 1].append(s)
            } else {
                runs.append([s])
            }
        }
        if runs.last?.last?.org == org { runs.removeLast() }
        guard let before = runs.last, let end = before.last, now.timeIntervalSince(end.at) <= within else { return nil }
        let run = before.filter { end.at.timeIntervalSince($0.at) <= window }
        guard let first = run.first else { return nil }
        let span = end.at.timeIntervalSince(first.at)
        guard span >= minSpan else { return nil }
        let hours = span / 3600
        return (max(0, end.five - first.five) / hours, max(0, end.week - first.week) / hours)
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

    /// Which team is in use when, if the team in use is used at `rate`: it runs until its 5 hours
    /// or a week reach the switch threshold, and then what the app does at the threshold happens,
    /// decided by the same rules: its free reset is used and it stays, or the best team that
    /// can be switched to takes over, or one whose free reset makes it usable does. When none of
    /// that can be done the team stays in use over the threshold until one of them can, or until
    /// its own limit resets. Windows reset at their reset times, and a 5-hour window that starts
    /// while a team runs resets 5 hours later. A team's free reset is counted on once.
    ///
    /// With `other`, the rate of another model: when no team can be used with the first one, the
    /// team in use goes on with it while its shared limits have room, or the best team for them
    /// takes over, until a team can be used with the first model again.
    static func forecast(_ usages: [OrgUsage], current: String, rate: (five: Double, week: Double), policy: Policy,
                         missing: [String: [String]], pagesHere: [String: Int] = [:], useFreeReset: Bool = true,
                         other: (five: Double, week: Double)? = nil, now: Date,
                         horizon: TimeInterval = 24 * 3600, step: TimeInterval = 60) -> Forecast {
        var teams = usages.filter { $0.error == nil }.map { u -> OrgUsage in
            var u = u
            if u.fiveHour == nil { u.fiveHour = UsageWindow(utilization: 0, resetsAt: nil) }
            if u.sevenDay == nil { u.sevenDay = UsageWindow(utilization: 0, resetsAt: nil) }
            return u
        }
        guard var at = teams.firstIndex(where: { $0.orgUuid == current }) else { return Forecast(legs: [], runsOutAt: nil) }
        let end = now.addingTimeInterval(horizon)
        var legs: [Leg] = []
        var start = now, t = now, how = LegStart.now
        var runsOutAt: Date?, firstOut: Date?, outByModel = false
        while t < end {
            t = min(end, t.addingTimeInterval(step))
            for i in teams.indices { teams[i].roll(to: t) }
            let onOther = how == .other
            teams[at].use(onOther ? other ?? rate : rate, hours: step / 3600, at: t, models: !onOther)
            let u = teams[at]
            let why = leaves(u, policy: policy)
            let stuck = how == .stuck
            if why == nil, !stuck, !onOther { continue }
            // What the app does at the threshold, or as soon as it can after it.
            var next: (at: Int, how: LegStart)?
            if why == nil {
                // On the other model, sessions go back to the first one only where its week is
                // under the target again, as the app moves them back; until then they stay on it.
                if onOther, (u.modelPeak?.utilization ?? 0) >= policy.targetWeeklyMax { continue }
                next = (at, .resumed)
            } else if useFreeReset, case .use(let grant, let five, let weekly) = policy.resetVerdict(u) {
                teams[at].takeReset(grant, five: five, weekly: weekly)
                next = (at, .reset)
            } else if let pick = policy.best(teams, current: u.orgUuid, missing: missing, pagesHere: pagesHere),
                      let i = teams.firstIndex(where: { $0.orgUuid == pick.orgUuid }) {
                next = (i, .switched)
            } else if useFreeReset, let fb = policy.resetFallback(teams, current: u.orgUuid, missing: missing),
                      let i = teams.firstIndex(where: { $0.orgUuid == fb.orgUuid }) {
                teams[i].takeReset(fb.grant, five: fb.fiveHourAfter, weekly: fb.weeklyAfter)
                next = (i, .switchedAndReset)
            }
            if next == nil, firstOut == nil {
                firstOut = t
                outByModel = teams.contains { ($0.modelPeak?.utilization ?? 0) >= policy.targetWeeklyMax }
            }
            // No team for the first model: the other model, on the team in use while its shared
            // limits have room, else on the best team for them.
            if next == nil, other != nil {
                if leavesShared(u, policy: policy) == nil {
                    if onOther { continue }
                    next = (at, .other)
                } else {
                    let shared = teams.map { u -> OrgUsage in
                        var u = u
                        u.models = nil
                        return u
                    }
                    if let pick = policy.best(shared, current: u.orgUuid, missing: missing, pagesHere: pagesHere),
                       let i = teams.firstIndex(where: { $0.orgUuid == pick.orgUuid }) {
                        next = (i, .other)
                    }
                }
            }
            if next == nil, stuck { continue }
            legs.append(Leg(org: u.orgUuid, name: u.name, start: start, end: t, why: stuck ? nil : why, how: how))
            start = t
            if next == nil, runsOutAt == nil { runsOutAt = t }
            (at, how) = next ?? (at, .stuck)
        }
        legs.append(Leg(org: teams[at].orgUuid, name: teams[at].name, start: start, end: end, how: how))
        return Forecast(legs: legs, runsOutAt: runsOutAt, firstOut: firstOut, outByModel: outByModel)
    }

    /// Fable first, another model while no team has it: the forecast with the other model, and
    /// its stretches. Nil when there is no time without a team for the first model, and when no
    /// model's own week is part of why (another model would change nothing).
    static func downgrade(_ usages: [OrgUsage], current: String, rate: (five: Double, week: Double), other: (five: Double, week: Double),
                          policy: Policy, missing: [String: [String]], pagesHere: [String: Int] = [:], useFreeReset: Bool = true,
                          now: Date, horizon: TimeInterval = 24 * 3600) -> Downgrade? {
        let f = forecast(usages, current: current, rate: rate, policy: policy, missing: missing, pagesHere: pagesHere,
                         useFreeReset: useFreeReset, other: other, now: now, horizon: horizon)
        guard let start = f.firstOut, f.outByModel else { return nil }
        var stretches: [Downgrade.Stretch] = []
        // A team switched to for the other model whose week for the first one is under the target
        // goes back to it at once: that leg lasts a step. It is not a stretch.
        for leg in f.legs where leg.how == .other && leg.end.timeIntervalSince(leg.start) > 60 {
            if let last = stretches.last, abs(last.end.timeIntervalSince(leg.start)) < 1 {
                stretches[stretches.count - 1].end = leg.end
                if !last.teams.contains(leg.org) { stretches[stretches.count - 1].teams.append(leg.org) }
            } else {
                stretches.append(Downgrade.Stretch(start: leg.start, end: leg.end, teams: [leg.org]))
            }
        }
        // Nothing needs the other model, and nothing runs out.
        if stretches.isEmpty, f.runsOutAt == nil { return nil }
        return Downgrade(start: start, stretches: stretches, runsOutAt: f.runsOutAt)
    }

    /// The rate the shared limits fill at: the measured week rate is that of the fuller of the
    /// whole week and a model's own week, and the two fill in proportion while that model is used.
    static func sharedRate(_ rate: (five: Double, week: Double), _ u: OrgUsage) -> (five: Double, week: Double) {
        guard u.weeklyPeak > 0 else { return rate }
        return (rate.five, rate.week * (u.sevenDay?.utilization ?? 0) / u.weeklyPeak)
    }

    /// Once a model's own week (Fable's) is used up on a team, what runs there runs on another
    /// model, held by the shared limits alone: the one of them that gets to its switch threshold
    /// first, and how much of it is used. The 5 hours go by `fiveRate` (points an hour) or else
    /// by their window's average, the week by its window's average; a window that resets before
    /// it gets there starts again from 0. With no pace for one of them, the fuller one against its
    /// threshold.
    static func firstShared(_ u: OrgUsage, fiveRate: Double?, policy: Policy, now: Date) -> (week: Bool, used: Double) {
        let five = u.fiveHour?.utilization ?? 0, week = u.sevenDay?.utilization ?? 0
        func average(_ w: UsageWindow?, length: TimeInterval) -> Double? {
            guard let w, let r = w.resetsAt else { return nil }
            let hours = now.timeIntervalSince(r.addingTimeInterval(-length)) / 3600
            return hours >= 1.0 / 6 ? w.utilization / hours : nil
        }
        func hours(_ used: Double, to limit: Double, rate: Double?, resetsAt: Date?) -> Double? {
            if used >= limit { return 0 }
            guard let rate, rate > 0 else { return nil }
            let h = (limit - used) / rate
            if let r = resetsAt {
                let left = r.timeIntervalSince(now) / 3600
                if left >= 0, h > left { return left + limit / rate }
            }
            return h
        }
        let toFive = hours(five, to: policy.fiveHourSwitchAt, rate: fiveRate ?? average(u.fiveHour, length: 5 * 3600),
                           resetsAt: u.fiveHour?.resetsAt)
        let toWeek = hours(week, to: policy.weeklySwitchAt, rate: average(u.sevenDay, length: 7 * 86400), resetsAt: u.sevenDay?.resetsAt)
        let weekFirst: Bool
        if let a = toFive, let b = toWeek {
            weekFirst = b < a
        } else {
            weekFirst = week / policy.weeklySwitchAt > five / policy.fiveHourSwitchAt
        }
        return weekFirst ? (true, week) : (false, five)
    }

    /// The limit at the switch threshold, as the forecast words it ("5 小时到 90%").
    private static func leaves(_ u: OrgUsage, policy: Policy) -> String? {
        if let w = u.fiveHour, w.utilization >= policy.fiveHourSwitchAt { return L("5 小时到", "5h at") + " \(Int(policy.fiveHourSwitchAt))%" }
        if let w = u.sevenDay, w.utilization >= policy.weeklySwitchAt { return L("周到", "week at") + " \(Int(policy.weeklySwitchAt))%" }
        if let m = u.modelPeak, m.utilization >= policy.weeklySwitchAt { return "\(m.name) " + L("周到", "week at") + " \(Int(policy.weeklySwitchAt))%" }
        return nil
    }

    /// The same for a model that only the shared limits hold.
    private static func leavesShared(_ u: OrgUsage, policy: Policy) -> String? {
        if let w = u.fiveHour, w.utilization >= policy.fiveHourSwitchAt { return L("5 小时到", "5h at") + " \(Int(policy.fiveHourSwitchAt))%" }
        if let w = u.sevenDay, w.utilization >= policy.weeklySwitchAt { return L("周到", "week at") + " \(Int(policy.weeklySwitchAt))%" }
        return nil
    }
}

/// How a team's usage moves in the forecast.
private extension OrgUsage {
    /// Empties the windows that have reset by `t`.
    mutating func roll(to t: Date) {
        if let r = fiveHour?.resetsAt, t >= r { fiveHour = UsageWindow(utilization: 0, resetsAt: nil) }
        if let r = sevenDay?.resetsAt, t >= r { sevenDay = UsageWindow(utilization: 0, resetsAt: nil) }
        guard var m = models else { return }
        for i in m.indices where m[i].resetsAt.map({ t >= $0 }) == true {
            m[i].utilization = 0
            m[i].resetsAt = nil
        }
        models = m
    }

    /// Being the team in use for `hours`. A model's own week is taken to fill as fast as the
    /// whole week: the measured rate is that of the fuller of the two. On another model
    /// (`models` false) the model weeks are left alone.
    mutating func use(_ rate: (five: Double, week: Double), hours: Double, at t: Date, models counts: Bool = true) {
        if fiveHour?.resetsAt == nil, rate.five > 0 { fiveHour?.resetsAt = t.addingTimeInterval(5 * 3600) }
        // A limit that is used up stops there: nothing more can be used of it.
        let five = min(100, (fiveHour?.utilization ?? 0) + rate.five * hours)
        let week = min(100, (sevenDay?.utilization ?? 0) + rate.week * hours)
        fiveHour?.utilization = five
        sevenDay?.utilization = week
        guard counts, var m = models else { return }
        for i in m.indices { m[i].utilization = min(100, m[i].utilization + rate.week * hours) }
        models = m
    }

    /// Its free reset used: the limits go to what `Policy.resetVerdict` says they will be, and
    /// the reset is gone.
    mutating func takeReset(_ grant: ResetGrant, five: Double, weekly: Double) {
        fiveHour = UsageWindow(utilization: five, resetsAt: grant.clears.contains("five_hour") ? nil : fiveHour?.resetsAt)
        sevenDay?.utilization = weekly
        if grant.clears.contains("seven_day_overage_included"), var m = models {
            for i in m.indices { m[i].utilization = 0 }
            models = m
        }
        reset?.usableId = nil
    }
}
