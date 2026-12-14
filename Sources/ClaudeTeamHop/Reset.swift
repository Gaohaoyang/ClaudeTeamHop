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
        return .use(grant, fiveHourAfter: five, weeklyAfter: weekly)
    }
}

/// Uses a team's free limit reset. A reset cannot be taken back, so nothing here sends the
/// request except `run` without `dryRun`.
enum Reset {
    /// What the server's answer to a reset request means.
    enum Answer: Equatable {
        case reset
        /// The server answered and did not reset.
        case refused(String)
        /// claude.ai wants the person to confirm who they are first.
        case needsPerson
        /// No usable answer: the reset may or may not have gone through.
        case unclear(String)
    }

    enum Outcome: Equatable {
        case done
        /// The usage is back under the threshold: nothing to do.
        case notNeeded
        /// There is no reset to use, or it would not help: nothing was sent.
        case notUsed
        case failed
        /// A rehearsal: everything but the request.
        case rehearsed
    }

    struct Report: Equatable {
        var outcome: Outcome
        var text: String
    }

    /// A rehearsal goes through every step, sends no reset request and switches no team. It is
    /// on when TEAMHOP_RESET_REHEARSAL is set in the environment: "1" rehearses on the team
    /// Desktop is on, an org id makes the threshold check (and nothing else) take that team for
    /// the one Desktop is on.
    private static let rehearsalValue = ProcessInfo.processInfo.environment["TEAMHOP_RESET_REHEARSAL"] ?? ""
    static var rehearsal: Bool { !rehearsalValue.isEmpty }
    static var rehearseAs: String? { rehearsalValue.count == 36 ? rehearsalValue : nil }

    /// The request is claude.ai's own. `request_id` lets the server tell a repeat from a second reset.
    static func body(grant: String, requestId: String) -> Data {
        let fields = ["program": "cedar_ember", "grant_id": grant, "request_id": requestId]
        return (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
    }

    static func answer(status: Int, json: Any?) -> Answer {
        let fields = json as? [String: Any]
        if status == 403 {
            let code = ((fields?["error"] as? [String: Any])?["details"] as? [String: Any])?["error_code"] as? String
            return code == "action_verification_required" ? .needsPerson : .refused("HTTP 403")
        }
        if status < 0 { return .unclear("没有收到回应") }
        if status >= 500 { return .unclear("HTTP \(status)") }
        guard (200..<300).contains(status) else { return .refused("HTTP \(status)") }
        guard let result = fields?["result"] as? String else { return .unclear("看不懂的回应") }
        if result == "reset" { return .reset }
        guard ["already_used", "not_limited", "cooldown", "ineligible", "unavailable"].contains(result) else {
            return .unclear("看不懂的回应")
        }
        return .refused((fields?["reason"] as? String).map { "\(result)（\($0)）" } ?? result)
    }

    static func post(org: String, grant: String, requestId: String) -> (Int, Any?) {
        Usage.post("/organizations/\(org)/reset_rate_limits", body: body(grant: grant, requestId: requestId), timeout: 35)
    }

    /// Looks at the team again, uses its reset if that is still the thing to do, and says what
    /// came of it with the usage before and after.
    static func run(org: String, name: String, policy: Policy) -> Report {
        run(org: org, name: name, policy: policy, dryRun: rehearsal,
            read: { Usage.usage(orgUuid: $0, name: name) },
            send: { org, grant, requestId in
                let (status, json) = post(org: org, grant: grant, requestId: requestId)
                return answer(status: status, json: json)
            })
    }

    /// `read` looks at a team's usage, `send` makes the request for (org, grant, request id).
    static func run(org: String, name: String, policy: Policy, dryRun: Bool,
                    read: (String) -> OrgUsage, send: (String, String, String) -> Answer) -> Report {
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
        let answer = send(org, grant.id, UUID().uuidString.lowercased())
        switch answer {
        case .refused(let why): return Report(outcome: .failed, text: "免费重置没成功：服务器没有重置（\(why)）")
        case .needsPerson: return Report(outcome: .failed, text: "免费重置没成功：claude.ai 要你本人先确认身份，自动做不了")
        case .reset, .unclear: break
        }
        let after = read(org)
        if case .unclear(let why) = answer {
            // The answer was lost. The reset went through only if the team now has one fewer.
            guard after.error == nil, let now = after.reset?.grants.first(where: { $0.id == grant.id }) else {
                return Report(outcome: .failed, text: "免费重置没成功：\(why)，之后也读不到这个 team 的重置次数")
            }
            if now.resetsLeft >= grant.resetsLeft { return Report(outcome: .failed, text: "免费重置没成功：\(why)，用量也没有变") }
        }
        var text = "已用掉一次免费重置：\(name) 5 小时 \(pct(before.fiveHour)) → \(pct(after.fiveHour))，周 \(pct(before.sevenDay)) → \(pct(after.sevenDay))"
        let left = after.error == nil ? after.reset?.left ?? 0 : max(0, (before.reset?.left ?? 1) - 1)
        text += left > 0 ? "；这个 team 还剩 \(left) 次免费重置" : "；这个 team 的免费重置用完了"
        if after.error == nil, policy.leaveReason(after) != nil { text += "；但用量还在切换阈值以上" }
        return Report(outcome: .done, text: text)
    }
}
