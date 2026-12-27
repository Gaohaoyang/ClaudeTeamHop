import XCTest
@testable import ClaudeTeamHop

/// 12-25 18:55: after a switch Desktop put up its "Approve Claude" window for the new team and
/// opened no session until the user had pressed it, 1h9m later. The app knew only the "Sign in
/// again" prompt: it said nothing, tried the relay twice and gave up, and the session the switch
/// had cut stood still for 2h48m. The lines below are Desktop's, with the org ids replaced.
final class ApprovalTests: XCTestCase {
    private func at(_ s: String) -> Date { DesktopLog.date(s)! }

    /// The switch, up to the window left open.
    private let blocked = [
        "2026-12-25 18:55:26 [info] [oauth-v2] performing fresh /authorize for orgId=org-b",
        "2026-12-25 18:55:26 [info] [oauth-v2] everyday token asked for a year (the organization sets no session length)",
        "2026-12-25 18:55:26 [info] [oauth-v2] fresh exchange failed for orgId=org-b (approval_needed)",
        "2026-12-25 18:55:26 [info] [CCD] LocalSessions.setFocusedSession: sessionId=null",
        "2026-12-25 18:55:26 [error] Cannot get base query config: oauth failed (approval_needed detail=<text len=36>)",
        "2026-12-25 18:55:26 [info] [custom-3p:idp] silent authorize: opening { host: 'claude.ai', allowedOrigins: 1 }",
        "2026-12-25 18:55:26 [info] [custom-3p:idp] silent authorize: ended { ending: 'load_failed', cause: 'quit' }",
        "2026-12-25 18:55:30 [error] Cannot get base query config: oauth failed (approval_needed detail=<text len=36>)",
        "2026-12-25 18:55:30 [info] [custom-3p:idp] silent authorize: opening { host: 'claude.ai', allowedOrigins: 1 }",
        "2026-12-25 18:55:31 [error] Cannot get base query config: oauth failed (approval_needed detail=<text len=36>)",
        "2026-12-25 18:55:31 [info] [oauth-v2] performing fresh /authorize for orgId=org-b",
        "2026-12-25 18:55:33 [info] [oauth-v2] performing fresh /authorize for orgId=org-b",
        "2026-12-25 18:55:33 [info] [oauth-v2] fresh exchange failed for orgId=org-b (missing_client_attestation)",
    ]
    private let timedOut = [
        "2026-12-25 19:05:30 [info] [custom-3p:idp] silent authorize: ended { ending: 'page_timeout' }",
        "2026-12-25 19:47:46 [info] [oauth-v2] performing fresh /authorize for orgId=org-b",
        "2026-12-25 19:47:47 [info] [oauth-v2] fresh exchange failed for orgId=org-b (missing_client_attestation)",
    ]
    private let approved = [
        "2026-12-25 20:04:54 [info] [custom-3p:idp] silent authorize: opening { host: 'claude.ai', allowedOrigins: 1 }",
        "2026-12-25 20:04:57 [info] [oauth-v2] performing fresh /authorize for orgId=org-b",
        "2026-12-25 20:04:58 [info] [oauth-v2] performing fresh /authorize for orgId=org-b",
        "2026-12-25 20:04:59 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_a",
    ]

    // MARK: reading Desktop's log

    func testAnApprovalNobodyGaveIsStillNeeded() {
        XCTAssertTrue(Approval.needed(blocked, org: "org-b", now: at("2026-12-25 18:55:46")))
        XCTAssertTrue(Approval.needed(blocked, org: "org-b", now: at("2026-12-25 19:05:00")))
    }

    /// Desktop closes the window by itself after 10 minutes; that approves nothing.
    func testTheWindowTimingOutIsNoApproval() {
        XCTAssertTrue(Approval.needed(blocked + timedOut, org: "org-b", now: at("2026-12-25 20:04:00")))
    }

    func testItIsOverOnceDesktopOpensSessionsAgain() {
        let all = blocked + timedOut + approved
        XCTAssertTrue(Approval.needed(all, org: "org-b", now: at("2026-12-25 20:04:59")), "the page is still loading")
        XCTAssertFalse(Approval.needed(all, org: "org-b", now: at("2026-12-25 20:05:05")))
    }

    /// 12-15 23:06: over within seconds, with no session opened yet: a sign-in that was not refused.
    func testASignInThatWasNotRefusedEndsItToo() {
        let quick = [
            "2026-12-15 23:06:40 [error] Cannot get base query config: oauth failed (approval_needed detail=<text len=36>)",
            "2026-12-15 23:06:40 [info] [custom-3p:idp] silent authorize: opening { host: 'claude.ai', allowedOrigins: 1 }",
            "2026-12-15 23:06:41 [error] Cannot get base query config: oauth failed (approval_needed detail=<text len=36>)",
            "2026-12-15 23:06:46 [info] [oauth-v2] performing fresh /authorize for orgId=org-c",
            "2026-12-15 23:06:47 [info] [CCD] LocalSessions.setFocusedSession: sessionId=null",
        ]
        XCTAssertTrue(Approval.needed(quick, org: "org-c", now: at("2026-12-15 23:06:47")))
        XCTAssertFalse(Approval.needed(quick, org: "org-c", now: at("2026-12-15 23:06:52")))
        XCTAssertTrue(Approval.needed(quick, org: "org-b", now: at("2026-12-15 23:06:52")), "another team's sign-in says nothing")
    }

