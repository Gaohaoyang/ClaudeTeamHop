import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

private func team(_ org: String, five: Double, fiveReset: Date?) -> OrgUsage {
    OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: fiveReset),
             sevenDay: UsageWindow(utilization: 20, resetsAt: nil), error: nil, fetchedAt: now, reset: nil,
             models: [ModelLimit(name: "Fable", utilization: 30, resetsAt: nil)])
}

private func filled(_ usages: [OrgUsage], samples: [UsageSample]) -> PanelModel {
    var snap = Snapshot(at: now, current: usages[0].orgUuid, usages: usages, missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
    snap.next = Config.defaults.policy.best(usages, current: usages[0].orgUuid, missing: [:])
    var st = PanelState()
    st.snap = snap
    st.samples = samples
    let m = PanelModel()
    PanelFill.fill(m, st, cfg: .defaults, now: now)
    return m
}

/// 12-21: for about 10 minutes after each 5-hour reset, and after each switch to a team whose
/// 5 hours had not started, the panel said 正在估算用量速度… and showed no timetable, 4 to 6
/// times a day: the speed was measured only on samples since the reset or switch. The pace the
/// user works at does not change there, so the one measured just before is used until the new
/// one is.
final class CarriedPaceTests: XCTestCase {
    /// 40 points an hour on "cur" until 4 minutes ago; its 5 hours reset 3 minutes ago.
    private let afterReset: [UsageSample] = [
        UsageSample(at: at(-34), org: "cur", five: 60, week: 20),
        UsageSample(at: at(-19), org: "cur", five: 70, week: 21),
        UsageSample(at: at(-4), org: "cur", five: 80, week: 22),
        UsageSample(at: at(-3), org: "cur", five: 1, week: 22),
    ]

    func testAfterAResetThePaceBeforeItCarriesOver() {
        XCTAssertNil(Race.rate(afterReset, org: "cur", now: now))
        let r = Race.carried(afterReset, org: "cur", now: now)
        XCTAssertEqual(r?.five ?? 0, 40, accuracy: 0.01)
        XCTAssertEqual(r?.week ?? 0, 4, accuracy: 0.01)
    }

    /// Just switched to "cur" from "old": no sample of "cur" yet, or one.
    func testAfterASwitchThePaceOnTheTeamLeftCarriesOver() {
        let s: [UsageSample] = [
            UsageSample(at: at(-32), org: "old", five: 70, week: 50),
            UsageSample(at: at(-2), org: "old", five: 90, week: 52),
        ]
        XCTAssertEqual(Race.carried(s, org: "cur", now: now)?.five ?? 0, 40, accuracy: 0.01)
        let one = s + [UsageSample(at: at(-1), org: "cur", five: 0, week: 10)]
        XCTAssertEqual(Race.carried(one, org: "cur", now: now)?.five ?? 0, 40, accuracy: 0.01)
    }

    /// A pace from more than an hour ago says little about now (the user may have stopped).
    func testAnOldPaceDoesNotCarryOver() {
        let s = afterReset.map { UsageSample(at: $0.at.addingTimeInterval(-2 * 3600), org: $0.org, five: $0.five, week: $0.week) }
        XCTAssertNil(Race.carried(s, org: "cur", now: now))
    }

    /// Once the new run has its 10 minutes it is the measured pace, and nothing is carried.
    func testNothingIsCarriedOnceThereIsAMeasuredPace() {
        let s = afterReset + [UsageSample(at: at(8), org: "cur", five: 5, week: 23)]
        XCTAssertNotNil(Race.rate(s, org: "cur", now: at(8)))
        XCTAssertNil(Race.carried(s, org: "cur", now: at(8)))
    }

    func testThePanelHasATimetableRightAfterAReset() {
        let m = filled([team("cur", five: 1, fiveReset: now.addingTimeInterval(5 * 3600 - 180)), team("b", five: 0, fiveReset: nil)],
                       samples: afterReset)
        XCTAssertNotEqual(m.headline, "正在估算用量速度…")
        XCTAssertFalse(m.steps.isEmpty)
        XCTAssertEqual(m.planNote, "按重置或切换前的速度估算：5 小时额度每小时用 40%")
    }

    /// 12-21 14:12: the window had run 12 minutes and was at 27%, far faster than the 22% an hour
    /// before the reset, but the readings did not span 10 minutes yet. The window's own average
    /// says more about now than the pace before it, so the carried pace only fills the minutes
    /// when there is neither.
    func testTheWindowsOwnAverageComesBeforeTheCarriedPace() {
        let m = filled([team("cur", five: 27, fiveReset: now.addingTimeInterval(5 * 3600 - 12 * 60)), team("b", five: 0, fiveReset: nil)],
                       samples: afterReset)
        XCTAssertEqual(m.planNote, "按这个 5 小时窗口的平均速度估算：每小时用 135%")
    }

    func testThePanelHasATimetableRightAfterASwitchToATeamNotStarted() {
        let s: [UsageSample] = [
            UsageSample(at: at(-32), org: "old", five: 70, week: 50),
            UsageSample(at: at(-2), org: "old", five: 90, week: 52),
        ]
        let m = filled([team("cur", five: 0, fiveReset: nil), team("old", five: 90, fiveReset: nil)], samples: s)
        XCTAssertNotEqual(m.headline, "正在估算用量速度…")
        XCTAssertFalse(m.steps.isEmpty)
    }
}
