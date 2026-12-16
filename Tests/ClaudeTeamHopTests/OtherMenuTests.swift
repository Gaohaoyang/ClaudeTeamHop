import XCTest
@testable import ClaudeTeamHop

/// 12-16 16:20: when an automatic switch started, a page inside Desktop had a menu of its own
/// open (who may view a project). The app took any menu entry on screen for the team menu, did
/// not find the team in it and gave up: "菜单里没有「…」，只看到：Private … / Internal … / …".
final class OtherMenuTests: XCTestCase {
    let names = ["Team A", "Team B", "Team C"]
    let other = ["Private Only you can view the project.", "Internal Only staff can view.", "More options… Groups and people"]
    let menu = ["Team A", "Settings", "Help", "Log out"]
    let teams = ["Team A Team · Premium seat", "Team B Team · Premium seat", "Personal Free"]

    func testAnotherMenuOnScreenIsNotTheTeamMenu() {
        XCTAssertFalse(OrgMenu.isOpen(expanded: false, shown: other, names: names))
    }

    func testTheButtonSaysWhenItsMenuIsOpen() {
        XCTAssertTrue(OrgMenu.isOpen(expanded: true, shown: other + menu, names: names))
        XCTAssertFalse(OrgMenu.isOpen(expanded: false, shown: [], names: names))
    }

    /// A page whose button does not say goes by the entries: the team menu names the team in
    /// use, and its list of teams the others.
    func testWithoutTheButtonsWordTheMenuThatNamesATeamIsTheTeamMenu() {
        XCTAssertTrue(OrgMenu.isOpen(expanded: nil, shown: menu, names: names))
        XCTAssertTrue(OrgMenu.isOpen(expanded: nil, shown: teams, names: names))
        XCTAssertFalse(OrgMenu.isOpen(expanded: nil, shown: other, names: names))
        XCTAssertFalse(OrgMenu.isOpen(expanded: nil, shown: [], names: names))
    }

    /// What was on screen before the team menu was opened stays out of what is read from it.
    func testTheOtherMenusEntriesAreLeftOut() {
        XCTAssertEqual(OrgMenu.own(other + menu, before: other) { $0 }, menu)
        XCTAssertEqual(OrgMenu.own(menu + teams, before: []) { $0 }, menu + teams)
        XCTAssertEqual(OrgMenu.own(other, before: other) { $0 }, [])
    }

    func testAnEntryBothMenusHaveIsLeftOutOnce() {
        XCTAssertEqual(OrgMenu.own(["Settings", "Team A", "Settings"], before: ["Settings"]) { $0 }, ["Team A", "Settings"])
    }

    /// The list of teams opens from the entry named after the team in use. "Help" opens a
    /// submenu too, and so may an entry of the other menu.
    func testTheListOfTeamsOpensFromTheEntryNamedAfterATeam() {
        let entries = [("More options…", true), ("Help", true), ("Team A", true), ("Settings", false)]
        XCTAssertEqual(OrgMenu.teamsEntry(entries, names: names, label: { $0.0 }, opensMenu: { $0.1 })?.0, "Team A")
    }

    func testAnEntryNamedAfterATeamThatOpensNothingIsNotIt() {
        let entries = [("Team A", false), ("Help", true)]
        XCTAssertEqual(OrgMenu.teamsEntry(entries, names: names, label: { $0.0 }, opensMenu: { $0.1 })?.0, "Help")
    }

    func testAMenuWithNoSubmenuHasNoListOfTeams() {
        let entries = [("Settings", false), ("Log out", false)]
        XCTAssertNil(OrgMenu.teamsEntry(entries, names: names, label: { $0.0 }, opensMenu: { $0.1 }))
    }

    /// The log says which other menu was up, each entry cut to 24 characters.
    func testAnotherOpenMenuIsNamedInTheLog() {
        XCTAssertEqual(OrgMenu.otherMenuText(["Private Only you can view the project.", "Internal Only staff can view.", "Everyone", "More"]),
                       "Desktop 或 Chrome 里另开着一个菜单（Private Only you can vie… / Internal Only staff can… / Everyone 等 4 项），不是 team 菜单，不去动它")
        XCTAssertEqual(OrgMenu.otherMenuText(["Copy"]), "Desktop 或 Chrome 里另开着一个菜单（Copy），不是 team 菜单，不去动它")
    }
}
