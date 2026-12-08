import AppKit
import ApplicationServices

enum WindowCommand {
    case activate, minimize, close
}

private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func invoke() { handler() }
}

enum WindowMenus {
    // Each action captures the exact AX element when the menu opens. List
    // refreshes or a focus change cannot redirect Close to another window.
    static func menu(for entries: [WindowEntry], actions: Bool,
                     perform: @escaping (WindowCommand, WindowEntry) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if actions, entries.count == 1, let entry = entries.first {
            let activate = ActionItem(entry.minimized ? "还原窗口" : "切换到窗口") { perform(.activate, entry) }
            menu.addItem(activate)
            var settable = DarwinBoolean(false)
            let minimize = ActionItem("最小化窗口") { perform(.minimize, entry) }
            minimize.isEnabled = !entry.minimized && AXUIElementIsAttributeSettable(entry.element,
                kAXMinimizedAttribute as CFString, &settable) == .success && settable.boolValue
            menu.addItem(minimize)
            menu.addItem(.separator())
            let close = ActionItem("关闭窗口") { perform(.close, entry) }
            close.isEnabled = Windows.control(entry.element, kAXCloseButtonAttribute).map {
                Windows.attribute($0, kAXEnabledAttribute) as? Bool != false
            } ?? false
            menu.addItem(close)
        } else {
            for entry in entries {
                let item = ActionItem(entry.title) { perform(.activate, entry) }
                if entry.focused { item.state = .on }
                if actions { item.submenu = self.menu(for: [entry], actions: true, perform: perform) }
                menu.addItem(item)
            }
        }
        return menu
    }
}
