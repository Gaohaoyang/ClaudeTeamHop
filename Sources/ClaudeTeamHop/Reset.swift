import Foundation

/// One free limit reset a team holds for this account ("Reset for free" on claude.ai's usage page).
struct ResetGrant: Codable, Equatable {
    var id: String
    var label: String?
    var resetsLeft: Int
    var endsAt: Date?
    /// The limits a reset empties: "five_hour", "seven_day_overage_included", …
    var clears: [String]
    var givesBackWeekly: Bool
}

/// The free limit resets of one team, as its usage answer lists them.
struct ResetOffer: Codable, Equatable {
    var grants: [ResetGrant]
    /// The grant that can be used right now, if any.
    var usableId: String?
    var cooldownUntil: Date?
    /// Points of the weekly limit a reset gives back, when that can be told.
    var weeklyGivenBack: Double?

    var usable: ResetGrant? { grants.first { $0.id == usableId } }
    var left: Int { grants.reduce(0) { $0 + $1.resetsLeft } }

    /// Reads the offer out of a usage answer asked for with `cedar_ember=1`; nil when the answer
    /// has none. The rules for what can be used now are the ones claude.ai's own page applies.
    static func parse(_ usage: [String: Any], now: Date = Date()) -> ResetOffer? {
        guard let offer = usage["cedar_ember"] as? [String: Any] else { return nil }
        func strings(_ any: Any?) -> [String] { (any as? [Any])?.compactMap { $0 as? String } ?? [] }
        func flag(_ any: Any?) -> Bool? { (any as? NSNumber)?.boolValue }
        let cooldown = Usage.date(offer["cooldown_until"]).flatMap { $0 > now ? $0 : nil }
        let exhausted = flag(offer["at_limit"]) == true ? Set(strings(offer["exhausted"])) : []
        let next = offer["next_grant_id"] as? String
        var grants: [ResetGrant] = []
        var usableId: String?
        for raw in (offer["grants"] as? [[String: Any]]) ?? [] {
            guard let id = raw["id"] as? String, let left = (raw["resets_left"] as? NSNumber)?.intValue else { continue }
            let ends = Usage.date(raw["ends_at"])
            if let ends, ends <= now { continue }
            let grant = ResetGrant(id: id, label: raw["label"] as? String, resetsLeft: max(0, left), endsAt: ends,
                                   clears: strings(raw["clears"]), givesBackWeekly: flag(raw["gives_back_weekly"]) == true)
            grants.append(grant)
            // Some grants can only be used once a limit they clear has been hit.
            let allowed = flag(raw["use_requires_limit"]) == false
                || !exhausted.isDisjoint(with: grant.clears + (grant.givesBackWeekly ? ["seven_day"] : []))
            if id == next, flag(offer["eligible"]) == true, cooldown == nil, left > 0, flag(raw["usable_now"]) == true,
               flag(raw["paused"]) != true, strings(raw["blocking"]).isEmpty, allowed {
                usableId = id
            }
        }
        // What a reset gives back of the week is what the model with its own weekly limit used.
        // With several such limits the answer does not say which one the reset is about.
        var givenBack: Double?
        if let id = usableId, grants.first(where: { $0.id == id })?.givesBackWeekly == true,
           let shares = usage["weekly_scoped_shares"] as? [[String: Any]], shares.count == 1 {
            givenBack = (shares[0]["used_percent_of_weekly"] as? NSNumber)?.doubleValue
        }
        return ResetOffer(grants: grants, usableId: usableId, cooldownUntil: cooldown, weeklyGivenBack: givenBack)
    }
}

/// A team that cannot be switched to as it is, but can once its free reset is used there.
struct ResetFallback: Equatable {
    var orgUuid: String
    var name: String
    var grant: ResetGrant
    var fiveHourAfter: Double
    var weeklyAfter: Double
}

enum ResetVerdict: Equatable {
    case use(ResetGrant, fiveHourAfter: Double, weeklyAfter: Double)
    case skip(String)
}

