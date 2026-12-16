import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600

private func team(_ org: String, five: Double, week: Double = 0, fable: Double = 0,
                  fiveReset: Date? = nil, weekReset: Date? = nil, fableReset: Date? = nil, error: String? = nil) -> OrgUsage {
    OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: fiveReset),
             sevenDay: UsageWindow(utilization: week, resetsAt: weekReset), error: error, fetchedAt: now,
             models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: fableReset)])
}

private func snapshot(_ usages: [OrgUsage], current: String, next: String?) -> Snapshot {
    Snapshot(at: now, current: current, usages: usages, missing: [:], reconnect: [:], blocked: [:],
             next: usages.first { $0.orgUuid == next }, leaveReason: nil)
}

/// The panel shows the teams as a relay: the one Desktop is on runs, the pick for the next switch
/// takes the baton next, other teams that could be switched to wait, and the rest sit on the bench
/// until their limits reset.
final class RaceTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    // MARK: lineup

    func testEachTeamGetsItsPlaceInTheRelayInConfigOrder() {
        let usages = [team("cur", five: 3, week: 1), team("nxt", five: 1, week: 30, fable: 65),
                      team("ok", five: 0, week: 35), team("tired", five: 0, week: 51, fable: 87),
                      team("out", five: 0, week: 52, fable: 100)]
        let lineup = Race.lineup(snapshot(usages, current: "cur", next: "nxt"), policy: policy,
                                 order: ["tired", "cur", "nxt", "ok", "out"], now: now)
        XCTAssertEqual(lineup.map(\.orgUuid), ["tired", "cur", "nxt", "ok", "out"])
        XCTAssertEqual(lineup.map(\.role), [.bench, .running, .next, .ready, .bench])
    }

    /// Each team shows how much is used, as Claude's own usage page does: of the 5-hour window and
    /// of the tighter week (the whole week or a model's own).
    func testEachTeamShowsHowMuchOfEachWindowIsUsed() {
        let r = Race.lineup(snapshot([team("cur", five: 3, week: 1, fable: 65)], current: "cur", next: nil),
                            policy: policy, order: ["cur"], now: now)[0]
        XCTAssertEqual(r.fiveUsed, 3)
        XCTAssertEqual(r.weekUsed, 65)
    }

    func testUsageOverTheLimitShowsAsFull() {
        let r = Race.lineup(snapshot([team("cur", five: 104, week: 1)], current: "cur", next: nil),
                            policy: policy, order: ["cur"], now: now)[0]
        XCTAssertEqual(r.fiveUsed, 100)
    }

    func testTeamsMissingFromTheConfigOrderComeLast() {
        let lineup = Race.lineup(snapshot([team("a", five: 0), team("b", five: 0)], current: "a", next: nil),
                                 policy: policy, order: ["b"], now: now)
        XCTAssertEqual(lineup.map(\.orgUuid), ["b", "a"])
    }

    func testATeamWhoseUsageCannotBeReadSitsOnTheBenchWithTheReason() {
        let r = Race.lineup(snapshot([team("cur", five: 0), team("x", five: 0, error: "HTTP 500")], current: "cur", next: nil),
                            policy: policy, order: ["cur", "x"], now: now)[1]
        XCTAssertEqual(r.role, .bench)
        XCTAssertEqual(r.why, "读不到用量")
        XCTAssertNil(r.back)
    }

    // MARK: back on the team

    /// A bench team can be switched to again once every limit that holds it has reset.
    func testABenchTeamIsBackWhenItsFableWeekResets() {
        let back = now.addingTimeInterval(30 * hour)
        let r = Race.lineup(snapshot([team("cur", five: 0), team("t", five: 0, week: 51, fable: 87, fableReset: back)],
                                     current: "cur", next: nil), policy: policy, order: ["cur", "t"], now: now)[1]
        XCTAssertEqual(r.back, back)
        XCTAssertEqual(r.why, "Fable 周 87%")
    }

    func testABenchTeamHeldByTwoLimitsIsBackWhenTheLaterOneResets() {
        let five = now.addingTimeInterval(2 * hour), week = now.addingTimeInterval(50 * hour)
        let u = team("t", five: 95, week: 90, fiveReset: five, weekReset: week)
        XCTAssertEqual(Race.backAt(u, policy: policy), week)
        XCTAssertEqual(Race.holding(u, policy: policy), "5 小时 95%、周 90%")
    }

    func testNoTimeIsGivenWhenALimitThatHoldsTheTeamHasNoResetTime() {
        XCTAssertNil(Race.backAt(team("t", five: 95, week: 90, fiveReset: now), policy: policy))
    }

    // MARK: time left

    func testTimeLeftReadsInDaysHoursOrMinutes() {
        XCTAssertEqual(Race.until(2 * 86400 + 1 * 3600 + 59), "2 天 1 小时")
        XCTAssertEqual(Race.until(3 * 86400 + 20), "3 天")
        XCTAssertEqual(Race.until(3 * 3600 + 57 * 60 + 30), "3 小时 57 分")
        XCTAssertEqual(Race.until(5 * 3600), "5 小时")
        XCTAssertEqual(Race.until(29 * 60 + 59), "29 分")
        XCTAssertEqual(Race.until(30), "不到 1 分")
        XCTAssertEqual(Race.until(-10), "不到 1 分")
    }

    // MARK: burn rate

    func testTheRateIsMeasuredOverTheSamplesOfTheCurrentTeamSinceItsLastReset() {
        let s: [UsageSample] = [
            UsageSample(at: now.addingTimeInterval(-50 * 60), org: "cur", five: 80, week: 10),
            UsageSample(at: now.addingTimeInterval(-40 * 60), org: "cur", five: 2, week: 10),   // its 5 hours reset
            UsageSample(at: now.addingTimeInterval(-10 * 60), org: "cur", five: 17, week: 11),
        ]
        let r = Race.rate(s, org: "cur", now: now)
        XCTAssertEqual(r?.five ?? 0, 30, accuracy: 0.01)   // 15 points in half an hour
        XCTAssertEqual(r?.week ?? 0, 2, accuracy: 0.01)
    }

    func testOnlyTheLatestRunOnTheTeamCounts() {
        let s: [UsageSample] = [
            UsageSample(at: now.addingTimeInterval(-50 * 60), org: "cur", five: 10, week: 1),
            UsageSample(at: now.addingTimeInterval(-30 * 60), org: "other", five: 50, week: 1),
            UsageSample(at: now.addingTimeInterval(-20 * 60), org: "cur", five: 40, week: 1),
            UsageSample(at: now, org: "cur", five: 50, week: 1),
        ]
        XCTAssertEqual(Race.rate(s, org: "cur", now: now)?.five ?? 0, 30, accuracy: 0.01)
    }

    func testNoRateFromLessThanTenMinutesOfSamples() {
        let s: [UsageSample] = [UsageSample(at: now.addingTimeInterval(-5 * 60), org: "cur", five: 10, week: 1),
                                UsageSample(at: now, org: "cur", five: 12, week: 1)]
        XCTAssertNil(Race.rate(s, org: "cur", now: now))
    }

    // MARK: forecast

    /// Ext3 at 60% burning 30 points an hour hands over at 90% in an hour; the next team starts
    /// from 0% and reaches 90% three hours later.
    func testTheBatonIsHandedOnWhenEachTeamReachesTheThreshold() {
        let usages = [team("cur", five: 60), team("b", five: 0, week: 40), team("c", five: 0, week: 20)]
        let f = Race.forecast(usages, current: "cur", rate: (five: 30, week: 0), policy: policy, missing: [:], now: now, horizon: 5 * hour)
        XCTAssertEqual(f.legs.map(\.org), ["cur", "c", "b"])
        XCTAssertEqual(f.legs[0].end.timeIntervalSince(now), 1 * hour, accuracy: 60)
        XCTAssertEqual(f.legs[1].end.timeIntervalSince(now), 4 * hour, accuracy: 120)
        XCTAssertEqual(f.legs[2].end.timeIntervalSince(now), 5 * hour, accuracy: 60)   // cut at the horizon
        XCTAssertNil(f.runsOutAt)
    }

    func testTheForecastSaysWhenNoTeamIsLeftToTakeTheBaton() {
        let usages = [team("cur", five: 60), team("b", five: 80)]
        let f = Race.forecast(usages, current: "cur", rate: (five: 30, week: 0), policy: policy, missing: [:], now: now)
        XCTAssertEqual(f.legs.map(\.org), ["cur"])
        XCTAssertEqual(f.runsOutAt?.timeIntervalSince(now) ?? 0, 1 * hour, accuracy: 60)
    }

    /// A team whose 5-hour window resets while others run joins the queue again.
    func testATeamWhose5HoursResetRunsAgain() {
        let usages = [team("cur", five: 60, fiveReset: now.addingTimeInterval(1.5 * hour)), team("b", five: 0)]
        let f = Race.forecast(usages, current: "cur", rate: (five: 30, week: 0), policy: policy, missing: [:], now: now, horizon: 6 * hour)
        XCTAssertEqual(f.legs.map(\.org), ["cur", "b", "cur"])
    }

    func testFewerMissingConnectorsGetTheBatonFirst() {
        let usages = [team("cur", five: 60), team("b", five: 0, week: 10), team("c", five: 0, week: 40)]
        let f = Race.forecast(usages, current: "cur", rate: (five: 30, week: 0), policy: policy, missing: ["b": ["Hex"]], now: now, horizon: 2 * hour)
        XCTAssertEqual(f.legs.map(\.org), ["cur", "c"])
    }

    func testTheWeekRunningOutAlsoEndsALeg() {
        let usages = [team("cur", five: 0, week: 93), team("b", five: 0)]
        let f = Race.forecast(usages, current: "cur", rate: (five: 1, week: 1), policy: policy, missing: [:], now: now, horizon: 4 * hour)
        XCTAssertEqual(f.legs.first?.end.timeIntervalSince(now) ?? 0, 2 * hour, accuracy: 60)
    }

    func testEachLegSaysWhichLimitEndsIt() {
        let f = Race.forecast([team("cur", five: 60), team("b", five: 0, week: 80)], current: "cur", rate: (five: 30, week: 10),
                              policy: policy, missing: [:], now: now, horizon: 6 * hour)
        XCTAssertEqual(f.legs.map(\.why), ["5 小时到 90%", "周到 95%"])
    }

    func testALegCutByTheHorizonHasNoReason() {
        let f = Race.forecast([team("cur", five: 0)], current: "cur", rate: (five: 1, week: 0), policy: policy, missing: [:], now: now, horizon: hour)
        XCTAssertNil(f.legs.last?.why)
    }

    // MARK: rate before there are samples

    /// Until enough samples are in, the rate is the average since each window started.
    func testTheRateFallsBackToTheAverageSinceEachWindowStarted() {
        // The 5 hours started 2 hours ago (they reset in 3) and are 40% used; the week started
        // 2 days ago and is 24% used.
        let u = team("cur", five: 40, week: 24, fiveReset: now.addingTimeInterval(3 * hour), weekReset: now.addingTimeInterval(5 * 24 * hour))
        let r = Race.windowRate(u, now: now)
        XCTAssertEqual(r?.five ?? 0, 20, accuracy: 0.01)
        XCTAssertEqual(r?.week ?? 0, 0.5, accuracy: 0.01)
    }

    /// The week that decides is the tighter one: Fable's own when it is used more.
    func testTheWindowRateFollowsTheTighterWeek() {
        let u = team("cur", five: 40, week: 10, fable: 48, fiveReset: now.addingTimeInterval(3 * hour),
                     weekReset: now.addingTimeInterval(6 * 24 * hour), fableReset: now.addingTimeInterval(3 * 24 * hour))
        XCTAssertEqual(Race.windowRate(u, now: now)?.week ?? 0, 0.5, accuracy: 0.01)   // 48% over 4 days
    }

    func testNoWindowRateInTheFirstTenMinutesOfA5HourWindow() {
        XCTAssertNil(Race.windowRate(team("cur", five: 3, fiveReset: now.addingTimeInterval(5 * hour - 300)), now: now))
    }

    // MARK: samples kept

    func testSamplesOlderThanThreeHoursAreDropped() {
        let s = [UsageSample(at: now.addingTimeInterval(-4 * hour), org: "a", five: 1, week: 1),
                 UsageSample(at: now.addingTimeInterval(-hour), org: "a", five: 2, week: 1)]
        XCTAssertEqual(Race.keep(s, now: now).map(\.five), [2])
    }

    // MARK: clock

    func testClockTimesSayTodayTomorrowOrTheDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Toronto")!
        let base = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10, minute: 30))!
        func at(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
        XCTAssertEqual(Race.clock(at(16, 14, 5), now: base, calendar: cal), "今天 14:05")
        XCTAssertEqual(Race.clock(at(17, 2, 10), now: base, calendar: cal), "明天 02:10")
        XCTAssertEqual(Race.clock(at(19, 9, 0), now: base, calendar: cal), "12月19日 09:00")
    }
}
