import XCTest
@testable import ClaudeTeamHop

/// After a switch, Desktop's connection to Chrome is still signed in on the team it left, and
/// Desktop dials it again only when the relay drops it (every 40 min to 4 h) or after a restart.
/// A restart right after the switch lets Chrome follow at once.
final class DesktopRestartTests: XCTestCase {
    let a = "org-a", b = "org-b"

    func testDesktopIsRestartedWhenItsConnectionToChromeIsOnTheTeamItLeft() {
        let bridge = DesktopLog.Bridge(dialedAt: Date(), org: a, extensionOn: true)
        XCTAssertTrue(Switcher.restartForChrome(target: b, bridge: bridge))
        // Even with the extension off that connection: sessions reach Chrome only through it.
        XCTAssertTrue(Switcher.restartForChrome(target: b, bridge: DesktopLog.Bridge(dialedAt: Date(), org: a, extensionOn: false)))
    }

    func testNoRestartWhenNoConnectionIsUp() {
        XCTAssertFalse(Switcher.restartForChrome(target: b, bridge: DesktopLog.Bridge()))
    }

    func testNoRestartWhenTheConnectionIsAlreadyOnTheTarget() {
        XCTAssertFalse(Switcher.restartForChrome(target: b, bridge: DesktopLog.Bridge(dialedAt: Date(), org: b, extensionOn: true)))
    }

    /// A switch run from a shell inside Desktop (a Claude Code session, its terminal panel) would
    /// be killed with Desktop and never open it again.
    func testAProcessStartedInsideDesktopIsSeenAsSuch() {
        let parents: [pid_t: pid_t] = [300: 200, 200: 100, 100: 1]
        let parent = { (p: pid_t) in parents[p] }
        XCTAssertTrue(Desktop.descends(from: 100, pid: 300, parent: parent))
        XCTAssertTrue(Desktop.descends(from: 200, pid: 300, parent: parent))
        XCTAssertFalse(Desktop.descends(from: 400, pid: 300, parent: parent))
        XCTAssertFalse(Desktop.descends(from: 300, pid: 300, parent: parent))
    }

    /// Desktop holds a quit back with "Quit anyway / [Wait for Claude] / Cancel" when sessions,
    /// background commands or terminal tabs are running or work is unsaved. The user chose
    /// (12-15) that the restart goes through: "Quit anyway".
    func testDesktopsQuitPromptIsAnsweredWithQuitAnyway() {
        XCTAssertEqual(Desktop.quitPromptConfirm(among: ["Quit anyway", "Wait for Claude", "Cancel"]), 0)
        XCTAssertEqual(Desktop.quitPromptConfirm(among: ["Cancel", "Quit anyway"]), 1)
    }

    /// Only the prompt that has both a "Quit anyway" and a "Cancel" is Desktop's quit prompt.
    func testOtherPromptsAreLeftAlone() {
        XCTAssertNil(Desktop.quitPromptConfirm(among: ["Switch organization", "Cancel"]))
        XCTAssertNil(Desktop.quitPromptConfirm(among: ["Quit anyway"]))
        XCTAssertNil(Desktop.quitPromptConfirm(among: []))
    }

    func testTheRealParentChainIsRead() {
        XCTAssertEqual(Desktop.parent(of: getpid()), getppid())
        XCTAssertTrue(Desktop.descends(from: getppid()))
        XCTAssertFalse(Desktop.descends(from: getpid() + 100_000))
    }
}
