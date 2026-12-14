import Foundation

/// Claude Desktop keeps one folder of Code session records per org
/// (claude-code-sessions/<account>/<org>/local_*.json) and loads only the current org's folder
/// when it switches. Sessions made in one team are therefore missing from the others. The
/// records hold no org or account id and the transcripts live outside these folders, so
/// copying a record into the target org's folder before the switch makes the session show up
/// (and lets the relay reach it) after the switch.
enum Sessions {
    struct SyncResult {
        var copied = 0
        var updated = 0
        var deleted = 0
        var archiveChanges = 0
        var failed = 0
        var text: String {
            "新增 \(copied) 个、更新 \(updated) 个、同步删除 \(deleted) 个、归档状态变化 \(archiveChanges) 个"
                + (failed > 0 ? "、失败 \(failed) 个" : "")
        }
    }

    /// A deletion marker "deleted_<uuid>" holds the deletion time in milliseconds.
    static func tombstoneDate(_ url: URL) -> Date? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let ms = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    /// Rewrites archived-sessions.idx from the records' isArchived flags (Desktop keeps the two
    /// identical); returns how many ids changed.
    static func rebuildArchiveIndex(_ dir: URL, backup: URL) -> Int {
        let fm = FileManager.default
        let idxURL = dir.appendingPathComponent("archived-sessions.idx")
        let old = (readJSON(idxURL)?["archived"] as? [String]) ?? []
        var flagged = Set<String>()
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix("local_") && name.hasSuffix(".json") {
            if (readJSON(dir.appendingPathComponent(name))?["isArchived"] as? Bool) == true { flagged.insert(String(name.dropLast(5))) }
        }
        let kept = old.filter { flagged.contains($0) }
        let added = flagged.subtracting(old).sorted()
        let new = kept + added
        let changes = (old.count - kept.count) + added.count
        guard changes > 0 else { return 0 }
        try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try? fm.copyItem(at: idxURL, to: backup.appendingPathComponent("archived-sessions.idx"))
        if let data = try? JSONSerialization.data(withJSONObject: ["v": 1, "archived": new]) {
            let tmp = dir.appendingPathComponent(".archived-sessions.idx.teamhop")
            try? data.write(to: tmp)
            if fm.fileExists(atPath: idxURL.path) { _ = try? fm.replaceItemAt(idxURL, withItemAt: tmp) } else { try? fm.moveItem(at: tmp, to: idxURL) }
        }
        return changes
    }

    static var root: URL { Paths.desktopData.appendingPathComponent("claude-code-sessions") }

