import CommonCrypto
import Foundation
import Security

struct UsageWindow: Codable, Equatable {
    var utilization: Double   // 0–100
    var resetsAt: Date?
}

/// A weekly limit of one model's own, apart from the team's whole week (Fable has one).
struct ModelLimit: Codable, Equatable {
    var name: String
    var utilization: Double   // 0–100
    var resetsAt: Date?

    /// Reads the `limits` list of a usage answer: its "weekly_scoped" entries are these.
    static func parse(_ usage: [String: Any]) -> [ModelLimit] {
        ((usage["limits"] as? [[String: Any]]) ?? []).compactMap { l in
            guard l["kind"] as? String == "weekly_scoped",
                  let pct = ((l["percent_precise"] ?? l["percent"]) as? NSNumber)?.doubleValue else { return nil }
            let model = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
            guard let name = model ?? l["scope_key"] as? String else { return nil }
            return ModelLimit(name: name, utilization: pct, resetsAt: Usage.date(l["resets_at"]))
        }
    }
}

struct OrgUsage: Codable, Equatable {
    var orgUuid: String
    var name: String
    var fiveHour: UsageWindow?
    var sevenDay: UsageWindow?
    var error: String?
    var fetchedAt: Date
    /// The team's free limit resets, when its usage answer lists any.
    var reset: ResetOffer? = nil
    /// Models with a weekly limit of their own.
    var models: [ModelLimit]? = nil

    /// The fullest model week, if a model has a weekly limit of its own.
    var modelPeak: ModelLimit? { models?.max { $0.utilization < $1.utilization } }

    /// The tighter of the whole week and a model's own week: a model whose week is used up cannot
    /// run however much of the team's week is left.
    var weeklyPeak: Double { max(sevenDay?.utilization ?? 0, modelPeak?.utilization ?? 0) }

    /// The tighter of the limits every model shares. A model's own week is left out: once it is
    /// used up the team still serves other models, so a turn running then can still finish.
    var peak: Double { max(fiveHour?.utilization ?? 0, sevenDay?.utilization ?? 0) }

    var line: String {
        if let error { return "读不到（\(error)）" }
        func pct(_ w: UsageWindow?) -> String { w.map { "\(Int($0.utilization.rounded()))%" } ?? "–" }
        var s = "5h \(pct(fiveHour)) · 周 \(pct(sevenDay))"
        for m in models ?? [] { s += " · \(m.name) 周 \(Int(m.utilization.rounded()))%" }
        if let r = fiveHour?.resetsAt, (fiveHour?.utilization ?? 0) >= 50 { s += " · 5h \(Usage.untilText(r))后重置" }
        if let left = reset?.left, left > 0 { s += " · 免费重置 \(left) 次" }
        return s
    }
}

/// Reads per-org usage from claude.ai with the session Claude Desktop is signed in with.
/// The session cookie sits in Desktop's cookie store, encrypted with the "Claude Safe Storage"
/// key in the login keychain (macOS asks the user once). It is used only against claude.ai and
/// is never written anywhere.
enum Usage {
    nonisolated(unsafe) private static var cachedSession: String?
    private static let lock = NSLock()

    // MARK: session cookie

