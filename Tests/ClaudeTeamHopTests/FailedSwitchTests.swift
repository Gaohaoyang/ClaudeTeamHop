import XCTest
@testable import ClaudeTeamHop

/// A switch that did not get Desktop to the target (12-15: the team menu was open when a click
/// elsewhere closed it) must be tried again soon: the team is still at its limit.
final class FailedSwitchTests: XCTestCase {
    func testAMenuThatVanishedIsOpenedAgain() {
        XCTAssertTrue(OrgMenu.retryAfterMiss(seen: [], attempt: 1))
        XCTAssertTrue(OrgMenu.retryAfterMiss(seen: [], attempt: 2))
        XCTAssertFalse(OrgMenu.retryAfterMiss(seen: [], attempt: 3))
    }

    /// 12-17 14:19: the menu came up in Chrome but its list of teams did not; the switch gave
    /// up as if the team did not exist, and the extension stayed behind for 70 minutes.
    func testAMenuWhoseListOfTeamsDidNotOpenIsOpenedAgain() {
        let seen = ["Team A", "Settings", "Profile", "Language", "Help", "View all plans", "Log out"]
        XCTAssertTrue(OrgMenu.retryAfterMiss(seen: seen, attempt: 1))
        XCTAssertTrue(OrgMenu.retryAfterMiss(seen: seen, attempt: 2))
        XCTAssertFalse(OrgMenu.retryAfterMiss(seen: seen, attempt: 3))
        XCTAssertEqual(OrgMenu.missText("Team C", seen: ["Team A\u{200B}", "Settings"]),
                       "team 列表没展开（菜单里只有：Team A / Settings），没点到「Team C」")
    }

    /// The list of teams is up and the target is not in it: it is really not there.
    func testAListOfTeamsWithoutTheTargetIsNotOpenedAgain() {
        let seen = ["Team A Team · Premium seat", "Team B Enterprise"]
        XCTAssertFalse(OrgMenu.retryAfterMiss(seen: seen, attempt: 1))
        XCTAssertEqual(OrgMenu.missText("Team C", seen: seen), "菜单里没有「Team C」，只看到：Team A Team · Premium seat / Team B Enterprise")
    }

    func testAVanishedMenuIsSaidPlainly() {
        XCTAssertEqual(OrgMenu.missText("Team C", seen: []), "team 菜单打开后又关掉了（可能被一次点击或按键关掉），没点到「Team C」")
    }

    /// 12-15 23:07 → 23:23: a team switched to at about 0% hit its 5-hour limit 16 minutes later,
    /// while a 20-minute quiet spell kept the app from doing anything about it.
    func testAfterASwitchTheNextAutomaticOneMayStartInTwoMinutes() {
        XCTAssertEqual(Switcher.autoCooldown(desktopOk: true), 2 * 60)
    }

    func testAfterAFailedSwitchTheNextTryComesInTwoMinutes() {
        XCTAssertEqual(Switcher.autoCooldown(desktopOk: false), 2 * 60)
    }
}
