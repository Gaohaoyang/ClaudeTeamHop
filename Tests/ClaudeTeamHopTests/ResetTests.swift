import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_797_000_000)
private func iso(_ offset: TimeInterval) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(offset)) }

/// One grant as claude.ai's usage answer lists it.
private func grant(_ more: [String: Any] = [:], id: String = "launch-reset", left: Int = 1, usable: Bool = true) -> [String: Any] {
    var g: [String: Any] = [
        "id": id, "label": "One reset", "resets_total": 1, "resets_left": left, "usable_now": usable, "paused": false,
        "blocking": [String](), "clears": ["five_hour", "seven_day_overage_included"], "gives_back_weekly": true,
        "use_requires_limit": false, "starts_at": iso(-86_400), "ends_at": iso(86_400 * 30),
    ]
    for (k, v) in more { g[k] = v }
    return g
}

/// The usage answer of a team, with its reset offer.
private func answer(grants: [[String: Any]], next: String? = "launch-reset", _ more: [String: Any] = [:],
                    shares: [Double] = [39]) -> [String: Any] {
    var offer: [String: Any] = ["eligible": true, "at_limit": false, "exhausted": [String](), "grants": grants,
                                "next_grant_id": next ?? NSNull(), "cooldown_until": NSNull()]
    for (k, v) in more { offer[k] = v }
    return ["cedar_ember": offer,
            "weekly_scoped_shares": shares.map { ["allowance_percent_of_weekly": 50, "limit_index": 2, "used_percent_of_weekly": $0] }]
}

/// What a team's usage answer says about its free limit resets.
final class ResetOfferTests: XCTestCase {
    func testAResetThatCanBeUsedNowIsRead() {
        let offer = ResetOffer.parse(answer(grants: [grant()]), now: now)
        XCTAssertEqual(offer?.usable?.id, "launch-reset")
        XCTAssertEqual(offer?.usable?.clears, ["five_hour", "seven_day_overage_included"])
        XCTAssertEqual(offer?.usable?.givesBackWeekly, true)
        XCTAssertEqual(offer?.usable?.endsAt, ISO8601DateFormatter().date(from: iso(86_400 * 30)))
        XCTAssertEqual(offer?.left, 1)
        XCTAssertEqual(offer?.weeklyGivenBack, 39)
    }

    func testAUsedUpResetIsListedButCannotBeUsed() {
        let offer = ResetOffer.parse(answer(grants: [grant(left: 0, usable: false)], next: nil), now: now)
        XCTAssertNil(offer?.usable)
        XCTAssertEqual(offer?.left, 0)
        XCTAssertEqual(offer?.grants.map(\.id), ["launch-reset"])
    }

    func testOfTwoGrantsTheOneTheServerNamesNextIsUsed() {
        let offer = ResetOffer.parse(answer(grants: [grant(left: 0, usable: false), grant(id: "second", left: 1)], next: "second"), now: now)
        XCTAssertEqual(offer?.usable?.id, "second")
        XCTAssertEqual(offer?.left, 1)
    }

    func testNoResetCanBeUsedDuringACooldown() {
        let offer = ResetOffer.parse(answer(grants: [grant()], ["cooldown_until": iso(90)]), now: now)
        XCTAssertNil(offer?.usable)
        XCTAssertEqual(offer?.left, 1)
        XCTAssertEqual(offer?.cooldownUntil, ISO8601DateFormatter().date(from: iso(90)))
        // Once the cooldown is over the same answer offers it again.
        XCTAssertEqual(ResetOffer.parse(answer(grants: [grant()], ["cooldown_until": iso(-5)]), now: now)?.usable?.id, "launch-reset")
    }

    func testAPausedBlockedOrUnusableGrantCannotBeUsed() {
        for more in [["paused": true], ["blocking": ["team"]], ["usable_now": false]] as [[String: Any]] {
            let offer = ResetOffer.parse(answer(grants: [grant(more)]), now: now)
            XCTAssertNil(offer?.usable, "\(more)")
            XCTAssertEqual(offer?.grants.count, 1, "\(more)")
        }
    }

    func testAnExpiredGrantDoesNotCount() {
        let offer = ResetOffer.parse(answer(grants: [grant(["ends_at": iso(-60)])]), now: now)
        XCTAssertNil(offer?.usable)
        XCTAssertEqual(offer?.left, 0)
    }

