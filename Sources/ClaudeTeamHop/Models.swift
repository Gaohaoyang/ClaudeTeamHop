import AppKit

/// Going on with another model (Opus 5.6) while no team has room for the one with a week of its
/// own (Fable), and back once a team has it again. A session's model is changed the way the user
/// changes it: `/model <id>` typed into its prompt box. Desktop records that in the session's
/// record (`LocalSessions.setModel`), and a switch carries the record to the next team.
enum Models {
    /// "Opus 5.6" → "claude-opus-5-6": the id `/model` takes for a model's name.
    static func id(_ name: String) -> String {
        "claude-" + name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
    }

    /// Whether `model` ("claude-fable-5-2") is one of `names` ("Fable"), the models with a week of their own.
    static func limited(_ model: String?, names: [String]) -> Bool {
        guard let model = model?.lowercased() else { return false }
        return names.contains { model.contains($0.lowercased()) }
    }

    /// The model session `id` is set to, from its record in `org`.
    static func of(_ id: String, org: String?) -> String? {
        Relay.sessionRecord(id, preferOrg: org ?? "")?["model"] as? String
    }

    /// "claude-opus-5-6" → "Opus 5.6", "claude-fable-5-2" → "Fable 5.2": a model id as people say it.
    static func name(_ id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let first = parts.first else { return id }
        let rest = parts.dropFirst()
        let word = first.prefix(1).uppercased() + first.dropFirst()
        return rest.isEmpty ? word : word + " " + rest.joined(separator: ".")
    }

    /// What a session whose model changed is told with the message that continues it. `back`:
    /// it goes back to the model it was on.
    static func note(_ c: Relay.ModelSet, back: Bool) -> String {
        let to = name(c.model), from = c.from.map(name)
        if back {
            let family = to.split(separator: " ").first.map(String.init) ?? to
            return "这个 team 的 \(family) 还有额度，已把这个会话" + (from.map { "从 \($0) " } ?? "") + "换回 \(to)。"
        }
        let family = from?.split(separator: " ").first.map(String.init) ?? "Fable"
        return "所有 team 的 \(family) 周额度都用完了，已把这个会话" + (from.map { "从 \($0) " } ?? "") + "换成 \(to)。"
    }

    // MARK: sessions moved to the other model

    private static var file: URL { Paths.supportDir.appendingPathComponent("moved-models.json") }