    private static func keychainPassword() -> Data? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Safe Storage",
            kSecAttrAccount as String: "Claude Key",
            kSecReturnData as String: true,
        ]
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st != errSecSuccess { Log.info("钥匙串读取失败（\(st)）"); return nil }
        return out as? Data
    }

    private static func decrypt(_ blob: Data, password: Data, stripHostHash: Bool) -> String? {
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) else { return nil }
        let cipher = blob.dropFirst(3)
        var key = [UInt8](repeating: 0, count: 16)
        let salt = Array("saltysalt".utf8)
        let pw = [UInt8](password)
        let st = pw.withUnsafeBufferPointer { p in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress!.withMemoryRebound(to: Int8.self, capacity: pw.count) { $0 }, pw.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        }
        guard st == kCCSuccess else { return nil }
        let iv = [UInt8](repeating: 0x20, count: 16)
        var out = [UInt8](repeating: 0, count: cipher.count + 16)
        var moved = 0
        let input = [UInt8](cipher)
        let r = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        key, key.count, iv, input, input.count, &out, out.count, &moved)
        guard r == kCCSuccess else { return nil }
        var plain = Data(out.prefix(moved))
        if stripHostHash && plain.count > 32 { plain = plain.dropFirst(32) }
        return String(data: plain, encoding: .utf8)
    }

    static func session() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let s = cachedSession { return s }
        let fm = FileManager.default
        let copy = fm.temporaryDirectory.appendingPathComponent("claudeteamhop-ck-\(UUID().uuidString).db")
        defer { try? fm.removeItem(at: copy) }
        do { try fm.copyItem(at: Paths.desktopData.appendingPathComponent("Cookies"), to: copy) } catch { return nil }
        let version = Int(run("/usr/bin/sqlite3", [copy.path, "select value from meta where key='version'"], timeout: 10).out
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let hex = run("/usr/bin/sqlite3", [copy.path,
            "select hex(encrypted_value) from cookies where name='sessionKey' and host_key like '%claude.ai' order by last_access_utc desc limit 1"],
            timeout: 10).out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hex.isEmpty, let blob = Data(hexString: hex) else { Log.info("Desktop 里没有 claude.ai 登录"); return nil }
        guard let pw = keychainPassword() else { return nil }
        guard let value = decrypt(blob, password: pw, stripHostHash: version >= 24), value.hasPrefix("sk-ant-") else {
            Log.info("Desktop 登录信息解不开"); return nil
        }
        cachedSession = value
        return value
    }

    static func forgetSession() { lock.lock(); cachedSession = nil; lock.unlock() }

    // MARK: claude.ai API

    static func get(_ path: String) -> (Int, Any?) {
        guard let s = session(), let url = URL(string: "https://claude.ai/api\(path)") else { return (-1, nil) }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("sessionKey=\(s)", forHTTPHeaderField: "Cookie")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("web_claude_ai", forHTTPHeaderField: "anthropic-client-platform")
        let sem = DispatchSemaphore(value: 0)
        var status = -1
        var body: Data?
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            body = data
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 25)
        if status == 401 || status == 403 { forgetSession() }
        return (status, body.flatMap { try? JSONSerialization.jsonObject(with: $0) })
    }

    /// Every org the account belongs to, as (uuid, name, team). `team` is false for the
    /// personal org and for API-only orgs.
    static func organizations() -> [(uuid: String, name: String, team: Bool)]? {
        let (status, json) = get("/organizations")
        guard status == 200, let list = json as? [[String: Any]] else {
            Log.info("读 org 列表失败（HTTP \(status)）"); return nil
        }
        return list.compactMap { o in
            guard let u = o["uuid"] as? String, let n = o["name"] as? String else { return nil }
            let chat = (o["capabilities"] as? [String])?.contains("chat") ?? false
            return (u, n, chat && o["raven_type"] is String)
        }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    /// A time as claude.ai writes it, with or without fractions of a second.
    static func date(_ any: Any?) -> Date? {
        (any as? String).flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
    }

    private static func window(_ any: Any?) -> UsageWindow? {
        guard let d = any as? [String: Any], let u = (d["utilization"] as? NSNumber)?.doubleValue else { return nil }
        return UsageWindow(utilization: u, resetsAt: date(d["resets_at"]))
    }

    static func usage(orgUuid: String, name: String) -> OrgUsage {
        // The same answer lists the team's free limit resets when asked for them.
        var (status, json) = get("/organizations/\(orgUuid)/usage?cedar_ember=1&skip_spend=1")
        if status != 200 { (status, json) = get("/organizations/\(orgUuid)/usage") }
        guard status == 200, let d = json as? [String: Any] else {
            return OrgUsage(orgUuid: orgUuid, name: name, error: "HTTP \(status)", fetchedAt: Date())
        }
        return OrgUsage(orgUuid: orgUuid, name: name, fiveHour: window(d["five_hour"]), sevenDay: window(d["seven_day"]),
                        error: nil, fetchedAt: Date(), reset: ResetOffer.parse(d), models: ModelLimit.parse(d))
    }

    /// Usage for every managed team (learns missing org ids from the org list first).
    static func all(_ cfg: inout Config) -> [OrgUsage] {
        if let orgs = organizations() {
            if cfg.teams.isEmpty {
                // Nothing configured yet: manage every team the account belongs to.
                let ignored = cfg.ignoredTeams ?? ["Personal"]
                cfg.teams = orgs.filter { $0.team && !ignored.contains($0.name) }
                    .map { Team(name: $0.name, orgUuid: $0.uuid) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                Log.info("从账号读到 \(cfg.teams.count) 个 team：\(cfg.names.joined(separator: "、"))")
            }
            for o in orgs {
                if let i = cfg.teams.firstIndex(where: { $0.name == o.name }), cfg.teams[i].orgUuid != o.uuid {
                    cfg.teams[i].orgUuid = o.uuid
                }
            }
            cfg.save()
        }
        let teams = cfg.teams.filter { $0.orgUuid != nil }
        var out = [OrgUsage?](repeating: nil, count: teams.count)
        DispatchQueue.concurrentPerform(iterations: teams.count) { i in
            out[i] = usage(orgUuid: teams[i].orgUuid!, name: teams[i].name)
        }
        let result = out.compactMap { $0 }
        writeJSON(result, to: Paths.logDir.appendingPathComponent("usage.json"))
        return result
    }

    static func untilText(_ date: Date) -> String {
        let s = max(0, Int(date.timeIntervalSinceNow))
        return s >= 3600 ? "\(s / 3600)h\((s % 3600) / 60)m" : "\(s / 60)m\(s % 60)s"
    }
}

extension Data {
    init?(hexString: String) {
        var data = Data(capacity: hexString.count / 2)
        var idx = hexString.startIndex
        while idx < hexString.endIndex {
            let next = hexString.index(idx, offsetBy: 2, limitedBy: hexString.endIndex) ?? hexString.endIndex
            guard let b = UInt8(hexString[idx..<next], radix: 16) else { return nil }
            data.append(b)
            idx = next
        }
        self = data
    }
}

struct ConnectorState: Codable {
    var name: String
    var status: String
    var requirement: String
    var uuid: String
    var url: String
    /// false when the org does not let this member connect it (an admin has to allow it first);
    /// such a connector is not shown on the connectors page at all.
    var eligible: Bool?
    var canConnect: Bool { eligible != false }
}

/// Connectors are set up per org: switching org can leave some of them signed out.
enum Connectors {
    static func list(orgUuid: String) -> [ConnectorState]? {
        let (status, json) = Usage.get("/organizations/\(orgUuid)/mcp/remote_servers_with_connection")
        guard status == 200, let arr = json as? [[String: Any]] else { return nil }
        return arr.map { o in
            let c = o["connection"] as? [String: Any]
            return ConnectorState(name: (o["name"] as? String) ?? "?",
                                  status: (c?["status"] as? String) ?? "unknown",
                                  requirement: (c?["connection_requirement"] as? String) ?? "",
                                  uuid: (o["uuid"] as? String) ?? "",
                                  url: (o["url"] as? String) ?? "",
                                  eligible: (c?["eligible"] as? NSNumber)?.boolValue)
        }
    }
}
