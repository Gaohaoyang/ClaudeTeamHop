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

/// What the buttons of Desktop's Usage page are taken for.
final class ResetButtonTests: XCTestCase {
    func testTheResetButtonIsKnownByItsLabel() {
        XCTAssertTrue(ResetButton.isReset("Reset for free"))
        XCTAssertTrue(ResetButton.isReset(" Reset for free\u{200B} "))
        // The row's title is read out with the button's own words.
        XCTAssertTrue(ResetButton.isReset("Reset for free Fable reset"))
        for other in ["Resets at 3:00 PM", "Limit resets", "No resets right now", "Reset", "Usage", ""] {
            XCTAssertFalse(ResetButton.isReset(other), other)
        }
    }

    func testTheConfirmingButtonIsTheOneThatNeitherCancelsNorCloses() {
        XCTAssertEqual(ResetButton.confirm(among: ["Cancel", "Reset"]), 1)
        XCTAssertEqual(ResetButton.confirm(among: ["Reset limits", "Cancel"]), 0)
        XCTAssertEqual(ResetButton.confirm(among: ["Close", "Cancel", "", "Yes, reset"]), 3)
    }

    func testWithoutOneClearCandidateNothingIsPressed() {
        XCTAssertNil(ResetButton.confirm(among: ["Cancel"]))
        XCTAssertNil(ResetButton.confirm(among: []))
        XCTAssertNil(ResetButton.confirm(among: ["Cancel", "Turn on extra usage", "Upgrade"]))
        XCTAssertNil(ResetButton.confirm(among: ["Cancel", "Reset now", "Reset later"]))
    }

    /// Desktop reports a button that opens a dialog as a pop-up button, and the reset button is
    /// one whenever its reset gives back part of the week.
    func testAButtonThatOpensADialogIsStillAButton() {
        for role in ["AXButton", "AXPopUpButton", "AXMenuButton"] { XCTAssertTrue(ResetButton.isButton(role), role) }
        for role in ["AXStaticText", "AXHeading", "AXLink", "AXGroup", ""] { XCTAssertFalse(ResetButton.isButton(role), role) }
    }

    func testOfSeveralCandidatesTheOneThatSaysResetIsTaken() {
        XCTAssertEqual(ResetButton.confirm(among: ["Cancel", "Learn more", "Reset now"]), 2)
    }

    /// The dialog Desktop showed at 20:37 on 12-15, when the app could not tell which to press.
    func testTheFreeResetOfferIsUsedNowNotSavedForLater() {
        XCTAssertEqual(ResetButton.confirm(among: ["Save for later", "Use now"]), 1)
        XCTAssertEqual(ResetButton.confirm(among: ["Use now", "Save for later"]), 0)
    }

    /// Something else can come up after the button (a check that it is really the person, an
    /// offer): only a dialog that speaks of resetting is confirmed.
    func testOnlyADialogThatSpeaksOfResettingIsConfirmed() {
        XCTAssertTrue(ResetButton.speaksOfReset(["Reset your limits?", "This uses your one free reset.", "Cancel", "Confirm"]))
        XCTAssertTrue(ResetButton.speaksOfReset(["Are you sure?", "Cancel", "RESET"]))
        XCTAssertFalse(ResetButton.speaksOfReset(["Verify it\u{2019}s you", "We sent a code to your email", "Cancel", "Continue"]))
        XCTAssertFalse(ResetButton.speaksOfReset([]))
    }

    /// Nothing here is left with Escape: the key goes to whatever has the keyboard, which may be
    /// the session in front (it stops the running turn), and on 12-16 it left a menu open. A
    /// confirmation that is not confirmed is left with its own button.
    func testAConfirmationIsLeftWithItsOwnButton() {
        XCTAssertEqual(ResetButton.dismiss(among: ["Save for later", "Use now"]), 0)
        XCTAssertEqual(ResetButton.dismiss(among: ["Use now", "Cancel"]), 1)
        XCTAssertEqual(ResetButton.dismiss(among: ["", "Verify", "Not now\u{200B}"]), 2)
    }

    func testADialogWithNoButtonThatLeavesItIsLeftOpen() {
        XCTAssertNil(ResetButton.dismiss(among: ["Verify", "Continue"]))
        XCTAssertNil(ResetButton.dismiss(among: []))
    }

    func testSettingsIsClosedWithItsCloseButton() {
        XCTAssertEqual(ResetButton.closeButton(among: ["Account", "Usage", "Appearance", "Close", "Add"]), 3)
        XCTAssertEqual(ResetButton.closeButton(among: ["账户", "关闭"]), 1)
        XCTAssertNil(ResetButton.closeButton(among: ["Account", "Usage", "Close chat"]))
    }

    /// What the log and the notice say about a dialog that could not be left.
    func testADialogLeftOpenIsSaid() {
        XCTAssertEqual(ResetButton.leftOpenText(dismissed: true), "")
        XCTAssertEqual(ResetButton.leftOpenText(dismissed: false), "；它还开着，要在 Desktop 里手动关掉")
    }
}

