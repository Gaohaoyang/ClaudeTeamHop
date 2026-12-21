import XCTest
@testable import ClaudeTeamHop

/// 12-17 and 12-18: every switch to a team whose sign-in Desktop's log called stale
/// (`session_stale_relogin`) waited 10 minutes "for the user to sign in again", though Desktop
/// showed nothing to sign in with and the sessions there ran (it falls back to another
/// credential). The cut sessions sat idle all that time. A switch now waits only while Desktop
/// shows a prompt to sign in.
final class SignInTests: XCTestCase {
    func testThePromptIsWhatDesktopShowsToSignIn() {
        XCTAssertTrue(Desktop.isSignInPrompt(role: "AXButton", label: "Sign in again", value: ""))
        XCTAssertTrue(Desktop.isSignInPrompt(role: "AXStaticText", label: "", value: "Sign in again to continue"))
        XCTAssertTrue(Desktop.isSignInPrompt(role: "AXButton", label: "Log in again", value: ""))
    }

    /// Text in a conversation that mentions it is not a prompt.
    func testAConversationMentioningItIsNotAPrompt() {
        XCTAssertFalse(Desktop.isSignInPrompt(role: "AXStaticText", label: "", value: "在 Desktop 里点「Sign in again」，登录 Team B。"))
        XCTAssertFalse(Desktop.isSignInPrompt(role: "AXHeading", label: "Sign in again", value: ""))
        XCTAssertFalse(Desktop.isSignInPrompt(role: "AXStaticText", label: "", value: "Sign in again to continue, the toast said, and then I clicked it and it worked"))
    }

    func testTheLogLineAloneIsNoReasonToWait() {
        XCTAssertEqual(Switcher.signInWait(staleInLog: true, signedIn: false, promptShown: false, underway: false), .none)
        XCTAssertEqual(Switcher.signInWait(staleInLog: true, signedIn: false, promptShown: true, underway: false), .wait)
        XCTAssertEqual(Switcher.signInWait(staleInLog: true, signedIn: true, promptShown: true, underway: false), .signedIn)
        XCTAssertEqual(Switcher.signInWait(staleInLog: false, signedIn: false, promptShown: true, underway: false), .wait)
        XCTAssertEqual(Switcher.signInWait(staleInLog: false, signedIn: false, promptShown: false, underway: false), .none)
    }
}
