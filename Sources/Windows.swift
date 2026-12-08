import AppKit
import ApplicationServices

struct WindowEntry {
    let app: NSRunningApplication
    let element: AXUIElement
    let title: String
    let minimized: Bool
    let focused: Bool
    let displayID: CGDirectDisplayID?

    var bounds: CGRect? = nil

    func matches(_ other: WindowEntry) -> Bool {
        app.processIdentifier == other.app.processIdentifier && CFEqual(element, other.element)
    }
}

enum Windows {
    // Apply a completed scan against the latest UI order: a drag can finish
    // while the reader is fetching windows on its background queue.
    static func ordered(_ fresh: [WindowEntry], following current: [WindowEntry]) -> [WindowEntry] {
        var remaining = Dictionary(fresh.map { ($0.element, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = current.compactMap { remaining.removeValue(forKey: $0.element) }
        return kept + fresh.compactMap { remaining.removeValue(forKey: $0.element) }
    }

    static func move(_ source: [WindowEntry], relativeTo target: [WindowEntry], after: Bool, in entries: inout [WindowEntry]) {
        let moved = Set(source.map(\.element))
        let anchors = Set(target.map(\.element))
        guard moved.isDisjoint(with: anchors) else { return }
        let block = entries.filter { moved.contains($0.element) }
        var rest = entries.filter { !moved.contains($0.element) }
        // Group members can be interleaved in the ungrouped order. Position
        // against the first member, which determines the group's displayed slot.
        guard let index = rest.firstIndex(where: { anchors.contains($0.element) }), !block.isEmpty else { return }
        rest.insert(contentsOf: block, at: after ? index + 1 : index)
        entries = rest
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func control(_ window: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(window, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func isAuxiliary(role: String?, subrole: String?) -> Bool {
        let types = [kAXHelpTagRole, "AXTooltip", kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole]
        return types.contains(role ?? "") || types.contains(subrole ?? "") ||
            subrole == kAXFloatingWindowSubrole || subrole == kAXSystemFloatingWindowSubrole
    }

    static func isFinderWindow(role: String?, subrole: String?, hasTitleOrDocument: Bool, hasWindowControls: Bool, minimized: Bool, fullScreen: Bool) -> Bool {
        guard role == kAXWindowRole else { return false }
        if subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole { return true }
        return minimized || fullScreen || (hasTitleOrDocument && hasWindowControls)
    }

    static func isFeishuWatermark(bundleID: String?, title: String?) -> Bool {
        guard let id = bundleID?.lowercased(),
              ["com.electron.lark", "com.bytedance.lark", "com.bytedance.feishu"].contains(id) else { return false }
        return title?.caseInsensitiveCompare("WatermarkWidget") == .orderedSame
    }

    static func isChromeWindow(role: String?, subrole: String?, interactive: @autoclosure () -> Bool) -> Bool {
        if role == kAXSheetRole { return true }
        guard role == kAXWindowRole, subrole != "AXTooltip", subrole != "AXHelpTag" else { return false }
        if subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole { return true }
        // Chrome implements hover bubbles with borderless native windows. Even a
        // URL or bookmark title is possible; use independent window controls.
        return interactive()
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent), extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    static func read(apps: [NSRunningApplication], frontPID: pid_t?, displays: [Display], previous: [WindowEntry]) -> [WindowEntry] {
        var result: [WindowEntry] = []
        lazy var floating = VisibleWindows(level: Int(CGWindowLevelForKey(.floatingWindow)))
        for app in apps where app.activationPolicy == .regular && !app.isTerminated {
            let pid = app.processIdentifier
            let chrome = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
                          "com.google.Chrome.canary", "org.chromium.Chromium"].contains(app.bundleIdentifier ?? "")
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.25)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
            guard status == .success, let windows = value as? [AXUIElement] else {
                // An app may briefly stop answering AX during a modal operation.
                if status == .cannotComplete { result += previous.filter { $0.app.processIdentifier == pid } }
                continue
            }
            let focused = frontPID == pid ? attribute(root, kAXFocusedWindowAttribute) : nil
            for window in windows {
                let subrole = attribute(window, kAXSubroleAttribute) as? String
                let role = attribute(window, kAXRoleAttribute) as? String
                guard !isAuxiliary(role: role, subrole: subrole) else { continue }
                let title = (attribute(window, kAXTitleAttribute) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if isFeishuWatermark(bundleID: app.bundleIdentifier, title: title) { continue }
                let minimized = attribute(window, kAXMinimizedAttribute) as? Bool ?? false
                let isFocused = focused.map { CFEqual($0, window) } ?? false
                let lastScreen = previous.first { $0.app.processIdentifier == pid && CFEqual($0.element, window) }?.displayID
                let keepScreen = minimized && displays.contains { $0.id == lastScreen }
                let bounds = keepScreen ? nil : frame(of: window)
                // AppKit hosts the Caps Lock indicator inside the typing app as a
                // small untitled floating AXDialog, even when the app is Chrome.
                if role == kAXWindowRole, subrole == kAXDialogSubrole, title?.isEmpty != false,
                   !minimized, !isFocused, let bounds, bounds.width <= 128, bounds.height <= 96,
                   floating.contains(pid: pid, frame: bounds),
                   attribute(window, kAXModalAttribute) as? Bool != true,
                   attribute(window, kAXMainAttribute) as? Bool != true,
                   attribute(window, kAXDocumentAttribute) == nil,
                   control(window, kAXCloseButtonAttribute) == nil,
                   control(window, kAXDefaultButtonAttribute) == nil,
                   control(window, kAXCancelButtonAttribute) == nil { continue }
                if chrome && !isChromeWindow(role: role, subrole: subrole,
                    interactive: minimized || isFocused || control(window, kAXCloseButtonAttribute) != nil ||
                        control(window, kAXMinimizeButtonAttribute) != nil || attribute(window, "AXFullScreen") as? Bool == true ||
                        attribute(window, kAXMainAttribute) as? Bool == true) { continue }
                if app.bundleIdentifier == "com.apple.finder" {
                    // Finder also exposes its desktop surface. A browser or dialog has
                    // window semantics even when its title is empty or localized.
                    let identified = title?.isEmpty == false || attribute(window, kAXDocumentAttribute) != nil
                    let controls = control(window, kAXCloseButtonAttribute) != nil || control(window, kAXMinimizeButtonAttribute) != nil
                    guard isFinderWindow(role: role, subrole: subrole,
                        hasTitleOrDocument: identified, hasWindowControls: controls, minimized: minimized,
                        fullScreen: attribute(window, "AXFullScreen") as? Bool ?? false) else { continue }
                }
                let screen = keepScreen ? lastScreen : Display.owner(of: bounds, among: displays, previous: lastScreen)
                result.append(WindowEntry(app: app, element: window,
                    title: title.flatMap { $0.isEmpty ? nil : $0 } ?? app.localizedName ?? "窗口",
                    minimized: minimized,
                    focused: isFocused, displayID: screen, bounds: bounds))
            }
        }
        return result
    }

}

// Dock restoration and app activation can finish after the AX action returns.
// Retry only the raise operation for the latest click, never the minimize toggle.
final class WindowSelection {
    private var request = 0

    func perform(_ command: WindowCommand, on entry: WindowEntry, completed: @escaping () -> Void) {
        switch command {
        case .activate:
            toggle(entry, minimizeIfActive: false, completed: completed)
        case .minimize, .close:
            request += 1
            guard !entry.app.isTerminated else { completed(); return }
            let status: AXError
            if command == .minimize {
                status = AXUIElementSetAttributeValue(entry.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            } else if let button = Windows.control(entry.element, kAXCloseButtonAttribute) {
                status = AXUIElementPerformAction(button, kAXPressAction as CFString)
            } else {
                status = .actionUnsupported
            }
            if status != .success { NSSound.beep() }
            completed()
        }
    }

    func toggle(_ entry: WindowEntry, minimizeIfActive: Bool = true, completed: @escaping () -> Void) {
        request += 1
        let token = request
        let app = entry.app
        guard !app.isTerminated else { completed(); return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        let window = entry.element
        AXUIElementSetMessagingTimeout(window, 0.25)
        func isFocused() -> Bool {
            app.isActive && Windows.attribute(root, kAXFocusedWindowAttribute).map { CFEqual($0, window) } == true
        }
        func isMinimized() -> Bool {
            Windows.attribute(window, kAXMinimizedAttribute) as? Bool ?? entry.minimized
        }
        if minimizeIfActive && entry.focused && !entry.minimized && !isMinimized() && isFocused() {
            if AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                completed()
                return
            }
        }
        let originalFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        func raise(attempt: Int) {
            guard self.request == token, !app.isTerminated else { return }
            if attempt > 0 {
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if front != originalFront && front != app.processIdentifier { completed(); return }
                if !app.isHidden && !isMinimized() && isFocused() { completed(); return }
            }
            if app.isHidden { app.unhide() }
            if isMinimized() {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            // Mark the intended sibling as main before activation, then raise it.
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            if !app.isActive {
                if attempt == 0 { _ = app.activate(options: []) }
                if !app.isActive { AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
            }
            let status = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            if status == .invalidUIElement || attempt == 3 { completed(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + [0.12, 0.24, 0.40][attempt]) { raise(attempt: attempt + 1) }
        }
        raise(attempt: 0)
    }
}
