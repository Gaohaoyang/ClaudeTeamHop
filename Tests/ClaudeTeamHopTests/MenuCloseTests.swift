import XCTest
@testable import ClaudeTeamHop

/// The team menu is closed with its own button, which closes the menu and its list of teams at
/// once. No key is sent: an Escape goes to whatever has the keyboard, which may be the session
/// in front (it stops the running turn, 12-15) or another page, and on 12-16 two of them left
/// the menu open.
final class MenuCloseTests: XCTestCase {
    /// `open[n]`: whether the team menu is open after n presses (the last value stays).
    private func presses(_ open: [Bool]) -> Int {
        var done = 0
        return OrgMenu.closeMenu(open: { open[min(done, open.count - 1)] }, press: { done += 1 }, settle: {})
    }

    /// Also when another menu of the app is showing: that one is not ours to close.
    func testNothingIsPressedWhenTheTeamMenuIsNotOpen() {
        XCTAssertEqual(presses([false]), 0)
    }

    func testOnePressClosesTheMenu() {
        XCTAssertEqual(presses([true, false]), 1)
    }

    func testAPressThatDidNotTakeIsRepeated() {
        XCTAssertEqual(presses([true, true, false]), 2)
    }

    /// The button opens and closes in turn: an odd number of presses leaves a menu whose state
    /// reads wrong closed, not open.
    func testAMenuThatStaysOpenIsNotPressedForever() {
        XCTAssertEqual(presses([true]), 3)
    }
}