    func testAGrantThatNeedsTheLimitToBeHitCanOnlyBeUsedThen() {
        let needs = grant(["use_requires_limit": true])
        XCTAssertNil(ResetOffer.parse(answer(grants: [needs]), now: now)?.usable)
        let atLimit = answer(grants: [needs], ["at_limit": true, "exhausted": ["five_hour"]])
        XCTAssertEqual(ResetOffer.parse(atLimit, now: now)?.usable?.id, "launch-reset")
        // The limit that was hit has to be one this reset clears.
        let other = answer(grants: [needs], ["at_limit": true, "exhausted": ["seven_day_opus"]])
        XCTAssertNil(ResetOffer.parse(other, now: now)?.usable)
    }

    func testATeamTheOfferDoesNotApplyToHasNothingToUse() {
        XCTAssertNil(ResetOffer.parse(["five_hour": ["utilization": 10]], now: now))
        XCTAssertNil(ResetOffer.parse(["cedar_ember": NSNull()], now: now))
        let notEligible = ResetOffer.parse(answer(grants: [grant()], ["eligible": false]), now: now)
        XCTAssertNil(notEligible?.usable)
        XCTAssertEqual(notEligible?.left, 1)
    }

    func testWhatTheWeekGetsBackIsKnownOnlyWithOneScopedLimit() {
        XCTAssertEqual(ResetOffer.parse(answer(grants: [grant()], shares: [12.5]), now: now)?.weeklyGivenBack, 12.5)
        XCTAssertNil(ResetOffer.parse(answer(grants: [grant()], shares: [39, 12]), now: now)?.weeklyGivenBack)
        XCTAssertNil(ResetOffer.parse(answer(grants: [grant()], shares: []), now: now)?.weeklyGivenBack)
        XCTAssertNil(ResetOffer.parse(answer(grants: [grant(["gives_back_weekly": false])]), now: now)?.weeklyGivenBack)
    }
}

private func usage(_ fiveHour: Double, weekly: Double, offer: ResetOffer?) -> OrgUsage {
    OrgUsage(orgUuid: "org", name: "Team", fiveHour: UsageWindow(utilization: fiveHour, resetsAt: nil),
             sevenDay: UsageWindow(utilization: weekly, resetsAt: nil), error: nil, fetchedAt: now, reset: offer)
}

private func offer(left: Int = 1, usable: Bool = true, clears: [String] = ["five_hour", "seven_day_overage_included"],
                   givesBack: Double? = 39) -> ResetOffer {
    let g = ResetGrant(id: "launch-reset", label: "One reset", resetsLeft: left, endsAt: now.addingTimeInterval(86_400),
                       clears: clears, givesBackWeekly: givesBack != nil)
    return ResetOffer(grants: [g], usableId: usable ? g.id : nil, cooldownUntil: nil, weeklyGivenBack: givesBack)
}

