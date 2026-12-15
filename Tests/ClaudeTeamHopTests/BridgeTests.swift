import XCTest
@testable import ClaudeTeamHop

/// Desktop reaches the Claude in Chrome extension through one connection to Claude's relay. It
/// signs that connection in with the org it is on when it dials and keeps it across an org
/// change, so the extension is reachable on the connection's org, not on Desktop's own.
final class BridgeTests: XCTestCase {
    var dir: URL!
    let t0 = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 7200).rounded())
    let a = "aaaaaaaa-0000-4000-8000-000000000001"
    let b = "bbbbbbbb-0000-4000-8000-000000000002"
    let c = "cccccccc-0000-4000-8000-000000000003"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("teamhop-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    /// A log line stamped `seconds` after t0, the way Desktop writes it (local wall clock).
    func line(_ seconds: TimeInterval, _ text: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(f.string(from: t0.addingTimeInterval(seconds))) [info] \(text)"
    }
    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    func orgChange(_ s: TimeInterval, _ from: String, _ to: String) -> String {
        line(s, "[LocalSessionManager] Org changed from \(from) to \(to), reinitializing sessions")
    }
    func dial(_ s: TimeInterval) -> String {
        line(s, "[claude-in-chrome] Connecting to bridge: wss://bridge.example/chrome/dddddddd-0000-4000-8000-000000000004")
    }
    func paired(_ s: TimeInterval) -> String { line(s, "[claude-in-chrome] Paired with Chrome extension (duration: 482ms)") }
    func noExtension(_ s: TimeInterval) -> String { line(s, "[claude-in-chrome] Waiting for Chrome extension to connect (duration: 301ms)") }
    func extensionJoined(_ s: TimeInterval) -> String { line(s, "[claude-in-chrome] Chrome extension connected to bridge") }
    func extensionLeft(_ s: TimeInterval) -> String {
        line(s, "[claude-in-chrome] Chrome extension disconnected from bridge (deviceId=eeeeeeee-0000-4000-8000-000000000005, selected=eeeeeeee-0000-4000-8000-000000000005)")
    }
    func closed(_ s: TimeInterval) -> String { line(s, "[claude-in-chrome] Bridge connection closed (code: 1006, duration: 7556433ms)") }
    func toolCall(_ s: TimeInterval) -> String { line(s, "[claude-in-chrome] Already connected and authenticated") }
    func desktopStarted(_ s: TimeInterval) -> String { line(s, "[claude-in-chrome] MCP server registered") }
    func write(_ name: String, _ lines: [String]) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: reading the connection from Desktop's log

    func testAConnectionKeepsTheOrgItWasDialedOnWhenDesktopChangesOrg() {
        let lines = [orgChange(0, c, a), dial(10), paired(11), toolCall(50), orgChange(100, a, b)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: b),
                       DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: true))
    }

    func testTheExtensionLeavingTheConnectionIsSeen() {
        let lines = [orgChange(0, c, a), dial(10), paired(11), orgChange(100, a, b), extensionLeft(112)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: b),
                       DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: false))
    }

    func testAConnectionDialedAfterTheOrgChangeCarriesTheNewOrg() {
        let lines = [orgChange(0, c, a), dial(10), paired(11), orgChange(100, a, b), extensionLeft(112),
                     closed(200), dial(203), paired(204)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: b),
                       DesktopLog.Bridge(dialedAt: at(203), org: b, extensionOn: true))
    }

    func testBetweenACloseAndTheNextDialNoConnectionIsUp() {
        let lines = [orgChange(0, c, a), dial(10), paired(11), orgChange(100, a, b), closed(200)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: b), DesktopLog.Bridge())
    }

    func testADesktopRestartDropsTheConnection() {
        let lines = [orgChange(0, c, a), dial(10), paired(11), desktopStarted(60)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: a), DesktopLog.Bridge())
    }

    func testAConnectionDialedBeforeTheFirstOrgLineWasDialedOnTheOrgThatChangeLeft() {
        let lines = [dial(10), paired(11), orgChange(100, a, b)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: b),
                       DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: true))
    }

    func testWithNoOrgLineAtAllTheConnectionIsOnTheOrgDesktopIsOnNow() {
        let lines = [dial(10), noExtension(11)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: a),
                       DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: false))
    }

    func testAnExtensionThatJoinsLaterIsSeen() {
        let lines = [orgChange(0, c, a), dial(10), noExtension(11), extensionJoined(40)]
        XCTAssertEqual(DesktopLog.bridge(lines: lines, currentOrg: a),
                       DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: true))
    }

    func testItReadsBackToTheLogFileThatHoldsTheDial() throws {
        let older = try write("main1.log", [orgChange(0, c, a), dial(10), paired(11)])
        let newest = try write("main.log", [toolCall(500), orgChange(600, a, b), extensionLeft(612), toolCall(700)])
        XCTAssertEqual(DesktopLog.bridge(files: [newest, older], currentOrg: b),
                       DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: false))
    }

    func testItStopsAtTheNewestLogFileThatHoldsADial() throws {
        let older = try write("main1.log", [orgChange(0, c, a), dial(10), paired(11)])
        let newest = try write("main.log", [closed(500), dial(503), paired(504)])
        // The older file's org line is not read, so the org is the one Desktop is on now.
        XCTAssertEqual(DesktopLog.bridge(files: [newest, older], currentOrg: b),
                       DesktopLog.Bridge(dialedAt: at(503), org: b, extensionOn: true))
    }

    // MARK: what a switch does with Chrome

    func testChromeStaysOnTheOrgDesktopsConnectionStillCarries() {
        let bridge = DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: true)
        XCTAssertEqual(Switcher.chromeStep(target: b, bridge: bridge, extensionOrg: a), .hold(org: a))
    }

    func testChromeMovesAtOnceWhenDesktopHasNoConnectionUp() {
        XCTAssertEqual(Switcher.chromeStep(target: b, bridge: DesktopLog.Bridge(), extensionOrg: a), .move)
    }

    func testChromeMovesAtOnceWhenTheConnectionIsAlreadyOnTheTarget() {
        let bridge = DesktopLog.Bridge(dialedAt: at(10), org: b, extensionOn: false)
        XCTAssertEqual(Switcher.chromeStep(target: b, bridge: bridge, extensionOrg: a), .move)
    }

    func testChromeMovesAtOnceWhenItIsNotOnTheConnectionsOrgAnyway() {
        let bridge = DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: false)
        XCTAssertEqual(Switcher.chromeStep(target: b, bridge: bridge, extensionOrg: c), .move)
        XCTAssertEqual(Switcher.chromeStep(target: b, bridge: bridge, extensionOrg: nil), .move)
    }

    // MARK: following later

    func testAHeldChromeWaitsWhileDesktopKeepsTheOldConnection() {
        let bridge = DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: true)
        XCTAssertFalse(Switcher.followDue(held: a, bridge: bridge, desktopOrg: b))
    }

    func testAHeldChromeFollowsOnceDesktopHasDialedAgainOrHasNoConnection() {
        let redialed = DesktopLog.Bridge(dialedAt: at(203), org: b, extensionOn: false)
        XCTAssertTrue(Switcher.followDue(held: a, bridge: redialed, desktopOrg: b))
        XCTAssertTrue(Switcher.followDue(held: a, bridge: DesktopLog.Bridge(), desktopOrg: b))
    }

    func testAHoldEndsWhenDesktopIsBackOnTheHeldOrg() {
        let bridge = DesktopLog.Bridge(dialedAt: at(10), org: a, extensionOn: true)
        XCTAssertTrue(Switcher.followDue(held: a, bridge: bridge, desktopOrg: a))
    }

    // MARK: the switch report

    func testAReportWrittenBeforeThisFieldExistedStillDecodes() throws {
        let old = """
        {"affected":[],"chrome":"扩展已跟到 B（未重启 Chrome）","chromeOk":true,"connectors":"未检查","desktop":"已切到 B（未重启）",
         "desktopOk":true,"from":"A","limitBlocked":[],"relay":"无需接力","seconds":49,"sessionSync":"未同步",
         "startedAt":"2026-01-01 00:00:00","summary":"已切到 B","to":"B"}
        """
        let report = try JSONDecoder().decode(SwitchReport.self, from: Data(old.utf8))
        XCTAssertNil(report.chromeHeldOn)
        XCTAssertTrue(report.chromeOk)
    }

    func testClosingAHoldRewritesTheChromePartOfTheReport() {
        var report = SwitchReport(startedAt: "2026-01-01 00:00:00", trigger: "命令行", from: "A", to: "B", toOrg: b,
                                  desktop: "已切到 B（未重启）", desktopOk: true, chrome: "扩展先留在 A", chromeOk: true, chromeHeldOn: a,
                                  affected: [], limitBlocked: [], relay: "无需接力", relayPlan: nil, connectors: "未检查",
                                  sessionSync: "未同步", seconds: 9, summary: "已切到 B｜Desktop：已切到 B（未重启）｜Chrome：扩展先留在 A｜登录：不需要")
        report.closeHold(chrome: "扩展已跟到 B", ok: true)
        XCTAssertNil(report.chromeHeldOn)
        XCTAssertEqual(report.chrome, "扩展已跟到 B")
        XCTAssertEqual(report.summary, "已切到 B｜Desktop：已切到 B（未重启）｜Chrome：扩展已跟到 B｜登录：不需要")
    }
}
