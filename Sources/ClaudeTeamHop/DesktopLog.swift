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

    /// The lines of a log file that hold any of `marks`, in file order. Searches the bytes
    /// instead of splitting the file into lines: the files hold tens of MB.
    static func lines(in url: URL, holding marks: [String]) -> [String] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return [] }
        let newline = UInt8(ascii: "\n")
        var found: [Data.Index: String] = [:]
        for mark in marks {
            let needle = Data(mark.utf8)
            var from = data.startIndex
            while from < data.endIndex, let hit = data.range(of: needle, in: from..<data.endIndex) {
                let start = data[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? data.startIndex
                let end = data[hit.upperBound...].firstIndex(of: newline) ?? data.endIndex
                found[start] = String(decoding: data[start..<end], as: UTF8.self)
                from = end
            }
        }
        return found.sorted { $0.key < $1.key }.map(\.value)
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
            for line in lines(in: f, holding: ["[LocalSessionManager] Org changed"]).reversed() {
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

    // MARK: - Org changes with their real time

    // Log lines carry wall-clock time with no zone, and the Mac may have moved to another time
    // zone since they were written. A log file's last line was written when the file was last
    // modified, so the difference between the two is how far that file's clock is from the
    // clock now (its "skew"); a file that starts with one skew and ends with another holds the
    // moment the clock changed.

    private static func lastDate(in data: Data) -> Date? {
        String(decoding: data.suffix(8192), as: UTF8.self).components(separatedBy: "\n").reversed().lazy.compactMap { date($0) }.first
    }

    /// How far the clock of the file's last lines is ahead of the clock now, to the quarter hour.
    static func endSkew(_ url: URL) -> TimeInterval {
        guard let h = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 8192 ? size - 8192 : 0)
        guard let last = lastDate(in: (try? h.readToEnd()) ?? Data()) else { return 0 }
        return skew(last, fileModified: Sessions.modified(url))
    }

    private static func skew(_ last: Date, fileModified: Date) -> TimeInterval {
        let s = (last.timeIntervalSince(fileModified) / 900).rounded() * 900
        return abs(s) <= 26 * 3600 ? s : 0   // time zones are at most 26 hours apart; more means the file was touched later
    }

    /// Wall-clock seconds of the time stamp that starts at `i`, with no time zone applied
    /// (only good for comparing one line with the next).
    private static func wallSeconds(_ data: Data, at i: Data.Index) -> Double? {
        guard data.endIndex - i >= 19 else { return nil }
        func num(_ from: Int, _ count: Int) -> Int? {
            var n = 0
            for k in 0..<count {
                let c = data[i + from + k]
                guard c >= 48, c <= 57 else { return nil }
                n = n * 10 + Int(c - 48)
            }
            return n
        }
        guard data[i + 4] == 45, data[i + 10] == 32, var y = num(0, 4), let m = num(5, 2), let d = num(8, 2),
              let hh = num(11, 2), let mm = num(14, 2), let ss = num(17, 2) else { return nil }
        if m <= 2 { y -= 1 }
        let era = y / 400, yoe = y - era * 400
        let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy
        return Double(days * 86_400 + hh * 3600 + mm * 60 + ss)
    }

    /// Where the wall clock changes inside a file: the line after the largest step backwards,
    /// or failing that after the longest silence (a move east looks like one).
    private static func clockChange(in data: Data) -> Data.Index {
        let newline = UInt8(ascii: "\n")
        var previous: Double?
        var back = (step: -300.0, at: Optional<Data.Index>.none), gap = (step: 0.0, at: Optional<Data.Index>.none)
        var i = data.startIndex
        while i < data.endIndex {
            if let w = wallSeconds(data, at: i) {
                if let p = previous {
                    if w - p < back.step { back = (w - p, i) }
                    if w - p > gap.step { gap = (w - p, i) }
                }
                previous = w
            }
            guard let nl = data[i...].firstIndex(of: newline) else { break }
            i = nl + 1
        }
        return back.at ?? gap.at ?? data.startIndex
    }

    /// The real time of a log file's first line, and every org change in it with its real time.
    /// `startSkew` is the skew the file begins with: the end skew of the file before it.
    /// Searches the bytes instead of parsing each line: the files hold tens of MB.
    static func orgChanges(in url: URL, startSkew: TimeInterval? = nil) -> (first: Date?, changes: [(at: Date, from: String, to: String)]) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return (nil, []) }
        let end = lastDate(in: data).map { skew($0, fileModified: Sessions.modified(url)) } ?? 0
        let start = startSkew ?? end
        let change = start == end ? data.startIndex : clockChange(in: data)
        let first = String(decoding: data.prefix(4096), as: UTF8.self).components(separatedBy: "\n").lazy.compactMap { date($0) }.first
        let needle = Data("[LocalSessionManager] Org changed from".utf8), newline = UInt8(ascii: "\n")
        var out: [(at: Date, from: String, to: String)] = []
        var from = data.startIndex
        while from < data.endIndex, let hit = data.range(of: needle, in: from..<data.endIndex) {
            let lineStart = data[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[hit.upperBound...].firstIndex(of: newline) ?? data.endIndex
            let line = String(decoding: data[lineStart..<lineEnd], as: UTF8.self)
            if let g = groups(orgChange, line), let t = date(line) {
                out.append((t.addingTimeInterval(-(lineStart < change ? start : end)), g[1], g[2]))
            }
            from = lineEnd
        }
        return (first?.addingTimeInterval(-start), out)
    }

    /// Desktop's latest org change: when it landed, and the orgs it went between.
    static func lastOrgChange(bytes: Int = 30_000_000) -> (at: Date, from: String, to: String)? {
        // Newest file first: a busy day can rotate the latest change out of main.log.
        for f in files() {
            for line in tail(f, bytes: bytes).reversed() where line.contains("Org changed") {
                if let g = groups(orgChange, line), let t = date(line) { return (t, g[1], g[2]) }
            }
        }
        return nil
    }

    // MARK: - Desktop's connection to Claude in Chrome

    /// Desktop's connection to the relay through which its sessions reach the Claude in Chrome
    /// extension. Desktop signs that connection in once, with the org it is on at that moment,
    /// and keeps it when it changes org afterwards; the relay pairs it only with an extension
    /// signed in to the same org. So after an org change the extension is reachable on the org
    /// of the connection, not on Desktop's own, until Desktop dials again.
    struct Bridge: Equatable {
        /// When the connection that is up was dialed; nil when none is up (the next one will
        /// carry the org Desktop is on when it dials).
        var dialedAt: Date?
        /// The org Desktop was on when it dialed.
        var org: String?
        /// Whether the relay has the extension on that connection.
        var extensionOn = false
    }

    private static let bridgeDial = "Connecting to bridge"
    /// After these no connection is up: it closed, went dead, or Desktop started anew.
    private static let bridgeDown = ["Bridge connection closed", "closing dead connection", "Bridge connect stuck", "MCP server registered"]
    private static func endsBridge(_ line: String) -> Bool { bridgeDown.contains { line.contains($0) } }

    /// The connection's state after `lines` (oldest first). `currentOrg` is the org Desktop is
    /// on now: the org of a connection that has no org change before or after it in `lines`.
    static func bridge(lines: [String], currentOrg: String?) -> Bridge {
        var out = Bridge()
        var org: String?
        for line in lines {
            if line.contains("[LocalSessionManager] Org changed") {
                guard let g = groups(orgChange, line) else { continue }
                // Dialed before the first org line: on the org this change leaves.
                if out.dialedAt != nil, out.org == nil { out.org = g[1] }
                org = g[2]
            } else if line.contains("[claude-in-chrome]") {
                if line.contains(bridgeDial) {
                    out = Bridge(dialedAt: date(line) ?? .distantPast, org: org)
                } else if endsBridge(line) {
                    out = Bridge()
                } else if out.dialedAt != nil {
                    if line.contains("Paired with Chrome extension") || line.contains("Chrome extension connected to bridge") {
                        out.extensionOn = true
                    } else if line.contains("Waiting for Chrome extension") || line.contains("Chrome extension disconnected from bridge") {
                        out.extensionOn = false
                    }
                }
            }
        }
        if out.dialedAt != nil, out.org == nil { out.org = currentOrg }
        return out
    }

    /// The connection's state now, from Desktop's log.
    static func bridge(files: [URL] = DesktopLog.files(), currentOrg: String? = DesktopLog.currentOrg()) -> Bridge {
        // Newest file first, back to the one that holds the latest dial or drop; then read oldest first.
        var chunks: [[String]] = []
        for f in files {
            let some = lines(in: f, holding: ["[claude-in-chrome]", "[LocalSessionManager] Org changed"])
            chunks.insert(some, at: 0)
            if some.contains(where: { $0.contains(bridgeDial) || endsBridge($0) }) { break }
        }
        return bridge(lines: Array(chunks.joined()), currentOrg: currentOrg)
    }

    /// Where each session's turns stand in Desktop's log.
    struct Turns: Equatable {
        /// Sessions with a turn started and not ended, and when it started.
        var open: [String: Date] = [:]
        /// When each session's latest turn ended.
        var ended: [String: Date] = [:]
        /// The open ones that only show start lines from right after Desktop opened the session,
        /// and when it did: they may have nothing to do.
        var opened: [String: Date] = [:]
    }

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let session = #"(local_[0-9a-f-]+)"#
    /// Desktop logs this whenever a session's Claude Code process starts a query: a turn the
    /// person or the app sent, and equally one the session starts by itself when a background
    /// command of its finishes. It also logs it when it has only opened a session and the process
    /// has nothing to do: `Turns.opened` marks those, for the transcript to settle.
    private static let turnStart = (mark: "Mapping internal session", re: regex(#"Mapping internal session \#(session) to CLI session"#))
    private static let opening = (mark: "Warming session", re: regex(#"Warming session \#(session)"#))
    private static let message = (mark: "LocalSessions.sendMessage", re: regex(#"LocalSessions\.sendMessage: sessionId=\#(session)"#))
    /// How long after opening a session its process logs its first start lines (6 s on 12-30).
    static let openingTime: TimeInterval = 20
    /// A turn is over at its "Query completed" line; a stopped turn has only its cycle line; and
    /// nothing runs in a session that was torn down, stopped, paused, disconnected or archived.
    private static let turnEnds: [(mark: String, re: NSRegularExpression)] = [
        ("Query completed for session", regex(#"\[Stop hook\] Query completed for session \#(session)"#)),
        ("cycle for", regex(#"\[CCD CycleHealth\] \S+ cycle for \#(session) \("#)),
        ("torn down", regex(#"Session \#(session) torn down"#)),
        ("Stopping session", regex(#"Stopping session \#(session)"#)),
        ("query iterator completed", regex(#"Session \#(session) query iterator completed"#)),
        ("Pausing session", regex(#"Pausing session \#(session)"#)),
        ("Idle timeout reached, disconnecting", regex(#"Idle timeout reached, disconnecting \#(session)"#)),
        ("Archived session", regex(#"Archived session \#(session)"#)),
    ]

    private static func first(_ re: NSRegularExpression, _ line: String) -> String? {
        guard let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let r = Range(m.range(at: 1), in: line) else { return nil }
        return String(line[r])
    }

    /// Every session's turns since `since`, from the start and end lines Desktop logs for them.
    /// Checked against 18 days of logs (2026-11-26 to 12-14): 3,804 start lines, and no end line
    /// without a start line before it. About half of all turns had no cycle around them, so the
    /// session record never showed them as open.
    static func turns(since: Date, files: [URL] = DesktopLog.files()) -> Turns {
        // Newest file first, back to the one that starts before `since`; then read oldest first.
        var chunks: [[String]] = []
        for f in files {
            let all = tail(f, bytes: 12_000_000)
            chunks.insert(all.filter { $0.contains("local_") || $0.contains("Org changed") }, at: 0)
            if let first = all.lazy.compactMap({ date($0) }).first, first < since { break }
        }
        var out = Turns()
        /// Sessions Desktop has opened that were sent nothing since, and when.
        var openedAt: [String: Date] = [:]
        for line in chunks.joined() {
            if line.contains(turnStart.mark) {
                guard let id = first(turnStart.re, line), let t = date(line), t >= since else { continue }
                let opened = openedAt[id].flatMap { t.timeIntervalSince($0) <= openingTime ? $0 : nil }
                if out.open[id] == nil {
                    out.open[id] = t
                    out.opened[id] = opened
                } else if opened == nil {
                    out.opened[id] = nil
                }
            } else if line.contains(opening.mark) {
                guard let id = first(opening.re, line), let t = date(line) else { continue }
                openedAt[id] = t
            } else if line.contains(message.mark) {
                guard let id = first(message.re, line) else { continue }
                openedAt[id] = nil
                out.opened[id] = nil
            } else if line.contains("[LocalSessionManager] Org changed") {
                // Changing org tears every session down.
                guard let t = date(line), t >= since else { continue }
                for id in out.open.keys { out.ended[id] = t }
                out.open.removeAll()
                out.opened.removeAll()
            } else if let end = turnEnds.first(where: { line.contains($0.mark) }) {
                guard let id = first(end.re, line), let t = date(line), t >= since else { continue }
                out.open[id] = nil
                out.opened[id] = nil
                openedAt[id] = nil
                out.ended[id] = t
            }
        }
        return out
    }

    /// Sessions that have put a permission prompt or a question to the person and have had no
    /// answer yet, with when they asked and for which tool. Desktop logs "Emitted tool
    /// permission request <id> for <tool> in session <session>" when it shows one (a question
    /// is a request for AskUserQuestion), and "Received permission response for <id>" or
    /// "Permission request <id> … aborted" when it ends. Only requests made at or after
    /// `since` count.
    static func awaitingPerson(since: Date, files: [URL] = DesktopLog.files()) -> [String: (at: Date, tool: String)] {
        // Newest file first, back to the one that starts before `since`; then read oldest first.
        var chunks: [[String]] = []
        for f in files {
            let all = tail(f, bytes: 12_000_000)
            chunks.insert(all.filter { $0.contains("ermission re") }, at: 0)
            if let first = all.lazy.compactMap({ date($0) }).first, first < since { break }
        }
        var open: [String: (session: String, at: Date, tool: String)] = [:]
        for line in chunks.joined() {
            if let g = groups(#"Emitted tool permission request (\S+) for (\S+) in session (local_[0-9a-f-]+)"#, line) {
                if let t = date(line), t >= since.addingTimeInterval(-2) { open[g[1]] = (g[3], t, g[2]) }
            } else if let g = groups(#"Received permission response for ([^:\s]+)"#, line)
                        ?? groups(#"Permission request (\S+) for \S+ aborted"#, line) {
                open[g[1]] = nil
            }
        }
        var out: [String: (at: Date, tool: String)] = [:]
        for r in open.values where (out[r.session]?.at ?? .distantPast) < r.at { out[r.session] = (r.at, r.tool) }
        return out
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

    /// Sessions whose process ended with the org change at `at`: the change closes every session
    /// that was open, busy or not, within a few seconds.
    static func closedSessions(in lines: [String], at: Date) -> [String] {
        var out: [String] = []
        for line in lines {
            guard let g = groups(#"Session (local_[0-9a-f-]+) query iterator completed"#, line), !out.contains(g[1]),
                  let t = date(line), t >= at.addingTimeInterval(-1), t <= at.addingTimeInterval(10) else { continue }
            out.append(g[1])
        }
        return out
    }

    /// Sessions whose latest cycle in the last `hours` ended on a usage limit and that have not
    /// had a healthy cycle since.
    static func limitBlockedSessions(hours: Double = 6) -> [String] {
        limitBlocked(hours: hours).map(\.id)
    }

    /// The same, each with Desktop's message for the limit ("You've hit your 5-hour limit · …",
    /// "… your Fable limit resets Dec 18 at 12pm …").
    static func limitBlocked(hours: Double = 6) -> [(id: String, message: String)] {
        limitBlocked(in: lines(since: Date().addingTimeInterval(-hours * 3600), bytes: 10_000_000))
    }

    static func limitBlocked(in lines: [String]) -> [(id: String, message: String)] {
        var blocked: [String: (at: Date, message: String)] = [:]
        for line in lines {
            if let g = groups(#"\[CCD CycleHealth\] (local_[0-9a-f-]+) api_error[^:]*: (.*)$"#, line),
               g[2].range(of: "limit|usage", options: [.regularExpression, .caseInsensitive]) != nil {
                blocked[g[1]] = (date(line) ?? .distantPast, g[2])
            } else if let g = groups(#"\[CCD CycleHealth\] healthy cycle for (local_[0-9a-f-]+)"#, line) {
                blocked[g[1]] = nil
            }
        }
        return blocked.sorted { $0.value.at < $1.value.at }.map { (id: $0.key, message: $0.value.message) }
    }

    /// Whether a limit message is about a model's own week ("your Fable limit"), one of `models`.
    static func byModel(_ message: String, models: [String]) -> Bool {
        models.contains { message.range(of: "\($0) limit", options: .caseInsensitive) != nil }
    }
}
