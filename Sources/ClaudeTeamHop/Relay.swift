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
    }
    struct Plan: Codable {
        var createdAt: String
        var from: String
        var to: String
        var sessions: [Item]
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

    static func message(from: String, to: String, reason: String, artifacts: [Artifact]) -> String {
        let why: String
        switch reason {
        case "limit": why = "你之前因为额度用完停下了，现在换到了有额度的 team"
        case "tasks": why = "你开着的后台任务（监控、轮询、定时检查之类）随切换停掉了"
        default: why = "你上一轮在切换时被中断了"
        }
        var text = "【Team 切换】刚刚从 \(from) 切到了 \(to)，\(why)。请沿着刚才的内容继续。"
        text += "你之前在后台跑的东西都随切换停掉了：本地服务（dev server、预览服务器等）请重新启动，监控、轮询、/loop、定时检查请按原来的设置重新打开。\n"
        if artifacts.isEmpty {
            text += "本会话没有发布过 artifact，不用迁移。"
        } else {
            let list = artifacts.map { a in "「\(a.title)」\(a.url)" + (a.sourcePath.map { "（源文件 \($0)）" } ?? "") }
            text += "另外检查本会话发布过的 artifact 要不要在当前 team 里重新创建：\(list.joined(separator: "；"))。"
            text += "在 \(from) 发布的 artifact 到了 \(to) 只能看、不能改：接下来还要更新的，用本地源文件在当前 team 重新发布"
            text += "（如果当前 team 里已有你迁过来的副本，就更新那一份，不要重复建），并把新链接换到引用它的地方（任务单、文档、PR 描述等）；"
            text += "已经定稿、不再修改的不用动。最后用一句话说明迁了哪些。"
        }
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

    /// True once `item.marker` shows up in a user entry near the end of its transcript
    /// (transcripts reach hundreds of MB, so only the tail is read).
    static func delivered(_ item: Item) -> Bool {
        guard let path = item.transcript, let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 4_000_000 ? size - 4_000_000 : 0)
        guard let data = try? h.readToEnd() else { return false }
        let text = String(decoding: data, as: UTF8.self)  // the cut may split a character; that line is ignored anyway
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

    static func makePlan(to: Team, affected: [(id: String, reason: String)], limited: [String], fromName: String,
                         relayID: String) -> Plan {
        var items: [Item] = []
        let marker = "接力编号 \(relayID)"
        let ordered = affected + limited.filter { id in !affected.contains { $0.id == id } }.map { (id: $0, reason: "limit") }
        for (id, reason) in ordered {
            let rec = sessionRecord(id, preferOrg: to.orgUuid ?? "")
            if (rec?["isArchived"] as? Bool) == true { continue }
            let arts = ((rec?["publishedArtifacts"] as? [[String: Any]]) ?? []).compactMap { a -> Artifact? in
                guard let url = a["url"] as? String else { return nil }
                return Artifact(url: url, title: (a["title"] as? String) ?? url, sourcePath: a["sourcePath"] as? String)
            }
            items.append(Item(sessionId: id,
                              title: (rec?["title"] as? String) ?? id,
                              cwd: (rec?["cwd"] as? String) ?? "",
                              reason: reason,
                              artifacts: arts,
                              message: message(from: fromName, to: to.name, reason: reason, artifacts: arts) + "（\(marker)）",
                              marker: marker,
                              transcript: transcriptPath(rec)))
        }
        return Plan(createdAt: Log.stamp(), from: fromName, to: to.name, sessions: items)
    }

    enum Outcome: Equatable { case sent, draft, failed(String) }

    /// The session Desktop has in front, from its log.
    static func focusedSession() -> String? {
        for line in DesktopLog.lines(since: Date().addingTimeInterval(-86_400)).reversed() {
            if let g = DesktopLog.groups(#"setFocusedSession: sessionId=(local_[0-9a-f-]+)"#, line) { return g[1] }
        }
        return nil
    }

    /// Brings `id` to the front of Desktop and returns its prompt box.
    static func open(_ id: String, ax: AXUIElement) -> AXUIElement? {
        let t = Date()
        run("/usr/bin/open", ["claude://claude.ai/epitaxy/\(id)"], timeout: 15)
        let shown = waitFor(10, every: 0.5) {
            DesktopLog.lines(since: t.addingTimeInterval(-1)).contains { $0.contains("setFocusedSession: sessionId=\(id)") } ? true : nil
        }
        guard shown != nil else { return nil }
        return waitFor(8, every: 0.5) {
            AX.first(in: AX.windows(ax)) { AX.role($0) == "AXTextArea" && AX.label($0) == "Prompt" }
        }
    }

    /// Types `item.message` into its session's prompt box and presses Send. A box that already
    /// holds text (a draft, or words Desktop gave back after the interruption) is left alone.
    static func send(_ item: Item, ax: AXUIElement) -> Outcome {
        guard let box = open(item.sessionId, ax: ax) else { return .failed("打不开这个会话或找不到输入框") }
        if !AX.value(box).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .draft }
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, item.message as CFString)
        guard waitFor(3, every: 0.3, { AX.value(box).contains(item.marker) ? true : nil }) != nil else {
            return .failed("消息没写进输入框")
        }
        let button = waitFor(5, every: 0.5) {
            AX.first(in: AX.windows(ax)) { AX.role($0) == "AXButton" && ["Send", "Send message", "发送"].contains(AX.label($0)) && AX.enabled($0) }
        }
        let t = Date()
        guard let button, AX.press(button) else { return .failed("找不到或按不下发送按钮") }
        let logged = waitFor(10, every: 0.5) {
            DesktopLog.lines(since: t.addingTimeInterval(-1)).contains { $0.contains("LocalSessions.sendMessage: sessionId=\(item.sessionId)") } ? true : nil
        }
        return logged != nil ? .sent : .failed("按了发送，但 Desktop 没有记下这条消息")
    }

    /// Sends every message, checks each one reached its transcript, then puts back the session
    /// that was in front. Returns a one-line report.
    static func deliver(_ plan: Plan) -> String {
        guard let app = Desktop.app else { return "Desktop 没在运行" }
        let ax = AX.appElement(app)
        let before = focusedSession()
        var sent: [Item] = [], drafts: [String] = [], failed: [String] = []
        for item in plan.sessions {
            var outcome = send(item, ax: ax)
            if case .failed = outcome { Thread.sleep(forTimeInterval: 2); outcome = send(item, ax: ax) }
            switch outcome {
            case .sent: sent.append(item)
            case .draft: drafts.append(item.title)
            case .failed(let why): failed.append("\(item.title)（\(why)）")
            }
            Log.info("接力 \(item.title)：\(outcome)")
        }
        let unseen = waitForDelivery(Plan(createdAt: plan.createdAt, from: plan.from, to: plan.to, sessions: sent), timeout: 30)
        failed += unseen.map { "\($0.title)（对话记录里没看到）" }
        if let before, !plan.sessions.contains(where: { $0.sessionId == before }) { _ = open(before, ax: ax) }
        var text = "已送达 \(sent.count - unseen.count)/\(plan.sessions.count)"
        if !drafts.isEmpty { text += "；输入框里有没发出的文字、没动：" + drafts.joined(separator: "、") }
        if !failed.isEmpty { text += "；没送到：" + failed.joined(separator: "、") }
        return text
    }
}
