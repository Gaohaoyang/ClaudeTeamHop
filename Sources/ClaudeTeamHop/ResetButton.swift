import AppKit
import ApplicationServices

/// Desktop's own reset button. claude.ai takes a reset only from its own pages (a request from
/// this app is answered "ineligible", reason "surface"), so the reset is used the way a person
/// uses it: Settings → Usage → "Reset for free" → confirm.
///
/// Layout (Desktop / claude.ai, 2026-12): Settings is a dialog over the page, opened from the
/// app menu; its "Usage" button shows the usage page, whose "Limit resets" part holds the button
/// for a team with a reset to use and "No resets right now" for one without. (The link
/// claude://claude.ai/settings/usage shows the same page but loads the whole window again.)
enum ResetButton {
    static let dialogs: Set<String> = ["AXApplicationDialog", "AXApplicationAlertDialog"]
    static let settingsTitles: Set<String> = ["Settings", "设置"]
    static let usageTabs: Set<String> = ["Usage", "用量", "使用情况"]
    /// Labels of buttons that leave a confirmation without confirming.
    static let dismissing: Set<String> = ["cancel", "close", "dismiss", "not now", "back", "go back", "save for later",
                                          "取消", "关闭"]

    /// Labels of the button that closes Settings.
    static let closing: Set<String> = ["close", "close settings", "关闭"]

    /// "Reset for free", as the Usage page labels the button.
    /// Whether a role is one Desktop gives a button. A button that opens a dialog or a menu
    /// (aria-haspopup) comes as a pop-up button, and the reset button is one whenever its reset
    /// gives back part of the week.
    static func isButton(_ role: String) -> Bool {
        ["AXButton", "AXPopUpButton", "AXMenuButton"].contains(role)
    }

    static func isReset(_ label: String) -> Bool {
        OrgMenu.clean(label).lowercased().hasPrefix("reset for free")
    }

    /// Of a confirmation's buttons, the one that confirms: the only one that neither cancels nor
    /// closes, or among several such the only one that says "reset". nil when that is not clear.
    static func confirm(among labels: [String]) -> Int? {
        let named = labels.map { OrgMenu.clean($0).lowercased() }
        let candidates = named.indices.filter { !named[$0].isEmpty && !dismissing.contains(named[$0]) }
        if candidates.count == 1 { return candidates[0] }
        let saying = candidates.filter { named[$0].contains("reset") }
        return saying.count == 1 ? saying[0] : nil
    }

    /// Of a dialog's buttons, the one that leaves it without confirming (Cancel, Save for
    /// later); nil when it has none. Nothing here is left with Escape: the key goes to whatever
    /// has the keyboard, which may be the session in front (it stops the running turn).
    static func dismiss(among labels: [String]) -> Int? {
        labels.firstIndex { dismissing.contains(OrgMenu.clean($0).lowercased()) }
    }

    /// Of Settings' buttons, its own Close button.
    static func closeButton(among labels: [String]) -> Int? {
        labels.firstIndex { closing.contains(OrgMenu.clean($0).lowercased()) }
    }

    static func leftOpenText(dismissed: Bool) -> String { dismissed ? "" : "；它还开着，要在 Desktop 里手动关掉" }

    /// Leaves a dialog that is not confirmed with its own button; false when it has none or the
    /// button could not be pressed, and the dialog stays.
    private static func leave(_ buttons: [AXUIElement], _ labels: [String]) -> Bool {
        guard let i = dismiss(among: labels), AX.press(buttons[i]) else { return false }
        Thread.sleep(forTimeInterval: 0.5)
        return true
    }

    /// Whether a dialog that came up after the button is the reset's own confirmation: something
    /// else can come up there (a check that it is really the person, an offer), and that is
    /// never confirmed.
    static func speaksOfReset(_ texts: [String]) -> Bool {
        texts.contains { $0.lowercased().contains("reset") }
    }

    private static func isDialog(_ e: AXUIElement) -> Bool { dialogs.contains(AX.str(e, kAXSubroleAttribute)) }
    private static func same(_ a: AXUIElement, _ b: AXUIElement) -> Bool { CFEqual(a, b) }

    /// Desktop with its Usage page open, and what has to be put back afterwards.
    private final class Visit {
        let app: NSRunningApplication
        let ax: AXUIElement
        /// Settings was closed before this visit, so it is closed again after it.
        var opened = false
        /// The app that was in front. Opening Settings brings Desktop forward.
        let front = NSWorkspace.shared.frontmostApplication

        init(app: NSRunningApplication) {
            self.app = app
            ax = AX.appElement(app)
        }

