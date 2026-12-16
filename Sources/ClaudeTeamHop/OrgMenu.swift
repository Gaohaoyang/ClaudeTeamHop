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

    static func orgItem(_ roots: [AXUIElement], _ name: String) -> AXUIElement? {
        menuItems(roots).first { orgName(AX.label($0)) == name }
    }

    /// The current-org entry that opens the org submenu.
    static func submenuTrigger(_ roots: [AXUIElement]) -> AXUIElement? {
        menuItems(roots).first { (AX.attr($0, "AXHasPopup") as? Bool) == true || (AX.attr($0, "AXHasPopup") as? Int) == 1 }
    }

    /// Closes the open team menu with Escape, one level per press, and presses nothing when no
    /// menu is showing: an Escape then goes to the session in front and stops its running turn.
    /// `shown` counts the menu entries on screen, `settle` waits for a press to take effect.
    /// Returns how many times it pressed.
    @discardableResult
    static func closeMenus(shown: () -> Int, press: () -> Void, settle: (Int) -> Void, limit: Int = 2) -> Int {
        var presses = 0
        while presses < limit {
            let before = shown()
            guard before > 0 else { break }
            press()
            presses += 1
            settle(before)
        }
        return presses
    }

    static func closeMenus(_ pid: pid_t, roots: () -> [AXUIElement]) {
        closeMenus(shown: { menuItems(roots()).count },
                   press: { AX.key(pid, AX.escape) },
                   settle: { before in
                       // A closing menu stays in the tree until its animation ends.
                       _ = waitFor(1, every: 0.1) { menuItems(roots()).count != before ? true : nil }
                       usleep(100_000)
                   })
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
        guard let button = findButton(names: names, roots: roots, wait: 10) else { Log.info("discover: 找不到菜单按钮"); return nil }
        guard openMenu(names: names, roots: roots) else { Log.info("discover: 菜单没弹出来"); _ = button; return nil }
        guard let trigger = waitFor(4, { submenuTrigger(roots()) }) else {
            Log.info("discover: 没有带子菜单的项；看到 \(menuItems(roots()).map { AX.label($0) + "/" + String(describing: AX.attr($0, "AXHasPopup")) })")
            closeMenus(pid, roots: roots); return nil
        }
        _ = AX.press(trigger)
        let found = waitFor(4) { () -> [String]? in
            let n = menuItems(roots()).compactMap { orgName(AX.label($0)) }
            return n.isEmpty ? nil : n
        }
        closeMenus(pid, roots: roots)
        return found
    }

    /// Opens the team menu. A page that has just loaded draws the button, then replaces it
    /// when it finishes starting up, so: let the page settle, look the button up again before
    /// every press, and never press while the menu is already open (that would close it).
    static func openMenu(names: [String], roots: () -> [AXUIElement], attempts: Int = 4) -> Bool {
        Thread.sleep(forTimeInterval: 1.5)
        for i in 0..<attempts {
            if !menuItems(roots()).isEmpty { return true }
            guard let button = menuButton(roots(), names: names) else {
                Thread.sleep(forTimeInterval: 1); continue
            }
            if (AX.attr(button, "AXExpanded") as? Bool) == true,
               waitFor(2, { menuItems(roots()).isEmpty ? nil : true }) != nil { return true }
            _ = AX.press(button)
            if waitFor(3, { menuItems(roots()).isEmpty ? nil : true }) != nil { return true }
            Log.info("team 菜单第 \(i + 1) 次没弹出来，重试")
            Thread.sleep(forTimeInterval: 1.5)
        }
        return false
    }

    static let confirmLabels: Set<String> = ["Switch organization", "Switch organisation", "切换组织"]

    /// After the target was not found in the open menu: whether to open the menu once more.
    /// A menu that shows nothing at all was closed under us (a click or a key anywhere closes
    /// it); one that shows other teams really lacks the target.
    static func retryAfterMiss(seen: [String], attempt: Int) -> Bool { seen.isEmpty && attempt < 2 }

    static func missText(_ target: String, seen: [String]) -> String {
        seen.isEmpty ? "team 菜单打开后又关掉了（可能被一次点击或按键关掉），没点到「\(target)」"
                     : "菜单里没有「\(target)」，只看到：\(seen.joined(separator: " / "))"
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
            guard openMenu(names: names, roots: roots) else { return .failed("team 菜单按了 4 次都没弹出来") }
            found = waitFor(1.5) { orgItem(roots(), target) }
            if found == nil, let trigger = waitFor(4, { submenuTrigger(roots()) }) {
                _ = AX.press(trigger)
                found = waitFor(3) { orgItem(roots(), target) }
            }
            if found != nil { break }
            let seen = menuItems(roots()).map(AX.label)
            closeMenus(pid, roots: roots)
            guard retryAfterMiss(seen: seen, attempt: attempt) else { return .failed(missText(target, seen: seen)) }
            Log.info("team 菜单打开后又关掉了（可能被一次点击或按键关掉），再开一次")
            attempt += 1
            Thread.sleep(forTimeInterval: 0.8)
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
