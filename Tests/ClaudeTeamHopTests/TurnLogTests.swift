import XCTest
@testable import ClaudeTeamHop

/// Desktop's log marks where each turn of a session starts and where it ends.
final class TurnLogTests: XCTestCase {
    var dir: URL!
    let t0 = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 7200).rounded())
    let a = "local_aaaaaaaa-0000-4000-8000-000000000001"
    let b = "local_bbbbbbbb-0000-4000-8000-000000000002"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("teamhop-turns-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    /// A log line stamped `seconds` after t0, the way Desktop writes it (local wall clock).
    func line(_ seconds: TimeInterval, _ text: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(f.string(from: t0.addingTimeInterval(seconds))) [info] \(text)"
    }
    func started(_ s: TimeInterval, _ id: String) -> String {
        line(s, "Mapping internal session \(id) to CLI session cccccccc-0000-4000-8000-000000000003")
    }
    func completed(_ s: TimeInterval, _ id: String) -> String {
        line(s, "[Stop hook] Query completed for session \(id)")
    }
    func cycle(_ s: TimeInterval, _ id: String, _ seconds: Int, _ health: String = "healthy") -> String {
        line(s, "[CCD CycleHealth] \(health) cycle for \(id) (\(seconds)s, hadFirstResponse=true)")
    }
    func write(_ name: String, _ lines: [String]) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testATurnWithAStartLineAndNoEndLineIsOpen() throws {
        let log = try write("main.log", [line(0, "something else"), started(10, a)])
        let turns = DesktopLog.turns(since: t0, files: [log])
        XCTAssertEqual(turns.open, [a: at(10)])
        XCTAssertTrue(turns.ended.isEmpty)
    }

    func testTheNormalEndLineClosesATurn() throws {
        let log = try write("main.log", [started(10, a), completed(70, a)])
        let turns = DesktopLog.turns(since: t0, files: [log])
        XCTAssertTrue(turns.open.isEmpty)
        XCTAssertEqual(turns.ended, [a: at(70)])
    }

    /// A background command finishes after a turn ends and the session starts its next turn by
    /// itself: Desktop logs the start line alone, with no cycle around it.
    func testATurnASessionStartsByItselfIsOpen() throws {
        let log = try write("main.log", [
            started(10, a), completed(370, a), cycle(372, a, 364),
            started(373, a),
        ])
        let turns = DesktopLog.turns(since: t0, files: [log])
        XCTAssertEqual(turns.open, [a: at(373)])
        XCTAssertEqual(turns.ended, [a: at(372)])
    }

    /// A stopped turn has no "Query completed" line; its cycle line is what ends it.
    func testACycleLineClosesAStoppedTurn() throws {
        let log = try write("main.log", [started(10, a), cycle(95, a, 85, "unhealthy")])
        let turns = DesktopLog.turns(since: t0, files: [log])
        XCTAssertTrue(turns.open.isEmpty)
        XCTAssertEqual(turns.ended, [a: at(95)])
    }

    func testEveryWayASessionStopsClosesItsTurn() throws {
        let endings = [
            "[CCD] Session \(a) torn down with 2 live task(s) — settling as stopped (exited)",
            "Stopping session \(a)",
            "Session \(a) query iterator completed",
            "[CCD] Pausing session \(a) (governor_evict)",
            "[WarmLifecycle:preview] Idle timeout reached, disconnecting \(a)",
            "Archived session \(a)",
        ]
        for (i, ending) in endings.enumerated() {
            let log = try write("main-\(i).log", [started(10, a), started(15, b), line(20, ending)])
            let turns = DesktopLog.turns(since: t0, files: [log])
            XCTAssertEqual(turns.open, [b: at(15)], ending)
            XCTAssertEqual(turns.ended, [a: at(20)], ending)
        }
    }

    func testLinesFromBeforeTheWindowAreIgnored() throws {
        let log = try write("main.log", [started(10, a), started(700, b)])
        XCTAssertEqual(DesktopLog.turns(since: at(600), files: [log]).open, [b: at(700)])
    }

    /// Changing org tears every session down, whatever its turn was doing.
    func testAnOrgChangeEndsEveryOpenTurn() throws {
        let log = try write("main.log", [
            started(10, a), started(20, b),
            line(30, "[LocalSessionManager] Org changed from 11111111-0000-4000-8000-000000000000 to 22222222-0000-4000-8000-000000000000, reinitializing sessions"),
            started(40, b),
        ])
        let turns = DesktopLog.turns(since: t0, files: [log])
        XCTAssertEqual(turns.open, [b: at(40)])
        XCTAssertEqual(turns.ended[a], at(30))
    }

    // MARK: sessions Desktop only opened

    func opened(_ s: TimeInterval, _ id: String) -> String { line(s, "[CCD] Warming session \(id)") }
    func sent(_ s: TimeInterval, _ id: String) -> String { line(s, "[info] LocalSessions.sendMessage: sessionId=\(id), messageLength=9") }

    /// 12-30 23:45: Desktop opened a session whose background tasks had been stopped. Its process
    /// logged start lines for the notes about them and then did nothing.
    func testAStartLineRightAfterOpeningIsMarked() throws {
        let log = try write("main.log", [opened(10, a), started(16, a), started(16, a), started(17, b)])
        let turns = DesktopLog.turns(since: t0, files: [log])
        XCTAssertEqual(turns.open, [a: at(16), b: at(17)])
        XCTAssertEqual(turns.opened, [a: at(10)])
    }

    func testAMessageOrALaterStartMakesItATurn() throws {
        let log = try write("main.log", [opened(10, a), started(16, a), sent(18, a), started(18, a),
                                         opened(10, b), started(12, b), started(60, b)])
        let turns = DesktopLog.turns(since: t0, files: [log])
        XCTAssertEqual(turns.open, [a: at(16), b: at(12)])
        XCTAssertTrue(turns.opened.isEmpty)
    }

    func testAMessageBeforeTheFirstStartLineMakesItATurnToo() throws {
        let log = try write("main.log", [opened(10, a), sent(12, a), started(13, a), opened(20, b), started(21, b), completed(30, b), started(31, b)])
        XCTAssertTrue(DesktopLog.turns(since: t0, files: [log]).opened.isEmpty)
    }

    func testATurnIsFollowedAcrossARotatedLog() throws {
        let older = try write("main1.log", [started(10, a), started(20, b)])
        let newer = try write("main.log", [completed(300, b), line(310, "something else")])
        // Newest first, as DesktopLog.files() lists them.
        let turns = DesktopLog.turns(since: t0, files: [newer, older])
        XCTAssertEqual(turns.open, [a: at(10)])
        XCTAssertEqual(turns.ended, [b: at(300)])
    }
}