/// At the switch threshold: spend the team's free reset, or leave the team as before.
final class ResetVerdictTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    /// The numbers of a real reset: 5-hour 90% → 1%, weekly 45% → 6% with 39 points given back.
    func testAResetIsUsedWhenItBringsTheTeamBackUnderTheLimits() {
        let o = offer()
        XCTAssertEqual(policy.resetVerdict(usage(90, weekly: 45, offer: o)), .use(o.grants[0], fiveHourAfter: 0, weeklyAfter: 6))
    }

    func testWithoutAUsableResetTheTeamIsLeft() {
        XCTAssertEqual(policy.resetVerdict(usage(90, weekly: 45, offer: nil)), .skip("这个 team 没有免费重置"))
        XCTAssertEqual(policy.resetVerdict(usage(90, weekly: 45, offer: offer(left: 0, usable: false))), .skip("这个 team 的免费重置用完了"))
        XCTAssertEqual(policy.resetVerdict(usage(90, weekly: 45, offer: offer(usable: false))), .skip("这个 team 的免费重置现在用不了"))
    }

    func testAResetIsNotSpentWhenTheWeekWouldStayTooFull() {
        // 96 − 5 = 91: over what a team may have to be switched to, so the reset would buy little.
        XCTAssertEqual(policy.resetVerdict(usage(40, weekly: 96, offer: offer(givesBack: 5))),
                       .skip("重置后预计 5 小时 0%、周 91%，还是不够用"))
    }

    func testAFullWeekIsResetWhenTheResetGivesMostOfItBack() {
        let o = offer(givesBack: 60)
        XCTAssertEqual(policy.resetVerdict(usage(20, weekly: 96, offer: o)), .use(o.grants[0], fiveHourAfter: 0, weeklyAfter: 36))
    }

    func testAResetThatLeavesTheFiveHourWindowFullIsNotSpentOnIt() {
        XCTAssertEqual(policy.resetVerdict(usage(92, weekly: 30, offer: offer(clears: ["seven_day_overage_included"]))),
                       .skip("重置后预计 5 小时 92%、周 0%，还是不够用"))
    }

    func testWhenWhatTheWeekGetsBackIsUnknownItCountsAsNothing() {
        let o = offer(givesBack: nil)
        XCTAssertEqual(policy.resetVerdict(usage(90, weekly: 45, offer: o)), .use(o.grants[0], fiveHourAfter: 0, weeklyAfter: 45))
        XCTAssertEqual(policy.resetVerdict(usage(90, weekly: 88, offer: o)), .skip("重置后预计 5 小时 0%、周 88%，还是不够用"))
    }

    func testAResetThatClearsTheWholeWeekEmptiesIt() {
        let o = offer(clears: ["five_hour", "seven_day"], givesBack: nil)
        XCTAssertEqual(policy.resetVerdict(usage(50, weekly: 97, offer: o)), .use(o.grants[0], fiveHourAfter: 0, weeklyAfter: 0))
    }
}

/// The reset request and what its answer means.
final class ResetRequestTests: XCTestCase {
    func testTheRequestNamesTheProgramTheGrantAndARequestId() throws {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Reset.body(grant: "launch-reset", requestId: "r-1")) as? [String: String])
        XCTAssertEqual(body, ["program": "cedar_ember", "grant_id": "launch-reset", "request_id": "r-1"])
    }

    func testOnlyAResetResultCountsAsReset() {
        XCTAssertEqual(Reset.answer(status: 200, json: ["result": "reset", "resets_left": 0]), .reset)
        for refusal in ["already_used", "not_limited", "cooldown", "ineligible", "unavailable"] {
            XCTAssertEqual(Reset.answer(status: 200, json: ["result": refusal, "reason": "why"]), .refused("\(refusal)（why）"), refusal)
        }
        XCTAssertEqual(Reset.answer(status: 200, json: ["result": "cooldown"]), .refused("cooldown"))
    }

    func testAStepUpCheckNeedsThePerson() {
        let json: [String: Any] = ["error": ["details": ["error_code": "action_verification_required"]]]
        XCTAssertEqual(Reset.answer(status: 403, json: json), .needsPerson)
        XCTAssertEqual(Reset.answer(status: 403, json: ["error": ["message": "no"]]), .refused("HTTP 403"))
    }

    func testAnAnswerThatSaysNothingIsUnclear() {
        XCTAssertEqual(Reset.answer(status: -1, json: nil), .unclear("没有收到回应"))
        XCTAssertEqual(Reset.answer(status: 502, json: nil), .unclear("HTTP 502"))
        XCTAssertEqual(Reset.answer(status: 200, json: ["result": "something_new"]), .unclear("看不懂的回应"))
        XCTAssertEqual(Reset.answer(status: 429, json: nil), .refused("HTTP 429"))
        XCTAssertEqual(Reset.answer(status: 404, json: nil), .refused("HTTP 404"))
    }
}