    /// Desktop's page puts "no session" in front whenever it loads, approved or not.
    func testNoSessionInFrontIsNotASessionOpened() {
        let lines = blocked + ["2026-12-25 18:56:00 [info] [CCD] LocalSessions.setFocusedSession: sessionId=null"]
        XCTAssertTrue(Approval.needed(lines, org: "org-b", now: at("2026-12-25 18:57:00")))
    }

    /// Desktop names what it was busy with when it was slow; that opens no session either.
    func testAWarningThatNamesASessionCallIsNotASessionOpened() {
        let lines = blocked + ["2026-12-25 18:56:00 [warn] [event-loop-stall] main process blocked for 521ms (task LocalSessions.getSSHConfigs=114ms, wait:off, total 40)"]
        XCTAssertTrue(Approval.needed(lines, org: "org-b", now: at("2026-12-25 18:57:00")))
    }

    /// Most switches ask for nothing; a refused token alone (12-25 13:47, over in a second) or a
    /// window for another part of Desktop (12-26 15:47, Chrome's) is no reason to wait either.
    func testWithoutTheRefusalThereIsNothingToWaitFor() {
        let now = at("2026-12-26 16:00:00")
        XCTAssertFalse(Approval.needed([], org: "org-b", now: now))
        XCTAssertFalse(Approval.needed(["2026-12-26 15:43:19 [info] [oauth] failed to obtain oauth token for orgId=org-b (missing_client_attestation status=400)"], org: "org-b", now: now))
        XCTAssertFalse(Approval.needed(["2026-12-26 15:47:07 [info] [custom-3p:idp] silent authorize: opening { host: 'claude.ai', allowedOrigins: 1 }"], org: "org-b", now: now))
    }

    // MARK: the relay held until then

    private func item(_ id: String) -> Relay.Item {
        Relay.Item(sessionId: id, title: id, cwd: "", reason: "tasks", artifacts: [], message: "go on", marker: "m")
    }

    private func held(_ ids: [String]) -> HeldRelay {
        HeldRelay(since: at("2026-12-25 18:55:24"), org: "org-b",
                  plan: Relay.Plan(createdAt: "", from: "Team A", to: "Team B", sessions: ids.map(item),
                                   models: ids.map { Relay.ModelSet(sessionId: $0, title: $0, model: "claude-opus-5-6", from: nil) }))
    }

    func testAHeldRelayGoesOutOnceTheApprovalIsGiven() {
        let h = held(["local_a"])
        XCTAssertEqual(h.step(currentOrg: "org-b", lines: blocked, now: at("2026-12-25 19:00:00")), .wait)
        XCTAssertEqual(h.step(currentOrg: "org-b", lines: blocked + timedOut, now: at("2026-12-25 19:50:00")), .wait)
        XCTAssertEqual(h.step(currentOrg: "org-b", lines: blocked + timedOut + approved, now: at("2026-12-25 20:05:05")), .deliver)
    }

    /// Desktop started again before the approval: its page loads, then asks once more.
    func testARestartedDesktopThatAsksAgainIsStillWaitedFor() {
        let again = [
            "2026-12-25 19:20:00 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_a",
            "2026-12-25 19:20:01 [error] Cannot get base query config: oauth failed (approval_needed detail=<text len=36>)",
        ]
        XCTAssertEqual(held(["local_a"]).step(currentOrg: "org-b", lines: blocked + timedOut.prefix(1) + again, now: at("2026-12-25 19:30:00")), .wait)
    }

    func testAHeldRelayIsForItsOwnTeamOnly() {
        XCTAssertEqual(held(["local_a"]).step(currentOrg: "org-c", lines: approved, now: at("2026-12-25 20:05:05")), .drop)
        XCTAssertEqual(held(["local_a"]).step(currentOrg: nil, lines: approved, now: at("2026-12-25 20:05:05")), .wait)
    }

    /// A session the user has already told to go on, or that runs again, gets no second message.
    func testSessionsThatHaveGoneOnAreLeftOut() {
        let sent = [
            "2026-12-25 18:40:00 [info] LocalSessions.sendMessage: sessionId=local_a, messageLength=3",
            "2026-12-25 20:05:01 [info] LocalSessions.sendMessage: sessionId=local_b, messageLength=3",
        ]
        let left = held(["local_a", "local_b", "local_c"]).left(sent: sent, running: ["local_c"])
        XCTAssertEqual(left.sessions.map(\.sessionId), ["local_a"], "a message from before the switch does not count")
        XCTAssertEqual(left.models?.map(\.sessionId), ["local_a"])
    }

    func testAHeldRelaySurvivesARestartOfTheApp() throws {
        let h = held(["local_a"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        writeJSON(h, to: file)
        let back = try JSONDecoder().decode(HeldRelay.self, from: Data(contentsOf: file))
        XCTAssertEqual(back.org, "org-b")
        XCTAssertEqual(back.since, h.since)
        XCTAssertEqual(back.plan.sessions.map(\.sessionId), ["local_a"])
    }
}
