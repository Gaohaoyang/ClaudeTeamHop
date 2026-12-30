import XCTest
@testable import ClaudeTeamHop

/// 12-30: "2 sessions are still running" said how many, not which. Every place that says so
/// names them: the panel, the notification, and the report of a switch that stopped waiting.
final class WaitNamesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let policy = Config.defaults.policy

    private func usage(_ five: Double) -> OrgUsage {
        OrgUsage(orgUuid: "org-a", name: "Team a", fiveHour: UsageWindow(utilization: five, resetsAt: nil),
                 sevenDay: UsageWindow(utilization: 0, resetsAt: nil), error: nil, fetchedAt: now)
    }

    private func waiting(_ titles: [String], language: String) -> PanelModel {
        var cfg = Config.defaults
        cfg.language = language
        var st = PanelState()
        st.snap = Snapshot(at: now, current: "org-a", usages: [usage(92)], missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
        st.pending = PendingView(team: "Team b", org: "org-b", fireAt: now, reason: "5 小时用量 92%",
                                 waitingSince: now.addingTimeInterval(-90), running: titles)
        let m = PanelModel()
        PanelFill.fill(m, st, cfg: cfg, now: now)
        return m
    }

    func testThePanelListsTheSessionsOnePerLine() {
        for language in ["zh", "en"] {
            let m = waiting(["Fix the login test", "Write the notes"], language: language)
            XCTAssertEqual(m.banner?.sessions, ["Fix the login test", "Write the notes"])
            XCTAssertNil(m.banner?.detail)
        }
    }

    func testACountdownListsNoSessions() {
        var st = PanelState()
        st.snap = Snapshot(at: now, current: "org-a", usages: [usage(92)], missing: [:], reconnect: [:], blocked: [:], next: nil, leaveReason: nil)
        st.pending = PendingView(team: "Team b", org: "org-b", fireAt: now.addingTimeInterval(30), reason: "5 小时用量 92%")
        let m = PanelModel()
        PanelFill.fill(m, st, cfg: .defaults, now: now)
        XCTAssertEqual(m.banner?.sessions, [])
        XCTAssertNotNil(m.banner?.detail)
    }

    func testTheNotificationNamesThem() {
        let text = policy.waitNotice(running: ["Fix the login test", "Write the notes"], team: "Team b")
        XCTAssertTrue(text.hasPrefix("2 个会话还在跑：「Fix the login test」「Write the notes」。"), text)
        XCTAssertTrue(text.contains("再切到 Team b（最多等 10m0s）"), text)
    }

    func testAWaitThatRanOutNamesTheOnesStillRunning() {
        XCTAssertEqual(policy.idleVerdict(running: ["A", "B"], waited: 600, usage: usage(93)),
                       .go(note: "等满 10m0s，还有 2 个会话在跑：「A」「B」"))
        XCTAssertEqual(policy.idleVerdict(running: ["A"], waited: 30, usage: usage(97)),
                       .go(note: "用量到 97%，不再等，还有 1 个会话在跑：「A」"))
    }

    /// The report is split at "｜" and "；" for the panel; one inside a title is part of the title.
    func testATitleIsNotTakenApart() {
        let (title, items) = StatusText.parse("已切到 Team b｜原因：自动：5 小时用量 90%，到了切换阈值；等满 10m0s，还有 2 个会话在跑：「a；b (1」「c｜d」｜会话：新增 1 个")
        XCTAssertEqual(title, ["已切到 Team b"])
        XCTAssertEqual(items.map(\.label), ["原因", "会话"])
        XCTAssertEqual(items.first?.lines, ["自动：5 小时用量 90%，到了切换阈值", "等满 10m0s，还有 2 个会话在跑：「a；b (1」「c｜d」"])
    }
}
