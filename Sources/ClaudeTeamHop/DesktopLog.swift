import Foundation

/// Reads Claude Desktop's main.log. Every signal ClaudeTeamHop verifies against comes from here:
/// the current org, the moment an org switch lands, and which sessions it interrupted.
enum DesktopLog {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func files() -> [URL] {
        (0...6).map { $0 == 0 ? Paths.desktopLog : Paths.desktopLogDir.appendingPathComponent("main\($0).log") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func tail(_ url: URL, bytes: Int) -> [String] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? h.seek(toOffset: start)
        let data = (try? h.readToEnd()) ?? Data()
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    static func date(_ line: String) -> Date? {
        guard line.count >= 19 else { return nil }
        return formatter.date(from: String(line.prefix(19)))
    }

    /// Lines of main.log written at or after `since` (log time has 1 s resolution).
    static func lines(since: Date, bytes: Int = 6_000_000) -> [String] {
        let floor = since.addingTimeInterval(-1)
        return tail(Paths.desktopLog, bytes: bytes).filter { (date($0) ?? .distantPast) >= floor }
    }

    static func groups(_ pattern: String, _ line: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: line).map { String(line[$0]) } ?? ""
        }
    }

    static let orgChange = #"\[LocalSessionManager\] Org changed from ([0-9a-f-]{36}) to ([0-9a-f-]{36})"#

    /// The org Desktop is on: the target of its latest "Org changed" line,
    /// else the org of the default Claude Code login (Desktop keeps it in step).
    static func currentOrg() -> String? {
        for f in files() {
            for line in tail(f, bytes: 12_000_000).reversed() {
                if let g = groups(orgChange, line) { return g[2] }
            }
        }
        let state = readJSON(Paths.home.appendingPathComponent(".claude.json"))
        return (state?["oauthAccount"] as? [String: Any])?["organizationUuid"] as? String
    }

    /// The org Desktop moved to after `since` (the target of the first "Org changed" line).
    static func waitForOrgChange(since: Date, timeout: TimeInterval) -> String? {
        waitFor(timeout, every: 0.5) {
            lines(since: since).lazy.compactMap { groups(orgChange, $0)?[2] }.first
        }
    }

    /// Desktop's latest org change: when it landed, and the orgs it went between.
    static func lastOrgChange(bytes: Int = 30_000_000) -> (at: Date, from: String, to: String)? {
        for line in tail(Paths.desktopLog, bytes: bytes).reversed() {
            if let g = groups(orgChange, line), let t = date(line) { return (t, g[1], g[2]) }
        }
        return nil
    }

    /// Sessions the switch hurt, as far as Desktop's log says, with why: "interrupted" (cut off
    /// mid-turn) or "tasks" (its background tasks — monitors, polls, watchers — were stopped).
    /// The log does not name every session an org change cuts off mid-turn; `Sessions.openTurns`
    /// finds those from the session records.
    static func affectedSessions(since: Date, bytes: Int = 6_000_000) -> [(id: String, reason: String)] {
        var out: [(id: String, reason: String)] = []
        for line in lines(since: since, bytes: bytes) {
            if let g = groups(#"(local_[0-9a-f-]+): torn down in mid-turn \(([a-z_]+)\)"#, line), g[2] != "archive" {
                if let i = out.firstIndex(where: { $0.id == g[1] }) { out[i].reason = "interrupted" }
                else { out.append((g[1], "interrupted")) }
            } else if let g = groups(#"Session (local_[0-9a-f-]+) torn down with [0-9]+ live task"#, line),
                      !out.contains(where: { $0.id == g[1] }) {
                out.append((g[1], "tasks"))
            }
        }
        return out
    }

    /// Sessions whose latest cycle in the last `hours` ended on a usage limit and that have not
    /// had a healthy cycle since.
    static func limitBlockedSessions(hours: Double = 6) -> [String] {
        let since = Date().addingTimeInterval(-hours * 3600)
        var blocked: [String: Date] = [:]
        for line in lines(since: since, bytes: 10_000_000) {
            if let g = groups(#"\[CCD CycleHealth\] (local_[0-9a-f-]+) api_error .*(limit|usage)"#, line) {
                blocked[g[1]] = date(line)
            } else if let g = groups(#"\[CCD CycleHealth\] healthy cycle for (local_[0-9a-f-]+)"#, line) {
                blocked[g[1]] = nil
            }
        }
        return blocked.sorted { $0.value < $1.value }.map(\.key)
    }
}