    /// Sessions whose turn was still open when an org change landed at `at` and that have not
    /// run since. Desktop keeps `turnOpenAt` in a session's record only while a turn is running,
    /// and an org change stops the session without closing the turn. The record in the org
    /// Desktop left is not written again, so whether a session has moved on is read from its
    /// record in the org Desktop went to: a message or a turn after `at` means it runs again.
    static func openTurns(from: String?, to: String?, at: Date) -> [String] {
        let fm = FileManager.default
        func time(_ rec: [String: Any], _ key: String) -> Date? {
            (rec[key] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        }
        var cut: [String] = [], movedOn = Set<String>()
        for acct in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            for org in [from, to].compactMap({ $0 }) {
                let dir = root.appendingPathComponent(acct).appendingPathComponent(org)
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let url = dir.appendingPathComponent(name)
                    // Only records touched lately can hold a turn that was open at the switch.
                    guard modified(url) >= at.addingTimeInterval(-86_400), let rec = readJSON(url),
                          (rec["isArchived"] as? Bool) != true else { continue }
                    let id = String(name.dropLast(5))
                    if org == to, ["turnOpenAt", "latestUserFrameAt", "lastTurnEdgeAt"].contains(where: { (time(rec, $0) ?? .distantPast) > at }) {
                        movedOn.insert(id)
                    }
                    if let opened = time(rec, "turnOpenAt"), opened <= at, opened >= at.addingTimeInterval(-86_400), !cut.contains(id) {
                        cut.append(id)
                    }
                }
            }
        }
        return cut.filter { !movedOn.contains($0) }
    }

    struct Running {
        var id: String
        var title: String
        var since: Date
        /// Set when the turn is stopped at a permission prompt or a question: when it asked, and the tool.
        var askedAt: Date? = nil
        var askedFor: String? = nil

        /// "停在提问上" / "停在权限确认上（<tool>）".
        var askText: String { askedFor == "AskUserQuestion" ? "停在提问上" : "停在权限确认上（\(askedFor ?? "?")）" }
    }

    /// Sessions with a turn running right now in `org`, the org Desktop is on, oldest turn first.
    /// Desktop keeps `turnOpenAt` in a record while its turn runs, and leaves it there when the
    /// turn is cut off by an org change or by Desktop quitting. A turn opened before `floor`
    /// (the later of Desktop's start and its last org change) is such a leftover.
    /// A session that only has background tasks running (monitors, polls) has no open turn and
    /// is not listed: those never end on their own, so waiting for them would not help.
    static func running(in org: String, after floor: Date, root: URL = Sessions.root) -> [Running] {
        let fm = FileManager.default
        let marker = Data("\"turnOpenAt\"".utf8)
        var out: [Running] = []
        for acct in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let dir = root.appendingPathComponent(acct).appendingPathComponent(org)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix("local_") && name.hasSuffix(".json") {
                let url = dir.appendingPathComponent(name)
                // Desktop writes the record when a turn opens, so one last written before `floor`
                // cannot hold a live turn. Most records are skipped here without being parsed.
                guard modified(url) > floor, let data = try? Data(contentsOf: url), data.range(of: marker) != nil,
                      let rec = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      (rec["isArchived"] as? Bool) != true,
                      let ms = (rec["turnOpenAt"] as? NSNumber)?.doubleValue else { continue }
                let since = Date(timeIntervalSince1970: ms / 1000)
                guard since > floor else { continue }
                out.append(Running(id: String(name.dropLast(5)), title: (rec["title"] as? String) ?? "未命名会话", since: since))
            }
        }
        return out.sorted { $0.since < $1.since }
    }

    /// Splits sessions with an open turn into the ones that are working and the ones stopped at
    /// a permission prompt or a question (`asks`, from `DesktopLog.awaitingPerson`). A stopped
    /// turn stays open until the person answers, which can take hours, and nothing is in flight
    /// in it, so it is not worth holding a switch for. The request has to come from the turn
    /// that is open now: an unanswered one from an earlier turn died with that turn.
    static func split(_ open: [Running], asks: [String: (at: Date, tool: String)]) -> (working: [Running], asking: [Running]) {
        var working: [Running] = [], asking: [Running] = []
        for var s in open {
            if let a = asks[s.id], a.at >= s.since.addingTimeInterval(-2) {
                s.askedAt = a.at
                s.askedFor = a.tool
                asking.append(s)
            } else {
                working.append(s)
            }
        }
        return (working, asking)
    }

    /// The org Desktop is on, the sessions working in it now, and the ones with an open turn
    /// that only wait for the person. Nothing runs while Desktop is closed.
    static func runningNow() -> (org: String?, sessions: [Running], asking: [Running]) {
        let last = DesktopLog.lastOrgChange()
        let org = last?.to ?? DesktopLog.currentOrg()
        guard let app = Desktop.app, let org else { return (org, [], []) }
        let floor = max(app.launchDate ?? .distantPast, last?.at ?? .distantPast)
        let open = running(in: org, after: floor)
        guard let oldest = open.map(\.since).min() else { return (org, [], []) }
        let parts = split(open, asks: DesktopLog.awaitingPerson(since: oldest))
        return (org, parts.working, parts.asking)
    }

    static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    /// Copies records the target org lacks, and refreshes ones the source has newer copies of
    /// (the replaced copies are backed up first).
    static func sync(from: String, to: String) -> SyncResult {
        var result = SyncResult()
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(atPath: root.path) else { return result }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let backup = Paths.backupDir.appendingPathComponent("sessions-\(f.string(from: Date()))")
        for acct in accounts {
            let src = root.appendingPathComponent(acct).appendingPathComponent(from)
            let dst = root.appendingPathComponent(acct).appendingPathComponent(to)
            guard let names = try? fm.contentsOfDirectory(atPath: src.path) else { continue }
            try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
            // Deletions made in the source team: retire the target's older copy (kept in the backup).
            for name in names where name.hasPrefix("deleted_") {
                let id = String(name.dropFirst("deleted_".count))
                guard let when = tombstoneDate(src.appendingPathComponent(name)) else { continue }
                let rec = dst.appendingPathComponent("local_\(id).json")
                if fm.fileExists(atPath: rec.path), modified(rec) <= when {
                    try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
                    if (try? fm.moveItem(at: rec, to: backup.appendingPathComponent(rec.lastPathComponent))) != nil { result.deleted += 1 }
                }
                if !fm.fileExists(atPath: dst.appendingPathComponent(name).path) {
                    try? fm.copyItem(at: src.appendingPathComponent(name), to: dst.appendingPathComponent(name))
                }
            }
            for name in names where name.hasPrefix("local_") && name.hasSuffix(".json") {
                let s = src.appendingPathComponent(name), d = dst.appendingPathComponent(name)
                // Deleted in the target team after the source copy last changed: leave it deleted.
                let id = String(name.dropFirst("local_".count).dropLast(".json".count))
                if let when = tombstoneDate(dst.appendingPathComponent("deleted_\(id)")), when >= modified(s) { continue }
                do {
                    if !fm.fileExists(atPath: d.path) {
                        try fm.copyItem(at: s, to: d)
                        result.copied += 1
                    } else if modified(s) > modified(d).addingTimeInterval(1) {
                        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
                        try? fm.copyItem(at: d, to: backup.appendingPathComponent(name))
                        let tmp = dst.appendingPathComponent(".\(name).teamhop")
                        try? fm.removeItem(at: tmp)
                        try fm.copyItem(at: s, to: tmp)
                        _ = try fm.replaceItemAt(d, withItemAt: tmp)
                        result.updated += 1
                    }
                } catch {
                    result.failed += 1
                }
            }
            result.archiveChanges += rebuildArchiveIndex(dst, backup: backup)
        }
        return result
    }
}
