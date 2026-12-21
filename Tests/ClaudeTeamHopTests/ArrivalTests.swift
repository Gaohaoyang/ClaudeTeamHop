import XCTest
@testable import ClaudeTeamHop

/// 12-21: three free resets in a row were left for the user to press. Twice the confirmation was
/// read before its buttons were there; once the Usage page did not show, because Desktop was
/// still reloading after a sign-in the app had stopped waiting for 4 seconds too early. The relay
/// then told three sessions to go on, straight into "You've hit your Fable limit".
final class ArrivalTests: XCTestCase {
    // MARK: the sign-in

    private let login = "2026-12-21 17:26:35 [info] [signin] window 1 at the login page (stepUp: yes, session stale relogin; reauth=1: yes; from=logout: yes)"
    private let auth = "2026-12-21 17:26:44 [info] [Auth] Starting ASWebAuth for: /sso/authorize (default browser: google chrome)"
    private let left = "2026-12-21 17:26:48 [info] [signin] window 1 left the sign in pages"

    func testASignInIsUnderWayFromTheLoginPageUntilDesktopLeavesIt() {
        XCTAssertFalse(Switcher.signInUnderway([]))
        XCTAssertFalse(Switcher.signInUnderway(["2026-12-21 17:26:30 [info] session_stale_relogin"]))
        XCTAssertTrue(Switcher.signInUnderway([login]))
        XCTAssertTrue(Switcher.signInUnderway([login, auth, "2026-12-21 17:26:45 [info] something else"]))
        XCTAssertFalse(Switcher.signInUnderway([login, auth, left]))
        XCTAssertTrue(Switcher.signInUnderway([login, auth, left, login]))
    }

    /// The prompt goes away once it is clicked; the sign-in it opened is still to be waited for.
    func testAClickedPromptIsStillWaitedFor() {
        XCTAssertEqual(Switcher.signInWait(staleInLog: true, signedIn: false, promptShown: false, underway: true), .wait)
        XCTAssertEqual(Switcher.signInWait(staleInLog: true, signedIn: true, promptShown: false, underway: true), .signedIn)
        XCTAssertEqual(Switcher.signInWait(staleInLog: true, signedIn: false, promptShown: false, underway: false), .none)
    }

    // MARK: the Usage page

    func testAPageThatDoesNotShowIsTriedOnceMore() {
        var opens = 0, pauses = 0
        let r = ResetButton.find(open: { opens += 1; return opens == 1 ? "Usage 页没有显示出来" : nil },
                                 look: { ResetButton.Found.button(7) }, pause: { problem in pauses += 1; XCTAssertEqual(problem, "Usage 页没有显示出来") })
        XCTAssertEqual(r, .button(7))
        XCTAssertEqual(opens, 2)
        XCTAssertEqual(pauses, 1)
    }

    func testTwoFailuresAreReported() {
        var opens = 0
        let r: ResetButton.Look<Int> = ResetButton.find(open: { opens += 1; return "Usage 页没有显示出来" },
                                                        look: { .none }, pause: { _ in })
        XCTAssertEqual(r, .failed("Usage 页没有显示出来（试了 2 次）"))
        XCTAssertEqual(opens, 2)
    }

    func testAPageWithoutTheButtonIsNotOpenedAgain() {
        var opens = 0
        let r: ResetButton.Look<Int> = ResetButton.find(open: { opens += 1; return nil }, look: { .none }, pause: { _ in })
        XCTAssertEqual(r, .none)
        XCTAssertEqual(opens, 1)
    }

    func testClosedSettingsAreOpenedOnceMore() {
        var looks = 0
        let r = ResetButton.find(open: { nil }, look: { () -> ResetButton.Found<Int> in looks += 1; return looks == 1 ? .closed : .button(1) }, pause: { _ in })
        XCTAssertEqual(r, .button(1))
    }

    // MARK: the confirmation

    /// 14:59 and 16:31: the title was there, the buttons were not yet.
    func testAConfirmationWhoseButtonsAreNotThereYetIsNotDecided() {
        XCTAssertEqual(ResetButton.judge(texts: ["Use your Fable reset now?"], labels: []), .unclear)
        XCTAssertEqual(ResetButton.judge(texts: ["Use your Fable reset now?"], labels: ["", ""]), .unclear)
        XCTAssertEqual(ResetButton.judge(texts: ["Use your Fable reset now?"], labels: ["Save for later", "Use now"]), .press(1))
    }

    func testADialogThatDoesNotSpeakOfResettingIsNeverPressed() {
        XCTAssertEqual(ResetButton.judge(texts: ["Verify it's you"], labels: ["Cancel", "Continue"]), .notReset)
        XCTAssertEqual(ResetButton.judge(texts: [], labels: []), .notReset)
    }

    // MARK: the relay after a reset that did not go through

    private let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85)

    private func team(five: Double, week: Double, fable: Double, error: String? = nil) -> OrgUsage {
        OrgUsage(orgUuid: "t", name: "Team t", fiveHour: UsageWindow(utilization: five, resetsAt: nil),
                 sevenDay: UsageWindow(utilization: week, resetsAt: nil), error: error, fetchedAt: Date(),
                 models: [ModelLimit(name: "Fable", utilization: fable, resetsAt: nil)])
    }

    func testOnlyFableOutMeansTheOtherModelCanGoOnThere() {
        XCTAssertEqual(policy.modelsOutAlone(team(five: 0, week: 48, fable: 100)), ["Fable"])
        XCTAssertEqual(policy.modelsOutAlone(team(five: 0, week: 0, fable: 0)), [])
        XCTAssertEqual(policy.modelsOutAlone(team(five: 97, week: 48, fable: 100)), [])
        XCTAssertEqual(policy.modelsOutAlone(team(five: 0, week: 99, fable: 100)), [])
        XCTAssertEqual(policy.modelsOutAlone(team(five: 0, week: 48, fable: 100, error: "HTTP 500")), [])
    }

    // MARK: the other model

    func testTheOtherModelIsOpus56UnlessTheConfigNamesOne() {
        var cfg = Config(teams: [])
        XCTAssertEqual(cfg.otherModelName, "Opus 5.6")
        XCTAssertEqual(Models.id(cfg.otherModelName), "claude-opus-5-6")
        cfg.fallbackModel = "Sonnet 5.6"
        XCTAssertEqual(cfg.otherModelName, "Sonnet 5.6")
    }
}
