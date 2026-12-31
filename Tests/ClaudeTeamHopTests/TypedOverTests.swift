import XCTest
@testable import ClaudeTeamHop

/// 12-30 23:44: the user was typing while the relay brought session after session to the front.
/// The keys landed in two prompt boxes, the relay left those sessions alone because of the text,
/// and never came back to them.
final class TypedOverTests: XCTestCase {
    // MARK: a pause in typing comes first

    private func wait(_ idle: [TimeInterval], limit: TimeInterval = 60) -> (paused: Bool, slept: TimeInterval) {
        var readings = idle[...], slept: TimeInterval = 0
        let paused = Typing.waitForPause(3, limit: limit, idle: { readings.count > 1 ? readings.removeFirst() : readings.first! }, sleep: { slept += $0 })
        return (paused, slept)
    }

    func testNothingIsWaitedForWhenNobodyTypes() {
        let r = wait([120])
        XCTAssertTrue(r.paused)
        XCTAssertEqual(r.slept, 0)
    }

    func testASessionIsOpenedOnlyAfterAPauseInTyping() {
        let r = wait([0.2, 0.1, 1.5, 2.5, 3.1])
        XCTAssertTrue(r.paused)
        XCTAssertGreaterThan(r.slept, 0)
    }

    func testSomeoneWhoNeverStopsTypingDoesNotHoldTheRelayForever() {
        let r = wait([0.1], limit: 60)
        XCTAssertFalse(r.paused)
        XCTAssertEqual(r.slept, 60, accuracy: 1)
    }

    // MARK: sessions left alone are kept

    private func item(_ id: String, note: String? = nil) -> Relay.Item {
        Relay.Item(sessionId: id, title: id, cwd: "", reason: "tasks", artifacts: [], message: "go on", marker: "m",
                   modelNote: note, needsModel: note == nil ? nil : true)
    }
    private func change(_ id: String) -> Relay.ModelSet { Relay.ModelSet(sessionId: id, title: id, model: "claude-opus-5-6", from: nil) }
    private func plan(_ ids: [String], models: [String] = []) -> Relay.Plan {
        Relay.Plan(createdAt: "", from: "Team A", to: "Team B", sessions: ids.map { item($0) }, models: models.isEmpty ? nil : models.map(change))
    }
    private let since = Date(timeIntervalSince1970: 1_800_000_000)
    private func held(_ ids: [String], models: [String] = []) -> HeldRelay {
        HeldRelay(since: since, org: "org-b", plan: plan(ids, models: models), boxes: true)
    }

    func testWhatTheBoxesKeptBackIsWhatIsLeft() {
        let left = Relay.leftover(plan(["a", "b", "c"], models: ["a", "b", "c"]), sessions: [item("b")], models: ["b", "c"])
        XCTAssertEqual(left?.sessions.map(\.sessionId), ["b"])
        XCTAssertEqual(left?.models?.map(\.sessionId), ["b", "c"])
        XCTAssertNil(Relay.leftover(plan(["a"], models: ["a"]), sessions: [], models: []))
    }

    /// The model went through and the message did not: the message is of use without another change.
    func testAMessageLeftAfterItsModelChangeNoLongerNeedsIt() {
        let left = Relay.leftover(plan(["a"], models: ["a"]), sessions: [item("a", note: "now on Opus")], models: [])
        XCTAssertNil(left?.sessions.first?.needsModel)
        XCTAssertNil(left?.sessions.first?.modelNote)
        XCTAssertNil(left?.models)
    }

    func testAKeptSessionGoesOnOnceItIsInFrontWithAnEmptyBox() {
        let h = held(["a", "b"])
        func step(_ front: String?, _ text: String?, idle: TimeInterval = 30, org: String? = "org-b") -> HeldRelay.Step {
            h.boxStep(currentOrg: org, front: front, text: text, idle: idle)
        }
        XCTAssertEqual(step("a", "\n"), .deliver)
        XCTAssertEqual(step("a", "oa'k"), .wait, "the text is the user's to clear")
        XCTAssertEqual(step("a", nil), .wait, "a box that cannot be read is not an empty one")
        XCTAssertEqual(step("a", "", idle: 1), .wait, "just cleared: the user may be about to type")
        XCTAssertEqual(step("c", ""), .wait)
        XCTAssertEqual(step(nil, nil), .wait)
        XCTAssertEqual(step("a", "", org: nil), .wait)
        XCTAssertEqual(step("a", "", org: "org-c"), .drop)
    }

    func testOnlyTheSessionInFrontIsTakenOut() {
        let h = held(["a", "b"], models: ["a"])
        XCTAssertEqual(h.only(["a"])?.plan.sessions.map(\.sessionId), ["a"])
        XCTAssertEqual(h.only(["a"])?.plan.models?.map(\.sessionId), ["a"])
        XCTAssertEqual(h.without(["a"])?.plan.sessions.map(\.sessionId), ["b"])
        XCTAssertNil(h.without(["a"])?.plan.models)
        XCTAssertNil(h.without(["a", "b"]))
        XCTAssertEqual(h.without(["a"])?.boxes, true)
    }

    /// A second relay on the same team adds to what the first one kept; the newer message wins.
    func testKeptSessionsAddUpOnTheSameTeamOnly() {
        let later = since.addingTimeInterval(600)
        let more = HeldRelay.adding(plan(["b", "c"]), org: "org-b", since: later, to: held(["a", "b"]))
        XCTAssertEqual(more.plan.sessions.map(\.sessionId), ["a", "b", "c"])
        XCTAssertEqual(more.since, later)
        XCTAssertEqual(more.boxes, true)
        XCTAssertEqual(HeldRelay.adding(plan(["c"]), org: "org-c", since: later, to: held(["a"])).plan.sessions.map(\.sessionId), ["c"])
        XCTAssertEqual(HeldRelay.adding(plan(["c"]), org: "org-b", since: later, to: nil).plan.sessions.map(\.sessionId), ["c"])
    }

    /// A file from before this one has no `boxes`: it waits for the approval, as it did.
    func testAnOlderHeldRelayStillWaitsForTheApproval() throws {
        let old = #"{"since": 0, "org": "org-b", "plan": {"createdAt": "", "from": "A", "to": "B", "sessions": []}}"#
        XCTAssertTrue(try JSONDecoder().decode(HeldRelay.self, from: Data(old.utf8)).waitsForApproval)
        XCTAssertFalse(held(["a"]).waitsForApproval)
    }

    // MARK: a session that was only opened is not at work

    private func request(_ time: String) -> String { #"{"type":"api-request","sessionId":"s","timestamp":"\#(time)"}"# }

    func testAnOpenedSessionIsAtWorkOnceItAsksTheModel() {
        let opened = ISO8601DateFormatter().date(from: "2026-12-31T04:44:59Z")!
        let before = request("2026-12-31T04:39:50.922Z"), after = request("2026-12-31T04:45:07.100Z")
        let note = #"{"type":"user","message":{"content":"<task-notification>"},"timestamp":"2026-12-31T04:45:05.109Z"}"#
        // Claude Code writes this by itself when it opens a session that was cut off.
        let filler = #"{"type":"assistant","message":{"model":"<synthetic>"},"timestamp":"2026-12-31T04:45:01.000Z"}"#
        XCTAssertEqual(Sessions.worked([before, filler, note], since: opened), false)
        XCTAssertEqual(Sessions.worked([before, note, after], since: opened), true)
        XCTAssertNil(Sessions.worked([note], since: opened), "a transcript without such lines says nothing")
    }
}
