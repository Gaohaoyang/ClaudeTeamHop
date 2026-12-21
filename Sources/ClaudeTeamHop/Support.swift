import AppKit
import Foundation

// MARK: - Paths

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let configDir = home.appendingPathComponent(".config/claudeteamhop")
    static let configFile = configDir.appendingPathComponent("config.json")
    static let supportDir = home.appendingPathComponent("Library/Application Support/ClaudeTeamHop")
    static let helperDir = supportDir.appendingPathComponent("helper")
    static let backupDir = supportDir.appendingPathComponent("backups")
    static let logDir = home.appendingPathComponent("Library/Logs/ClaudeTeamHop")
    static let desktopLogDir = home.appendingPathComponent("Library/Logs/Claude")
    static let desktopLog = desktopLogDir.appendingPathComponent("main.log")
    static let desktopData = home.appendingPathComponent("Library/Application Support/Claude")
    static let chromeData = home.appendingPathComponent("Library/Application Support/Google/Chrome")
    static let extensionID = "fcoeoabgfenejglbffodgkkbkcdhcgfn"

    static func extensionStorage(profile: String) -> URL {
        chromeData.appendingPathComponent(profile)
            .appendingPathComponent("Local Extension Settings")
            .appendingPathComponent(extensionID)
    }
}

// MARK: - Config

struct Team: Codable, Equatable {
    /// The org name as claude.ai's account menu shows it.
    var name: String
    /// Learned from Desktop's log the first time ClaudeTeamHop switches to the team.
    var orgUuid: String?
    /// What the menu bar shows for the team. Defaults to the initials of the name.
    var short: String? = nil

    /// "Acme Research 2" → "AR2", "Acme-invite only(Main)" → "AIO".
    static func initials(_ name: String) -> String {
        let bare = name.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
        let words = bare.split { !$0.isLetter && !$0.isNumber }
        let out = words.map { w in w.allSatisfy(\.isNumber) ? String(w) : String(w.prefix(1)).uppercased() }.joined()
        return out.isEmpty ? String(name.prefix(4)) : out
    }
}

struct Config: Codable {
    var teams: [Team]
    /// Chrome profile folder that holds the Claude in Chrome extension.
    var chromeProfile: String?
    /// Absolute path to a node binary (the LevelDB helper runs on it).
    var nodePath: String?
    /// Folder the relay session opens in.
    var relayFolder: String?
    /// Send the "please continue" message to interrupted sessions after a switch.
    var relayEnabled: Bool?
    /// Teams in the account menu that ClaudeTeamHop leaves out.
    var ignoredTeams: [String]?
    var autoSwitch: Bool?
    /// Leave the current team when its 5-hour usage reaches this percent.
    var fiveHourSwitchAt: Double?
    /// Leave the current team when its weekly usage reaches this percent.
    var weeklySwitchAt: Double?
    /// Only move to teams below these.
    var targetFiveHourMax: Double?
    var targetWeeklyMax: Double?
    /// Connectors the user relies on; a target that has them signed in ranks first.
    var coreConnectors: [String]?
    var launchAtLogin: Bool?
    /// An automatic switch waits up to this many minutes for running sessions to finish their
    /// turn (default 10; 0 switches at once, as before).
    var idleWaitMinutes: Double?
    /// It stops waiting when the 5-hour or weekly usage reaches this percent (default 97).
    var noWaitAt: Double?
    /// At the switch threshold, use the team's free limit reset first when it has one that
    /// helps (by pressing Desktop's own reset button), and switch only without one (default
    /// true). When false, the switch notice only says that a reset is there to use by hand.
    var useFreeReset: Bool?
    /// The model to go on with once a model with a week of its own (Fable) is used up on every
    /// team (default "Opus 5.6"). Automatic switching then picks teams by the 5-hour and weekly
    /// limits and moves stopped sessions to it with `/model claude-opus-5-6` (the id is made from
    /// the name); the panel says how long it lasts.
    var fallbackModel: String?
    var otherModelName: String { fallbackModel ?? "Opus 5.6" }
    /// The language of the panel and the menu bar title: "zh" (default) or "en". The panel's
    /// 中 / EN switch sets it.
    var language: String?

    var english: Bool { language == "en" }

    var policy: Policy {
        Policy(fiveHourSwitchAt: fiveHourSwitchAt ?? 90, weeklySwitchAt: weeklySwitchAt ?? 95,
               targetFiveHourMax: targetFiveHourMax ?? 70, targetWeeklyMax: targetWeeklyMax ?? 85,
               idleWaitMax: max(0, idleWaitMinutes ?? 10) * 60, noWaitAt: noWaitAt ?? 97)
    }

    var profile: String { chromeProfile ?? "Profile 1" }
    var names: [String] { teams.map(\.name) }
    func shortName(_ name: String) -> String {
        teams.first { $0.name == name }?.short ?? Team.initials(name)
    }

