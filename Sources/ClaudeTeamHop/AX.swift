import AppKit
import ApplicationServices

/// Thin helpers over the macOS Accessibility API.
enum AX {
    static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func str(_ e: AXUIElement, _ name: String) -> String { (attr(e, name) as? String) ?? "" }
    static func role(_ e: AXUIElement) -> String { str(e, kAXRoleAttribute) }
    static func value(_ e: AXUIElement) -> String { (attr(e, kAXValueAttribute) as? String) ?? "" }
    static func enabled(_ e: AXUIElement) -> Bool { (attr(e, kAXEnabledAttribute) as? Bool) ?? true }

    /// A yes/no attribute (Chromium gives some as 0 or 1); nil when the element does not have it.
    static func flag(_ e: AXUIElement, _ name: String) -> Bool? {
        guard let v = attr(e, name) else { return nil }
        if let b = v as? Bool { return b }
        return (v as? NSNumber).map { $0.intValue != 0 }
    }

    static func label(_ e: AXUIElement) -> String {
        let t = str(e, kAXTitleAttribute)
        return t.isEmpty ? str(e, kAXDescriptionAttribute) : t
    }

    static func children(_ e: AXUIElement) -> [AXUIElement] {
        (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    static func promptForTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func runningApp(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    /// The app's AX element with its web content switched on (Electron / Chromium build the
    /// web accessibility tree only when an assistive client asks for it).
    static func appElement(_ app: NSRunningApplication, enhanced: Bool = false) -> AXUIElement {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if enhanced { AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        return ax
    }

    static func windows(_ app: AXUIElement) -> [AXUIElement] {
        (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        guard let w = attr(app, kAXFocusedWindowAttribute) else { return nil }
        return (w as! AXUIElement)
    }

    /// Depth-first search; `budget` caps how many nodes are visited.
    static func first(in roots: [AXUIElement], maxDepth: Int = 90, budget: Int = 80_000,
                      _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        var visited = 0
        func walk(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
            visited += 1
            if visited > budget || depth > maxDepth { return nil }
            if match(e) { return e }
            for c in children(e) { if let hit = walk(c, depth + 1) { return hit } }
            return nil
        }
        for r in roots { if let hit = walk(r, 0) { return hit } }
        return nil
    }

    static func all(in roots: [AXUIElement], maxDepth: Int = 90, budget: Int = 80_000,
                    _ match: (AXUIElement) -> Bool) -> [AXUIElement] {
        var visited = 0
        var hits: [AXUIElement] = []
        func walk(_ e: AXUIElement, _ depth: Int) {
            visited += 1
            if visited > budget || depth > maxDepth { return }
            if match(e) { hits.append(e) }
            for c in children(e) { walk(c, depth + 1) }
        }
        for r in roots { walk(r, 0) }
        return hits
    }

    @discardableResult
    /// What an element can be told to do ("AXPress", "AXShowMenu", ...).
    static func actions(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(e, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    static func press(_ e: AXUIElement) -> Bool {
        AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
    }

    static func key(_ pid: pid_t, _ code: CGKeyCode, command: Bool = false) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            if command { ev?.flags = .maskCommand }
            ev?.postToPid(pid)
            usleep(30_000)
        }
    }

    static let escape: CGKeyCode = 53
    static let w: CGKeyCode = 13
    static let comma: CGKeyCode = 43
}