/// The whole step: look again, send, and say what came of it.
final class ResetRunTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    /// Runs the step against a scripted team: `readings` are what each look at the usage returns.
    func run(_ readings: [OrgUsage], answer: Reset.Answer = .reset, dryRun: Bool = false) -> (report: Reset.Report, sent: [String]) {
        var left = readings, sent: [String] = []
        let report = Reset.run(org: "org", name: "Team", policy: policy, dryRun: dryRun,
                               read: { _ in left.count > 1 ? left.removeFirst() : left[0] },
                               send: { org, grant, requestId in sent.append("\(org) \(grant) \(requestId.isEmpty ? "no id" : "id")"); return answer })
        return (report, sent)
    }

    func testItResetsAndSaysWhatTheUsageWasBeforeAndAfter() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.outcome, .done)
        XCTAssertEqual(r.sent, ["org launch-reset id"])
        XCTAssertEqual(r.report.text, "已用掉一次免费重置：Team 5 小时 90% → 1%，周 45% → 6%；这个 team 的免费重置用完了")
    }

    func testItSaysHowManyResetsAreLeft() {
        let after = ResetOffer(grants: offer(left: 0, usable: false).grants + [ResetGrant(id: "second", label: nil, resetsLeft: 1, endsAt: nil, clears: ["five_hour"], givesBackWeekly: false)],
                               usableId: nil, cooldownUntil: now.addingTimeInterval(90), weeklyGivenBack: nil)
        let r = run([usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: after)])
        XCTAssertTrue(r.report.text.hasSuffix("；这个 team 还剩 1 次免费重置"), r.report.text)
    }

    func testItSendsNothingOnceTheUsageIsBackUnderTheThreshold() {
        let r = run([usage(40, weekly: 45, offer: offer())])
        XCTAssertEqual(r.report.outcome, .notNeeded)
        XCTAssertEqual(r.sent, [])
    }

    func testItSendsNothingWhenTheResetIsGoneOrWouldNotHelp() {
        var r = run([usage(90, weekly: 45, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.outcome, .notUsed)
        XCTAssertEqual(r.report.text, "没用免费重置：这个 team 的免费重置用完了")
        XCTAssertEqual(r.sent, [])
        r = run([usage(40, weekly: 96, offer: offer(givesBack: 5))])
        XCTAssertEqual(r.report.outcome, .notUsed)
        XCTAssertEqual(r.sent, [])
    }

    func testItSendsNothingWhenTheUsageCannotBeRead() {
        var broken = usage(90, weekly: 45, offer: offer())
        broken.error = "HTTP 500"
        let r = run([broken])
        XCTAssertEqual(r.report.outcome, .notUsed)
        XCTAssertEqual(r.sent, [])
    }

    func testARefusalIsNotClaimedAsAReset() {
        let r = run([usage(90, weekly: 45, offer: offer())], answer: .refused("cooldown"))
        XCTAssertEqual(r.report.outcome, .failed)
        XCTAssertEqual(r.report.text, "免费重置没成功：服务器没有重置（cooldown）")
        XCTAssertEqual(r.sent.count, 1)
    }

    func testAStepUpCheckIsReportedAsNeedingThePerson() {
        let r = run([usage(90, weekly: 45, offer: offer())], answer: .needsPerson)
        XCTAssertEqual(r.report.outcome, .failed)
        XCTAssertEqual(r.report.text, "免费重置没成功：claude.ai 要你本人先确认身份，自动做不了")
    }

    /// The answer was lost, but the reset went through: the usage shows it.
    func testAnUnclearAnswerCountsAsResetWhenTheUsageShowsIt() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: offer(left: 0, usable: false))], answer: .unclear("没有收到回应"))
        XCTAssertEqual(r.report.outcome, .done)
        XCTAssertEqual(r.sent.count, 1)
    }

    func testAnUnclearAnswerIsAFailureWhenNothingChanged() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(91, weekly: 45, offer: offer())], answer: .unclear("HTTP 502"))
        XCTAssertEqual(r.report.outcome, .failed)
        XCTAssertEqual(r.report.text, "免费重置没成功：HTTP 502，用量也没有变")
    }

    /// The server said it reset, but the team is still over the threshold: say so, do not dress it up.
    func testAResetThatDidNotBringTheUsageDownIsSaidPlainly() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(90, weekly: 45, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.outcome, .done)
        XCTAssertTrue(r.report.text.contains("用量还在切换阈值以上"), r.report.text)
    }

    func testARehearsalSendsNothing() {
        let r = run([usage(90, weekly: 45, offer: offer())], dryRun: true)
        XCTAssertEqual(r.report.outcome, .rehearsed)
        XCTAssertEqual(r.sent, [])
        XCTAssertEqual(r.report.text, "演练，没有真的重置：本来会用掉 Team 的一次免费重置（launch-reset），预计 5 小时 90% → 0%，周 45% → 6%")
    }
}
