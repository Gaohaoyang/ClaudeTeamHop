import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600

private func team(_ org: String, five: Double, week: Double = 0, fiveReset: Date? = nil, reset: Bool = false) -> OrgUsage {
    let offer = reset ? ResetOffer(grants: [ResetGrant(id: "g", label: nil, resetsLeft: 1, endsAt: nil, clears: ["five_hour"],
                                                       givesBackWeekly: false)], usableId: "g", cooldownUntil: nil, weeklyGivenBack: nil) : nil
    return OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: fiveReset),
                    sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: nil, fetchedAt: now, reset: offer,
                    models: [ModelLimit(name: "Fable", utilization: 0, resetsAt: nil)])
}

/// The first team is the one in use, burning `rate` points of its 5 hours an hour.
private func state(_ usages: [OrgUsage], rate: Double = 30, cfg: Config = .defaults) -> PanelState {
    let cur = usages[0]
    var snap = Snapshot(at: now, current: cur.orgUuid, usages: usages, missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
    snap.next = cfg.policy.best(usages, current: cur.orgUuid, missing: [:])
    var st = PanelState()
    st.snap = snap
    let five = cur.fiveHour?.utilization ?? 0
    st.samples = [-60.0, -30, 0].map {
        UsageSample(at: now.addingTimeInterval($0 * 60), org: cur.orgUuid, five: five + rate * $0 / 60, week: cur.weeklyPeak)
    }
    return st
}

private func filled(_ st: PanelState, cfg: Config = .defaults) -> PanelModel {
    let m = PanelModel()
    PanelFill.fill(m, st, cfg: cfg, now: now)
    return m
}

/// The panel says what is going to happen as a timetable: one line per change, with its time,
/// in the order they come. (It used to be a strip cut into unlabeled stretches.)
final class TimetableTests: XCTestCase {
    func testTheTimetableStartsWithTheTeamInUse() {
        let m = filled(state([team("cur", five: 60), team("b", five: 0)]))
        XCTAssertEqual(m.steps.first, PlanStep(id: 0, kind: .now, time: "现在", text: "在用 Team cur", away: "", why: ""))
    }

    func testASwitchIsALineWithItsTimeAndHowFarOffItIs() {
        let m = filled(state([team("cur", five: 60), team("b", five: 0)]))
        XCTAssertEqual(m.steps.dropFirst().first,
                       PlanStep(id: 1, kind: .change, time: Race.time(now.addingTimeInterval(hour), now: now), text: "切到 Team b",
                                away: "1 小时后", why: "Team cur 5 小时到 90%"))
    }

    func testTheTimetableSaysWhatSpeedItGoesBy() {
        let m = filled(state([team("cur", five: 60), team("b", five: 0)]))
        XCTAssertEqual(m.planNote, "按最近的速度估算：5 小时额度每小时用 30%")
    }

    /// The team's free reset comes before a switch, so the first line is the reset, and the
    /// headline says so instead of promising a switch.
    func testAFreeResetIsALineThatSaysTheTeamStays() {
        let m = filled(state([team("cur", five: 60, reset: true), team("b", five: 0)]))
        XCTAssertEqual(m.steps.map(\.kind).prefix(3), [.now, .reset, .change])
        XCTAssertEqual(m.steps[1].text, "用免费重置，继续用 Team cur")
        XCTAssertEqual(m.steps[2].text, "切到 Team b")
        XCTAssertEqual(m.steps[2].away, "4 小时后")
        XCTAssertEqual(m.headline, "预计 1 小时后用免费重置")
        XCTAssertEqual(m.subline, "TC 5 小时到 90% 时先重置，不切 team")
    }

    func testASwitchThatUsesTheOtherTeamsResetSaysSo() {
        let m = filled(state([team("cur", five: 60), team("b", five: 80, reset: true)]))
        XCTAssertEqual(m.steps[1].text, "切到 Team b，并用它的免费重置")
    }

    /// Up to seven changes are listed (it used to be three); the rest are counted.
    func testTheTimetableShowsSevenChangesAndCountsTheRest() {
        // Their 5 hours do not come back within the day, so each is used once.
        let later = now.addingTimeInterval(30 * hour)
        let teams = [team("cur", five: 60, week: 60)] + (1...10).map { team("t\($0)", five: 0, week: Double($0) * 5, fiveReset: later) }
        let m = filled(state(teams, rate: 90))
        XCTAssertEqual(m.steps.count, 8)
        XCTAssertEqual(m.steps.dropFirst().map(\.text), (1...7).map { "切到 Team t\($0)" })
        XCTAssertTrue(m.planEnd.hasPrefix("之后还会再切换 "), m.planEnd)
    }

    /// A stretch with no team to switch to beyond the listed changes is said in the last line,
    /// with its start and end, and marked: it is the one thing the user may have to act on.
    func testAGapAfterTheListedChangesIsMarked() {
        // Each team's 5 hours last an hour at this pace and do not come back within the day;
        // "cur" is back at 12:00.
        let later = now.addingTimeInterval(30 * hour)
        let teams = [team("cur", five: 60, week: 60, fiveReset: now.addingTimeInterval(12 * hour))]
            + (1...9).map { team("t\($0)", five: 0, week: Double($0) * 5, fiveReset: later) }
        let m = filled(state(teams, rate: 90))
        let from = Race.time(now.addingTimeInterval(9 * hour + 20 * 60), now: now)
        let to = Race.time(now.addingTimeInterval(12 * hour), now: now)
        XCTAssertEqual(m.steps.count, 8)
        XCTAssertEqual(m.planEnd, "之后还会再切换 3 次；\(from)–\(to) 没有可切换的 team")
        XCTAssertTrue(m.planEndAlert)
        let fine = filled(state([team("cur", five: 60), team("b", five: 0)], rate: 12))
        XCTAssertFalse(fine.planEndAlert)
    }

    /// With no team to switch to, the line says so, and the next line says when it goes on.
    func testAGapIsALineAndSoIsTheEndOfIt() {
        let m = filled(state([team("cur", five: 60), team("b", five: 80, fiveReset: now.addingTimeInterval(2 * hour))]))
        XCTAssertEqual(m.steps[1].kind, .alert)
        XCTAssertEqual(m.steps[1].text, "没有可切换的 team，要等额度恢复")
        XCTAssertEqual(m.steps[1].away, "1 小时后")
        XCTAssertEqual(m.steps[2].text, "切到 Team b")
        XCTAssertEqual(m.steps[2].away, "2 小时后")
        XCTAssertEqual(m.steps[2].why, "Team b 的额度恢复")
        XCTAssertEqual(m.headline, "预计 1 小时后没有可切换的 team")
        XCTAssertEqual(m.subline, "TC 5 小时到 90% 时要等额度恢复，预计 \(Race.time(now.addingTimeInterval(2 * hour), now: now)) 有 team 可用")
        XCTAssertEqual(m.rows[1].role, .next)
    }

    func testATeamThatGoesOnAfterItsOwnResetIsALine() {
        let m = filled(state([team("cur", five: 60, fiveReset: now.addingTimeInterval(1.5 * hour)), team("b", five: 80)]))
        XCTAssertEqual(m.steps[2].kind, .reset)
        XCTAssertEqual(m.steps[2].text, "Team cur 的额度恢复，继续用")
    }

    func testWithNothingElseComingTheTimetableSaysTheQuotaLasts() {
        let m = filled(state([team("cur", five: 10), team("b", five: 0)], rate: 0))
        XCTAssertEqual(m.steps.count, 1)
        XCTAssertEqual(m.planEnd, "到 \(Race.time(now.addingTimeInterval(24 * hour), now: now)) 都不用切换")
        XCTAssertEqual(m.planNote, "最近没有用量")
        // The headline's second line does not repeat the speed: it gives the team's usage.
        XCTAssertEqual(m.headline, "预计 24 小时内不用切换")
        XCTAssertEqual(m.subline, "Team cur 已用：5 小时 10% · 周 0% · Fable 周 0%")
    }

    func testAfterTheLastChangeTheTimetableSaysTheQuotaLasts() {
        let m = filled(state([team("cur", five: 60), team("b", five: 0)], rate: 1))
        XCTAssertEqual(m.steps.map(\.kind), [.now])
        // 12 points an hour fill only 60% of a 5-hour window, so a fresh team lasts.
        let fast = filled(state([team("cur", five: 60), team("b", five: 0)], rate: 12))
        XCTAssertEqual(fast.steps.map(\.text), ["在用 Team cur", "切到 Team b"])
        XCTAssertEqual(fast.planEnd, "之后到 \(Race.time(now.addingTimeInterval(24 * hour), now: now)) 额度都够用")
    }

    /// Nothing switches by itself with automatic switching off: the timetable stops at the
    /// threshold and says so.
    func testWithAutomaticSwitchingOffTheTimetableStopsAtTheThreshold() {
        var cfg = Config.defaults
        cfg.autoSwitch = false
        let m = filled(state([team("cur", five: 60), team("b", five: 0)], cfg: cfg), cfg: cfg)
        XCTAssertEqual(m.steps.count, 2)
        XCTAssertEqual(m.steps[1].kind, .alert)
        XCTAssertEqual(m.steps[1].text, "5 小时到 90%，自动切换已关，不会自动切")
        XCTAssertEqual(m.headline, "预计 1 小时后到切换阈值")
    }

    func testWithoutASpeedThereIsNoTimetable() {
        var st = state([team("cur", five: 60), team("b", five: 0)])
        st.samples = []
        let m = filled(st)
        XCTAssertEqual(m.steps, [])
        XCTAssertEqual(m.planNote, "还没有足够的用量数据，过几分钟就能估出来")
    }

    // MARK: the team list agrees with the timetable

    /// The team marked 下一个 is the one the timetable switches to, which need not be the one that
    /// would be picked right now: here "later" is over its 5 hours now, is back in half an hour,
    /// and has more of its week left than "b" when the switch comes.
    func testTheNextTeamInTheListIsTheOneTheTimetableSwitchesTo() {
        let later = team("later", five: 95, week: 5, fiveReset: now.addingTimeInterval(0.5 * hour))
        let m = filled(state([team("cur", five: 60), team("b", five: 0, week: 40), later]))
        XCTAssertEqual(m.steps[1].text, "切到 Team later")
        XCTAssertEqual(m.rows.map(\.role), [.running, .ready, .next])
        XCTAssertEqual(m.rows[2].detail, "预计 \(Race.time(now.addingTimeInterval(hour), now: now)) 切到这里 · 30 分后恢复")
        XCTAssertEqual(m.rows[1].detail, "可以切换")
    }

    func testTheNextTeamSaysWhenItIsSwitchedTo() {
        let m = filled(state([team("cur", five: 60, reset: true), team("b", five: 0)]))
        XCTAssertEqual(m.rows[1].role, .next)
        XCTAssertEqual(m.rows[1].detail, "预计 \(Race.time(now.addingTimeInterval(4 * hour), now: now)) 切到这里")
        XCTAssertEqual(m.rows[0].detail, "5 小时到 90%还有 1 小时 · 到时先重置")
    }

    /// With no switch within the day the next team is the one that would be picked right now,
    /// and its line does not skip the free reset that comes before any switch.
    func testTheNextTeamSaysThatTheFreeResetComesFirst() {
        let m = filled(state([team("cur", five: 10, reset: true), team("b", five: 0)], rate: 1))
        XCTAssertEqual(m.rows[1].role, .next)
        XCTAssertEqual(m.rows[1].detail, "免费重置用过后，再到阈值时切到这里")
        let plain = filled(state([team("cur", five: 10), team("b", five: 0)], rate: 1))
        XCTAssertEqual(plain.rows[1].detail, "到阈值时切到这里")
    }

    /// Without a timetable the list falls back on the team that would be picked right now.
    func testWithoutATimetableTheNextTeamIsTheOnePickedNow() {
        var st = state([team("cur", five: 60), team("b", five: 0)])
        st.samples = []
        let m = filled(st)
        XCTAssertEqual(m.rows[1].role, .next)
        XCTAssertEqual(m.rows[1].detail, "到阈值时切到这里")
    }
}
