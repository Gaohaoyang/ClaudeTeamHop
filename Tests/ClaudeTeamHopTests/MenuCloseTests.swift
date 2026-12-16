import XCTest
@testable import ClaudeTeamHop

/// Escape closes Desktop's open menu, one level per press. With no menu showing, the key goes to
/// the session in front and stops its running turn (12-15: a failed switch did exactly that).
final class MenuCloseTests: XCTestCase {
    /// `shown[n]`: how many menu entries show after n presses (the last value stays).
    private func presses(_ shown: [Int]) -> Int {
        var done = 0
        return OrgMenu.closeMenus(shown: { shown[min(done, shown.count - 1)] }, press: { done += 1 }, settle: { _ in })
    }

    func testNoEscapeIsSentWhenNoMenuIsShowing() {
        XCTAssertEqual(presses([0]), 0)
    }

    func testOneOpenMenuTakesOneEscape() {
        XCTAssertEqual(presses([4, 0]), 1)
    }

    func testAMenuWithItsSubmenuOpenTakesTwo() {
        XCTAssertEqual(presses([9, 4, 0]), 2)
    }

    func testAMenuThatStaysUpIsNotPressedForever() {
        XCTAssertEqual(presses([4]), 2)
    }
}
