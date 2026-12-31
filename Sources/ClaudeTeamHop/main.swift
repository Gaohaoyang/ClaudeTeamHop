import AppKit

let usage = """
ClaudeTeamHop — switch Claude Desktop between teams, keep Claude in Chrome within reach of its
sessions, watch every team's usage and move to the best one automatically.

  claudeteamhop                       menu bar app (default when launched as ClaudeTeamHop.app)
  claudeteamhop status                Desktop / extension teams and readiness
  claudeteamhop usage                 5-hour / weekly usage of every team, missing connectors, next pick
  claudeteamhop panel-preview <png> [--demo] [--dark] [--en|--zh]  draw the menu bar panel into a picture (--demo: made-up
                                teams; --en / --zh: in English or Chinese instead of the config's language)
  claudeteamhop connectors [--all]    connector sign-in state per team
  claudeteamhop teams                 read the team list from Desktop's account menu
  claudeteamhop switch <team> [--no-relay] [--restart-fallback] [--force-chrome]
  claudeteamhop setup [--yes]         install the helper and turn on the extension's follow mode
                                (quits and reopens Chrome once)
  claudeteamhop chrome <team>         only move claude.ai in Chrome (and so the extension)
  claudeteamhop chrome-follow         finish a switch that left Chrome on the old team, once Desktop has
                                reconnected to Chrome (the menu bar app does this by itself)
  claudeteamhop chrome-probe          read the team menu of claude.ai in Chrome without switching
  claudeteamhop force-chrome <team>   fallback: restart Chrome with the extension set to <team>
  claudeteamhop model-test <session> <model>  type /model <model> into one session and check Desktop recorded it
  claudeteamhop other-model              what happens once Fable is out on every team, and sessions stopped by a limit
  claudeteamhop relay-test <session> [--dry-run]  send a session a harmless test message (--dry-run: print the real one)
  claudeteamhop artifacts [--all]     published pages and the team each copy lives in
  claudeteamhop relay-missed [--dry-run] [--only] [<session id>…]  resend "continue" to sessions the last switch cut off
                                that are still stopped, and to any session named here (local_… id);
                                --only: to the named ones alone
  claudeteamhop running               sessions mid-turn right now (an automatic switch waits for these)
  claudeteamhop reset-check           open Desktop's Usage page and say whether its reset button is there (presses nothing)
  claudeteamhop affected [since]      sessions a switch hurt since "yyyy-MM-dd HH:mm:ss"
"""

func team(_ cfg: Config, _ args: [String]) -> Team {
    guard let q = args.first(where: { !$0.hasPrefix("--") }), let t = cfg.team(matching: q) else {
        print("找不到 team。可选：\(cfg.names.joined(separator: " / "))"); exit(2)
    }
    return t
}

let args = Array(CommandLine.arguments.dropFirst())
let cfg = Config.load()

switch args.first {
case nil where Bundle.main.bundleURL.pathExtension == "app" && isatty(STDIN_FILENO) == 0, "menubar":
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = MenuBarApp()
    app.delegate = delegate
    app.run()

case "status":
    print(Switcher.status(cfg))

case "usage":
    var c = cfg
    print(Snapshot.take(&c).describe(c))

case "panel-preview":
    // Draws the menu bar panel with the current usage into a PNG (reads usage, changes nothing).
    guard args.count > 1 else { print("用法：claudeteamhop panel-preview <out.png>"); exit(2) }
    var c = cfg
    var st = PanelState()
    if args.contains("--demo") {
        (st, c) = PanelDemo.state()
    } else {
        st.snap = Snapshot.take(&c)
        if let data = try? Data(contentsOf: MenuBarApp.samplesFile), let s = try? JSONDecoder().decode([UsageSample].self, from: data) { st.samples = s }
    }
    if args.contains("--en") { c.language = "en" }
    if args.contains("--zh") { c.language = "zh" }
    let model = PanelModel()
    PanelFill.fill(model, st, cfg: c)
    let ok = MainActor.assumeIsolated { PanelPicture.write(model, to: URL(fileURLWithPath: args[1]), dark: args.contains("--dark")) }
    print(ok ? "已写入 \(args[1])" : "没画出来")

case "connectors":
    for t in cfg.teams where t.orgUuid != nil {
        guard let list = Connectors.list(orgUuid: t.orgUuid!) else { print("\(t.name)：读不到"); continue }
        let byStatus = Dictionary(grouping: list, by: { $0.status })
        print("\(t.name)：" + byStatus.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: "，"))
        print("    已连：" + list.filter { $0.status == "connected" }.map(\.name).joined(separator: "、"))
        let broken = list.filter { $0.status == "needs_reconnect" }.map(\.name)
        if !broken.isEmpty { print("    要重连：" + broken.joined(separator: "、")) }
        if args.contains("--all") { for c in list where c.status == "not_connected" { print("    未连：\(c.name)") } }
    }

