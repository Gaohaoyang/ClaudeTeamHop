import XCTest
@testable import ClaudeTeamHop

private let now = Date(timeIntervalSince1970: 1_800_000_000)  // a Friday, 08:00 UTC
private let hour: TimeInterval = 3600

private func team(_ org: String, five: Double, week: Double = 0, fable: Double = 0, fiveReset: Date? = nil, reset: Bool = false) -> OrgUsage {
    let offer = reset ? ResetOffer(grants: [ResetGrant(id: "g", label: nil, resetsLeft: 1, endsAt: nil, clears: ["five_hour"],
                                                       givesBackWeekly: false)], usableId: "g", cooldownUntil: nil, weeklyGivenBack: nil) : nil
    return OrgUsage(orgUuid: org, name: "Team \(org)", fiveHour: UsageWindow(utilization: five, resetsAt: fiveReset),
                    sevenDay: UsageWindow(utilization: week, resetsAt: now.addingTimeInterval(50 * hour)), error: nil, fetchedAt: now, reset: offer,
                    models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: now.addingTimeInterval(50 * hour))])
}

/// The first team is the one in use, burning `rate` points of its 5 hours an hour.
private func state(_ usages: [OrgUsage], rate: Double = 30, atThreshold: Bool = false) -> PanelState {
    let cur = usages[0], policy = Config.defaults.policy
    var snap = Snapshot(at: now, current: cur.orgUuid, usages: usages, missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
    snap.next = policy.best(usages, current: cur.orgUuid, missing: [:])
    // Worded when the usage was read, as the app does: in Chinese.
    if atThreshold { snap.leaveReason = policy.leaveReason(cur) }
    var st = PanelState()
    st.snap = snap
    let five = cur.fiveHour?.utilization ?? 0
    st.samples = [-60.0, -30, 0].map {
        UsageSample(at: now.addingTimeInterval($0 * 60), org: cur.orgUuid, five: five + rate * $0 / 60, week: cur.weeklyPeak)
    }
    return st
}

private var english: Config {
    var c = Config.defaults
    c.language = "en"
    return c
}

private func filled(_ st: PanelState, cfg: Config = .defaults) -> PanelModel {
    let m = PanelModel()
    PanelFill.fill(m, st, cfg: cfg, now: now)
    return m
}

/// Every text of the panel, for looking at them all at once.
private func texts(_ m: PanelModel) -> [String] {
    [m.headline, m.subline, m.status, m.updated, m.planNote, m.planEnd, m.fallback, m.fallbackDetail, m.fallbackHelp]
        + [m.banner?.text, m.banner?.detail].compactMap { $0 } + (m.banner?.sessions ?? [])
        + m.steps.flatMap { [$0.time, $0.text, $0.away, $0.why] }
        + m.rows.flatMap { [$0.detail] + $0.bars.flatMap { [$0.label, $0.resets, $0.help] } }
}

/// The panel speaks Chinese or English, as the config's `language` says; the 中 / EN switch at
/// the bottom of the panel sets it. Times the forecast expects say so (预计).
final class LanguageTests: XCTestCase {
    // MARK: 预计

    /// The headline's time comes from the forecast, which goes by the pace of the last hour.
    func testAForecastSwitchSaysItIsExpected() {
        let m = filled(state([team("cur", five: 60), team("b", five: 0)]))
        XCTAssertEqual(m.headline, "预计 1 小时后切换")
    }

    /// A switch that is announced counts down for real: no 预计.
    func testACountdownIsNotAnEstimate() {
        var st = state([team("cur", five: 92), team("b", five: 0)])
        st.pending = PendingView(team: "Team b", org: "b", fireAt: now.addingTimeInterval(30), reason: "5 小时用量 92%")
        let m = filled(st)
        XCTAssertTrue(m.headline.hasPrefix("30 秒后切到"), m.headline)
        XCTAssertFalse(m.headline.contains("预计"))
        XCTAssertEqual(filled(st, cfg: english).headline, "Switching to \(Config.defaults.shortName("Team b")) in 30s")
    }

    // MARK: English

    func testChineseIsTheDefault() throws {
        XCTAssertFalse(Config.defaults.english)
        let cfg = try JSONDecoder().decode(Config.self, from: Data(#"{"teams": [], "language": "en"}"#.utf8))
        XCTAssertTrue(cfg.english)
        XCTAssertFalse(filled(state([team("cur", five: 60), team("b", five: 0)])).english)
    }

    func testThePanelSpeaksEnglish() {
        let m = filled(state([team("cur", five: 60), team("b", five: 0)]), cfg: english)
        XCTAssertTrue(m.english)
        XCTAssertEqual(m.headline, "Expected switch in 1h")
        XCTAssertTrue(m.subline.hasSuffix("5h at 90%: switch to \(Config.defaults.shortName("Team b"))"), m.subline)
        XCTAssertEqual(m.steps.first?.time, "Now")
        XCTAssertEqual(m.steps.first?.text, "Using Team cur")
        XCTAssertEqual(m.steps.dropFirst().first?.text, "Switch to Team b")
        XCTAssertEqual(m.steps.dropFirst().first?.away, "in 1h")
        XCTAssertEqual(m.planNote, "Estimated from the recent pace: 30% of the 5-hour limit per hour")
        XCTAssertEqual(m.rows.first?.bars.map(\.label), ["5h", "Week", "Fable"])
        // The week resets in two days, on a Sunday.
        XCTAssertTrue(m.rows.first?.bars[1].resets.hasPrefix("Sun ") == true, m.rows.first?.bars[1].resets ?? "")
    }

    /// No Chinese is left in the English panel, whatever it shows (team names aside).
    func testNoChineseIsLeftInTheEnglishPanel() {
        var demo = PanelDemo.state(now: now)
        demo.1.language = "en"
        var pending = state([team("cur", five: 92), team("b", five: 0)], atThreshold: true)
        pending.pending = PendingView(team: "Team b", org: "b", fireAt: now.addingTimeInterval(30), reason: "5 小时用量 92%")
        var waiting = pending
        waiting.pending?.waitingSince = now.addingTimeInterval(-90)
        waiting.pending?.running = ["a session"]
        var off = english
        off.autoSwitch = false
        let cases: [(PanelState, Config)] = [
            (state([team("cur", five: 60), team("b", five: 0)]), english),
            (state([team("cur", five: 60, reset: true), team("b", five: 0)]), english),
            (state([team("cur", five: 60, fiveReset: now.addingTimeInterval(2 * hour)), team("b", five: 80)]), english),
            (state([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)]), english),
            (state([team("cur", five: 95), team("b", five: 80)], atThreshold: true), english),
            (state([team("cur", five: 95), team("b", five: 0)], atThreshold: true), off),
            (state([team("cur", five: 10), team("b", five: 0)], rate: 1), english),
            (pending, english), (waiting, english), demo,
        ]
        for (st, cfg) in cases {
            for t in texts(filled(st, cfg: cfg)) {
                // CJK characters and punctuation, full-width forms too (not the "·" separator).
                XCTAssertNil(t.range(of: "[\\u4e00-\\u9fff\\u3000-\\u303f\\uff00-\\uffef]", options: .regularExpression), t)
            }
        }
    }

    /// The reason worded in Chinese when the usage was read is said again in English.
    func testTheReasonToLeaveIsWordedAgain() {
        let m = filled(state([team("cur", five: 95), team("b", five: 80)], atThreshold: true), cfg: english)
        XCTAssertEqual(m.headline, "At the switch threshold, but no team to switch to")
        XCTAssertTrue(m.subline.hasPrefix("5h usage 95%; "), m.subline)
    }

    func testTheOtherModelInEnglish() {
        let m = filled(state([team("cur", five: 60, week: 10), team("b", five: 0, week: 20, fable: 100)]), cfg: english)
        XCTAssertEqual(m.headline, "Expected switch to TB in 1h, moving to Opus 5.6")
        XCTAssertTrue(m.fallback.hasPrefix("When Fable runs out, use Opus 5.6: it lasts until "), m.fallback)
        XCTAssertTrue(m.fallbackDetail.hasPrefix("Stretches on Opus 5.6: "), m.fallbackDetail)
    }

    func testTheStatusLineIsSaidInThePanelsLanguage() {
        var st = state([team("cur", five: 60), team("b", five: 0)])
        st.lastStatus = Words("已切到 Team b", "Switched to Team b")
        XCTAssertEqual(filled(st).status, "已切到 Team b")
        XCTAssertEqual(filled(st, cfg: english).status, "Switched to Team b")
    }

    func testAFreeResetIsReportedInEnglish() {
        let done = Reset.Report(outcome: .done, text: "已用掉免费重置", after: team("b", five: 3))
        XCTAssertEqual(MenuBarApp.english(done, team: "Team b"), "✓ Team b's free reset was used: 5h now 3%")
        XCTAssertEqual(MenuBarApp.english(Reset.Report(outcome: .rehearsed, text: ""), team: "Team b"), "Rehearsal: no reset button was pressed")
    }

    func testTheMenuBarTitleSpeaksEnglish() {
        var st = state([team("cur", five: 60, week: 30), team("b", five: 0)])
        XCTAssertEqual(PanelFill.title(st, cfg: english).1, "Team cur used: 5h 60%, this week 30%, Fable this week 0%")
        XCTAssertEqual(PanelFill.title(st, cfg: .defaults).1, "Team cur 已用：5 小时 60%，本周 30%，Fable 本周 0%")
        st.busy = true
        XCTAssertEqual(PanelFill.title(st, cfg: english).0, " Switching…")
    }

    // MARK: times

    func testTimesInEnglish() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        Lang.speaking(english) {
            XCTAssertEqual(Race.until(30), "<1m")
            XCTAssertEqual(Race.until(29 * 60), "29m")
            XCTAssertEqual(Race.until(3 * hour + 57 * 60), "3h 57m")
            XCTAssertEqual(Race.until(2 * 86400 + hour), "2d 1h")
            XCTAssertEqual(Race.away(29 * 60), "in 29m")
            XCTAssertEqual(Race.clock(now.addingTimeInterval(hour), now: now, calendar: cal), "today 09:00")
            XCTAssertEqual(Race.time(now.addingTimeInterval(hour), now: now, calendar: cal), "09:00")
            XCTAssertEqual(Race.time(now.addingTimeInterval(24 * hour), now: now, calendar: cal), "tomorrow 08:00")
            XCTAssertEqual(Race.time(now.addingTimeInterval(10 * 24 * hour), now: now, calendar: cal), "Jan 25 08:00")
            XCTAssertEqual(Race.resetTime(now.addingTimeInterval(3 * 24 * hour), now: now, calendar: cal), "Mon 08:00")
            XCTAssertEqual(Race.resetTime(now.addingTimeInterval(-60), now: now, calendar: cal), "reset")
            XCTAssertEqual(Race.span(now.addingTimeInterval(24 * hour), now.addingTimeInterval(26 * hour), now: now, calendar: cal), "tomorrow 08:00–10:00")
        }
    }

    /// Only the panel and the menu bar title speak English: logs and notifications, made outside
    /// them, stay in Chinese.
    func testOnlyThePanelSpeaksEnglish() {
        _ = filled(state([team("cur", five: 60), team("b", five: 0)]), cfg: english)
        XCTAssertFalse(Lang.en)
        XCTAssertEqual(Race.until(90), "1 分")
        XCTAssertEqual(Config.defaults.policy.leaveReason(team("cur", five: 95)), "5 小时用量 95%")
    }
}
