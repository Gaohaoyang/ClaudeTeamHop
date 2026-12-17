import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600

private func team(_ org: String, five: Double, week: Double, fable: Double? = nil,
                  fiveReset: Date? = nil, weekReset: Date? = nil, fableReset: Date? = nil, error: String? = nil) -> OrgUsage {
    OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: fiveReset),
             sevenDay: UsageWindow(utilization: week, resetsAt: weekReset), error: error, fetchedAt: now,
             models: fable.map { [ModelLimit(name: "Fable", utilization: $0, resetsAt: fableReset)] })
}

private func rows(_ usages: [OrgUsage]) -> [PanelRow] {
    var st = PanelState()
    st.snap = Snapshot(at: now, current: usages[0].orgUuid, usages: usages, missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
    let m = PanelModel()
    PanelFill.fill(m, st, cfg: .defaults, now: now)
    return m.rows
}

/// Each team in the list shows every limit it has as a bar of its own (its 5 hours, its week,
/// and the week of a model that has one: Fable), with the time that limit resets beside it.
/// The week bar used to show the fuller of the week and Fable's week, and no reset time showed.
final class LimitBarsTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)
    let fiveAt = now.addingTimeInterval(2 * hour), weekAt = now.addingTimeInterval(100 * hour), fableAt = now.addingTimeInterval(76 * hour)

    // MARK: what a team's row is given

    func testTheWeekAndAModelsWeekAreToldApart() {
        let snap = Snapshot(at: now, current: "cur", usages: [team("cur", five: 3, week: 1, fable: 65, fiveReset: fiveAt, weekReset: weekAt, fableReset: fableAt)],
                            missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
        let r = Race.lineup(snap, policy: policy, order: ["cur"], now: now)[0]
        XCTAssertEqual(r.fiveUsed, 3)
        XCTAssertEqual(r.weekUsed, 1)
        XCTAssertEqual(r.models, [ModelLimit(name: "Fable", utilization: 65, resetsAt: fableAt)])
        XCTAssertEqual(r.fiveResetsAt, fiveAt)
        XCTAssertEqual(r.weekResetsAt, weekAt)
    }

    func testAModelOverItsLimitShowsAsFull() {
        let snap = Snapshot(at: now, current: "cur", usages: [team("cur", five: 3, week: 1, fable: 104)],
                            missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
        XCTAssertEqual(Race.lineup(snap, policy: policy, order: ["cur"], now: now)[0].models.map(\.utilization), [100])
    }

    // MARK: the bars

    func testEachTeamHasABarForItsFiveHoursItsWeekAndItsModelsWeek() {
        let bars = rows([team("cur", five: 62, week: 35, fable: 30)])[0].bars
        XCTAssertEqual(bars.map(\.label), ["5 小时", "周", "Fable"])
        XCTAssertEqual(bars.map(\.used), [62, 35, 30])
    }

    func testATeamWithNoModelLimitHasTwoBars() {
        XCTAssertEqual(rows([team("cur", five: 62, week: 35)])[0].bars.map(\.label), ["5 小时", "周"])
    }

    func testEachBarSaysWhenItsLimitResets() {
        let bars = rows([team("cur", five: 62, week: 35, fable: 30, fiveReset: fiveAt, weekReset: weekAt, fableReset: fableAt)])[0].bars
        XCTAssertEqual(bars.map(\.resets), [fiveAt, weekAt, fableAt].map { Race.resetTime($0, now: now) })
    }

    /// claude.ai gives no reset time for a 5-hour window nothing has been used of: the window
    /// starts with the first use.
    func testAFiveHourWindowThatHasNotStartedSaysSo() {
        let bar = rows([team("cur", five: 0, week: 35, fable: 30)])[0].bars[0]
        XCTAssertEqual(bar.resets, "未开始")
        XCTAssertEqual(bar.help, "5 小时额度已用 0%；这个 5 小时窗口还没开始，用的时候才开始计时")
    }

    func testAResetTimeThatIsNotKnownIsLeftOut() {
        let bars = rows([team("cur", five: 40, week: 35, fable: 30)])[0].bars
        XCTAssertEqual(bars.map(\.resets), ["", "", ""])
        XCTAssertEqual(bars[1].help, "周额度已用 35%")
    }

    func testATeamWhoseUsageCannotBeReadHasEmptyBars() {
        let bars = rows([team("cur", five: 10, week: 10), team("b", five: 0, week: 0, fable: 0, error: "HTTP 500")])[1].bars
        XCTAssertEqual(bars.map(\.label), ["5 小时", "周"])
        XCTAssertEqual(bars.map(\.used), [nil, nil])
        XCTAssertEqual(bars.map(\.resets), ["", ""])
        XCTAssertEqual(bars.map(\.help), ["5 小时用量未知", "周用量未知"])
    }

    /// Pointing at a bar gives the day as well and how long it is until then.
    func testPointingAtABarGivesTheDayAndHowLongUntilTheReset() {
        let bars = rows([team("cur", five: 62, week: 35, fable: 30, fiveReset: fiveAt, weekReset: weekAt, fableReset: fableAt)])[0].bars
        XCTAssertEqual(bars[0].help, "5 小时额度已用 62%，\(Race.clock(fiveAt, now: now)) 重置（还有 2 小时）")
        XCTAssertEqual(bars[1].help, "周额度已用 35%，\(Race.clock(weekAt, now: now)) 重置（还有 4 天 4 小时）")
        XCTAssertEqual(bars[2].help, "Fable 周额度已用 30%，\(Race.clock(fableAt, now: now)) 重置（还有 3 天 4 小时）")
    }

    /// With nothing coming, the header says how much of the team in use is used: its model's
    /// week too, which is often the fullest of the three.
    func testTheHeaderGivesTheModelsWeekToo() {
        var st = PanelState()
        st.snap = Snapshot(at: now, current: "cur", usages: [team("cur", five: 10, week: 20, fable: 93)], missing: [:], reconnect: [:], blocked: [:],
                           next: nil, leaveReason: nil)
        let m = PanelModel()
        PanelFill.fill(m, st, cfg: .defaults, now: now)
        XCTAssertEqual(m.subline, "Team cur 已用：5 小时 10% · 周 20% · Fable 周 93%")
    }

    // MARK: the time of a reset

    func testAResetTimeNamesItsDayWhenItIsNotToday() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Toronto")!
        func at(_ day: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
        let base = at(16, 10, 0)   // a Wednesday
        XCTAssertEqual(Race.resetTime(at(16, 14, 5), now: base, calendar: cal), "14:05")
        XCTAssertEqual(Race.resetTime(at(17, 2, 10), now: base, calendar: cal), "明天 02:10")
        XCTAssertEqual(Race.resetTime(at(18, 12, 0), now: base, calendar: cal), "周五 12:00")
        XCTAssertEqual(Race.resetTime(at(20, 19, 0), now: base, calendar: cal), "周日 19:00")
        XCTAssertEqual(Race.resetTime(at(22, 7, 0), now: base, calendar: cal), "周二 07:00")
    }

    /// A week from now the weekday alone would read as today.
    func testAResetAWeekAwayIsGivenByItsDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Toronto")!
        func at(_ day: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h))! }
        XCTAssertEqual(Race.resetTime(at(23, 9), now: at(16, 10), calendar: cal), "12月23日 09:00")
    }

    /// A reading from before the limit reset: its time has passed.
    func testAResetTimeThatHasPassedSaysSo() {
        XCTAssertEqual(Race.resetTime(now.addingTimeInterval(-60), now: now), "已重置")
    }
}
