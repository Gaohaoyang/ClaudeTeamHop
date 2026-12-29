import XCTest
@testable import ClaudeTeamHop

/// 12-29: "Restart Chrome" quit the user's Chrome while a test ran a headless one. `open -a` took
/// the headless one for the app being open already, so the user's Chrome did not come back.
final class OwnChromeTests: XCTestCase {
    private let binary = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

    func testAChromeWithItsOwnDataFolderIsNotTheUsers() {
        XCTAssertTrue(Chrome.isUsers(command: binary))
        XCTAssertTrue(Chrome.isUsers(command: binary + " --restore-last-session --profile-directory=Default"))
        XCTAssertFalse(Chrome.isUsers(command: binary + " --headless=new --user-data-dir=/tmp/x --no-first-run"))
        XCTAssertFalse(Chrome.isUsers(command: binary + " --remote-debugging-port=0"))
        XCTAssertFalse(Chrome.isUsers(command: binary + " --headless"))
    }

    /// Even as the only Chrome there is: it was the one taken, and quit, before.
    func testATestsChromeIsNeverTaken() {
        XCTAssertNil(Chrome.usersIndex(among: [binary + " --headless=new --user-data-dir=/tmp/x"]))
        XCTAssertNil(Chrome.usersIndex(among: []))
        XCTAssertEqual(Chrome.usersIndex(among: [binary + " --headless=new --user-data-dir=/tmp/x", binary]), 1)
        XCTAssertEqual(Chrome.usersIndex(among: [""]), 0, "ps said nothing: as before, the only one is the user's")
    }

    func testChromeIsOpenedNextToATestsChrome() {
        XCTAssertEqual(Chrome.openArguments(["--restore-last-session"], profile: "Default"),
                       ["-n", "-a", "Google Chrome", "--args", "--profile-directory=Default", "--restore-last-session"])
    }
}