    /// Sessions moved to the other model, each with the model it was on.
    static func moved() -> [String: String] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private static func save(_ moved: [String: String]) {
        try? FileManager.default.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)
        writeJSON(moved, to: file)
    }

    // MARK: what to change

    /// The sessions to move to `other`: those on a model in `names` and those such a model's
    /// week stopped (`byModel`). A session already on `other` is left alone.
    static func toOther(_ sessions: [(id: String, title: String, model: String?, byModel: Bool)], other: String, names: [String]) -> [Relay.ModelSet] {
        sessions.compactMap { s in
            guard s.model != other, limited(s.model, names: names) || s.byModel else { return nil }
            return Relay.ModelSet(sessionId: s.id, title: s.title, model: other, from: s.model)
        }
    }

    /// The sessions to move back to the model they were on before (`moved`), skipping those the
    /// user has put on yet another model since, and those that are archived (`gone`).
    static func back(_ moved: [String: String], current: [String: String?], titles: [String: String] = [:], other: String) -> [Relay.ModelSet] {
        moved.sorted { $0.key < $1.key }.compactMap { id, from in
            guard let now = current[id], now == other else { return nil }
            return Relay.ModelSet(sessionId: id, title: titles[id] ?? id, model: from, from: now)
        }
    }

    /// Whether the sessions moved off Fable go back to it on the team in use, with no switch:
    /// its week there is under the target again and the team is not about to be left (a switch
    /// moves them back on its own). Not without Fable's number to go by.
    static func backHere(_ u: OrgUsage?, leaving: Bool, policy: Policy) -> Bool {
        guard !leaving, let u, u.error == nil, let m = u.modelPeak else { return false }
        return m.utilization < policy.targetWeeklyMax
    }

    /// The sessions moved to `other` to move back now, read on `org`: those still on `other`
    /// there. Archived ones, and ones the user has put on yet another model since, are forgotten.
    static func backChanges(org: String, other: String, forgetting: Bool = true) -> [Relay.ModelSet] {
        let moved = moved()
        guard !moved.isEmpty else { return [] }
        var current: [String: String?] = [:], titles: [String: String] = [:]
        for id in moved.keys {
            guard let rec = Relay.sessionRecord(id, preferOrg: org), (rec["isArchived"] as? Bool) != true else { continue }
            current[id] = rec["model"] as? String
            titles[id] = rec["title"] as? String
        }
        if forgetting { forget(moved.keys.filter { (current[$0] ?? nil) != other }) }
        return back(moved, current: current, titles: titles, other: other)
    }

    /// Of those, the ones to type `/model` into now: not mid-turn, not stopped at a prompt, not
    /// tried a moment ago.
    static func readyToMoveBack(_ changes: [Relay.ModelSet], running: Set<String>, tried: Set<String>) -> [Relay.ModelSet] {
        changes.filter { !running.contains($0.sessionId) && !tried.contains($0.sessionId) }
    }

    /// The relay for sessions moved to `other` where they stand (no switch): the ones in `ids`
    /// (stopped by a model's week, from Desktop's log) that are not archived and not on `other`
    /// already. Each gets `/model` first and then a message to go on.
    static func stayPlan(_ ids: [String], org: String?, here: String, other: String, names: [String], relayID: String) -> Relay.Plan {
        let marker = "接力编号 \(relayID)"
        var items: [Relay.Item] = [], sessions: [(id: String, title: String, model: String?, byModel: Bool)] = []
        for id in ids {
            guard let rec = Relay.sessionRecord(id, preferOrg: org ?? ""), (rec["isArchived"] as? Bool) != true else { continue }
            let model = rec["model"] as? String
            guard model != other else { continue }
            let title = (rec["title"] as? String) ?? id
            sessions.append((id: id, title: title, model: model, byModel: true))
            items.append(Relay.Item(sessionId: id, title: title, cwd: (rec["cwd"] as? String) ?? "", reason: "model", artifacts: [],
                                    message: "【换模型】你上一轮因为 \(names.first ?? "Fable") 的周限额用完停下了；没有切 team，还在 \(here)，会话里的东西都还在。请沿着刚才的内容继续。（\(marker)）",
                                    marker: marker, transcript: Relay.transcriptPath(rec)))
        }
        let plan = Relay.Plan(createdAt: Log.stamp(), from: here, to: here, sessions: items)
        return Relay.with(toOther(sessions, other: other, names: names), plan, back: false)
    }

    // MARK: typing

    /// Types `/model <id>` into each session and waits for Desktop to record it. Returns a line
    /// for the log, or nil when there was nothing to change. Sessions moved to the other model are
    /// remembered; those moved back are forgotten.
    static func apply(_ changes: [Relay.ModelSet], ax: AXUIElement) -> (text: String?, done: Set<String>, drafts: Set<String>) {
        guard !changes.isEmpty else { return (nil, [], []) }
        var moved = moved()
        var done: [String] = [], drafts: [String] = [], failed: [String] = []
        var doneIds: Set<String> = [], draftIds: Set<String> = []
        for c in changes {
            let command = "/model \(c.model)"
            var outcome = Relay.type(command, into: c.sessionId, ax: ax, written: command,
                                     logged: "LocalSessions.setModel: sessionId=\(c.sessionId), model=\(c.model)")
            if case .failed = outcome {
                Thread.sleep(forTimeInterval: 2)
                outcome = Relay.type(command, into: c.sessionId, ax: ax, written: command,
                                     logged: "LocalSessions.setModel: sessionId=\(c.sessionId), model=\(c.model)")
            }
            Log.info("换模型 \(c.title)：\(c.from ?? "?") → \(c.model)：\(outcome)")
            switch outcome {
            case .sent:
                done.append(c.title)
                doneIds.insert(c.sessionId)
                if moved[c.sessionId] == c.model { moved[c.sessionId] = nil }  // back on the model it was on
                else if moved[c.sessionId] == nil, let from = c.from { moved[c.sessionId] = from }
            case .draft:
                drafts.append(c.title)
                draftIds.insert(c.sessionId)
            case .failed(let why): failed.append("\(c.title)（\(why)）")
            }
        }
        save(moved)
        var text = "换模型 \(done.count)/\(changes.count)"
        if !drafts.isEmpty { text += "；输入框里有没发出的文字、没换：" + drafts.joined(separator: "、") }
        if !failed.isEmpty { text += "；没换成：" + failed.joined(separator: "、") }
        return (text, doneIds, draftIds)
    }

    /// Forgets sessions that are no longer to be moved back (archived, or put on yet another model).
    static func forget(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        var m = moved()
        for id in ids { m[id] = nil }
        save(m)
    }
}
