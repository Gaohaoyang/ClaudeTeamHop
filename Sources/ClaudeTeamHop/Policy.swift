import Foundation

struct Policy {
    var fiveHourSwitchAt: Double
    var weeklySwitchAt: Double
    var targetFiveHourMax: Double
    var targetWeeklyMax: Double

    var summary: String {
        "5 小时到 \(Int(fiveHourSwitchAt))% 或周用量到 \(Int(weeklySwitchAt))% 时切走；只切到 5 小时 < \(Int(targetFiveHourMax))%、周 < \(Int(targetWeeklyMax))% 的 team"
    }

    /// Why the current team should be left, or nil.
    func leaveReason(_ u: OrgUsage) -> String? {
        if let w = u.fiveHour, w.utilization >= fiveHourSwitchAt { return "5 小时用量 \(Int(w.utilization.rounded()))%" }
        if let w = u.sevenDay, w.utilization >= weeklySwitchAt { return "周用量 \(Int(w.utilization.rounded()))%" }
        return nil
    }

    func eligible(_ u: OrgUsage) -> Bool {
        u.error == nil && (u.fiveHour?.utilization ?? 0) < targetFiveHourMax && (u.sevenDay?.utilization ?? 0) < targetWeeklyMax
    }

    /// Best team to move to: core connectors signed in first, then the most weekly headroom
    /// (weekly is the scarce budget), then 5-hour usage, then the earlier 5-hour reset.
    func best(_ usages: [OrgUsage], current: String?, missing: [String: [String]]) -> OrgUsage? {
        usages.filter { $0.orgUuid != current && eligible($0) }.min { a, b in
            let ma = missing[a.orgUuid]?.count ?? 0, mb = missing[b.orgUuid]?.count ?? 0
            if ma != mb { return ma < mb }
            let wa = a.sevenDay?.utilization ?? 0, wb = b.sevenDay?.utilization ?? 0
            if abs(wa - wb) > 1 { return wa < wb }
            let fa = a.fiveHour?.utilization ?? 0, fb = b.fiveHour?.utilization ?? 0
            if abs(fa - fb) > 1 { return fa < fb }
            return (a.fiveHour?.resetsAt ?? .distantFuture) < (b.fiveHour?.resetsAt ?? .distantFuture)
        }
    }
}

/// One snapshot of every team: usage, missing connectors, and the pick.
struct Snapshot {
    var at: Date
    var current: String?
    var usages: [OrgUsage]
    var missing: [String: [String]]     // orgUuid → core connectors not signed in
    var reconnect: [String: [String]]   // orgUuid → connectors that need reconnecting
    var blocked: [String: [String]]     // orgUuid → missing core connectors the org does not allow
    var next: OrgUsage?
    var leaveReason: String?

    var currentUsage: OrgUsage? { usages.first { $0.orgUuid == current } }

    static func take(_ cfg: inout Config) -> Snapshot {
        let current = DesktopLog.currentOrg()
        let usages = Usage.all(&cfg)
        var states: [String: [ConnectorState]] = [:]
        let lock = NSLock()
        let ids = usages.map(\.orgUuid)
        DispatchQueue.concurrentPerform(iterations: ids.count) { i in
            if let l = Connectors.list(orgUuid: ids[i]) { lock.lock(); states[ids[i]] = l; lock.unlock() }
        }
        if cfg.coreConnectors == nil, let cur = current, let l = states[cur] {
            cfg.coreConnectors = l.filter { $0.status == "connected" }.map(\.name)
            cfg.save()
        }
        let core = Set(cfg.coreConnectors ?? [])
        var missing: [String: [String]] = [:], reconnect: [String: [String]] = [:], blocked: [String: [String]] = [:]
        for (org, l) in states {
            let connected = Set(l.filter { $0.status == "connected" }.map(\.name))
            missing[org] = core.subtracting(connected).sorted()
            let notAllowed = Set(l.filter { !$0.canConnect }.map(\.name))
            blocked[org] = missing[org]?.filter { notAllowed.contains($0) }
            reconnect[org] = l.filter { $0.status == "needs_reconnect" }.map(\.name)
        }
        let policy = cfg.policy
        let cu = usages.first { $0.orgUuid == current }
        return Snapshot(at: Date(), current: current, usages: usages, missing: missing, reconnect: reconnect, blocked: blocked,
                        next: policy.best(usages, current: current, missing: missing),
                        leaveReason: cu.flatMap { policy.leaveReason($0) })
    }

    /// "Google Drive（team 未开放）、Hex": marks the ones the user cannot connect themselves.
    static func label(_ missing: [String], blocked: [String]?) -> String {
        missing.map { (blocked ?? []).contains($0) ? "\($0)（team 未开放）" : $0 }.joined(separator: "、")
    }

    func describe(_ cfg: Config) -> String {
        var lines: [String] = []
        for u in usages {
            var l = (u.orgUuid == current ? "▶ " : u.orgUuid == next?.orgUuid ? "→ " : "  ") + u.name + "：" + u.line
            if let m = missing[u.orgUuid], !m.isEmpty { l += "｜缺 " + Snapshot.label(m, blocked: blocked[u.orgUuid]) }
            lines.append(l)
        }
        lines.append("下一个：" + (next?.name ?? "没有符合条件的 team"))
        if let r = leaveReason { lines.append("当前 team 该切了：\(r)") }
        lines.append("规则：" + cfg.policy.summary)
        return lines.joined(separator: "\n")
    }
}
