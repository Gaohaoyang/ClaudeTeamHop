import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600
private let minute: TimeInterval = 60

private func team(_ org: String, five: Double, week: Double = 0, fable: Double? = 0, fiveReset: Date? = nil) -> OrgUsage {
    OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: fiveReset),
             sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: nil, fetchedAt: now,
             models: fable.map { [ModelLimit(name: "Fable", utilization: $0, resetsAt: nil)] })
}

/// The first team is the one in use, burning `rate` points of its 5 hours an hour.
private func filled(_ usages: [OrgUsage], rate: Double = 30, cfg: Config = .defaults) -> PanelModel {
    let cur = usages[0]
    var snap = Snapshot(at: now, current: cur.orgUuid, usages: usages, missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
    snap.next = cfg.policy.best(usages, current: cur.orgUuid, missing: [:])
    snap.leaveReason = cfg.policy.leaveReason(cur)
    var st = PanelState()
    st.snap = snap
    let five = cur.fiveHour?.utilization ?? 0
    st.samples = [-60.0, -30, 0].map {
        UsageSample(at: now.addingTimeInterval($0 * 60), org: cur.orgUuid, five: five + rate * $0 / 60, week: cur.weeklyPeak)
    }
    let m = PanelModel()
    PanelFill.fill(m, st, cfg: cfg, now: now)
    return m
}

private func at(_ seconds: TimeInterval) -> String { Race.time(now.addingTimeInterval(seconds), now: now) }

/// Fable is used first. A model's own week (Fable's) holds only that model: the 5 hours and the
/// whole week are what every model shares. So while no team can be used with Fable, sessions can
/// go on with another model (Opus 5.5) on the teams whose 5 hours and week have room, back to
/// Fable as soon as a team has it again. The panel says until when that lasts at the current
/// pace, and lists the stretches with the other model and their teams.
final class FallbackModelTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    private func downgrade(_ usages: [OrgUsage], horizon: TimeInterval = 24 * hour) -> Downgrade? {
        Race.downgrade(usages, current: usages[0].orgUuid, rate: (five: 30, week: 0), other: (five: 30, week: 0), policy: policy,
                       missing: [:], now: now, horizon: horizon)
    }

    // MARK: the forecast with the other model

    /// With Fable gone everywhere, the other model goes on as long as some team's 5 hours and
    /// week have room, switching between them at the usual thresholds.
    func testTheOtherModelLastsUntilTheSharedLimitsRunOutToo() {
        // Team cur reaches 90% of its 5 hours in 1 hour; team b has no Fable left but its 5 hours
        // are empty: the other model runs there for 3 hours.
        let d = downgrade([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)], horizon: 4.5 * hour)
        XCTAssertEqual(d?.start.timeIntervalSince(now) ?? 0, hour, accuracy: 1)
        XCTAssertEqual(d?.stretches.count, 1)
        XCTAssertEqual(d?.stretches.first?.start.timeIntervalSince(now) ?? 0, hour, accuracy: 1)
        XCTAssertEqual(d?.stretches.first?.end.timeIntervalSince(now) ?? 0, 4 * hour, accuracy: 1)
        XCTAssertEqual(d?.stretches.first?.teams, ["b"])
        XCTAssertEqual(d?.runsOutAt?.timeIntervalSince(now) ?? 0, 4 * hour, accuracy: 1)
    }

    /// Fable comes first: as soon as a team can be used with it again, the other model stops.
    func testTheOtherModelIsUsedOnlyUntilFableIsBack() {
        let d = downgrade([team("cur", five: 60, week: 10, fiveReset: now.addingTimeInterval(2 * hour)),
                           team("b", five: 0, week: 20, fable: 100)], horizon: 3 * hour)
        XCTAssertEqual(d?.stretches.count, 1)
        XCTAssertEqual(d?.stretches.first?.end.timeIntervalSince(now) ?? 0, 2 * hour, accuracy: 1)
        XCTAssertNil(d?.runsOutAt)
    }

    /// Every stretch without Fable in the day is one, not only the first.
    func testEachStretchWithoutFableIsOne() {
        let d = downgrade([team("cur", five: 60, week: 10, fiveReset: now.addingTimeInterval(2 * hour)),
                           team("b", five: 0, week: 20, fable: 100)])
        XCTAssertGreaterThanOrEqual(d?.stretches.count ?? 0, 2)
        XCTAssertEqual(d?.stretches.dropFirst().first?.start.timeIntervalSince(now) ?? 0, 5 * hour, accuracy: 1)
    }

    func testTheOtherModelCanLastPastTheForecast() {
        let d = downgrade([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)], horizon: 3 * hour)
        XCTAssertEqual(d?.stretches.first?.end.timeIntervalSince(now) ?? 0, 3 * hour, accuracy: 1)
        XCTAssertNil(d?.runsOutAt)
    }

    /// The team in use is kept while its own 5 hours and week have room.
    func testTheTeamInUseIsKeptWhenOnlyFableIsOut() {
        let d = downgrade([team("cur", five: 10, week: 10, fable: 96), team("b", five: 0, week: 30, fable: 100)])
        XCTAssertEqual(d?.start.timeIntervalSince(now) ?? 0, minute, accuracy: 1)
        XCTAssertEqual(d?.stretches.first?.teams, ["cur", "b"])
    }

    func testWhenNoTeamHasRoomForTheOtherModelItSaysSo() {
        let d = downgrade([team("cur", five: 60, week: 10), team("b", five: 80, week: 20, fable: 100)])
        XCTAssertEqual(d?.stretches, [])
        XCTAssertEqual(d?.runsOutAt?.timeIntervalSince(now) ?? 0, hour, accuracy: 1)
    }

    /// A team whose Fable week is between the target (85%) and the switch threshold (95%) is not
    /// one to switch to for Fable. A switch there for Opus 5.5 moves the sessions to Opus, and
    /// they go back to Fable only where its week is under the target (85%), as the app does.
    func testASwitchForOpusStaysOnOpusUntilFableIsUnderTheTarget() {
        let d = downgrade([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 90)], horizon: 3 * hour)
        XCTAssertEqual(d?.stretches.first?.teams, ["b"])
        XCTAssertEqual(d?.stretches.first?.start.timeIntervalSince(now) ?? 0, hour, accuracy: 1)
        XCTAssertEqual(d?.stretches.first?.end.timeIntervalSince(now) ?? 0, 3 * hour, accuracy: 1)
    }

    /// On Opus 5.5 where Fable is used up, Fable's week resetting there moves the sessions back.
    func testFableResettingOnTheTeamInUseEndsTheStretch() {
        var cur = team("cur", five: 10, week: 10, fable: 100)
        cur.models?[0].resetsAt = now.addingTimeInterval(2 * hour)
        let f = Race.forecast([cur, team("b", five: 0, week: 20, fable: 100)], current: "cur", rate: (five: 10, week: 0), policy: policy,
                              missing: [:], other: (five: 10, week: 0), now: now, horizon: 3 * hour)
        XCTAssertEqual(f.legs.map(\.how), [.now, .other, .resumed])
        XCTAssertEqual(f.legs[2].start.timeIntervalSince(now), 2 * hour, accuracy: 61)
    }

    /// When teams run out because of their 5 hours alone, another model would change nothing.
    func testWithoutFableBeingWhyThereIsNoDowngrade() {
        XCTAssertNil(downgrade([team("cur", five: 60), team("b", five: 0)]))
    }

    /// The timetable is what the app does by itself: the other model stays out of it.
    func testTheTimetableItselfIsUnchanged() {
        let usages = [team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)]
        let f = Race.forecast(usages, current: "cur", rate: (five: 30, week: 0), policy: policy, missing: [:], now: now, horizon: 3 * hour)
        XCTAssertEqual(f.legs.map(\.how), [.now, .stuck])
    }

    /// The whole week fills slower than Fable's own week when they are in proportion: the rate
    /// measured is that of the fuller one.
    func testTheWeekRateOfTheOtherModelIsTheWholeWeeksShare() {
        let r = Race.sharedRate((five: 30, week: 2), team("cur", five: 10, week: 30, fable: 60))
        XCTAssertEqual(r.five, 30)
        XCTAssertEqual(r.week, 1, accuracy: 0.0001)
        XCTAssertEqual(Race.sharedRate((five: 30, week: 2), team("cur", five: 10, week: 0, fable: 0)).week, 2)
    }

    // MARK: the panel

    func testThePanelSaysHowLongTheOtherModelLastsAndWhere() {
        let m = filled([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)])
        XCTAssertEqual(m.fallback, "Fable 用完时改用 Opus 5.5：能撑到 \(at(4 * hour))，还有 4 小时")
        // The same comes again later in the day: every stretch is listed.
        let first = Race.span(now.addingTimeInterval(hour), now.addingTimeInterval(4 * hour), now: now)
        XCTAssertTrue(m.fallbackDetail.hasPrefix("要用 Opus 5.5 的时段：\(first) Team b；"), m.fallbackDetail)
        XCTAssertEqual(m.fallbackHelp,
                       "Fable 的周限额只管 Fable；Opus 5.5 只受 5 小时和整周额度限制。按现在的速度估算：5 小时额度每小时用得和现在一样多，整周额度按整周和 Fable 周的比例折算；有 team 能用 Fable 时先用 Fable。所有 team 的 Fable 都用完时，自动切换改按 5 小时和整周额度选 team，"
                       + "把被 Fable 挡住或切换时打断的会话换成 Opus 5.5 后让它们继续；当前 team 的 5 小时和整周还够时不切 team。之后切到 Fable 还有额度的 team，或当前 team 的 Fable 周用量回到 85% 以下时，再把这些会话换回原来的模型；只换本 app 换过的，你自己换的不动。")
    }

    /// The headline says it too when running out of Fable is the next thing coming.
    func testTheHeadlineSaysHowLongTheOtherModelLasts() {
        let m = filled([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)])
        // Automatic switching goes on with Opus 5.5 then (the user chose this on 12-17).
        XCTAssertEqual(m.headline, "预计 1 小时后切到 TB，改用 Opus 5.5")
        XCTAssertEqual(m.subline, "TC 5 小时到 90% 时没有能用 Fable 的 team；改用 Opus 5.5 能撑到 \(at(4 * hour))")
        // The timetable's row for it is a change, not a warning.
        XCTAssertEqual(m.steps.dropFirst().first?.text, "切到 Team b，改用 Opus 5.5")
        XCTAssertEqual(m.steps.dropFirst().first?.kind, .change)
    }

    /// 12-17 23:36: on Opus 5.5 with Fable used up everywhere, the timetable said "没有可切换的
    /// team，要等额度恢复" whenever the team in use ran out of its 5 hours, though the other teams
    /// had room for Opus. The timetable is what the app does, Opus included: it switches there.
    func testTheTimetableSwitchesForOpusInsteadOfWaiting() {
        let m = filled([team("cur", five: 60, week: 50, fable: 100), team("b", five: 0, week: 45, fable: 91),
                        team("c", five: 0, week: 48, fable: 95)])
        XCTAssertFalse(m.steps.contains { $0.kind == .alert }, m.steps.map(\.text).joined(separator: " / "))
        XCTAssertEqual(m.steps.first?.text, "在用 Team cur · Opus 5.5（Fable 本周 100%）")
        XCTAssertEqual(m.steps.dropFirst().first?.text, "切到 Team b，继续用 Opus 5.5")
        XCTAssertEqual(m.steps.dropFirst().first?.time, at(hour))
        // Already on Opus there: the headline says so, and the team's row gives the time to its
        // 5-hour threshold, not to Fable's (long past).
        XCTAssertEqual(m.headline, "没有 team 能用 Fable，现在用 Opus 5.5")
        XCTAssertEqual(m.rows.first { $0.name == "Team cur" }?.detail.hasPrefix("5 小时到 90%还有 1 小时"), true,
                       m.rows.first { $0.name == "Team cur" }?.detail ?? "")
    }

    /// Back on Fable where its week resets: the timetable says so.
    func testTheTimetableSaysWhenFableIsBack() {
        var cur = team("cur", five: 10, week: 10, fable: 100)
        cur.models?[0].resetsAt = now.addingTimeInterval(2 * hour)
        let m = filled([cur, team("b", five: 0, week: 20, fable: 100)], rate: 10)
        XCTAssertEqual(m.steps.dropFirst().first?.text, "Team cur 的 Fable 恢复，换回 Fable")
    }

    func testEveryStretchIsListed() {
        let m = filled([team("cur", five: 60, week: 10, fiveReset: now.addingTimeInterval(2 * hour)), team("b", five: 0, week: 20, fable: 100)])
        let first = Race.span(now.addingTimeInterval(hour), now.addingTimeInterval(2 * hour), now: now)
        XCTAssertTrue(m.fallbackDetail.hasPrefix("要用 Opus 5.5 的时段：\(first) Team b；"), m.fallbackDetail)
    }

    /// Fable already out on every team: the team in use goes on with the other model.
    func testWithFableAlreadyOutTheTeamInUseGoesOn() {
        let m = filled([team("cur", five: 10, week: 10, fable: 96), team("b", five: 0, week: 30, fable: 100)])
        XCTAssertEqual(m.headline, "没有别的 team 能用 Fable，接下来改用 Opus 5.5")
        XCTAssertEqual(m.subline, "Fable 周用量 96%；不切 team，被 Fable 挡住的会话换成 Opus 5.5 后继续")
        XCTAssertEqual(m.fallback, "Fable 用完时改用 Opus 5.5：24 小时内都够用")
        XCTAssertEqual(m.fallbackDetail,
                       "要用 Opus 5.5 的时段：\(Race.span(now.addingTimeInterval(minute), now.addingTimeInterval(24 * hour), now: now)) Team cur、Team b")
    }

    func testWhenTheOtherModelWouldNotHelpEitherTheLineSaysSo() {
        let m = filled([team("cur", five: 60, week: 10), team("b", five: 80, week: 20, fable: 100)])
        XCTAssertEqual(m.fallback, "\(at(hour)) 起改用 Opus 5.5 也没有 team 可用：各 team 的 5 小时或整周额度也不够")
        XCTAssertEqual(m.fallbackDetail, "")
        XCTAssertFalse(m.subline.contains("Opus"), m.subline)
    }

    func testWithATeamLeftToSwitchToThereIsNoLine() {
        XCTAssertEqual(filled([team("cur", five: 60), team("b", five: 0)]).fallback, "")
    }

    /// Without any model that has a week of its own, the shared limits are all there is.
    func testWithoutAModelLimitThereIsNoLine() {
        let m = filled([team("cur", five: 60, fable: nil), team("b", five: 80, fable: nil)])
        XCTAssertEqual(m.steps.first { $0.kind == .alert }?.text, "没有可切换的 team，要等额度恢复")
        XCTAssertEqual(m.fallback, "")
    }

    func testWithAutomaticSwitchingOffThereIsNoLine() {
        var cfg = Config.defaults
        cfg.autoSwitch = false
        XCTAssertEqual(filled([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)], cfg: cfg).fallback, "")
    }

    func testTheOtherModelCanBeSetInTheConfig() {
        var cfg = Config.defaults
        cfg.fallbackModel = "Opus 6"
        let m = filled([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)], cfg: cfg)
        XCTAssertTrue(m.fallback.hasPrefix("Fable 用完时改用 Opus 6："), m.fallback)
    }
}
