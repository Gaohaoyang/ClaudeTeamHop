import XCTest
@testable import ClaudeTeamHop

/// A switch that did not get Desktop to the target (12-15: the team menu was open when a click
/// elsewhere closed it) must be tried again soon: the team is still at its limit.
final class FailedSwitchTests: XCTestCase {
    func testAMenuThatVanishedIsOpenedOnceMore() {
        XCTAssertTrue(OrgMenu.retryAfterMiss(seen: [], attempt: 1))
        XCTAssertFalse(OrgMenu.retryAfterMiss(seen: [], attempt: 2))
    }

    /// The menu is up and shows other teams: the target is really not in it.
    func testAMenuWithoutTheTargetIsNotOpenedAgain() {
        XCTAssertFalse(OrgMenu.retryAfterMiss(seen: ["Team A", "Team B"], attempt: 1))
    }

    func testTheMissIsSaidPlainly() {
        XCTAssertEqual(OrgMenu.missText("Team C", seen: []), "team 菜单打开后又关掉了（可能被一次点击或按键关掉），没点到「Team C」")
        XCTAssertEqual(OrgMenu.missText("Team C", seen: ["Team A", "Team B"]), "菜单里没有「Team C」，只看到：Team A / Team B")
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
