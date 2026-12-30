import XCTest
@testable import ClaudeTeamHop

/// Some models have a weekly limit of their own, apart from the team's whole week: a team whose
/// Fable week is used up cannot run Fable even though its weekly total is far from full.

private let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85,
                            idleWaitMax: 600, noWaitAt: 97)

private func team(_ id: String = "org", fiveHour: Double = 30, weekly: Double = 50, fable: Double? = nil,
                  reset: ResetOffer? = nil) -> OrgUsage {
    OrgUsage(orgUuid: id, name: "Team \(id)", fiveHour: UsageWindow(utilization: fiveHour, resetsAt: nil),
             sevenDay: UsageWindow(utilization: weekly, resetsAt: nil), error: nil, fetchedAt: Date(), reset: reset,
             models: fable.map { [ModelLimit(name: "Fable", utilization: $0, resetsAt: nil)] })
}

final class ModelLimitTests: XCTestCase {
    /// The shape of a real answer (12-15): the team's week at 52%, Fable's at 100%.
    func testAModelsOwnWeeklyLimitIsReadFromTheLimitList() {
        let answer: [String: Any] = ["limits": [
            ["group": "session", "kind": "session", "percent": 32, "percent_precise": 31.5, "scope": NSNull(),
             "resets_at": "2026-12-16T02:19:59.593894+00:00"],
            ["group": "weekly", "kind": "weekly_all", "percent": 52, "percent_precise": 51.3, "scope": NSNull(),
             "resets_at": "2026-12-18T16:59:59.593910+00:00"],
            ["group": "weekly", "kind": "weekly_scoped", "percent": 100, "percent_precise": 100, "is_active": true,
             "scope": ["model": ["display_name": "Fable", "id": NSNull()], "surface": NSNull()], "scope_key": "fable",
             "resets_at": "2026-12-18T16:59:59.594055+00:00"],
        ]]
        let models = ModelLimit.parse(answer)
        XCTAssertEqual(models.map(\.name), ["Fable"])
        XCTAssertEqual(models.first?.utilization, 100)
        XCTAssertEqual(models.first?.resetsAt, Usage.date("2026-12-18T16:59:59.594055+00:00"))
    }

    func testAnAnswerWithoutModelLimitsHasNone() {
        XCTAssertEqual(ModelLimit.parse([:]).count, 0)
        XCTAssertEqual(ModelLimit.parse(["limits": NSNull()]).count, 0)
        XCTAssertEqual(ModelLimit.parse(["limits": [["kind": "weekly_all", "percent": 40]]]).count, 0)
    }

    /// A limit whose scope names no model still counts, under the name its scope key gives.
    func testAScopedLimitWithoutAModelNameIsKnownByItsKey() {
        let answer: [String: Any] = ["limits": [["kind": "weekly_scoped", "percent": 70, "scope_key": "cowork"]]]
        XCTAssertEqual(ModelLimit.parse(answer).map(\.name), ["cowork"])
    }

    func testAUsedUpModelWeekIsAReasonToLeave() {
        XCTAssertEqual(policy.leaveReason(team(fable: 100)), "Fable 周用量 100%")
        XCTAssertEqual(policy.leaveReason(team(fable: 95)), "Fable 周用量 95%")
        XCTAssertNil(policy.leaveReason(team(fable: 94)))
        XCTAssertNil(policy.leaveReason(team()))
    }

    func testATeamWhoseModelWeekIsNearlyFullIsNotSwitchedTo() {
        XCTAssertFalse(policy.eligible(team(fable: 85)))
        XCTAssertTrue(policy.eligible(team(fable: 58)))
    }

    /// Weekly headroom picks the team: what counts is the tighter of the whole week and a model's week.
    func testTheTeamWithMoreRoomInEitherWeekIsPicked() {
        let lowWeekFullFable = team("a", weekly: 10, fable: 80)
        let higherWeekEmptyFable = team("b", weekly: 20, fable: 20)
        XCTAssertEqual(policy.best([lowWeekFullFable, higherWeekEmptyFable], current: nil, missing: [:])?.orgUuid, "b")
    }

    func testTheUsageLineShowsTheModelWeek() {
        XCTAssertEqual(team(fiveHour: 32, weekly: 52, fable: 100).line, "5h 32% · 周 52% · Fable 周 100%")
        XCTAssertEqual(team(fiveHour: 32, weekly: 52).line, "5h 32% · 周 52%")
    }

    /// A turn still running once Fable's week is used up runs on another model, which the team
    /// still serves: the switch waits for it as for any running turn. (12-15: the first switch
    /// for a used-up Fable week cut two such turns off at once.)
    func testAUsedUpModelWeekDoesNotStopTheWaitForRunningTurns() {
        XCTAssertEqual(policy.idleVerdict(running: ["a"], waited: 0, usage: team(fable: 100)), .wait)
        XCTAssertEqual(policy.idleVerdict(running: ["a"], waited: 0, usage: team(weekly: 97, fable: 100)),
                       .go(note: "用量到 97%，不再等，还有 1 个会话在跑：「a」"))
    }

    /// The launch reset refills the Fable allowance ("seven_day_overage_included").
    func testAResetThatRefillsTheModelAllowanceEmptiesTheModelWeek() {
        let g = ResetGrant(id: "r", label: nil, resetsLeft: 1, endsAt: nil, clears: ["five_hour", "seven_day_overage_included"],
                           givesBackWeekly: true)
        let o = ResetOffer(grants: [g], usableId: "r", cooldownUntil: nil, weeklyGivenBack: 50)
        XCTAssertEqual(policy.resetVerdict(team(fiveHour: 32, weekly: 52, fable: 100, reset: o)),
                       .use(g, fiveHourAfter: 0, weeklyAfter: 2))
    }

    func testAResetThatLeavesTheModelWeekFullIsNotSpentOnIt() {
        let g = ResetGrant(id: "r", label: nil, resetsLeft: 1, endsAt: nil, clears: ["five_hour"], givesBackWeekly: false)
        let o = ResetOffer(grants: [g], usableId: "r", cooldownUntil: nil, weeklyGivenBack: nil)
        XCTAssertEqual(policy.resetVerdict(team(fiveHour: 32, weekly: 52, fable: 100, reset: o)),
                       .skip("重置后预计 Fable 周用量还是 100%，不够用"))
    }
}
