import Foundation

/// Desktop's "Approve Claude" window. On some switches Desktop asks the user to approve it on the
/// new team before Claude Code can run there. Until they do, it opens no session, so the relay
/// can reach none (12-25: the approval came 1h9m after the switch). Desktop closes the window
/// after 10 minutes and does not put it up again by itself. The app only says so and waits: the
/// approval is the user's to give.
enum Approval {
    private static let refused = "approval_needed"
    private static let window = "silent authorize: opening"
    /// A session brought to the front, or sent a message. ("sessionId=null", no session in front,
    /// is logged whenever the page loads, approved or not.)
    private static let sessions = ["LocalSessions.setFocusedSession: sessionId=local_", "LocalSessions.sendMessage: sessionId=local_"]
    private static let signIn = "performing fresh /authorize"
    private static let failures = ["fresh exchange failed", "failed to obtain oauth token"]

    /// How long a sign that it was given must stand: a sign-in is refused a second or two after
    /// it is asked for, and a page that has just loaded may still find that it must ask.
    static let settle: TimeInterval = 5

    /// Whether Desktop still waits for the approval, by its log lines since the switch.
    static func needed(_ lines: [String], org: String, now: Date = Date()) -> Bool {
        lines.contains { $0.contains(refused) } && !given(lines, org: org, now: now)
    }

    /// Whether the approval was given: after the last time Desktop asked, it opened a session, or
    /// signed in to `org` without being refused.
    static func given(_ lines: [String], org: String, now: Date = Date()) -> Bool {
        let start = lines.lastIndex { $0.contains(refused) || $0.contains(window) }.map { $0 + 1 } ?? 0
        func stands(_ line: String) -> Bool { DesktopLog.date(line).map { now.timeIntervalSince($0) >= settle } ?? false }
        var signedIn: String?
        for line in lines[start...] {
            if sessions.contains(where: line.contains), stands(line) { return true }
            guard line.contains("orgId=\(org)") else { continue }
            if line.contains(signIn) { signedIn = line }
            else if failures.contains(where: line.contains) { signedIn = nil }
        }
        return signedIn.map(stands) ?? false
    }

    /// The lines these go by, written since `since`. A long wait can outlast main.log, so the
    /// file before it is read too when it reaches that far.
    static func log(since: Date) -> [String] {
        let marks = [refused, window, signIn] + sessions + failures
        return DesktopLog.files().prefix(2).filter { Sessions.modified($0) >= since }.reversed()
            .flatMap { DesktopLog.lines(in: $0, holding: marks) }
            .filter { (DesktopLog.date($0) ?? .distantPast) >= since.addingTimeInterval(-1) }
    }

    static func needed(since: Date, org: String) -> Bool { needed(log(since: since), org: org) }
}

/// A relay that could not go out because Desktop still waited for the approval. Kept in a file,
/// so that it outlives the switch and a restart of the app; the menu bar app sends it once the
/// approval is given.
///
/// The same file keeps the sessions the relay left alone because their prompt box held text
/// (`boxes`). Each goes on once the user has it in front with the box empty.
struct HeldRelay: Codable {
    /// When the switch landed that it belongs to; Desktop asked for the approval after that.
    var since: Date
    /// The team it is for.
    var org: String
    var plan: Relay.Plan
    /// Held for text in the prompt boxes; otherwise for the approval.
    var boxes: Bool? = nil

    var waitsForApproval: Bool { boxes != true }

    enum Step: Equatable {
        case wait, deliver
        /// Desktop has moved to another team without this app.
        case drop
    }

    /// `lines`: Desktop's log since `since`.
    func step(currentOrg: String?, lines: [String], now: Date = Date()) -> Step {
        guard let currentOrg else { return .wait }
        guard currentOrg == org else { return .drop }
        return Approval.given(lines, org: org, now: now) ? .deliver : .wait
    }

    /// The same for sessions held for the text in their boxes. `front` is the session Desktop
    /// shows, `text` what its box holds (nil: not read) and `idle` how long ago a key was pressed:
    /// a box just cleared may be about to get the user's own message.
    func boxStep(currentOrg: String?, front: String?, text: String?, idle: TimeInterval) -> Step {
        guard let currentOrg else { return .wait }
        guard currentOrg == org else { return .drop }
        guard let front, ids.contains(front), let text, idle >= 5 else { return .wait }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .deliver : .wait
    }

    /// Every session it holds something for.
    var ids: Set<String> { Set(plan.sessions.map(\.sessionId) + (plan.models ?? []).map(\.sessionId)) }

    /// Only what it holds for these sessions; nil when that is nothing.
    func only(_ ids: Set<String>) -> HeldRelay? {
        var part = self
        part.plan.sessions = plan.sessions.filter { ids.contains($0.sessionId) }
        let models = (plan.models ?? []).filter { ids.contains($0.sessionId) }
        part.plan.models = models.isEmpty ? nil : models
        return part.ids.isEmpty ? nil : part
    }

    func without(_ ids: Set<String>) -> HeldRelay? { only(self.ids.subtracting(ids)) }

    /// `plan` held for the boxes, together with what is held for them on the same team already.
    static func adding(_ plan: Relay.Plan, org: String, since: Date, to old: HeldRelay?) -> HeldRelay {
        var new = HeldRelay(since: since, org: org, plan: plan, boxes: true)
        if let old, old.boxes == true, old.org == org, let rest = old.without(new.ids) {
            new.plan.sessions = rest.plan.sessions + plan.sessions
            let models = (rest.plan.models ?? []) + (plan.models ?? [])
            new.plan.models = models.isEmpty ? nil : models
        }
        return new
    }

    /// Keeps `plan` for later; sessions held before that have gone on by now are let go.
    static func keep(_ plan: Relay.Plan, org: String) {
        let old = load().flatMap { held in held.only(Set(held.leftNow().sessions.map(\.sessionId) + (held.leftNow().models ?? []).map(\.sessionId))) }
        adding(plan, org: org, since: Date(), to: old).save()
    }

    /// Lets go of these sessions.
    static func forget(_ ids: Set<String>) {
        guard let held = load() else { return }
        if let rest = held.without(ids) { rest.save() } else { clear() }
    }

    /// The plan without the sessions that have gone on since: the user sent them something
    /// (`lines`), or they are running.
    func left(sent lines: [String], running: Set<String>) -> Relay.Plan {
        let later = lines.filter { (DesktopLog.date($0) ?? .distantPast) >= since }
        func stopped(_ id: String) -> Bool {
            !running.contains(id) && !later.contains { $0.contains("LocalSessions.sendMessage: sessionId=\(id)") }
        }
        var left = plan
        left.sessions = plan.sessions.filter { stopped($0.sessionId) }
        left.models = plan.models?.filter { stopped($0.sessionId) }
        return left
    }

    /// The same, by Desktop's log and what runs now.
    func leftNow() -> Relay.Plan {
        left(sent: Approval.log(since: since), running: Set(Sessions.runningNow().working.map(\.id)))
    }

    static let file = Paths.supportDir.appendingPathComponent("held-relay.json")

    static func load() -> HeldRelay? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(HeldRelay.self, from: $0) }
    }

    func save() { writeJSON(self, to: Self.file) }

    static func clear() { try? FileManager.default.removeItem(at: file) }
}
