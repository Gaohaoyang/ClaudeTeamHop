import XCTest
@testable import ClaudeTeamHop

/// `relay-missed <session id>…`: a stopped session the switch log does not list (12-15: one the
/// app itself had stopped just before the switch) can be named and gets the same message.
final class NamedRelayTests: XCTestCase {
    func testASessionNamedByHandJoinsTheOnesTheLogFound() {
        let all = Relay.adding(["local_b"], to: [(id: "local_a", reason: "tasks")])
        XCTAssertEqual(all.map(\.id), ["local_a", "local_b"])
        XCTAssertEqual(all.map(\.reason), ["tasks", "turn"])
    }

    func testASessionTheLogAlreadyFoundKeepsItsReasonAndIsNotAddedTwice() {
        let all = Relay.adding(["local_a", "local_b", "local_b"], to: [(id: "local_a", reason: "tasks")])
        XCTAssertEqual(all.map(\.id), ["local_a", "local_b"])
        XCTAssertEqual(all.first?.reason, "tasks")
    }

    /// 12-15: between the dry run and the real one the user had restarted the session themself.
    func testANamedSessionThatIsRunningAgainIsLeftOut() {
        let all = Relay.adding(["local_a", "local_b"], to: [], running: ["local_a"])
        XCTAssertEqual(all.map(\.id), ["local_b"])
    }

    func testOtherArgumentsAreNotTakenForSessions() {
        XCTAssertTrue(Relay.adding(["relay-missed", "--dry-run"], to: []).isEmpty)
    }
}
