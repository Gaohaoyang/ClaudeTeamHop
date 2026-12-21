import XCTest
@testable import ClaudeTeamHop

/// 12-21 17:27: the relay reached three sessions, but the team's Fable was used up, so each turn
/// it started ended at once on "You've hit your Fable limit". After the free reset they sat
/// there: relay-missed looked only for sessions the switch cut off, and those had "moved on".
final class MissedRelayTests: XCTestCase {
    private let cut: [(id: String, reason: String)] = [("local_a", "tasks"), ("local_b", "turn")]

    func testSessionsStoppedOnALimitAreContinuedToo() {
        let m = Relay.missed(cut: [], limited: ["local_a", "local_c"], named: [], running: [])
        XCTAssertEqual(m.cut.map(\.id), [])
        XCTAssertEqual(m.limited, ["local_a", "local_c"])
    }

    /// The relay already gave it the message (with its queued ones); it stopped on the limit
    /// after that, so it is told about the limit and its queued messages are not sent again.
    func testASessionCutOffAndThenStoppedOnALimitIsContinuedForTheLimit() {
        let m = Relay.missed(cut: cut, limited: ["local_a"], named: [], running: [])
        XCTAssertEqual(m.cut.map(\.id), ["local_b"])
        XCTAssertEqual(m.limited, ["local_a"])
    }

    func testRunningSessionsAreLeftAlone() {
        let m = Relay.missed(cut: cut, limited: ["local_c"], named: ["local_d"], running: ["local_b", "local_c", "local_d"])
        XCTAssertEqual(m.cut.map(\.id), ["local_a"])
        XCTAssertEqual(m.limited, [])
    }

    func testNamedSessionsAreAdded() {
        let m = Relay.missed(cut: [], limited: ["local_a"], named: ["local_a", "local_e", "not an id"], running: [])
        XCTAssertEqual(m.cut.map(\.id), ["local_e"])
        XCTAssertEqual(m.limited, ["local_a"])
    }
}