/// The whole step: look again, press, and say what came of it.
final class ResetRunTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    /// Runs the step against a scripted team: `readings` are what each look at the usage returns
    /// (the last one again for every further look).
    func run(_ readings: [OrgUsage], answer: Reset.Answer = .pressed, dryRun: Bool = false) -> (report: Reset.Report, presses: Int, looks: Int) {
        var left = readings, presses = 0, looks = 0
        let report = Reset.run(org: "org", name: "Team", policy: policy, dryRun: dryRun,
                               read: { _ in looks += 1; return left.count > 1 ? left.removeFirst() : left[0] },
                               press: { presses += 1; return answer }, pause: {})
        return (report, presses, looks)
    }

    func testItResetsAndSaysWhatTheUsageWasBeforeAndAfter() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.outcome, .done)
        XCTAssertEqual(r.presses, 1)
        XCTAssertEqual(r.report.text, "已用掉一次免费重置：Team 5 小时 90% → 1%，周 45% → 6%；这个 team 的免费重置用完了")
    }

    /// The step hands on the usage it read after the reset, so that the app can show it at once
    /// instead of the number from before until its next full refresh is back.
    func testItHandsOnTheUsageItReadAfterTheReset() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.after?.fiveHour?.utilization, 1)
        XCTAssertEqual(r.report.after?.sevenDay?.utilization, 6)
        XCTAssertEqual(r.report.after?.reset?.left, 0)
    }

    func testAResetThatDidNotHappenHandsOnNoUsage() {
        XCTAssertNil(run([usage(90, weekly: 45, offer: offer())]).report.after)
        XCTAssertNil(run([usage(90, weekly: 45, offer: offer())], dryRun: true).report.after)
    }

    func testItSaysHowManyResetsAreLeft() {
        let after = ResetOffer(grants: offer(left: 0, usable: false).grants + [ResetGrant(id: "second", label: nil, resetsLeft: 1, endsAt: nil, clears: ["five_hour"], givesBackWeekly: false)],
                               usableId: nil, cooldownUntil: now.addingTimeInterval(90), weeklyGivenBack: nil)
        let r = run([usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: after)])
        XCTAssertTrue(r.report.text.hasSuffix("；这个 team 还剩 1 次免费重置"), r.report.text)
    }

    func testItPressesNothingOnceTheUsageIsBackUnderTheThreshold() {
        let r = run([usage(40, weekly: 45, offer: offer())])
        XCTAssertEqual(r.report.outcome, .notNeeded)
        XCTAssertEqual(r.presses, 0)
    }

    func testItPressesNothingWhenTheResetIsGoneOrWouldNotHelp() {
        var r = run([usage(90, weekly: 45, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.outcome, .notUsed)
        XCTAssertEqual(r.report.text, "没用免费重置：这个 team 的免费重置用完了")
        XCTAssertEqual(r.presses, 0)
        r = run([usage(40, weekly: 96, offer: offer(givesBack: 5))])
        XCTAssertEqual(r.report.outcome, .notUsed)
        XCTAssertEqual(r.presses, 0)
    }

    func testItPressesNothingWhenTheUsageCannotBeRead() {
        var broken = usage(90, weekly: 45, offer: offer())
        broken.error = "HTTP 500"
        let r = run([broken])
        XCTAssertEqual(r.report.outcome, .notUsed)
        XCTAssertEqual(r.presses, 0)
    }

    func testAButtonThatCouldNotBePressedIsAFailure() {
        let r = run([usage(90, weekly: 45, offer: offer())], answer: .notPressed("Usage 页上没有 Reset for free 按钮"))
        XCTAssertEqual(r.report.outcome, .failed)
        XCTAssertEqual(r.report.text, "免费重置没成功：Usage 页上没有 Reset for free 按钮")
        XCTAssertEqual(r.looks, 1)
    }

    /// Pressing is not proof: the reset happened only if the team now has one fewer.
    func testAPressThatChangedNothingIsNotClaimedAsAReset() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(91, weekly: 45, offer: offer())])
        XCTAssertEqual(r.report.outcome, .failed)
        XCTAssertEqual(r.report.text, "免费重置没成功：点了 Reset for free，但用量和重置次数都没有变")
        XCTAssertEqual(r.presses, 1)
        XCTAssertEqual(r.looks, 4)
    }

    func testAResetThatShowsUpALittleLaterIsStillSeen() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.outcome, .done)
        XCTAssertEqual(r.looks, 3)
        XCTAssertEqual(r.presses, 1)
    }

    /// A used-up grant that is no longer listed: the usage itself shows the reset.
    func testAResetIsSeenFromTheUsageWhenItsGrantIsNoLongerListed() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(1, weekly: 6, offer: nil)])
        XCTAssertEqual(r.report.outcome, .done)
        XCTAssertEqual(r.report.text, "已用掉一次免费重置：Team 5 小时 90% → 1%，周 45% → 6%；这个 team 的免费重置用完了")
    }

    /// The reset is counted, but the team is still over the threshold: say so, do not dress it up.
    func testAResetThatDidNotBringTheUsageDownIsSaidPlainly() {
        let r = run([usage(90, weekly: 45, offer: offer()), usage(90, weekly: 45, offer: offer(left: 0, usable: false))])
        XCTAssertEqual(r.report.outcome, .done)
        XCTAssertTrue(r.report.text.contains("用量还在切换阈值以上"), r.report.text)
    }

    func testWhenTheUsageCannotBeReadAfterThePressItSaysSo() {
        var broken = usage(90, weekly: 45, offer: offer())
        broken.error = "HTTP 500"
        let r = run([usage(90, weekly: 45, offer: offer()), broken])
        XCTAssertEqual(r.report.outcome, .failed)
        XCTAssertEqual(r.report.text, "免费重置没成功：点了 Reset for free，但之后读不到 Team 的用量，不知道有没有重置")
        XCTAssertEqual(r.presses, 1)
    }

    func testARehearsalPressesNothing() {
        let r = run([usage(90, weekly: 45, offer: offer())], dryRun: true)
        XCTAssertEqual(r.report.outcome, .rehearsed)
        XCTAssertEqual(r.presses, 0)
        XCTAssertEqual(r.report.text, "演练，没有真的重置：本来会用掉 Team 的一次免费重置（launch-reset），预计 5 小时 90% → 0%，周 45% → 6%")
    }
}