extension Policy {
    /// Whether a team that reached the switch threshold should spend its free reset instead of
    /// being left: there is one to use now, and it would bring the team back under what a team
    /// must have to be switched to. A reset that leaves the team nearly full buys little, and
    /// there are few of them.
    func resetVerdict(_ u: OrgUsage) -> ResetVerdict {
        guard let offer = u.reset else { return .skip("这个 team 没有免费重置") }
        guard let grant = offer.usable else {
            return .skip(offer.left > 0 ? "这个 team 的免费重置现在用不了" : "这个 team 的免费重置用完了")
        }
        let five = grant.clears.contains("five_hour") ? 0 : (u.fiveHour?.utilization ?? 0)
        let givenBack = grant.givesBackWeekly ? offer.weeklyGivenBack ?? 0 : 0
        let weekly = grant.clears.contains("seven_day") ? 0 : max(0, (u.sevenDay?.utilization ?? 0) - givenBack)
        if five >= targetFiveHourMax || weekly >= targetWeeklyMax {
            return .skip("重置后预计 5 小时 \(Int(five.rounded()))%、周 \(Int(weekly.rounded()))%，还是不够用")
        }
        // The model's own allowance comes back with "seven_day_overage_included" (the launch reset
        // says it refills the Fable allowance); without it the model's week stays where it is.
        if let m = u.modelPeak, !grant.clears.contains("seven_day_overage_included"), m.utilization >= targetWeeklyMax {
            return .skip("重置后预计 \(m.name) 周用量还是 \(Int(m.utilization.rounded()))%，不够用")
        }
        return .use(grant, fiveHourAfter: five, weeklyAfter: weekly)
    }
}

extension Policy {
    /// When no team can be switched to as it is: the team whose free reset, used right after
    /// switching there, would make it one. Picked as `best` picks: among the teams whose week
    /// after the reset is within `evenWithin` points of the least used one, fewer missing core
    /// connectors first, then the week, then the emptier 5 hours. The current team is not one: its
    /// own reset is what the threshold uses first.
    func resetFallback(_ usages: [OrgUsage], current: String?, missing: [String: [String]]) -> ResetFallback? {
        let options = usages.compactMap { u -> (fb: ResetFallback, missing: Int, week: Double)? in
            guard u.orgUuid != current, u.error == nil, case .use(let g, let five, let weekly) = resetVerdict(u) else { return nil }
            // A model's own week comes back with "seven_day_overage_included" (see `resetVerdict`).
            let model = g.clears.contains("seven_day_overage_included") ? 0 : (u.modelPeak?.utilization ?? 0)
            return (ResetFallback(orgUuid: u.orgUuid, name: u.name, grant: g, fiveHourAfter: five, weeklyAfter: weekly),
                    missing[u.orgUuid]?.count ?? 0, max(weekly, model))
        }
        let least = options.map(\.week).min() ?? 0
        return options.filter { $0.week < least + Policy.evenWithin }.min { a, b in
            if a.missing != b.missing { return a.missing < b.missing }
            if abs(a.week - b.week) > 1 { return a.week < b.week }
            return a.fb.fiveHourAfter < b.fb.fiveHourAfter
        }?.fb
    }
}

/// Uses a team's free limit reset. A reset cannot be taken back, so nothing here presses the
/// button except `run` without `dryRun`.
enum Reset {
    /// What came of going for Desktop's reset button.
    enum Answer: Equatable {
        /// The button and its confirmation were pressed. Whether the reset happened is read
        /// from the usage afterwards.
        case pressed
        case notPressed(String)
    }

    enum Outcome: Equatable {
        case done
        /// The usage is back under the threshold: nothing to do.
        case notNeeded
        /// There is no reset to use, or it would not help: nothing was pressed.
        case notUsed
        case failed
        /// A rehearsal: everything but the press.
        case rehearsed
    }

    struct Report: Equatable {
        var outcome: Outcome
        var text: String
        /// After a reset that happened: the team's usage as read right after it.
        var after: OrgUsage? = nil
    }

