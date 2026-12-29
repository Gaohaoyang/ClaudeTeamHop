import XCTest
@testable import ClaudeTeamHop

private let at = Date(timeIntervalSince1970: 1_800_000_000)

private func grant() -> ResetGrant {
    ResetGrant(id: "g", label: nil, resetsLeft: 1, endsAt: nil, clears: ["five_hour", "seven_day_overage_included"], givesBackWeekly: true)
}

private func team(_ org: String, five: Double, week: Double, fable: Double = 0, reset: Bool = false, usable: Bool = true,
                  givesBack: Double? = nil, error: String? = nil) -> OrgUsage {
    let g = grant()
    let offer = reset ? ResetOffer(grants: [g], usableId: usable ? g.id : nil, cooldownUntil: nil, weeklyGivenBack: givesBack) : nil
    return OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: nil),
                    sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: error, fetchedAt: at, reset: offer,
                    models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: nil)])
}

/// No team can be switched to as it is: the fallback is a team that can once its free reset is
/// used there, right after the switch.
final class ResetFallbackTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    /// 12-15 23:53: every other team was at its 5-hour limit or out of Fable for the week, and two
    /// of those at their limit still held a free reset.
    func testATeamAtItsLimitWithAFreeResetIsTheFallback() {
        let usages = [team("cur", five: 14, week: 3), team("e1", five: 0, week: 51, fable: 87),
                      team("e2", five: 100, week: 18, fable: 35, reset: true, givesBack: 18)]
        XCTAssertNil(policy.best(usages, current: "cur", missing: [:]))
        let fb = policy.resetFallback(usages, current: "cur", missing: [:])
        XCTAssertEqual(fb?.orgUuid, "e2")
        XCTAssertEqual(fb?.name, "Team e2")
        XCTAssertEqual(fb?.fiveHourAfter, 0)
        XCTAssertEqual(fb?.weeklyAfter, 0)
    }

    func testAResetThatCannotBeUsedNowIsNoFallback() {
        XCTAssertNil(policy.resetFallback([team("e2", five: 100, week: 18, reset: true, usable: false)], current: "cur", missing: [:]))
        XCTAssertNil(policy.resetFallback([team("e2", five: 100, week: 18)], current: "cur", missing: [:]))
    }

    /// Its own reset is what the threshold uses first anyway.
    func testTheCurrentTeamIsNotItsOwnFallback() {
        XCTAssertNil(policy.resetFallback([team("cur", five: 100, week: 18, reset: true)], current: "cur", missing: [:]))
    }

    /// The reset gives nothing back of a week that is 90% used.
    func testATeamTheResetWouldNotBringUnderTheTargetIsNoFallback() {
        XCTAssertNil(policy.resetFallback([team("e2", five: 100, week: 90, reset: true)], current: "cur", missing: [:]))
    }

    func testATeamWhoseUsageCannotBeReadIsNoFallback() {
        XCTAssertNil(policy.resetFallback([team("e2", five: 100, week: 18, reset: true, error: "HTTP 500")], current: "cur", missing: [:]))
    }

    /// As for a switch without a reset: the week first, the connectors among teams about even.
    func testMoreOfTheWeekLeftFirstThenFewerMissingConnectors() {
        let a = team("a", five: 100, week: 30, reset: true), b = team("b", five: 100, week: 10, reset: true)
        let c = team("c", five: 100, week: 25, reset: true)
        XCTAssertEqual(policy.resetFallback([a, b], current: "cur", missing: [:])?.orgUuid, "b")
        XCTAssertEqual(policy.resetFallback([a, b], current: "cur", missing: ["b": ["Hex"]])?.orgUuid, "b")
        XCTAssertEqual(policy.resetFallback([c, b], current: "cur", missing: ["b": ["Hex"]])?.orgUuid, "c")
    }

    func testTheThresholdLineSaysTheSwitchAndTheResetThere() {
        let fb = ResetFallback(orgUuid: "e2", name: "Team e2", grant: grant(), fiveHourAfter: 0, weeklyAfter: 0)
        XCTAssertEqual(Snapshot.atThreshold(team("cur", five: 14, week: 3), next: nil, fallback: fb, Config(teams: [])),
                       "切到 Team e2，切过去后马上用掉它的免费重置（预计重置后 5 小时 0%、周 0%）；Team cur 自己不用免费重置：这个 team 没有免费重置")
    }

    func testWithFreeResetsTurnedOffThereIsNoFallback() {
        var cfg = Config(teams: [])
        cfg.useFreeReset = false
        let fb = ResetFallback(orgUuid: "e2", name: "Team e2", grant: grant(), fiveHourAfter: 0, weeklyAfter: 0)
        XCTAssertEqual(Snapshot.atThreshold(team("cur", five: 14, week: 3), next: nil, fallback: fb, cfg), "没有符合条件的 team 可以切")
    }

    func testTheTeamListShowsTheFallbackAsTheNextPick() {
        let fb = ResetFallback(orgUuid: "e2", name: "Team e2", grant: grant(), fiveHourAfter: 0, weeklyAfter: 0)
        let snap = Snapshot(at: at, current: "cur", usages: [team("cur", five: 14, week: 3), team("e2", five: 100, week: 18, reset: true)],
                            missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil, resetFallback: fb)
        let text = snap.describe(Config(teams: []))
        XCTAssertTrue(text.contains("→ Team e2："), text)
        XCTAssertTrue(text.contains("下一个：没有直接能切的 team；备选：切到 Team e2，切过去后马上用掉它的免费重置（预计重置后 5 小时 0%、周 0%）"), text)
    }

    /// The reset there comes once Desktop is on the team, before the relay wakes the sessions:
    /// woken first, they would stop at the limit again.
    func testTheResetThereIsUsedOnlyOnceDesktopIsOnThatTeam() {
        var o = SwitchOptions(); o.resetThere = true
        XCTAssertTrue(Switcher.usesResetThere(o, desktopOk: true, desktopOn: "e2", target: "e2"))
        XCTAssertFalse(Switcher.usesResetThere(o, desktopOk: false, desktopOn: "e2", target: "e2"))
        XCTAssertFalse(Switcher.usesResetThere(o, desktopOk: true, desktopOn: "cur", target: "e2"))
        XCTAssertFalse(Switcher.usesResetThere(o, desktopOk: true, desktopOn: nil, target: nil))
        XCTAssertFalse(Switcher.usesResetThere(SwitchOptions(), desktopOk: true, desktopOn: "e2", target: "e2"))
    }
}