case "api-shape":
    // Debug: prints the JSON structure (keys and types, no values) of a claude.ai API path.
    // A third argument names one top-level key to print in full.
    func shape(_ x: Any?, _ d: Int = 0) -> Any {
        if let o = x as? [String: Any] { return d > 3 ? "{…}" : o.mapValues { shape($0, d + 1) } }
        if let a = x as? [Any] { return a.isEmpty ? [] : [shape(a[0], d + 1), "×\(a.count)"] }
        if x is NSNumber { return "num" }; if x is String { return "str" }; return "null"
    }
    let (st, json) = Usage.get(args.count > 1 ? args[1] : "/organizations")
    print("HTTP \(st)")
    if args.count > 2 {
        let value = (json as? [String: Any])?[args[2]] ?? NSNull()
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
        print(data.map { String(decoding: $0, as: UTF8.self) } ?? "null")
    } else if let data = try? JSONSerialization.data(withJSONObject: shape(json), options: [.prettyPrinted, .sortedKeys]) {
        print(String(decoding: data, as: UTF8.self))
    }

case "ax-find":
    // Debug: what Desktop's windows hold that matches a pattern (role, label or text), for
    // finding out what a page calls its buttons.
    guard args.count > 1, let re = try? NSRegularExpression(pattern: args[1], options: [.caseInsensitive]) else {
        print("用法：claudeteamhop ax-find <正则>"); exit(2)
    }
    guard let app = Desktop.app else { print("Claude Desktop 没在运行"); exit(1) }
    let ax = AX.appElement(app)
    Thread.sleep(forTimeInterval: 0.5)
    func line(_ e: AXUIElement) -> String {
        [AX.role(e), AX.str(e, kAXSubroleAttribute), AX.label(e), AX.value(e), AX.actions(e).joined(separator: ",")]
            .map { String($0.prefix(140)) }.joined(separator: " | ")
    }
    let hits = AX.all(in: AX.windows(ax)) { e in
        let text = line(e)
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
    for e in hits.prefix(80) { print(line(e)) }
    print("\(hits.count) 个匹配；Desktop 在当前桌面上有 \(AX.windows(ax).count) 个窗口")

case "teams":
    var c = cfg
    if Switcher.discoverTeams(&c) != nil {
        print("ClaudeTeamHop 管理的 team：\(c.names.joined(separator: " / "))（忽略：\((c.ignoredTeams ?? []).joined(separator: ", "))）")
    } else {
        print("读不到 Desktop 的 team 菜单"); exit(1)
    }

case "switch":
    let rest = Array(args.dropFirst())
    var o = SwitchOptions()
    o.relay = !rest.contains("--no-relay")
    o.restartFallback = rest.contains("--restart-fallback")
    o.forceChromeFallback = rest.contains("--force-chrome")
    let r = Switcher.run(to: team(cfg, rest), cfg: cfg, options: o)
    if r.chromeHeldOn != nil { print("Chrome 之后由菜单栏 app 自动跟过去；它没在运行的话，到时运行 claudeteamhop chrome-follow") }
    exit(r.desktopOk && r.chromeOk ? 0 : 1)

case "setup":
    guard Helper.install(cfg) else { exit(1) }
    if !AX.trusted { print("提示：当前进程没有辅助功能权限") }
    if Chrome.extensionState(cfg)?.followEnabled == true { print("扩展跟随已开启"); exit(0) }
    guard args.contains("--yes") else { print("会退出并重开 Chrome 一次。确认请加 --yes"); exit(2) }
    let ok = Chrome.enableFollow(cfg)
    Thread.sleep(forTimeInterval: 6)
    print(ok && Chrome.extensionState(cfg)?.followEnabled == true ? "准备完成：扩展跟随已开启" : "准备未完成，看日志")

case "chrome":
    let t = team(cfg, Array(args.dropFirst()))
    let outcome = Chrome.switchClaudeAi(to: t, cfg: cfg)
    print("claude.ai：\(outcome.text)")
    if !outcome.isFailure, let uuid = t.orgUuid {
        if Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 40) {
            print("扩展已跟到 \(t.name)；" + Switcher.reach(uuid, cfg))
        } else {
            print("40 秒内扩展没跟上")
        }
    }