    /// A rehearsal goes through every step, presses no reset button and switches no team. It is
    /// on when TEAMHOP_RESET_REHEARSAL is set in the environment: "1" rehearses on the team
    /// Desktop is on, an org id makes the threshold check (and nothing else) take that team for
    /// the one Desktop is on.
    private static let rehearsalValue = ProcessInfo.processInfo.environment["TEAMHOP_RESET_REHEARSAL"] ?? ""
    static var rehearsal: Bool { !rehearsalValue.isEmpty }
    static var rehearseAs: String? { rehearsalValue.count == 36 ? rehearsalValue : nil }

    static func run(org: String, name: String, policy: Policy) -> Report {
        run(org: org, name: name, policy: policy, dryRun: rehearsal,
            read: { Usage.usage(orgUuid: $0, name: name) },
            press: { ResetButton.press() },
            pause: { Thread.sleep(forTimeInterval: 5) })
    }

    /// Looks at the team again, uses its reset if that is still the thing to do, and says what
    /// came of it with the usage before and after. `read` looks at a team's usage, `press`
    /// goes for the button, `pause` waits between the looks that follow a press.
    static func run(org: String, name: String, policy: Policy, dryRun: Bool, read: (String) -> OrgUsage,
                    press: () -> Answer, pause: () -> Void) -> Report {
        func pct(_ w: UsageWindow?) -> String { w.map { "\(Int($0.utilization.rounded()))%" } ?? "?" }
        let before = read(org)
        if let error = before.error { return Report(outcome: .notUsed, text: "没用免费重置：读不到 \(name) 的用量（\(error)）") }
        guard policy.leaveReason(before) != nil else {
            return Report(outcome: .notNeeded, text: "\(name) 的用量回到阈值以下了，不用重置")
        }
        let grant: ResetGrant, five: Double, weekly: Double
        switch policy.resetVerdict(before) {
        case .skip(let why): return Report(outcome: .notUsed, text: "没用免费重置：\(why)")
        case .use(let g, let f, let w): (grant, five, weekly) = (g, f, w)
        }
        if dryRun {
            return Report(outcome: .rehearsed, text: "演练，没有真的重置：本来会用掉 \(name) 的一次免费重置（\(grant.id)），预计 5 小时 \(pct(before.fiveHour)) → \(Int(five.rounded()))%，周 \(pct(before.sevenDay)) → \(Int(weekly.rounded()))%")
        }
        if case .notPressed(let why) = press() { return Report(outcome: .failed, text: "免费重置没成功：\(why)") }
        // Pressing is not proof, and the reset can take a moment to show: it happened once the
        // team has one fewer. A grant that is no longer listed is judged by the usage itself.
        var after = before
        for look in 0..<3 {
            if look > 0 { pause() }
            after = read(org)
            guard after.error == nil else { continue }
            let happened: Bool
            if let left = after.reset?.grants.first(where: { $0.id == grant.id })?.resetsLeft {
                happened = left < grant.resetsLeft
            } else {
                happened = policy.leaveReason(after) == nil
            }
            guard happened else { continue }
            var text = "已用掉一次免费重置：\(name) 5 小时 \(pct(before.fiveHour)) → \(pct(after.fiveHour))，周 \(pct(before.sevenDay)) → \(pct(after.sevenDay))"
            let left = after.reset?.left ?? 0
            text += left > 0 ? "；这个 team 还剩 \(left) 次免费重置" : "；这个 team 的免费重置用完了"
            if policy.leaveReason(after) != nil { text += "；但用量还在切换阈值以上" }
            return Report(outcome: .done, text: text, after: after)
        }
        return Report(outcome: .failed, text: after.error == nil
            ? "免费重置没成功：点了 Reset for free，但用量和重置次数都没有变"
            : "免费重置没成功：点了 Reset for free，但之后读不到 \(name) 的用量，不知道有没有重置")
    }
}
