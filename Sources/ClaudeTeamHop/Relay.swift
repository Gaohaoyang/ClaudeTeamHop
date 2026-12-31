import AppKit

/// After a switch, sessions that were cut off (or stuck on a usage limit) get a message asking
/// them to continue and to check their artifacts. ClaudeTeamHop opens each session in Desktop, puts
/// the message in its prompt box and presses Send, as the user would. (Messages sent from another
/// session are not used: a session in a different permission mode holds or refuses them.)
enum Relay {
    struct Artifact: Codable { var url: String; var title: String; var sourcePath: String? }
    struct Item: Codable {
        var sessionId: String
        var title: String
        var cwd: String
        var reason: String
        var artifacts: [Artifact]
        var message: String
        /// Text that appears in the target's transcript once the message has really arrived.
        var marker: String
        var transcript: String?
        /// Messages that were waiting in the session's queue when it was cut off, added to `message`.
        var queued: Int?
        /// Said in the message when the session's model changed first (`Plan.models`).
        var modelNote: String? = nil
        /// The message is of no use unless that change went through: the model it is on is used up.
        var needsModel: Bool? = nil
    }
    /// A session's model to change before any message goes out (`Models`).
    struct ModelSet: Codable, Equatable {
        var sessionId: String
        var title: String
        var model: String
        /// The model it was on.
        var from: String?
    }
    struct Plan: Codable {
        var createdAt: String
        var from: String
        var to: String
        var sessions: [Item]
        var models: [ModelSet]? = nil
    }

    static func sessionRecord(_ id: String, preferOrg: String) -> [String: Any]? {
        let root = Paths.desktopData.appendingPathComponent("claude-code-sessions")
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(atPath: root.path) else { return nil }
        for acct in accounts {
            let preferred = root.appendingPathComponent(acct).appendingPathComponent(preferOrg).appendingPathComponent("\(id).json")
            if let j = readJSON(preferred) { return j }
        }
        for acct in accounts {
            let acctDir = root.appendingPathComponent(acct)
            for org in (try? fm.contentsOfDirectory(atPath: acctDir.path)) ?? [] {
                if let j = readJSON(acctDir.appendingPathComponent(org).appendingPathComponent("\(id).json")) { return j }
            }
        }
        return nil
    }

    /// `pages` is what the session should do about the pages it published (`Artifacts.advice`).
    static func message(from: String, to: String, reason: String, pages: String) -> String {
        // Claude Code brings a session's timers back when it opens; setting them again doubles them.
        let timers = "先用 CronList 看一眼，还在就不要重建，没有了再按原来的设置建"
        if reason == "timers" {
            return "【Team 切换】刚刚从 \(from) 切到了 \(to)，你设的定时任务随切换停了一会儿。会话重新打开后它们会自己恢复：\(timers)。"
                + "停着的时候错过的那一轮现在补一次，已经做完的事不用重做。\n" + pages
        }
        let why: String
        switch reason {
        case "limit": why = "你之前因为额度用完停下了，现在换到了有额度的 team"
        case "tasks": why = "你开着的后台任务（监控、轮询、定时检查之类）随切换停掉了"
        default: why = "你上一轮在切换时被中断了"
        }
        var text = "【Team 切换】刚刚从 \(from) 切到了 \(to)，\(why)。请沿着刚才的内容继续。"
        text += "你之前在后台跑的东西都随切换停掉了：本地服务（dev server、预览服务器等）请重新启动，后台跑着的监控和轮询请按原来的设置重新打开。定时任务会自己恢复：\(timers)。\n"
        text += pages
        return text
    }

