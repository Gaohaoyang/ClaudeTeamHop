import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func state(five: Double, week: Double, fable: Double = 0, error: String? = nil) -> PanelState {
    let usage = OrgUsage(orgUuid: "cur", name: "Team cur", fiveHour: UsageWindow(utilization: five, resetsAt: nil),
                         sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: error, fetchedAt: now,
                         models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: nil)])
    var st = PanelState()
    st.snap = Snapshot(at: now, current: "cur", usages: [usage], missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
    return st
}

/// The menu bar icon is a ring that shows how much of the current team is left: the same number
/// the title next to it gives.
final class StatusIconTests: XCTestCase {
    func testTheRingShowsWhatIsLeftOfTheFiveHours() {
        XCTAssertEqual(PanelFill.left(state(five: 62, week: 35)) ?? -1, 38, accuracy: 0.001)
    }

    func testTheRingShowsTheWeekWhenThatIsTighter() {
        XCTAssertEqual(PanelFill.left(state(five: 10, week: 80)) ?? -1, 20, accuracy: 0.001)
    }

    func testAModelsOwnWeekCountsAsTheWeek() {
        XCTAssertEqual(PanelFill.left(state(five: 10, week: 20, fable: 93)) ?? -1, 7, accuracy: 0.001)
    }

    func testTheRingNeverGoesBelowEmpty() {
        XCTAssertEqual(PanelFill.left(state(five: 104, week: 20)) ?? -1, 0, accuracy: 0.001)
    }

    func testTheRingIsBlankWithoutUsage() {
        XCTAssertNil(PanelFill.left(PanelState()))
        XCTAssertNil(PanelFill.left(state(five: 10, week: 20, error: "读不到用量")))
    }

    func testTheRingIsBlankWhileSwitching() {
        var st = state(five: 62, week: 35)
        st.busy = true
        XCTAssertNil(PanelFill.left(st))
    }

    func testTheTitleGivesTheSameNumberAsTheRing() {
        let st = state(five: 10, week: 20, fable: 93)
        XCTAssertTrue(PanelFill.title(st, cfg: Config.defaults).0.hasSuffix(" 7%"))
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
        XCTAssertTrue(StatusIcon.image(left: 38).isTemplate)
        XCTAssertTrue(StatusIcon.image(left: nil).isTemplate)
    }
}