        var roots: [AXUIElement] { AX.windows(ax) }

        func settingsDialog() -> AXUIElement? {
            AX.first(in: roots) { ResetButton.isDialog($0) && ResetButton.settingsTitles.contains(AX.label($0)) }
        }

        /// Opens Settings → Usage; nil when it is showing, else what went wrong.
        func open() -> String? {
            Thread.sleep(forTimeInterval: 0.4)
            // Accessibility only sees windows on the current Space: bring Desktop here first.
            if roots.isEmpty {
                app.unhide()
                app.activate(options: [.activateAllWindows])
                if waitFor(6, every: 0.3, { self.roots.isEmpty ? nil : true }) == nil { return "Desktop 没有可以操作的窗口" }
            }
            var settings = settingsDialog()
            if settings == nil {
                opened = true
                // The app menu's own item, as a person would pick it; ⌘, when it is not found.
                let bar = AX.attr(ax, kAXMenuBarAttribute).map { [$0 as! AXUIElement] } ?? []
                let item = AX.first(in: bar, maxDepth: 6, budget: 3000) { e in
                    AX.role(e) == "AXMenuItem" && ["Settings", "Preferences", "设置", "偏好设置"].contains { AX.label(e).hasPrefix($0) }
                }
                if let item { _ = AX.press(item) } else { AX.key(app.processIdentifier, AX.comma, command: true) }
                settings = waitFor(8, every: 0.4) { self.settingsDialog() }
            }
            guard settings != nil else { return "打不开 Desktop 的 Settings" }
            func inSettings(_ match: @escaping (AXUIElement) -> Bool) -> AXUIElement? {
                settingsDialog().flatMap { AX.first(in: [$0], match) }
            }
            guard let tab = waitFor(6, every: 0.4, { inSettings { ResetButton.isButton(AX.role($0)) && ResetButton.usageTabs.contains(AX.label($0)) } }) else {
                return "Settings 里找不到 Usage 这一页"
            }
            _ = AX.press(tab)
            let shown = waitFor(8, every: 0.4) { inSettings { AX.role($0) == "AXHeading" && ResetButton.usageTabs.contains(AX.label($0)) } }
            return shown == nil ? "Usage 页没有显示出来" : nil
        }

        enum Found { case button(AXUIElement), none, closed }

        /// Looks for the reset button. The page draws its limits a moment after it opens, and
        /// the reset part comes with them, so "none" is said only once that part has been
        /// there for a while. Settings is looked up afresh every time: the page redraws it, and
        /// a person can close it.
        func lookForButton(wait: TimeInterval) -> Found {
            let deadline = Date().addingTimeInterval(wait)
            var partSeen: Date?
            while true {
                guard let settings = settingsDialog() else { return .closed }
                if let button = AX.first(in: [settings], { ResetButton.isButton(AX.role($0)) && ResetButton.isReset(AX.label($0)) && AX.enabled($0) }) {
                    return .button(button)
                }
                if partSeen == nil, AX.first(in: [settings], { AX.role($0) == "AXHeading" && AX.label($0) == "Limit resets" }) != nil {
                    partSeen = Date()
                }
                if let partSeen, Date().timeIntervalSince(partSeen) > 3 { return .none }
                if Date() > deadline { return .none }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }

        /// What the page says about resets, for the log.
        func resetTexts() -> [String] {
            guard let settings = settingsDialog() else { return [] }
            var seen: [String] = []
            for e in AX.all(in: [settings], { ["AXStaticText", "AXHeading"].contains(AX.role($0)) || ResetButton.isButton(AX.role($0)) }) {
                let role = AX.role(e)
                var text = OrgMenu.clean(role == "AXStaticText" ? AX.value(e) : AX.label(e))
                guard text.lowercased().contains("reset") else { continue }
                // A button is marked as one, and as greyed out when it is: that is what a
                // failed search needs to say.
                if ResetButton.isButton(role) { text = (AX.enabled(e) ? "按钮：" : "灰掉的按钮：") + text }
                if !seen.contains(text) { seen.append(text) }
            }
            return seen
        }

        /// Puts Desktop back the way it was found. Settings is closed with its own Close button.
        func close() {
            if opened {
                for _ in 0..<2 {
                    guard let settings = settingsDialog() else { break }
                    let buttons = AX.all(in: [settings]) { ResetButton.isButton(AX.role($0)) }
                    guard let i = ResetButton.closeButton(among: buttons.map(AX.label)) else { break }
                    _ = AX.press(buttons[i])
                    if waitFor(3, every: 0.3, { self.settingsDialog() == nil ? true : nil }) != nil { break }
                }
                if settingsDialog() != nil { Log.info("Settings 没关上，还开着：在 Desktop 里手动关一下") }
            }
            // (A fresh look at Desktop: the values of an existing object only move with a run loop.)
            if let front, front.processIdentifier != app.processIdentifier,
               NSRunningApplication(processIdentifier: app.processIdentifier)?.isActive == true {
                front.activate(options: [])
            }
        }
    }