case "chrome-follow":
    let r = Switcher.followChrome(cfg)
    print(r.text)
    if case .failed = r { exit(1) }

case "bridge":
    // Debug: Desktop's connection to Claude in Chrome as its log shows it; with paths, as
    // those log files show it (newest first).
    let files = args.dropFirst().map { URL(fileURLWithPath: $0) }
    print(Switcher.describe(files.isEmpty ? Switcher.bridgeNow() : DesktopLog.bridge(files: files, currentOrg: nil), cfg))

case "chrome-probe":
    print(Chrome.probe(cfg).map { "Chrome 里的 team：" + $0.joined(separator: " / ") } ?? "Chrome 里读不到 team 菜单")

case "force-chrome":
    let t = team(cfg, Array(args.dropFirst()))
    guard let uuid = t.orgUuid else { print("\(t.name) 的 ID 还没学到，先运行 claudeteamhop usage"); exit(2) }
    let ok = Chrome.forceOrg(uuid, cfg: cfg) && Chrome.waitForExtension(org: uuid, cfg: cfg, timeout: 60)
    print(ok ? "扩展已切到 \(t.name)" : "扩展仍未切到 \(t.name)")

case "sync-sessions":
    // Copy sessions (with archive state and deletions) from Desktop's current team to <team>.
    let t = team(cfg, Array(args.dropFirst()))
    guard let from = DesktopLog.currentOrg(), let to = t.orgUuid, from != to else { print("需要一个不是当前 team 的目标"); exit(2) }
    print("\(cfg.name(of: from)) → \(t.name)：" + Sessions.sync(from: from, to: to).text)

case "connector-info":
    // connector-info <team> <name>: the fields that say where a connector is added from.
    guard args.count > 2, let org = team(cfg, [args[1]]).orgUuid else { print("用法：claudeteamhop connector-info <team> <connector 名>"); exit(2) }
    let (status, json) = Usage.get("/organizations/\(org)/mcp/remote_servers_with_connection")
    guard status == 200, let arr = json as? [[String: Any]] else { print("HTTP \(status)"); exit(1) }
    for o in arr where ((o["name"] as? String) ?? "").localizedCaseInsensitiveContains(args[2]) {
        for k in ["name", "directory_slug", "url", "uuid", "mcp_directory_server_uuid", "existing", "anthropic_managed", "auto_connect", "additional_install"] {
            print("\(k)：\(o[k].map { "\($0)" } ?? "nil")")
        }
        print("connection：\(o["connection"] ?? "nil")")
    }

