import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func usage(_ org: String, five: Double, week: Double = 20, at: TimeInterval = 0, error: String? = nil) -> OrgUsage {
    OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: nil),
             sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: error, fetchedAt: now.addingTimeInterval(at))
}

/// A reading of one team that is newer than the snapshot's goes into the snapshot at once. After
/// a free reset the menu bar went on showing the usage from before the reset (96%) until the next
/// full refresh of every team was back, which takes from a few seconds to most of a minute.
final class FreshReadingTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    private func snapshot(_ usages: [OrgUsage], leave: String? = nil) -> Snapshot {
        Snapshot(at: now, current: "cur", usages: usages, missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: leave)
    }

    func testTheReadingAfterAResetShowsInTheMenuBarAtOnce() {
        var snap = snapshot([usage("cur", five: 96), usage("b", five: 3)], leave: "5 小时用量 96%")
        snap.adopt(usage("cur", five: 0, week: 0, at: 60), policy: policy)
        XCTAssertEqual(snap.currentUsage?.fiveHour?.utilization, 0)
        XCTAssertNil(snap.leaveReason)
        var st = PanelState()
        st.snap = snap
        XCTAssertEqual(PanelFill.title(st, cfg: .defaults).0, " TC 0%")
        XCTAssertEqual(PanelFill.used(st), 0)
    }

    /// A refresh that was already under way when the reset happened comes back with the usage
    /// from before it: the newer reading stays.
    func testAnOlderReadingDoesNotReplaceANewerOne() {
        var snap = snapshot([usage("cur", five: 0, at: 60)])
        snap.adopt(usage("cur", five: 96, at: 0), policy: policy)
        XCTAssertEqual(snap.currentUsage?.fiveHour?.utilization, 0)
    }

    func testAReadingThatFailedIsNotTaken() {
        var snap = snapshot([usage("cur", five: 96)], leave: "5 小时用量 96%")
        snap.adopt(usage("cur", five: 0, at: 60, error: "HTTP 500"), policy: policy)
        XCTAssertEqual(snap.currentUsage?.fiveHour?.utilization, 96)
        XCTAssertEqual(snap.leaveReason, "5 小时用量 96%")
    }

    /// Whether to leave is judged on the team Desktop is on: a newer reading of another team
    /// changes that team's numbers and nothing else.
    func testANewerReadingOfAnotherTeamLeavesTheVerdictAlone() {
        var snap = snapshot([usage("cur", five: 96), usage("b", five: 3)], leave: "5 小时用量 96%")
        snap.adopt(usage("b", five: 40, at: 60), policy: policy)
        XCTAssertEqual(snap.usages[1].fiveHour?.utilization, 40)
        XCTAssertEqual(snap.leaveReason, "5 小时用量 96%")
    }

    func testAReadingStillOverTheThresholdKeepsTheVerdict() {
        var snap = snapshot([usage("cur", five: 96)], leave: "5 小时用量 96%")
        snap.adopt(usage("cur", five: 93, at: 60), policy: policy)
        XCTAssertEqual(snap.leaveReason, "5 小时用量 93%")
    }
}
