import AppKit
import ApplicationServices

enum MenuOutcome: Equatable {
    case alreadyThere
    case switched
    case failed(String)

    var isFailure: Bool { if case .failed = self { return true }; return false }
    var text: String {
        switch self {
        case .alreadyThere: return "已经在目标 team"
        case .switched: return "已切换"
        case .failed(let why): return "失败：\(why)"
        }
    }
}

/// Drives the account menu that claude.ai draws at the bottom of its sidebar. Claude Desktop
/// and claude.ai in Chrome render the same web app, so one routine serves both.
///
/// Layout (Desktop 18.x / claude.ai, 2026-12): a pop-up button labelled
/// "<display name> <org name>" opens a menu whose first item is the current org; that item
/// has a submenu listing every org as "<org name> <plan>" (e.g. "Acme Team · Premium seat").
/// Picking an org there runs the page's own switch: it writes the lastActiveOrg cookie and reloads.
enum OrgMenu {
    static let itemRoles: Set<String> = ["AXMenuItem", "AXMenuItemRadio", "AXMenuItemCheckBox"]
    static let sidebarOpeners = ["Open sidebar", "Expand sidebar", "Show sidebar", "打开侧边栏", "展开侧边栏"]
    static let planSuffix = try! NSRegularExpression(pattern: #"^(.+?) (Team|Enterprise|Pro|Max|Free|Plus)( · .*)?$"#)

    /// "Acme Team · Premium seat" → "Acme"; nil when the label is not an org entry.
    static func orgName(_ raw: String) -> String? {
        let label = clean(raw)
        let r = NSRange(label.startIndex..., in: label)
        guard let m = planSuffix.firstMatch(in: label, range: r), let g = Range(m.range(at: 1), in: label) else { return nil }
        return String(label[g])
    }

    /// Desktop labels the button "Alex Acme"; claude.ai in Chrome labels it
    /// "Alex · Acme" followed by a zero-width space.
    static func clean(_ label: String) -> String {
        label.replacingOccurrences(of: "\u{200B}", with: "").replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isCurrent(_ buttonLabel: String, _ name: String) -> Bool {
        let l = clean(buttonLabel)
        return l == name || l.hasSuffix(" " + name)
    }

    static func menuButton(_ roots: [AXUIElement], names: [String]) -> AXUIElement? {
        AX.first(in: roots) { e in
            let role = AX.role(e)
            guard role == "AXPopUpButton" || role == "AXButton" || role == "AXMenuButton" else { return false }
            let l = AX.label(e)
            guard !l.isEmpty, !l.hasPrefix("More options") else { return false }
            return names.contains { isCurrent(l, $0) }
        }
    }

    static func menuItems(_ roots: [AXUIElement]) -> [AXUIElement] {
        AX.all(in: roots) { itemRoles.contains(AX.role($0)) }
    }

    static func orgItem(_ items: [AXUIElement], _ name: String) -> AXUIElement? {
        items.first { orgName(AX.label($0)) == name }
    }

    // MARK: whose menu

    /// Whether the team menu is open. Its button says so itself (aria-expanded). Menu entries on
    /// screen do not: another menu of the app may be showing (a page in the browser pane with a
    /// menu of its own, a session's menu), and on 12-16 one was taken for the team menu. A
    /// button that does not say goes by what the entries say: the team menu names the team in
    /// use, and its list of teams the others.
    static func isOpen(expanded: Bool?, shown: [String], names: [String]) -> Bool {
        expanded ?? shown.contains { l in names.contains(clean(l)) || orgName(l).map(names.contains) == true }
    }

    /// The team menu's own entries among everything that shows: those that were not on screen
    /// before it was opened. Each earlier entry takes out one entry of the same wording.
    static func own<T>(_ shown: [T], before: [String], label: (T) -> String) -> [T] {
        var left = before
        return shown.filter { e in
            guard let i = left.firstIndex(of: label(e)) else { return true }
            left.remove(at: i)
            return false
        }
    }

    /// The entry that opens the list of teams: the one named after a team (the team in use).
    /// Other entries open a submenu too ("Help"); only a menu that names no team falls back to
    /// the first that does.
    static func teamsEntry<T>(_ own: [T], names: [String], label: (T) -> String, opensMenu: (T) -> Bool) -> T? {
        let openers = own.filter(opensMenu)
        return openers.first { names.contains(clean(label($0))) } ?? openers.first
    }

    static func otherMenuText(_ shown: [String]) -> String {
        let some = shown.prefix(3).map { l -> String in
            let l = clean(l)
            return l.count > 24 ? String(l.prefix(24)).trimmingCharacters(in: .whitespaces) + "…" : l
        }.joined(separator: " / ")
        return "Desktop 或 Chrome 里另开着一个菜单（\(some)\(shown.count > 3 ? " 等 \(shown.count) 项" : "")），不是 team 菜单，不去动它"
    }

    static func opensMenu(_ e: AXUIElement) -> Bool { AX.flag(e, "AXHasPopup") == true }

    static func teamMenuOpen(names: [String], roots: [AXUIElement]) -> Bool {
        isOpen(expanded: menuButton(roots, names: names).flatMap { AX.flag($0, "AXExpanded") },
               shown: menuItems(roots).map(AX.label), names: names)
    }

    /// The team menu's own entries: `others` is what another menu was showing when it was opened.
    static func ownItems(_ roots: [AXUIElement], others: [String]) -> [AXUIElement] {
        own(menuItems(roots), before: others, label: AX.label)
    }

    /// Closes the team menu with its own button, which closes the menu and its list of teams at
    /// once, and presses nothing when the team menu is not open. No key is sent: an Escape goes
    /// to whatever has the keyboard, which may be the session in front (it stops the running
    /// turn) or another page, and it has left the menu open. `settle` waits for a press to take
    /// effect. The button opens and closes in turn, hence the odd limit: a menu whose state
    /// reads wrong ends up closed. Returns how many times it pressed.
    @discardableResult
    static func closeMenu(open: () -> Bool, press: () -> Void, settle: () -> Void, limit: Int = 3) -> Int {
        var presses = 0
        while presses < limit, open() {
            press()
            presses += 1
            settle()
        }
        return presses
    }

    static func closeMenu(names: [String], roots: () -> [AXUIElement]) {
        func open() -> Bool { teamMenuOpen(names: names, roots: roots()) }
        closeMenu(open: open,
                  press: { if let b = menuButton(roots(), names: names) { _ = AX.press(b) } },
                  settle: {
                      _ = waitFor(2, every: 0.1) { open() ? nil : true }
                      usleep(100_000)
                  })
        if open() { Log.info("team 菜单没关上，还开着") }
    }

    static func findButton(names: [String], roots: () -> [AXUIElement], wait: TimeInterval) -> AXUIElement? {
        if let b = waitFor(min(wait, 6), { menuButton(roots(), names: names) }) { return b }
        // A collapsed sidebar hides the menu; open it and look again.
        if let opener = AX.first(in: roots(), { AX.role($0) == "AXButton" && sidebarOpeners.contains(AX.label($0)) }) {
            _ = AX.press(opener)
        }
        return waitFor(max(wait - 6, 2)) { menuButton(roots(), names: names) }
    }

    /// Opens the org submenu and returns the org names it lists (then closes it).
    static func discover(names: [String], app: AXUIElement, pid: pid_t, roots: () -> [AXUIElement]) -> [String]? {
        guard findButton(names: names, roots: roots, wait: 10) != nil else { Log.info("discover: 找不到菜单按钮"); return nil }
        guard let others = openMenu(names: names, roots: roots) else { Log.info("discover: 菜单没弹出来"); return nil }
        func mine() -> [AXUIElement] { ownItems(roots(), others: others) }
        guard let trigger = waitFor(4, { teamsEntry(mine(), names: names, label: AX.label, opensMenu: opensMenu) }) else {
            Log.info("discover: 没有带子菜单的项；看到 \(mine().map { AX.label($0) + "/" + String(describing: AX.attr($0, "AXHasPopup")) })")
            closeMenu(names: names, roots: roots); return nil
        }
        _ = AX.press(trigger)
        let found = waitFor(4) { () -> [String]? in
            let n = mine().compactMap { orgName(AX.label($0)) }
            return n.isEmpty ? nil : n
        }
        closeMenu(names: names, roots: roots)
        return found
    }

    /// Opens the team menu and returns what another menu of the app was showing at that moment
    /// (nothing, as a rule); nil when the team menu would not open. A page that has just loaded
    /// draws the button, then replaces it when it finishes starting up, so: let the page settle,
    /// look the button up again before every press, and never press while the menu is already
    /// open (that would close it).
    static func openMenu(names: [String], roots: () -> [AXUIElement], attempts: Int = 4) -> [String]? {
        Thread.sleep(forTimeInterval: 1.5)
        var others: [String] = []
        // Open, and drawn: the button may say so a moment before the entries are there.
        func ready() -> Bool {
            let r = roots()
            return teamMenuOpen(names: names, roots: r) && !ownItems(r, others: others).isEmpty
        }
        for i in 0..<attempts {
            let r = roots()
            guard let button = menuButton(r, names: names) else {
                Thread.sleep(forTimeInterval: 1); continue
            }
            let shown = menuItems(r).map(AX.label)
            if isOpen(expanded: AX.flag(button, "AXExpanded"), shown: shown, names: names) {
                if waitFor(2, { ready() ? true : nil }) != nil { return others }
            } else {
                // The team menu is closed, so whatever shows belongs to another menu.
                if !shown.isEmpty, shown != others { Log.info(otherMenuText(shown)) }
                others = shown
                _ = AX.press(button)
                if waitFor(3, { ready() ? true : nil }) != nil { return others }
            }
            Log.info("team 菜单第 \(i + 1) 次没弹出来，重试")
            Thread.sleep(forTimeInterval: 1.5)
        }
        return nil
    }

    static let confirmLabels: Set<String> = ["Switch organization", "Switch organisation", "切换组织"]

    /// After the target was not found in the open menu: whether to open the menu once more
    /// (three opens in all). Only a menu that lists teams (entries "<team> <plan>") says the
    /// target is not there. One that lists none was closed under us (a click or a key anywhere
    /// closes it), or showed only its first level: on 12-17 at 14:19 the list of teams in Chrome
    /// did not open (only "<team in use> / Settings / Profile / …"), the switch gave up, and the
    /// same step worked at once an hour later.
    static func retryAfterMiss(seen: [String], attempt: Int) -> Bool {
        attempt < 3 && !listsTeams(seen)
    }

    static func listsTeams(_ seen: [String]) -> Bool { seen.contains { orgName($0) != nil } }

    static func missText(_ target: String, seen: [String]) -> String {
        if seen.isEmpty { return "team 菜单打开后又关掉了（可能被一次点击或按键关掉），没点到「\(target)」" }
        let shown = seen.map(clean).joined(separator: " / ")
        return listsTeams(seen) ? "菜单里没有「\(target)」，只看到：\(shown)"
                                : "team 列表没展开（菜单里只有：\(shown)），没点到「\(target)」"
    }

    static func switchTo(_ target: String, names: [String], app: AXUIElement, pid: pid_t,
                         roots: () -> [AXUIElement], waitForButton: TimeInterval = 20) -> MenuOutcome {
        guard let button = findButton(names: names, roots: roots, wait: waitForButton) else {
            return .failed("找不到侧边栏底部的 team 菜单")
        }
        let current = clean(AX.label(button))
        if isCurrent(current, target) { return .alreadyThere }
        var found: AXUIElement?
        var attempt = 1
        while found == nil {
            guard let others = openMenu(names: names, roots: roots) else { return .failed("team 菜单按了 4 次都没弹出来") }
            func mine() -> [AXUIElement] { ownItems(roots(), others: others) }
            found = waitFor(1.5) { orgItem(mine(), target) }
            if found == nil, let trigger = waitFor(4, { teamsEntry(mine(), names: names, label: AX.label, opensMenu: opensMenu) }) {
                _ = AX.press(trigger)
                found = waitFor(3) { orgItem(mine(), target) }
            }
            if found != nil { break }
            // Entries of another menu do not count: with the team menu gone, nothing was seen.
            let seen = teamMenuOpen(names: names, roots: roots()) ? mine().map(AX.label) : []
            closeMenu(names: names, roots: roots)
            guard retryAfterMiss(seen: seen, attempt: attempt) else { return .failed(missText(target, seen: seen)) }
            Log.info(seen.isEmpty ? "team 菜单打开后又关掉了（可能被一次点击或按键关掉），再开一次"
                                  : "team 列表没展开（菜单里只有：\(seen.map(clean).joined(separator: " / "))），再开一次")
            attempt += 1
            Thread.sleep(forTimeInterval: 1.5)
        }
        guard let hit = found, AX.press(hit) else { return .failed("按不下菜单项 \(target)") }
        // Desktop asks first when leaving an org with open terminals or running sessions
        // ("Switch to X? … drafts will be deleted"); the user chose to confirm it automatically.
        if let confirm = waitFor(4, every: 0.3, {
            AX.first(in: roots()) { AX.role($0) == "AXButton" && confirmLabels.contains(AX.label($0)) && AX.enabled($0) }
        }) {
            Log.info("Desktop 弹出切换确认框，自动点「\(AX.label(confirm))」")
            guard AX.press(confirm) else { return .failed("按不下切换确认框里的按钮") }
        }
        return .switched
    }
}