case "relay-test":
    // relay-test <session id>: run the real relay (plan, resend, delivery check) against one session.
    guard args.count > 1 else { print("用法：claudeteamhop relay-test <local_… 会话 id>"); exit(2) }
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
    let id = f.string(from: Date())
    let cur = DesktopLog.currentOrg().map { cfg.name(of: $0) } ?? "当前 team"
    let here = cfg.team(uuid: DesktopLog.currentOrg() ?? "") ?? Team(name: cur, orgUuid: DesktopLog.currentOrg())
    var plan = Relay.makePlan(to: here, affected: [(id: args[1], reason: "tasks")], limited: [], fromName: cur, relayID: "test-\(id)")
    // --dry-run: print the message a real switch would send this session, and send nothing.
    if args.contains("--dry-run") { print(plan.sessions.first?.message ?? "这个会话已归档或找不到"); exit(0) }
    for i in plan.sessions.indices {
        plan.sessions[i].message = "【ClaudeTeamHop 接力测试】这是一条测试消息，不是真的切换了 team。请只回复“收到接力测试”，不要做其它事。（\(plan.sessions[i].marker)）"
    }
    writeJSON(plan, to: Paths.logDir.appendingPathComponent("relay-test-\(id).json"))
    print("transcript：\(plan.sessions.first?.transcript ?? "找不到")")
    print(Relay.deliver(plan, keep: false))

case "model-test":
    // model-test <session> <model id>: type `/model <id>` into one session, as the relay does, and
    // check that Desktop recorded it. Changes that session's model; nothing is remembered.
    guard args.count > 2, let app = Desktop.app else { print("用法：claudeteamhop model-test <local_… 会话 id> <模型 id>（Desktop 要在运行）"); exit(2) }
    let org = DesktopLog.currentOrg()
    print("之前：\(Models.of(args[1], org: org) ?? "读不到")")
    let command = "/model \(args[2])"
    let ax = AX.appElement(app)
    let before = Relay.focusedSession()
    let outcome = Relay.type(command, into: args[1], ax: ax, written: command,
                             logged: "LocalSessions.setModel: sessionId=\(args[1]), model=\(args[2])")
    if let before, before != args[1] { _ = Relay.open(before, ax: ax) }
    print("结果：\(outcome)")
    Thread.sleep(forTimeInterval: 2)
    print("之后：\(Models.of(args[1], org: org) ?? "读不到")")

case "other-model":
    // other-model: what automatic switching would do now about the other model, and the sessions
    // a model's week stopped. Changes nothing.
    var c = cfg
    let snap = Snapshot.take(&c)
    let names = snap.modelNames
    print("有自己周限额的模型：\(names.joined(separator: "、"))")
    print("下一步：\(snap.otherStep(cfg.policy).map { "\($0)" } ?? "不涉及（有能用 \(names.first ?? "Fable") 的 team，或没到阈值）")")
    let blocked = DesktopLog.limitBlocked()
    for b in blocked {
        let by = DesktopLog.byModel(b.message, models: names)
        print("\(b.id) \(by ? "被模型周限额挡住" : "被共享额度挡住") 模型 \(Models.of(b.id, org: snap.current) ?? "?")：\(b.message.prefix(80))")
    }
    if blocked.isEmpty { print("没有被额度挡住的会话") }
    let other = Models.id(cfg.otherModelName)
    let back = snap.current.map { Models.backChanges(org: $0, other: other, forgetting: false) } ?? []
    print("由本 app 换到 \(cfg.otherModelName)、等换回的会话：\(back.count) 个" + back.map { "\n  「\($0.title)」\($0.from ?? "?") → \($0.model)" }.joined())
    let leaving = snap.leaveReason != nil
    let fable = snap.currentUsage?.modelPeak.map { "\($0.name) 本周 \(Int($0.utilization.rounded()))%" } ?? "读不到 Fable"
    print("不切 team 就地换回：" + (Models.backHere(snap.currentUsage, leaving: leaving, policy: cfg.policy)
        ? "会（\(fable)，空闲 1 分钟后）"
        : "现在不会（\(fable)；" + ((snap.currentUsage?.modelPeak?.utilization ?? 100) >= cfg.policy.targetWeeklyMax
            ? "要低于 \(Int(cfg.policy.targetWeeklyMax))%）" : "这个 team 到了切换阈值，切到有 Fable 的 team 时再换回）")))

