import XCTest
@testable import ClaudeTeamHop

private let at = Date(timeIntervalSince1970: 1_800_000_000)

private func team(_ org: String, five: Double = 0, week: Double, fable: Double = 0) -> OrgUsage {
    OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: nil),
             sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: nil, fetchedAt: at,
             models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: nil)])
}

/// The teams are used evenly: the week comes before the connectors. With the connectors first,
/// nine switches in a row (12-21 to 12-29) went back and forth between the two teams that miss
/// the fewest, and the week of the others ran out unused.
final class EvenUseTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    func testATeamWithMuchMoreOfItsWeekLeftIsPickedDespiteItsConnectors() {
        let usages = [team("full", week: 35), team("bare", week: 0)]
        XCTAssertEqual(policy.best(usages, current: "cur", missing: ["bare": ["Drive", "Hex"]])?.orgUuid, "bare")
    }

    func testAmongTeamsUsedAboutAsMuchTheConnectorsDecide() {
        let missing = ["bare": ["Drive", "Hex"]]
        XCTAssertEqual(policy.best([team("full", week: 19), team("bare", week: 0)], current: "cur", missing: missing)?.orgUuid, "full")
        XCTAssertEqual(policy.best([team("full", week: 20), team("bare", week: 0)], current: "cur", missing: missing)?.orgUuid, "bare")
    }

    /// What is compared is the least used team that can be switched to, not one at its 5 hours.
    func testATeamThatCannotBeUsedNowDoesNotSetTheMark() {
        let usages = [team("busy", five: 90, week: 0), team("full", week: 30), team("bare", week: 25)]
        XCTAssertEqual(policy.best(usages, current: "cur", missing: ["bare": ["Hex"]])?.orgUuid, "full")
    }

    /// A model's own week counts, as it does for whether a team can be used at all.
    func testAModelsOwnWeekCounts() {
        let usages = [team("full", week: 5, fable: 60), team("bare", week: 10, fable: 10)]
        XCTAssertEqual(policy.best(usages, current: "cur", missing: ["bare": ["Hex"]])?.orgUuid, "bare")
        XCTAssertEqual(policy.bestShared(usages, current: "cur", missing: ["bare": ["Hex"]])?.orgUuid, "full", "without Fable")
    }

    /// Pages in use only settle it between teams that miss as many connectors.
    func testPagesDoNotOutweighTheWeek() {
        let usages = [team("full", week: 35), team("bare", week: 0)]
        XCTAssertEqual(policy.best(usages, current: "cur", missing: [:], pagesHere: ["full": 5])?.orgUuid, "bare")
    }

    func testTheRuleIsSaidWithTheOthers() {
        XCTAssertTrue(policy.summary.hasSuffix("先选周用量最少的，相差不到 20 个百分点时选缺 connector 最少的"), policy.summary)
    }

    /// Four teams over a day of steady work: the two that miss the most get their turn too.
    func testEveryTeamGetsATurn() {
        let usages = [team("a", week: 50), team("b", week: 40), team("c", week: 0), team("d", week: 0)]
        let f = Race.forecast(usages, current: "a", rate: (five: 20, week: 3), policy: policy,
                              missing: ["b": ["Drive"], "c": ["Drive", "Hex"], "d": ["Drive", "Hex", "Slack"]], now: at, horizon: 24 * 3600)
        XCTAssertTrue(Set(f.legs.map(\.org)).isSuperset(of: ["c", "d"]), "\(f.legs.map(\.org))")
    }
}