/// What one look at the current team concludes about its sessions.
final class ReadingTests: XCTestCase {
    var root: URL!
    let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
    var floor: Date { now.addingTimeInterval(-86_400) }   // Desktop started, or last changed org, a day ago

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("teamhop-reading-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    var folder: URL { root.appendingPathComponent("account").appendingPathComponent("here") }

    func write(_ id: String, _ record: [String: Any]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: record).write(to: folder.appendingPathComponent("local_\(id).json"))
    }
    func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    func ms(_ secondsAgo: TimeInterval) -> Double { ago(secondsAgo).timeIntervalSince1970 * 1000 }
    func read(turns: DesktopLog.Turns = .init(), asks: [String: (at: Date, tool: String)] = [:],
              previous: [Sessions.Running] = [], worked: Bool? = nil) -> Sessions.Reading {
        Sessions.reading(org: "here", floor: floor, turns: turns, asks: { _ in asks }, previous: previous,
                         worked: { _, _ in worked }, at: now, root: root)
    }
    /// A session that the look `seen` seconds ago found mid-turn.
    func was(_ id: String, _ title: String, since: TimeInterval, seen: TimeInterval = 15) -> Sessions.Running {
        Sessions.Running(id: id, title: title, since: ago(since), seen: ago(seen))
    }

    func testASessionTheLogShowsMidTurnCountsWithoutAnOpenTurnInItsRecord() throws {
        try write("selfstarted", ["title": "Started by a finished background command"])
        try write("idle", ["title": "Idle"])
        let r = read(turns: .init(open: ["local_selfstarted": ago(40)]))
        XCTAssertEqual(r.working.map(\.id), ["local_selfstarted"])
        XCTAssertEqual(r.working.first?.title, "Started by a finished background command")
        XCTAssertEqual(r.working.first?.since, ago(40))
    }

    func testASessionTheLogShowsMidTurnCountsEvenWhenItsRecordCannotBeRead() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{ not a record".utf8).write(to: folder.appendingPathComponent("local_broken.json"))
        let r = read(turns: .init(open: ["local_broken": ago(4900), "local_norecord": ago(30)]))
        XCTAssertEqual(r.working.map(\.id), ["local_broken", "local_norecord"])
    }

    /// Opened, start lines logged, nothing asked of the model since: there is nothing to wait for.
    func testASessionThatWasOnlyOpenedIsNotRunning() throws {
        try write("opened", ["title": "Opened"])
        let turns = DesktopLog.Turns(open: ["local_opened": ago(240)], opened: ["local_opened": ago(246)])
        XCTAssertTrue(read(turns: turns, worked: false).waitFor.isEmpty)
        XCTAssertTrue(read(turns: turns, previous: [was("local_opened", "Opened", since: 240)], worked: false).waitFor.isEmpty)
        XCTAssertTrue(read(turns: turns, worked: false).evidence.contains("「Opened」"))
        XCTAssertEqual(read(turns: turns, worked: true).working.map(\.id), ["local_opened"])
        XCTAssertEqual(read(turns: turns, worked: nil).working.map(\.id), ["local_opened"], "not known: it counts")
        XCTAssertEqual(read(turns: .init(open: ["local_opened": ago(240)]), worked: false).working.map(\.id), ["local_opened"], "not just opened: the log is right")
    }