case "forecast":
    // forecast: the next 24 hours as the panel's timetable works them out, leg by leg, with
    // Fable alone and with the other model once Fable is used up. Changes nothing.
    var c = cfg
    let snap = Snapshot.take(&c)
    let now = Date()
    guard let current = snap.current, let cur = snap.currentUsage, cur.error == nil else { print("读不到当前 team 的用量"); exit(1) }
    let samples = MenuBarApp.loadSamples()
    guard let rate = Race.rate(samples, org: current, now: now) ?? Race.windowRate(cur, now: now) ?? Race.carried(samples, org: current, now: now) else { print("还没有速度可估"); exit(1) }
    print(String(format: "速度：5 小时每小时 %.1f%%，周每小时 %.2f%%", rate.five, rate.week))
    func show(_ f: Forecast) {
        for l in f.legs {
            print("  \(Race.time(l.start, now: now)) – \(Race.time(l.end, now: now))  \(l.name)  \(l.how)  \(l.why ?? "")")
        }
    }
    print("只用 Fable：")
    show(Race.forecast(snap.usages, current: current, rate: rate, policy: cfg.policy, missing: snap.missing, pagesHere: snap.pagesHere,
                       useFreeReset: cfg.useFreeReset ?? true, now: now))
    print("Fable 用完改用 \(cfg.otherModelName)：")
    show(Race.forecast(snap.usages, current: current, rate: rate, policy: cfg.policy, missing: snap.missing, pagesHere: snap.pagesHere,
                       useFreeReset: cfg.useFreeReset ?? true, other: Race.sharedRate(rate, cur), now: now))

case "artifacts":
    // artifacts [--all]            pages in use (or all) and the team each copy lives in
    // artifacts advice <session>   what the relay would tell that session in the current team
    // artifacts owner <url> <team> record by hand which team a page belongs to
    if args.count > 3, args[1] == "owner" {
        // The team by name, or its org id as Claude reports it (an "org_mismatch" error names the owner).
        let isOrgId = args[3].count == 36 && args[3].filter({ $0 == "-" }).count == 4
        guard let org = isOrgId ? args[3] : cfg.team(matching: args[3])?.orgUuid else { print("找不到 team。可选：\(cfg.names.joined(separator: " / "))"); exit(2) }
        Artifacts.setOwner(url: args[2], org: org)
        print("已记下：\(args[2]) 属于 \(cfg.name(of: org))")
    } else if args.count > 2, args[1] == "advice" {
        let all = Artifacts.pages()
        let here = DesktopLog.currentOrg() ?? ""
        let rec = Relay.sessionRecord(args[2], preferOrg: here)
        let urls = ((rec?["publishedArtifacts"] as? [[String: Any]]) ?? []).compactMap { $0["url"] as? String }
        print(Artifacts.advice(for: urls, in: here, pages: all, name: { cfg.name(of: $0) }))
    } else {
        let all = Artifacts.pages()
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        let groups = args.contains("--all") ? all.map { [$0] } : Artifacts.inUse(all)
        print("登记了 \(all.count) 个页面，其中 \(all.filter { $0.owner != nil }.count) 个知道属于哪个 team。" + (args.contains("--all") ? "" : "下面是在用的 \(groups.count) 个（--all 看全部）："))
        for g in groups {
            print("「\(g[0].title)」")
            let keys = g
            let copies = all.filter { p in keys.contains { $0.url == p.url || ($0.sourcePath != nil && $0.sourcePath == p.sourcePath) || $0.title == p.title } }
            for p in copies { print("    \(p.owner.map { cfg.name(of: $0) } ?? "不确定")｜\(f.string(from: p.updatedAt))｜\(p.url)") }
        }
    }

