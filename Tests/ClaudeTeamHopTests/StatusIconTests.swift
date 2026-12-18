import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func state(five: Double, week: Double, fable: Double = 0, error: String? = nil,
                   fiveReset: Date? = nil, weekReset: Date? = nil) -> PanelState {
    let usage = OrgUsage(orgUuid: "cur", name: "Team cur", fiveHour: UsageWindow(utilization: five, resetsAt: fiveReset),
                         sevenDay: UsageWindow(utilization: week, resetsAt: weekReset), error: error, fetchedAt: now,
                         models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: nil)])
    var st = PanelState()
    st.snap = Snapshot(at: now, current: "cur", usages: [usage], missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
    return st
}

/// The menu bar icon is a ring that fills as the current team is used: the same number the title
/// next to it gives, and the same way round as Claude's own usage page (percent used).
final class StatusIconTests: XCTestCase {
    func testTheRingShowsHowMuchOfTheFiveHoursIsUsed() {
        XCTAssertEqual(PanelFill.used(state(five: 62, week: 35)) ?? -1, 62, accuracy: 0.001)
    }

    func testTheRingShowsTheWeekWhenThatIsFuller() {
        XCTAssertEqual(PanelFill.used(state(five: 10, week: 80)) ?? -1, 80, accuracy: 0.001)
    }

    func testAModelsOwnWeekCountsAsTheWeek() {
        XCTAssertEqual(PanelFill.used(state(five: 10, week: 20, fable: 93)) ?? -1, 93, accuracy: 0.001)
    }

    /// 12-17: with Fable used up on the team in use, its sessions run on Opus 5.5 there, held by
    /// the 5 hours and the whole week alone; the ring said 100% (Fable's week) all the same.
    /// With no pace to go by it shows the fuller of the two against its threshold.
    func testOnceFableIsOutHereTheRingShowsTheSharedLimits() {
        XCTAssertEqual(PanelFill.used(state(five: 30, week: 66, fable: 100), now: now) ?? -1, 66, accuracy: 0.001)
        XCTAssertEqual(PanelFill.used(state(five: 80, week: 66, fable: 100), now: now) ?? -1, 80, accuracy: 0.001)
        XCTAssertTrue(PanelFill.title(state(five: 30, week: 66, fable: 100), cfg: Config.defaults, now: now).0.hasSuffix(" 66%"))
    }

    /// At the pace so far, the one of the two that gets to its switch threshold first.
    func testOnceFableIsOutHereTheRingShowsTheLimitThatComesFirst() {
        let hour: TimeInterval = 3600
        // 5 hours: 30% in the hour since the window started, so 90% two hours from now.
        // Week: 66% in six days, so 95% days from now; it resets in one and starts again.
        let st = state(five: 30, week: 66, fable: 100, fiveReset: now + 4 * hour, weekReset: now + 24 * hour)
        XCTAssertEqual(PanelFill.used(st, now: now) ?? -1, 30, accuracy: 0.001)
        // Week: 94.5% in six days, so 95% within the hour.
        let full = state(five: 30, week: 94.5, fable: 100, fiveReset: now + 4 * hour, weekReset: now + 24 * hour)
        XCTAssertEqual(PanelFill.used(full, now: now) ?? -1, 94.5, accuracy: 0.001)
    }

    func testOnceFableIsOutHereTheTooltipSaysWhatTheNumberIs() {
        let tip = PanelFill.title(state(five: 30, week: 66, fable: 100), cfg: Config.defaults, now: now).1
        XCTAssertEqual(tip, "Team cur 已用：5 小时 30%，本周 66%，Fable 本周 100%；Fable 在这里用完了，会话用 Opus 5.5，图标显示本周的用量")
    }

    func testTheRingNeverGoesOverFull() {
        XCTAssertEqual(PanelFill.used(state(five: 104, week: 20)) ?? -1, 100, accuracy: 0.001)
    }

    func testTheRingIsBlankWithoutUsage() {
        XCTAssertNil(PanelFill.used(PanelState()))
        XCTAssertNil(PanelFill.used(state(five: 10, week: 20, error: "读不到用量")))
    }

    func testTheRingIsBlankWhileSwitching() {
        var st = state(five: 62, week: 35)
        st.busy = true
        XCTAssertNil(PanelFill.used(st))
    }

    func testTheTitleGivesTheSameNumberAsTheRing() {
        let st = state(five: 10, week: 20, fable: 93)
        XCTAssertTrue(PanelFill.title(st, cfg: Config.defaults).0.hasSuffix(" 93%"))
    }

    func testTheTooltipSaysTheNumbersAreUsage() {
        let tip = PanelFill.title(state(five: 10, week: 20, fable: 93), cfg: Config.defaults).1
        XCTAssertEqual(tip, "Team cur 已用：5 小时 10%，本周 20%，Fable 本周 93%")
    }

    /// The panel says "已用" wherever it gives a percent, so that 100% cannot be read as "all left".
    func testThePanelSaysItsPercentsAreUsage() {
        let (st, cfg) = PanelDemo.state()
        let m = PanelModel()
        PanelFill.fill(m, st, cfg: cfg)
        let atlas = m.rows.first { $0.name == "Atlas Team" }
        XCTAssertEqual(atlas?.bars.map(\.used), [62, 35, 30])
        var fresh = st
        fresh.samples = []
        fresh.snap?.usages[0].fiveHour?.resetsAt = nil
        PanelFill.fill(m, fresh, cfg: cfg)
        XCTAssertEqual(m.subline, "Atlas Team 已用：5 小时 62% · 周 35% · Fable 周 30%")
    }

    /// The title next to the ring is plain text: an arrow for a switch that is due, no emoji.
    func testASwitchThatIsDueShowsAsAnArrowToTheTeam() {
        var (st, cfg) = PanelDemo.state()
        st.pending = PendingView(team: "Borealis Team", org: "demo-Borealis", fireAt: now, reason: "5 小时到 90%")
        XCTAssertEqual(PanelFill.title(st, cfg: cfg).0, " → Borealis")
        st.pending?.reset = true
        XCTAssertEqual(PanelFill.title(st, cfg: cfg).0, " ↻ 重置")
    }

    func testTheIconFollowsTheMenuBarColor() {
        XCTAssertTrue(StatusIcon.image(used: 38).isTemplate)
        XCTAssertTrue(StatusIcon.image(used: nil).isTemplate)
    }
}
