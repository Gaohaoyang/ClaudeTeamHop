import Foundation

/// Pages (artifacts) the sessions have published, and which team each one lives in.
///
/// A page belongs to the team it was published in: from another team it cannot be read, changed
/// or commented on, so after a switch a session has to publish its own copy there. This keeps
/// track of the copies, so a session is told which one to update instead of making one more,
/// and so the next team can be one that already holds the pages in use.
enum Artifacts {
    struct Page {
        var url: String
        var title: String
        var sourcePath: String?
        var updatedAt: Date
        /// Latest activity of an unarchived session that published it (.distantPast when there is none).
        var activeAt: Date
        /// The org it was published in, when known.
        var owner: String?
    }

    struct Change: Codable, Equatable { var at: Double; var from: String; var to: String }

    /// What is kept between runs. Desktop's log rotates, so the org changes read from it are
    /// saved, and so is every owner once it has been worked out.
    struct Store: Codable {
        /// Page url → the org it was published in.
        var owners: [String: String] = [:]
        /// Desktop's org changes, oldest first; they are complete from `knownSince` on.
        var changes: [Change] = []
        var knownSince: Double?
        var scannedThrough: Double?
    }

    static var file: URL { Paths.supportDir.appendingPathComponent("artifacts.json") }

    static func load() -> Store {
        guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Store.self, from: data) else { return Store() }
        return s
    }

    // MARK: - Which org Desktop was on

    /// Adds the org changes in Desktop's logs to the store. Older log files are read only as far
    /// back as the last scan did not reach.
    static func readChanges(into store: inout Store) {
        var found: [Change] = []
        var earliest: Date?
        var reached = false
        let files = DesktopLog.files()   // newest first
        for (i, file) in files.enumerated() {
            let before = i + 1 < files.count ? DesktopLog.endSkew(files[i + 1]) : nil
            let (first, changes) = DesktopLog.orgChanges(in: file, startSkew: before)
            found += changes.map { Change(at: $0.at.timeIntervalSince1970, from: $0.from, to: $0.to) }
            if let first { earliest = min(earliest ?? first, first) }
            if let first, let through = store.scannedThrough, first.timeIntervalSince1970 <= through { reached = true; break }
        }
        let now = Date().timeIntervalSince1970
        for c in found where c.at <= now + 60 {
            // The same log line read again after the Mac's clock moved to another time zone can
            // come out a whole number of quarter hours away: that is not a second change.
            let seen = store.changes.contains { k in
                let apart = abs(k.at - c.at)
                return k.from == c.from && k.to == c.to && apart <= 26 * 3600 && abs(apart - (apart / 900).rounded() * 900) <= 2
            }
            if !seen { store.changes.append(c) }
        }
        store.changes.sort { $0.at < $1.at }
        if let e = earliest?.timeIntervalSince1970 {
            // Logs that no longer reach back to the last scan leave a gap: start over from them.
            let gap = store.scannedThrough != nil && !reached
            store.knownSince = gap ? e : min(store.knownSince ?? e, e)
        }
    }

    /// The org Desktop was on at `date`, or nil for a time the saved changes do not cover.
    static func org(at date: Date, _ store: Store) -> String? {
        let t = date.timeIntervalSince1970
        guard let since = store.knownSince, t >= since, t <= Date().timeIntervalSince1970 + 60 else { return nil }
        if let last = store.changes.last(where: { $0.at <= t }) { return last.to }
        return store.changes.first?.from ?? DesktopLog.currentOrg()
    }

    // MARK: - Reading the session records

    private struct Record {
        var archived: Bool
        var lastActivity: Date
        var entries: [(url: String, title: String, sourcePath: String?, updatedAt: Date)]
    }

    private static let lock = NSLock()
    private static var parsed: [String: (modified: Date, record: Record)] = [:]

    /// The newest record of every session (each org folder holds its own copy of a record).
    private static func newestRecords() -> [(path: String, modified: Date)] {
        let fm = FileManager.default
        var newest: [String: (path: String, modified: Date)] = [:]
        for acct in (try? fm.contentsOfDirectory(atPath: Sessions.root.path)) ?? [] {
            let acctDir = Sessions.root.appendingPathComponent(acct)
            for org in (try? fm.contentsOfDirectory(atPath: acctDir.path)) ?? [] {
                let dir = acctDir.appendingPathComponent(org)
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let url = dir.appendingPathComponent(name)
                    let m = Sessions.modified(url)
                    if m > (newest[name]?.modified ?? .distantPast) { newest[name] = (url.path, m) }
                }
            }
        }
        return Array(newest.values)
    }

    private static func record(_ path: String, modified: Date) -> Record? {
        lock.lock(); let hit = parsed[path]; lock.unlock()
        if let hit, hit.modified == modified { return hit.record }
        guard let rec = readJSON(URL(fileURLWithPath: path)) else { return nil }
        func time(_ v: Any?) -> Date? {
            if let n = v as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue / 1000) }
            if let s = v as? String, let d = Double(s) { return Date(timeIntervalSince1970: d / 1000) }
            return nil
        }
        let entries = ((rec["publishedArtifacts"] as? [[String: Any]]) ?? []).compactMap { a -> (url: String, title: String, sourcePath: String?, updatedAt: Date)? in
            guard let url = a["url"] as? String else { return nil }
            return (url, (a["title"] as? String) ?? url, a["sourcePath"] as? String, time(a["updatedAt"]) ?? .distantPast)
        }
        let r = Record(archived: (rec["isArchived"] as? Bool) == true, lastActivity: time(rec["lastActivityAt"]) ?? .distantPast, entries: entries)
        lock.lock(); parsed[path] = (modified, r); lock.unlock()
        return r
    }

    // MARK: - Pages

    /// Every published page, newest first, with its owner where it is known. A page whose owner
    /// is new gets the org Desktop was on when it was last published (a page can only be
    /// published from the org that owns it), and that is saved.
    static func pages() -> [Page] {
        var store = load()
        let before = (store.owners, store.changes, store.knownSince)
        readChanges(into: &store)
        var byURL: [String: Page] = [:]
        for f in newestRecords() {
            guard let r = record(f.path, modified: f.modified) else { continue }
            let active = r.archived ? Date.distantPast : r.lastActivity
            for e in r.entries {
                guard var p = byURL[e.url] else {
                    byURL[e.url] = Page(url: e.url, title: e.title, sourcePath: e.sourcePath, updatedAt: e.updatedAt, activeAt: active, owner: nil)
                    continue
                }
                if e.updatedAt > p.updatedAt { p.updatedAt = e.updatedAt; p.title = e.title; p.sourcePath = e.sourcePath ?? p.sourcePath }
                if p.sourcePath == nil { p.sourcePath = e.sourcePath }
                p.activeAt = max(p.activeAt, active)
                byURL[e.url] = p
            }
        }
        for (url, var p) in byURL {
            if let o = store.owners[url] { p.owner = o }
            else if let o = org(at: p.updatedAt, store) { p.owner = o; store.owners[url] = o }
            byURL[url] = p
        }
        let stale = (store.scannedThrough ?? 0) < Date().timeIntervalSince1970 - 6 * 3600
        if before.0 != store.owners || before.1 != store.changes || before.2 != store.knownSince || stale {
            store.scannedThrough = Date().timeIntervalSince1970
            writeJSON(store, to: file)
        }
        return byURL.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func setOwner(url: String, org: String) {
        var store = load()
        store.owners[url] = org
        writeJSON(store, to: file)
    }

    /// The page in `org` that is a copy of `page`: published from the same source file (sure),
    /// or only carrying the same title (likely).
    static func copy(of page: Page, in org: String, among pages: [Page]) -> (same: Page?, sameTitle: Page?) {
        let there = pages.filter { $0.owner == org && $0.url != page.url }
        let same = page.sourcePath.flatMap { src in there.first { $0.sourcePath == src } }
        return (same, same == nil ? there.first { $0.title == page.title } : nil)
    }

    /// Pages in use: published by an unarchived session that was active in the last day, and
    /// themselves published in the last week. One page with copies in several teams counts once.
    static func inUse(_ pages: [Page], now: Date = Date()) -> [[Page]] {
        var groups: [[Page]] = []
        for p in pages where p.activeAt >= now.addingTimeInterval(-86_400) && p.updatedAt >= now.addingTimeInterval(-7 * 86_400) {
            let i = groups.firstIndex { g in g.contains { ($0.sourcePath != nil && $0.sourcePath == p.sourcePath) || $0.title == p.title } }
            if let i { groups[i].append(p) } else { groups.append([p]) }
        }
        return groups
    }

    /// How many of the pages in use already have a copy in each org.
    static func coverage(orgs: [String]) -> (total: Int, have: [String: Int]) {
        let all = pages()
        let groups = inUse(all)
        var have: [String: Int] = [:]
        for org in orgs {
            let there = all.filter { $0.owner == org }
            have[org] = groups.filter { g in
                there.contains { t in g.contains { $0.url == t.url || ($0.sourcePath != nil && $0.sourcePath == t.sourcePath) || $0.title == t.title } }
            }.count
        }
        return (groups.count, have)
    }

    // MARK: - What a session is told after a switch

    /// What a session that now runs in `org` should do about the pages it published: for each
    /// one, whether it is here, has a copy here, or is out of reach in another team.
    static func advice(for urls: [String], in org: String, pages: [Page], name: (String) -> String, limit: Int = 6) -> String {
        let mine = pages.filter { urls.contains($0.url) }   // newest first
        if mine.isEmpty { return "本会话没有发布过页面（artifact），不用处理。" }
        let here = Set(mine.filter { $0.owner == org }.map(\.url))
        var lines: [String] = []
        var left = mine.count
        for p in mine {
            if lines.count == limit { break }
            left -= 1
            let label = "「\(p.title)」"
            if p.owner == org { lines.append("\(label)就在本 team：\(p.url)，照常更新。"); continue }
            let whereItIs = p.owner.map { "原来那份在 \(name($0))（\(p.url)），这里读不了也改不了" } ?? "原来那份（\(p.url)）不确定在哪个 team，这里多半读不了"
            let found = copy(of: p, in: org, among: pages)
            // Its copy here is one of this session's own pages: that line already says what to do.
            if let c = found.same ?? found.sameTitle, here.contains(c.url) { continue }
            if let c = found.same {
                lines.append("\(label)\(whereItIs)。本 team 已有一份：\(c.url)，以后只更新这一份，不要再新发。")
            } else if let c = found.sameTitle {
                lines.append("\(label)\(whereItIs)。本 team 有个同名页面：\(c.url)，先确认是不是同一份，是就只更新它。")
            } else {
                var how = "要改就按你手上的内容在本 team 发一份"
                if let src = p.sourcePath {
                    how = FileManager.default.fileExists(atPath: src) ? "要改就用源文件 \(src) 在本 team 发一份" : "源文件 \(src) 已经不在了，要改就按你手上的内容在本 team 发一份"
                }
                lines.append("\(label)\(whereItIs)，本 team 还没有。不用改就别动；\(how)，并把新链接告诉用户。")
            }
        }
        var text = "你发布过的页面（artifact 只属于发布它的 team，换了 team 就读不了、改不了，旧页面上的评论串也带不过来；用户在旧页面上提的评论，直接在对话里回复）：\n"
        text += lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        if left > 0 { text += "\n另有 \(left) 个更早的页面没列出，用到时同样处理。" }
        text += "\n只处理接下来确实要改的页面，其它不用动。新发了页面的话，用一句话说明发了哪些、新链接是什么。"
        return text
    }
}