    func testASessionOpenedAMomentAgoStillCounts() throws {
        try write("opened", ["title": "Opened"])
        let r = read(turns: .init(open: ["local_opened": ago(4)], opened: ["local_opened": ago(6)]), worked: false)
        XCTAssertEqual(r.working.map(\.id), ["local_opened"])
    }

    func testAnOpenTurnInTheRecordCountsWhateverTheTranscriptSays() throws {
        try write("opened", ["title": "Opened", "turnOpenAt": ms(240)])
        let r = read(turns: .init(open: ["local_opened": ago(240)], opened: ["local_opened": ago(246)]), worked: false)
        XCTAssertEqual(r.working.map(\.id), ["local_opened"])
    }

    func testAnArchivedSessionIsNotRunningWhateverTheLogSays() throws {
        try write("archived", ["title": "Archived", "isArchived": true])
        try write("live", ["title": "Live"])
        let r = read(turns: .init(open: ["local_archived": ago(40), "local_live": ago(20)]))
        XCTAssertEqual(r.working.map(\.id), ["local_live"])
    }

    func testATurnBeganAtTheEarlierOfWhatTheRecordAndTheLogSay() throws {
        try write("both", ["title": "Both", "turnOpenAt": ms(100)])
        let r = read(turns: .init(open: ["local_both": ago(97)]))
        XCTAssertEqual(r.working.map(\.id), ["local_both"])
        XCTAssertEqual(r.working.first?.since.timeIntervalSince1970 ?? 0, ago(100).timeIntervalSince1970, accuracy: 0.01)
    }

    /// 2026-12-14 00:59: a session 81 minutes into a turn was read as "not running" once, and the
    /// switch went ahead. Not reading a session as running does not show that its turn ended.
    func testASessionSeenRunningIsNotFinishedUntilTheLogShowsItsTurnEnded() throws {
        let r = read(previous: [was("local_long", "Long turn", since: 4900)])
        XCTAssertTrue(r.working.isEmpty)
        XCTAssertEqual(r.unconfirmed.map(\.id), ["local_long"])
        XCTAssertEqual(r.waitFor.map(\.id), ["local_long"])
    }

    func testAnEndLineSinceTheLastLookMeansItFinished() throws {
        let r = read(turns: .init(ended: ["local_long": ago(5)]),
                     previous: [was("local_long", "Long turn", since: 4900), was("local_other", "Other", since: 300)])
        XCTAssertEqual(r.unconfirmed.map(\.id), ["local_other"])
        XCTAssertEqual(r.waitFor.map(\.id), ["local_other"])
    }

    /// The end line of an earlier turn says nothing about the turn seen running afterwards.
    func testAnEndLineFromBeforeTheLastLookProvesNothing() throws {
        let r = read(turns: .init(ended: ["local_long": ago(60)]), previous: [was("local_long", "Long turn", since: 50)])
        XCTAssertEqual(r.unconfirmed.map(\.id), ["local_long"])
    }

    /// A session that has gone quiet keeps the time it was last seen running, so an end line
    /// that turns up later still confirms it.
    func testAnEndLineThatTurnsUpLaterStillConfirms() throws {
        let first = read(previous: [was("local_long", "Long turn", since: 4900, seen: 30)])
        XCTAssertEqual(first.waitFor.map(\.id), ["local_long"])
        let second = read(turns: .init(ended: ["local_long": ago(20)]), previous: first.waitFor)
        XCTAssertTrue(second.waitFor.isEmpty)
    }

    func testASessionStillRunningIsListedOnce() throws {
        try write("long", ["title": "Long turn", "turnOpenAt": ms(4900)])
        let r = read(previous: [was("local_long", "Long turn", since: 4900)])
        XCTAssertEqual(r.working.map(\.id), ["local_long"])
        XCTAssertEqual(r.working.first?.seen, now)
        XCTAssertTrue(r.unconfirmed.isEmpty)
        XCTAssertEqual(r.waitFor.map(\.id), ["local_long"])
    }

    func testASessionNowStoppedAtAQuestionIsNotWaitedFor() throws {
        try write("asking", ["title": "Asking", "turnOpenAt": ms(300)])
        let r = read(asks: ["local_asking": (at: ago(100), tool: "AskUserQuestion")],
                     previous: [was("local_asking", "Asking", since: 300)])
        XCTAssertEqual(r.asking.map(\.id), ["local_asking"])
        XCTAssertTrue(r.waitFor.isEmpty)
    }

    func testTheEvidenceSaysWhatWasReadAndWhatWasAssumed() throws {
        try write("working", ["title": "Working", "turnOpenAt": ms(60)])
        let r = read(turns: .init(open: ["local_selfstarted": ago(20)], ended: ["local_done": ago(5)]),
                     previous: [was("local_gone", "Gone quiet", since: 500), was("local_done", "Done", since: 400)])
        XCTAssertTrue(r.evidence.contains("记录里 1 个"), r.evidence)
        XCTAssertTrue(r.evidence.contains("日志里 1 个"), r.evidence)
        XCTAssertTrue(r.evidence.contains("「Done」"), r.evidence)
        XCTAssertTrue(r.evidence.contains("「Gone quiet」"), r.evidence)
    }
}
