import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func team(_ org: String, five: Double, week: Double = 0, fable: Double? = 0) -> OrgUsage {
    OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: nil),
             sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: nil, fetchedAt: now,
             models: fable.map { [ModelLimit(name: "Fable", utilization: $0, resetsAt: nil)] })
}

/// Once no team has room for Fable, automatic switching goes on with Opus 5.5: it stays where
/// the 5 hours and the whole week have room and moves the sessions Fable stopped to Opus, or
/// switches to the best team for Opus. A later switch to a team with Fable moves them back.
final class OtherModelTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    /// The snapshot `Snapshot.take` would make: the first team is the one in use.
    private func snapshot(_ usages: [OrgUsage]) -> Snapshot {
        let cur = usages[0].orgUuid
        let next = policy.best(usages, current: cur, missing: [:])
        let fallback = next == nil ? policy.resetFallback(usages, current: cur, missing: [:]) : nil
        return Snapshot(at: now, current: cur, usages: usages, missing: [:], reconnect: [:], blocked: [:], next: next,
                        leaveReason: policy.leaveReason(usages[0]), resetFallback: fallback,
                        otherNext: next == nil && fallback == nil ? policy.bestShared(usages, current: cur, missing: [:]) : nil)
    }

    // MARK: when

    func testItStaysWhenOnlyFableIsOutAndTheTeamInUseHasRoom() {
        let s = snapshot([team("cur", five: 40, week: 50, fable: 96), team("b", five: 0, week: 10, fable: 99)])
        XCTAssertNil(s.next)
        XCTAssertEqual(s.otherStep(policy), .stay)
    }

    func testItSwitchesForOpusWhenTheTeamInUseIsOutOfItsFiveHours() {
        // Team b has no Fable left but room in its 5 hours and week; team c has neither.
        let s = snapshot([team("cur", five: 92, week: 40, fable: 60), team("b", five: 10, week: 30, fable: 99),
                          team("c", five: 80, week: 30, fable: 99)])
        XCTAssertNil(s.next)
        XCTAssertEqual(s.otherStep(policy), .switchTo("b"))
    }

    func testATeamWithFableComesFirst() {
        let s = snapshot([team("cur", five: 40, week: 50, fable: 96), team("b", five: 0, week: 10, fable: 20)])
        XCTAssertEqual(s.next?.orgUuid, "b")
        XCTAssertNil(s.otherStep(policy))
    }

    func testNothingWhenOpusHasNoTeamEither() {
        let s = snapshot([team("cur", five: 92, week: 40, fable: 99), team("b", five: 80, week: 30, fable: 99)])
        XCTAssertNil(s.otherStep(policy))
    }

    func testNothingBelowTheThreshold() {
        let s = snapshot([team("cur", five: 40, week: 50, fable: 80), team("b", five: 0, week: 10, fable: 99)])
        XCTAssertNil(s.leaveReason)
        XCTAssertNil(s.otherStep(policy))
    }

    func testTheSharedLimitsLeaveTheModelWeekOut() {
        XCTAssertNil(policy.sharedLeaveReason(team("cur", five: 40, week: 50, fable: 100)))
        XCTAssertNotNil(policy.sharedLeaveReason(team("cur", five: 91, week: 50, fable: 10)))
        XCTAssertEqual(snapshot([team("cur", five: 40, fable: 96), team("b", five: 0, fable: 99), team("c", five: 50, week: 70, fable: 99)])
            .modelNames, ["Fable"])
    }

    // MARK: Desktop's log

    func testSessionsStoppedByFableAreToldApartFromTheFiveHours() {
        let lines = [
            "2026-12-15 16:57:16 [warn] [CCD CycleHealth] local_aaa api_error (success): You've hit your individual spend limit · ask your admin for a higher limit · your Fable limit resets Dec 18 at 12pm (America/Toronto). Switch to another model",
            "2026-12-15 16:58:00 [warn] [CCD CycleHealth] local_bbb api_error (success): You've hit your 5-hour limit · resets 5pm (America/Toronto)",
            "2026-12-15 16:58:30 [warn] [CCD CycleHealth] local_ccc api_error (success): You've hit your 5-hour limit · resets 5pm (America/Toronto)",
            "2026-12-15 17:10:00 [info] [CCD CycleHealth] healthy cycle for local_ccc",
            "2026-12-15 17:11:00 [warn] [CCD CycleHealth] local_ddd api_error (error): Overloaded",
        ]
        let blocked = DesktopLog.limitBlocked(in: lines)
        XCTAssertEqual(blocked.map(\.id), ["local_aaa", "local_bbb"])
        XCTAssertTrue(DesktopLog.byModel(blocked[0].message, models: ["Fable"]))
        XCTAssertFalse(DesktopLog.byModel(blocked[1].message, models: ["Fable"]))
    }

    // MARK: which sessions change model

    func testModelIdsAndNames() {
        XCTAssertEqual(Models.id("Opus 5.5"), "claude-opus-5-5")
        XCTAssertEqual(Models.name("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(Models.name("claude-fable-5-2"), "Fable 5.2")
        XCTAssertEqual(Models.name("claude-fable-5"), "Fable 5")
        XCTAssertTrue(Models.limited("claude-fable-5-2", names: ["Fable"]))
        XCTAssertFalse(Models.limited("claude-opus-5-5", names: ["Fable"]))
        XCTAssertFalse(Models.limited(nil, names: ["Fable"]))
    }

    func testSessionsOnFableOrStoppedByItMoveToOpus() {
        let changes = Models.toOther([
            (id: "a", title: "A", model: "claude-fable-5-2", byModel: false),
            (id: "b", title: "B", model: "claude-opus-5-5", byModel: true),
            (id: "c", title: "C", model: "claude-sonnet-5-5", byModel: false),
            (id: "d", title: "D", model: "claude-sonnet-5-5", byModel: true),
        ], other: "claude-opus-5-5", names: ["Fable"])
        XCTAssertEqual(changes, [
            Relay.ModelSet(sessionId: "a", title: "A", model: "claude-opus-5-5", from: "claude-fable-5-2"),
            Relay.ModelSet(sessionId: "d", title: "D", model: "claude-opus-5-5", from: "claude-sonnet-5-5"),
        ])
    }

    func testOnlySessionsStillOnOpusGoBack() {
        let moved = ["a": "claude-fable-5-2", "b": "claude-fable-5-2", "c": "claude-fable-5"]
        // b was put on Fable by hand since; c is gone.
        let current: [String: String?] = ["a": "claude-opus-5-5", "b": "claude-fable-5-2"]
        XCTAssertEqual(Models.back(moved, current: current, titles: ["a": "A"], other: "claude-opus-5-5"),
                       [Relay.ModelSet(sessionId: "a", title: "A", model: "claude-fable-5-2", from: "claude-opus-5-5")])
    }

    func testTheContinueMessageSaysWhatChanged() {
        let item = Relay.Item(sessionId: "a", title: "A", cwd: "", reason: "limit", artifacts: [], message: "请继续。（接力编号 x）",
                              marker: "接力编号 x", transcript: nil, queued: nil)
        let plan = Relay.Plan(createdAt: "", from: "X", to: "Y", sessions: [item])
        let toOpus = Relay.with([Relay.ModelSet(sessionId: "a", title: "A", model: "claude-opus-5-5", from: "claude-fable-5-2")], plan, back: false)
        XCTAssertEqual(toOpus.sessions[0].modelNote, "所有 team 的 Fable 周额度都用完了，已把这个会话从 Fable 5.2 换成 Opus 5.5。")
        XCTAssertEqual(toOpus.sessions[0].needsModel, true)
        XCTAssertEqual(toOpus.models?.count, 1)
        let back = Relay.with([Relay.ModelSet(sessionId: "a", title: "A", model: "claude-fable-5-2", from: "claude-opus-5-5")], plan, back: true)
        XCTAssertEqual(back.sessions[0].modelNote, "这个 team 的 Fable 还有额度，已把这个会话从 Opus 5.5 换回 Fable 5.2。")
        XCTAssertNil(back.sessions[0].needsModel)
        // No change: nothing added.
        XCTAssertNil(Relay.with([], plan, back: false).models)
    }
}