    /// A look without a press: opens the Usage page, says what it shows about resets, and puts
    /// Desktop back.
    static func check() -> String {
        guard AX.trusted else { return "没有辅助功能权限，操作不了 Desktop" }
        guard let app = Desktop.app else { return "Claude Desktop 没在运行" }
        let visit = Visit(app: app)
        defer { visit.close() }
        for attempt in 1...2 {
            if let problem = visit.open() { return problem }
            let found = visit.lookForButton(wait: 12)
            if case .closed = found {
                if attempt == 1 { continue }
                return "Settings 打开后两次都被关掉了，没看成"
            }
            let texts = visit.resetTexts().map { "「\($0)」" }.joined()
            var button = "没有"
            if case .button(let b) = found { button = "有（「\(OrgMenu.clean(AX.label(b)))」），没有点" }
            return "Usage 页打开了；页面上关于重置的文字：\(texts.isEmpty ? "没有" : texts)；Reset for free 按钮：\(button)"
        }
        return "没看成"
    }

    /// Presses the reset button and its confirmation.
    static func press() -> Reset.Answer {
        guard AX.trusted else { return .notPressed("没有辅助功能权限，操作不了 Desktop") }
        guard let app = Desktop.app else { return .notPressed("Claude Desktop 没在运行") }
        let visit = Visit(app: app)
        defer { visit.close() }
        var button: AXUIElement?
        for attempt in 1...2 where button == nil {
            if let problem = visit.open() { return .notPressed(problem) }
            switch visit.lookForButton(wait: 12) {
            case .button(let b):
                button = b
            case .none:
                let texts = visit.resetTexts().map { "「\($0)」" }.joined()
                return .notPressed("Desktop 的 Usage 页上没有 Reset for free 按钮" + (texts.isEmpty ? "" : "（页面上写着\(texts)）"))
            case .closed:
                if attempt == 1 { Log.info("Settings 打开后被关掉了，再打开一次"); continue }
                return .notPressed("Desktop 的 Settings 打开后两次都被关掉了")
            }
        }
        guard let button else { return .notPressed("没找到 Reset for free 按钮") }
        let before = AX.all(in: visit.roots, isDialog)
        guard AX.press(button) else { return .notPressed("按不下 Reset for free 按钮") }
        // The page asks before it resets. The confirmation is the dialog that was not there before.
        guard let dialog = waitFor(8, every: 0.3, {
            AX.all(in: visit.roots, isDialog).first { d in !before.contains { same($0, d) } }
        }) else {
            Log.info("点了 Reset for free，没有弹出确认框")
            return .pressed
        }
        let buttons = AX.all(in: [dialog]) { isButton(AX.role($0)) && AX.enabled($0) }
        let labels = buttons.map { OrgMenu.clean(AX.label($0)) }
        let seen = "看到的按钮：\(labels.filter { !$0.isEmpty }.joined(separator: " / "))"
        let texts = [AX.label(dialog)] + AX.all(in: [dialog]) { ["AXStaticText", "AXHeading"].contains(AX.role($0)) }.map { AX.value($0) + AX.label($0) } + labels
        guard speaksOfReset(texts) else {
            let title = AX.label(dialog)
            return .notPressed("点了 Reset for free 之后弹出的不是重置确认框（「\(title)」，\(seen)），没有点" + leftOpenText(dismissed: leave(buttons, labels)))
        }
        guard let pick = confirm(among: labels) else {
            return .notPressed("重置确认框里认不出哪个是确认按钮（\(seen)），没有点" + leftOpenText(dismissed: leave(buttons, labels)))
        }
        Log.info("Desktop 弹出重置确认框「\(AX.label(dialog))」，点「\(labels[pick])」")
        guard AX.press(buttons[pick]) else {
            return .notPressed("按不下重置确认框里的「\(labels[pick])」" + leftOpenText(dismissed: leave(buttons, labels)))
        }
        // The confirmation stays up while the reset is on its way.
        _ = waitFor(40, every: 0.5) { AX.all(in: visit.roots, isDialog).contains { same($0, dialog) } ? nil : true }
        return .pressed
    }
}