    /// The Claude Code transcript (~/.claude/projects/<folder>/<cli id>.jsonl) behind a session record.
    static func transcriptPath(_ rec: [String: Any]?) -> String? {
        guard let cli = rec?["cliSessionId"] as? String else { return nil }
        let root = Paths.home.appendingPathComponent(".claude/projects")
        for dir in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            let f = root.appendingPathComponent(dir).appendingPathComponent("\(cli).jsonl")
            if FileManager.default.fileExists(atPath: f.path) { return f.path }
        }
        return nil
    }

    static func tailText(_ path: String, bytes: UInt64 = 4_000_000) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > bytes ? size - bytes : 0)
        guard let data = try? h.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)  // the cut may split a line; that line does not parse and is skipped
    }

    /// Messages the user sent while the session was busy that it never got to: the transcript
    /// records each one entering the queue ("enqueue") and leaving it ("dequeue" / "remove").
    /// A session cut off mid-turn loses its queue, so what is still in it has to be sent again.
    /// Only entries from the last `window` before `at` count, so an old leftover is not resent.
    static func queuedMessages(_ path: String?, at: Date, window: TimeInterval = 3600) -> [String] {
        guard let path, let text = tailText(path) else { return [] }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var pending: [String] = []
        for line in text.split(separator: "\n") where line.contains("queue-operation") {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  obj["type"] as? String == "queue-operation", let op = obj["operation"] as? String,
                  let when = (obj["timestamp"] as? String).flatMap({ iso.date(from: $0) }),
                  when >= at.addingTimeInterval(-window), when <= at.addingTimeInterval(5) else { continue }
            switch op {
            case "enqueue": pending.append((obj["content"] as? String) ?? "")
            case "dequeue", "remove": if !pending.isEmpty { pending.removeFirst() }
            default: pending.removeAll()
            }
        }
        return pending
    }

    /// True once `item.marker` shows up in a user entry near the end of its transcript
    /// (transcripts reach hundreds of MB, so only the tail is read).
    static func delivered(_ item: Item) -> Bool {
        guard let path = item.transcript, let text = tailText(path) else { return false }
        return text.split(separator: "\n").contains { line in
            line.contains(item.marker) && !line.contains("\"type\":\"assistant\"")
        }
    }

    /// Waits for every message to arrive; returns the items still missing.
    static func waitForDelivery(_ plan: Plan, timeout: TimeInterval) -> [Item] {
        var missing = plan.sessions
        let deadline = Date().addingTimeInterval(timeout)
        while !missing.isEmpty && Date() < deadline {
            Thread.sleep(forTimeInterval: 5)
            missing.removeAll(where: delivered)
        }
        return missing
    }

    /// `cutAt` is when the org change landed; sessions it cut off get their lost queue back.
    /// The sessions a resend goes to: the ones the switch log found, plus any named by hand
    /// (`local_…` ids; a session the log missed), each once. A named session that is mid-turn
    /// again (`running`) is left out: it has been continued already.
    static func adding(_ named: [String], to found: [(id: String, reason: String)],
                       running: Set<String> = []) -> [(id: String, reason: String)] {
        var all = found
        for id in named where id.hasPrefix("local_") && !running.contains(id) && !all.contains(where: { $0.id == id }) {
            all.append((id: id, reason: "turn"))
        }
        return all
    }

    /// The sessions still to continue after a switch: those it cut off, those whose latest turn
    /// stopped on a usage limit (the relay reached them, but the team was out of room), and those
    /// named by hand; none that runs now. One in both of the first two is continued for the limit:
    /// its queued messages went with the relay before.
    static func missed(cut: [(id: String, reason: String)], limited: [String], named: [String],
                       running: Set<String>) -> (cut: [(id: String, reason: String)], limited: [String]) {
        let limited = limited.filter { !running.contains($0) }
        let left = cut.filter { !running.contains($0.id) && !limited.contains($0.id) }
        return (adding(named.filter { !limited.contains($0) }, to: left, running: running), limited)
    }

    static func makePlan(to: Team, affected: [(id: String, reason: String)], limited: [String], fromName: String,
                         relayID: String, cutAt: Date? = nil) -> Plan {
        var items: [Item] = []
        let cfg = Config.load()
        lazy var pages = Artifacts.pages()
        let marker = "接力编号 \(relayID)"
        let ordered = affected + limited.filter { id in !affected.contains { $0.id == id } }.map { (id: $0, reason: "limit") }
        for (id, reason) in ordered {
            let rec = sessionRecord(id, preferOrg: to.orgUuid ?? "")
            if (rec?["isArchived"] as? Bool) == true { continue }
            let arts = ((rec?["publishedArtifacts"] as? [[String: Any]]) ?? []).compactMap { a -> Artifact? in
                guard let url = a["url"] as? String else { return nil }
                return Artifact(url: url, title: (a["title"] as? String) ?? url, sourcePath: a["sourcePath"] as? String)
            }
            let title = (rec?["title"] as? String) ?? id
            let transcript = transcriptPath(rec)
            let advice = arts.isEmpty ? "本会话没有发布过页面（artifact），不用处理。"
                : Artifacts.advice(for: arts.map(\.url), in: to.orgUuid ?? "", pages: pages, name: { cfg.name(of: $0) })
            var text = message(from: fromName, to: to.name, reason: reason, pages: advice)
            let queued = reason == "limit" ? [] : (cutAt.map { queuedMessages(transcript, at: $0) } ?? [])
            let readable = queued.filter { !$0.isEmpty }
            if !queued.isEmpty {
                Log.info("「\(title)」被打断时还有 \(queued.count) 条排队消息没处理" + (readable.count < queued.count ? "（其中 \(queued.count - readable.count) 条读不出原文）" : "") + "，附在继续消息里")
                text += "\n\n另外，切换时你还有 \(queued.count) 条排队中的消息没来得及处理"
                text += readable.isEmpty ? "，但原文读不出来，请提醒用户重发。" : "，原文附在下面，请一并处理；如果某条你其实已经处理过，就忽略它。"
                if !readable.isEmpty && readable.count < queued.count { text += "还有 \(queued.count - readable.count) 条读不出原文，请提醒用户重发。" }
                for (i, q) in readable.enumerated() {
                    text += "\n\n—— 排队消息 \(i + 1) 开始 ——\n\(q)\n—— 排队消息 \(i + 1) 结束 ——"
                }
                text += "\n\n"
            }
            items.append(Item(sessionId: id, title: title,
                              cwd: (rec?["cwd"] as? String) ?? "",
                              reason: reason,
                              artifacts: arts,
                              message: text + "（\(marker)）",
                              marker: marker,
                              transcript: transcript,
                              queued: queued.isEmpty ? nil : queued.count))
        }
        return Plan(createdAt: Log.stamp(), from: fromName, to: to.name, sessions: items)
    }

    /// Puts model changes on a plan: each changed session that gets a message is told about it.
    /// `back`: the sessions go back to the model they were on.
    static func with(_ changes: [ModelSet], _ plan: Plan, back: Bool) -> Plan {
        var plan = plan
        plan.models = changes.isEmpty ? nil : changes
        for c in changes {
            guard let i = plan.sessions.firstIndex(where: { $0.sessionId == c.sessionId }) else { continue }
            plan.sessions[i].modelNote = Models.note(c, back: back)
            plan.sessions[i].needsModel = back ? nil : true
        }
        return plan
    }

    /// What is left of `plan` when the prompt boxes held text: these messages, and the model
    /// changes of these sessions. nil when that is nothing.
    static func leftover(_ plan: Plan, sessions: [Item], models: Set<String>) -> Plan? {
        var left = plan
        let changes = (plan.models ?? []).filter { models.contains($0.sessionId) }
        left.models = changes.isEmpty ? nil : changes
        left.sessions = sessions.map { item in
            // Its model has changed: the message already says so and needs nothing more.
            var item = item
            if !models.contains(item.sessionId) { item.modelNote = nil; item.needsModel = nil }
            return item
        }
        return left.sessions.isEmpty && left.models == nil ? nil : left
    }

    enum Outcome: Equatable { case sent, draft, failed(String) }

    /// The session Desktop has in front, from its log.
    static func focusedSession(bytes: Int = 6_000_000) -> String? {
        for line in DesktopLog.tail(Paths.desktopLog, bytes: bytes).reversed() where line.contains("setFocusedSession") {
            guard let g = DesktopLog.groups(#"setFocusedSession: sessionId=(local_[0-9a-f-]+|null)"#, line) else { continue }
            guard let t = DesktopLog.date(line), t >= Date().addingTimeInterval(-86_400) else { return nil }
            return g[1] == "null" ? nil : g[1]
        }
        return nil
    }

    /// What the prompt box Desktop shows now holds; nil when there is none.
    static func boxText() -> String? {
        guard let app = Desktop.app else { return nil }
        let ax = AX.appElement(app)
        return promptBox(ax).map(AX.value)
    }

    private static func promptBox(_ ax: AXUIElement) -> AXUIElement? {
        AX.first(in: AX.windows(ax)) { AX.role($0) == "AXTextArea" && AX.label($0) == "Prompt" }
    }

    /// Brings `id` to the front of Desktop and returns its prompt box.
    static func open(_ id: String, ax: AXUIElement) -> AXUIElement? {
        let t = Date()
        run("/usr/bin/open", ["claude://claude.ai/epitaxy/\(id)"], timeout: 15)
        // Desktop logs the focus change; when the session is already in front it logs nothing new.
        let shown = waitFor(10, every: 0.5) {
            DesktopLog.lines(since: t.addingTimeInterval(-1)).contains { $0.contains("setFocusedSession: sessionId=\(id)") } ? true : nil
        }
        guard shown != nil || focusedSession(bytes: 30_000_000) == id else { return nil }
        return waitFor(8, every: 0.5) { promptBox(ax) }
    }

    /// Types `item.message` into its session's prompt box and presses Send. A box that already
    /// holds text (a draft, or words Desktop gave back after the interruption) is left alone.
    static func send(_ item: Item, ax: AXUIElement) -> Outcome {
        type(item.message, into: item.sessionId, ax: ax, written: item.marker,
             logged: "LocalSessions.sendMessage: sessionId=\(item.sessionId)")
    }

    /// Opens session `id`, puts `text` in its prompt box and presses Send. Done once the box shows
    /// `written` and Desktop's log has a line with `logged` after the press. It first waits for a
    /// pause in the user's typing, which would go into the box.
    static func type(_ text: String, into id: String, ax: AXUIElement, written: String, logged: String) -> Outcome {
        let asked = Date()
        let paused = Typing.waitForPause()
        let waited = Date().timeIntervalSince(asked)
        if waited >= 1 { Log.info("你在打字，等了 \(mmss(waited)) 再打开会话" + (paused ? "" : "（还没停，不再等）")) }
        guard let box = open(id, ax: ax) else { return .failed("打不开这个会话或找不到输入框") }
        if !AX.value(box).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .draft }
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, text as CFString)
        guard waitFor(3, every: 0.3, { AX.value(box).contains(written) ? true : nil }) != nil else {
            return .failed("消息没写进输入框")
        }
        let button = waitFor(5, every: 0.5) {
            AX.first(in: AX.windows(ax)) { AX.role($0) == "AXButton" && ["Send", "Send message", "发送"].contains(AX.label($0)) && AX.enabled($0) }
        }
        let t = Date()
        guard let button, AX.press(button) else { return .failed("找不到或按不下发送按钮") }
        let seen = waitFor(10, every: 0.5) {
            DesktopLog.lines(since: t.addingTimeInterval(-1)).contains { $0.contains(logged) } ? true : nil
        }
        return seen != nil ? .sent : .failed("按了发送，但 Desktop 没有记下")
    }

    /// Sends every message, checks each one reached its transcript, then puts back the session
    /// that was in front. Returns a one-line report. Sessions left alone because their box holds
    /// text are kept (`HeldRelay`) and go on once it is empty; `keep: false` drops them.
    static func deliver(_ plan: Plan, keep: Bool = true) -> String {
        guard let app = Desktop.app else { return "Desktop 没在运行" }
        let ax = AX.appElement(app)
        let before = focusedSession()
        var sent: [Item] = [], drafts: [Item] = [], failed: [String] = []
        // Models first, so that the messages run on the model they are meant for.
        let models = Models.apply(plan.models ?? [], ax: ax)
        for var item in plan.sessions {
            if models.drafts.contains(item.sessionId) {
                drafts.append(item)  // the box that kept the model from changing
                Log.info("接力 \(item.title)：\(Outcome.draft)")
                continue
            }
            if let note = item.modelNote {
                if models.done.contains(item.sessionId) {
                    let tail = "（\(item.marker)）"
                    if item.message.hasSuffix(tail) { item.message = String(item.message.dropLast(tail.count)) + "\n" + note + tail }
                } else if item.needsModel == true {
                    failed.append("\(item.title)（模型没换成，没发继续消息）")
                    continue
                }
            }
            var outcome = send(item, ax: ax)
            if case .failed = outcome { Thread.sleep(forTimeInterval: 2); outcome = send(item, ax: ax) }
            switch outcome {
            case .sent: sent.append(item)
            case .draft: drafts.append(item)
            case .failed(let why): failed.append("\(item.title)（\(why)）")
            }
            Log.info("接力 \(item.title)：\(outcome)")
        }
        let unseen = waitForDelivery(Plan(createdAt: plan.createdAt, from: plan.from, to: plan.to, sessions: sent), timeout: 30)
        failed += unseen.map { "\($0.title)（对话记录里没看到）" }
        if let before, !plan.sessions.contains(where: { $0.sessionId == before }) { _ = open(before, ax: ax) }
        var text = plan.sessions.isEmpty ? "" : "已送达 \(sent.count - unseen.count)/\(plan.sessions.count)"
        if let m = models.text { text += (text.isEmpty ? "" : "；") + m }
        var kept = false
        if keep, let rest = leftover(plan, sessions: drafts, models: models.drafts), let org = DesktopLog.currentOrg() {
            HeldRelay.keep(rest, org: org)
            kept = true
            let titles = Policy.names(drafts.isEmpty ? (rest.models ?? []).map(\.title) : drafts.map(\.title))
            notify("ClaudeTeamHop · 有会话还没继续", String("\(titles)的输入框里有字，我没动。打开它、清空输入框，我就让它继续。".prefix(220)))
        }
        if !drafts.isEmpty { text += "；输入框里有字、先没发" + (kept ? "（打开它并清空后自动继续）" : "") + "：" + Policy.names(drafts.map(\.title)) }
        if text.hasPrefix("；") { text.removeFirst() }
        if !failed.isEmpty { text += "；没送到：" + failed.joined(separator: "、") }
        return text
    }
}