    static let defaults = Config(
        // Filled in on the first usage refresh with every team the account belongs to.
        teams: [],
        chromeProfile: "Profile 1", nodePath: nil, relayFolder: nil, relayEnabled: true, ignoredTeams: ["Personal"], autoSwitch: true,
        fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85, coreConnectors: nil, launchAtLogin: true,
        idleWaitMinutes: 10, noWaitAt: 97)

    static func load() -> Config {
        if let data = try? Data(contentsOf: Paths.configFile),
           let cfg = try? JSONDecoder().decode(Config.self, from: data) {
            return cfg
        }
        let cfg = Config.defaults
        cfg.save()
        return cfg
    }

    func save() {
        try? FileManager.default.createDirectory(at: Paths.configDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) { try? data.write(to: Paths.configFile) }
    }

    func team(matching query: String) -> Team? {
        let q = query.lowercased()
        return teams.first { $0.orgUuid?.lowercased() == q || $0.name.lowercased() == q }
            ?? teams.first { ($0.orgUuid?.lowercased().hasPrefix(q) ?? false) || $0.name.lowercased().contains(q) }
    }

    func team(uuid: String?) -> Team? { uuid == nil ? nil : teams.first { $0.orgUuid == uuid } }

    /// Records the org id Desktop reported after switching to `name`.
    mutating func learn(name: String, uuid: String) {
        for i in teams.indices where teams[i].orgUuid == uuid && teams[i].name != name { teams[i].orgUuid = nil }
        if let i = teams.firstIndex(where: { $0.name == name }) { teams[i].orgUuid = uuid }
        else { teams.append(Team(name: name, orgUuid: uuid)) }
        save()
    }

    /// Merges the org names read from the account menu, keeping learned ids.
    mutating func merge(discovered: [String]) {
        var out: [Team] = []
        if ignoredTeams == nil { ignoredTeams = ["Personal"] }
        for n in discovered where !(ignoredTeams ?? []).contains(n) {
            if let t = teams.first(where: { $0.name == n }) ?? teams.first(where: { n.hasPrefix($0.name) || $0.name.hasPrefix(n) }) {
                out.append(Team(name: n, orgUuid: t.orgUuid, short: t.short))
            } else {
                out.append(Team(name: n, orgUuid: nil))
            }
        }
        if !out.isEmpty { teams = out; save() }
    }
    func name(of uuid: String?) -> String { team(uuid: uuid)?.name ?? (uuid.map { String($0.prefix(8)) } ?? "未知") }
}

// MARK: - Logging

enum Log {
    nonisolated(unsafe) static var echo = true
    /// Called with each message as it is logged (the panel shows the steps of a running switch).
    nonisolated(unsafe) static var onLine: ((String) -> Void)?
    static let file = Paths.logDir.appendingPathComponent("claudeteamhop.log")
    private static let lock = NSLock()

    static func info(_ message: String) {
        let line = "\(stamp()) \(message)"
        onLine?(message)
        lock.lock(); defer { lock.unlock() }
        if echo { print(line); fflush(stdout) }
        try? FileManager.default.createDirectory(at: Paths.logDir, withIntermediateDirectories: true)
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: file)
        }
    }

    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}

// MARK: - Process helpers

struct RunResult {
    var status: Int32
    var out: String
    var err: String
    var ok: Bool { status == 0 }
}

@discardableResult
func run(_ path: String, _ args: [String], timeout: TimeInterval = 120) -> RunResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = (env["PATH"] ?? "") + ":/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
    p.environment = env
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return RunResult(status: -1, out: "", err: "\(error)") }
    let deadline = Date().addingTimeInterval(timeout)
    var outData = Data(), errData = Data()
    let group = DispatchGroup()
    group.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    if p.isRunning { p.terminate() }
    _ = group.wait(timeout: .now() + 5)
    p.waitUntilExit()
    return RunResult(status: p.terminationStatus,
                     out: String(decoding: outData, as: UTF8.self),
                     err: String(decoding: errData, as: UTF8.self))
}

/// Polls `body` until it returns a value or `timeout` passes.
func waitFor<T>(_ timeout: TimeInterval, every interval: TimeInterval = 0.3, _ body: () -> T?) -> T? {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if let v = body() { return v }
        Thread.sleep(forTimeInterval: interval)
    } while Date() < deadline
    return body()
}

/// 157 → "2m37s".
func mmss(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded()))
    return "\(s / 60)m\(s % 60)s"
}

func notify(_ title: String, _ body: String) {
    let title = Reset.rehearsal ? "（演练）" + title : title
    func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    run("/usr/bin/osascript", ["-e", "display notification \"\(esc(body))\" with title \"\(esc(title))\""], timeout: 10)
}

/// Whether the screen is locked: the accessibility API cannot drive an app's menus then.
func screenLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
}

func readJSON(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func writeJSON<T: Encodable>(_ value: T, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if let data = try? enc.encode(value) { try? data.write(to: url) }
}
