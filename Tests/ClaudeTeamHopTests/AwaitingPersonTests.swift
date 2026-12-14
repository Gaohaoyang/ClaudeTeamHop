import XCTest
@testable import ClaudeTeamHop

/// Sessions stopped at a permission prompt or a question do not count as running.
final class AwaitingPersonTests: XCTestCase {
    var dir: URL!
    let t0 = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 7200).rounded())
    let a = "local_aaaaaaaa-0000-4000-8000-000000000001"
    let b = "local_bbbbbbbb-0000-4000-8000-000000000002"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("teamhop-logs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    /// A log line stamped `seconds` after t0, the way Desktop writes it (local wall clock).
    func line(_ seconds: TimeInterval, _ text: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(f.string(from: t0.addingTimeInterval(seconds))) [info] \(text)"
    }
    func asked(_ s: TimeInterval, _ id: String, _ tool: String, _ session: String) -> String {
        line(s, "Emitted tool permission request \(id) for \(tool) in session \(session)")
    }
    func answered(_ s: TimeInterval, _ id: String, _ tool: String) -> [String] {
        [line(s, "LocalSessions.respondToToolPermission: requestId=\(id), decision=once, hasUpdatedInput=true"),
         line(s, "Received permission response for \(id): once (tool: \(tool))")]
    }
    func write(_ name: String, _ lines: [String]) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testAnUnansweredQuestionOrPromptMeansWaiting() throws {
        let log = try write("main.log", [
            line(0, "something else"),
            asked(10, "req-1", "AskUserQuestion", a),
            asked(20, "req-2", "mcp__some__tool", b),
        ])
        let waiting = DesktopLog.awaitingPerson(since: t0, files: [log])
        XCTAssertEqual(waiting[a]?.tool, "AskUserQuestion")
        XCTAssertEqual(waiting[a]?.at, t0.addingTimeInterval(10))
        XCTAssertEqual(waiting[b]?.tool, "mcp__some__tool")
    }

    func testAnsweredAndAbortedRequestsAreOver() throws {
        let log = try write("main.log", [
            asked(10, "req-1", "AskUserQuestion", a)] + answered(40, "req-1", "AskUserQuestion") + [
            asked(50, "req-2", "mcp__some__tool", b),
            line(90, "Permission request req-2 for mcp__some__tool aborted"),
        ])
        XCTAssertTrue(DesktopLog.awaitingPerson(since: t0, files: [log]).isEmpty)
    }

    func testOnlyTheLatestOpenRequestOfASessionCounts() throws {
        let log = try write("main.log", [
            asked(10, "req-1", "AskUserQuestion", a)] + answered(40, "req-1", "AskUserQuestion") + [
            asked(60, "req-2", "mcp__some__tool", a),
        ])
        let waiting = DesktopLog.awaitingPerson(since: t0, files: [log])
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting[a]?.tool, "mcp__some__tool")
        XCTAssertEqual(waiting[a]?.at, t0.addingTimeInterval(60))
    }

    func testRequestsFromBeforeTheWindowAreIgnored() throws {
        let log = try write("main.log", [asked(10, "req-1", "AskUserQuestion", a)])
        XCTAssertTrue(DesktopLog.awaitingPerson(since: t0.addingTimeInterval(600), files: [log]).isEmpty)
    }

    func testARequestIsFollowedAcrossARotatedLog() throws {
        let older = try write("main1.log", [
            asked(10, "req-1", "AskUserQuestion", a),
            asked(20, "req-2", "AskUserQuestion", b),
        ])
        let newer = try write("main.log", answered(300, "req-1", "AskUserQuestion") + [line(310, "something else")])
        // Newest first, as DesktopLog.files() lists them.
        let waiting = DesktopLog.awaitingPerson(since: t0, files: [newer, older])
        XCTAssertEqual(Array(waiting.keys), [b])
    }

    func testAStoppedTurnIsNotWorking() {
        let turn = t0.addingTimeInterval(100)
        let open = [Sessions.Running(id: a, title: "Asks", since: turn), Sessions.Running(id: b, title: "Works", since: turn)]
        let parts = Sessions.split(open, asks: [a: (at: turn.addingTimeInterval(30), tool: "AskUserQuestion")])
        XCTAssertEqual(parts.working.map(\.id), [b])
        XCTAssertEqual(parts.asking.map(\.id), [a])
        XCTAssertEqual(parts.asking[0].askText, "停在提问上")
    }

    func testARequestFromAnEarlierTurnDoesNotStopThisOne() {
        // The request was never answered (Desktop quit); the session has since started a new turn.
        let turn = t0.addingTimeInterval(1000)
        let open = [Sessions.Running(id: a, title: "Resumed", since: turn)]
        let parts = Sessions.split(open, asks: [a: (at: turn.addingTimeInterval(-600), tool: "mcp__some__tool")])
        XCTAssertEqual(parts.working.map(\.id), [a])
        XCTAssertTrue(parts.asking.isEmpty)
    }
}