case "relay-missed":
    // Runs the relay again for Desktop's latest org change: sessions it cut off that are still
    // stopped (one that has moved on since no longer shows an open turn from before the change).
    guard let last = DesktopLog.lastOrgChange() else { print("Desktop 的日志里没有切换记录"); exit(1) }
    let to = cfg.team(uuid: last.to) ?? Team(name: cfg.name(of: last.to), orgUuid: last.to)
    // --only: just the sessions named here, not the others that are still stopped.
    let named = args.filter { $0.hasPrefix("local_") }
    var missed = Relay.missed(cut: Switcher.affected(since: last.at, cutAt: last.at, from: last.from, to: last.to, logBytes: 30_000_000),
                              limited: DesktopLog.limitBlockedSessions(), named: named,
                              running: Set(Sessions.runningNow().working.map(\.id)))
    if args.contains("--only") {
        missed.cut.removeAll { !named.contains($0.id) }
        missed.limited.removeAll { !named.contains($0) }
    }
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
    let plan = Relay.makePlan(to: to, affected: missed.cut, limited: missed.limited, fromName: cfg.name(of: last.from),
                              relayID: f.string(from: last.at) + "-补发", cutAt: last.at)
    print("最近一次切换：\(Log.stamp(last.at)) \(cfg.name(of: last.from)) → \(to.name)")
    for s in plan.sessions { print("  \(s.title)（\(s.reason)" + (s.queued.map { "，\($0) 条排队消息" } ?? "") + "）") }
    if plan.sessions.isEmpty { print("没有还停着的会话"); exit(0) }
    if args.contains("--dry-run") { exit(0) }
    if let held = HeldRelay.load(), held.waitsForApproval, held.step(currentOrg: last.to, lines: Approval.log(since: held.since)) == .wait {
        print("Desktop 还在等你点「Approve Claude」确认，现在打不开会话；点完后会自动让它们继续")
        exit(1)
    }
    writeJSON(plan, to: Paths.logDir.appendingPathComponent("relay-\(f.string(from: last.at))-missed.json"))
    HeldRelay.forget(Set(plan.sessions.map(\.sessionId)))
    let result = Relay.deliver(plan)
    Log.info("补发接力（\(Log.stamp(last.at)) 那次切换）：\(result)")
    print(result)

case "running":
    // What an automatic switch that came due right now would wait for.
    let now = Sessions.runningNow()
    if now.working.isEmpty {
        print("\(cfg.name(of: now.org)) 里现在没有会话在跑：自动切换到了阈值会直接切")
    } else {
        print("\(cfg.name(of: now.org)) 里正在跑的会话（\(now.working.count) 个）：")
        for s in now.working { print("  「\(s.title)」这一轮已跑 \(mmss(Date().timeIntervalSince(s.since)))｜\(s.id)") }
    }
    if !now.asking.isEmpty {
        print("在等你确认或回答、不算在跑的会话（\(now.asking.count) 个）：")
        for s in now.asking { print("  「\(s.title)」\(s.askText)，已等 \(mmss(Date().timeIntervalSince(s.askedAt ?? s.since)))｜\(s.id)") }
    }
    print("依据：\(now.evidence)")
    print(cfg.policy.waitSummary)

case "reset-check":
    print(ResetButton.check())

case "affected", "interrupted":
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let since = args.count > 1 ? (f.date(from: args.dropFirst().joined(separator: " ")) ?? Date().addingTimeInterval(-3600))
                               : Date().addingTimeInterval(-3600)
    print("受影响：\(DesktopLog.affectedSessions(since: since).map { "\($0.id) (\($0.reason))" })")
    print("卡额度：\(DesktopLog.limitBlockedSessions())")

default:
    print(usage)
}
