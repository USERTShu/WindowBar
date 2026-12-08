import AppKit

enum BarOption: String, CaseIterable {
    case titles = "ShowWindowTitles"
    case separate = "SeparateWindows"
    case clickMinimizes = "ClickActiveWindowMinimizes"
    case allDisplays = "ShowOnAllDisplays"
    case localWindows = "ShowLocalWindowsOnly"
    case login = "LaunchAtLogin"
    case hideDock = "HideNativeDock"

    var label: String {
        switch self {
        case .titles: return "在图标旁显示文字"
        case .separate: return "同一应用的窗口分开显示"
        case .clickMinimizes: return "再次点击当前窗口时最小化"
        case .allDisplays: return "在每台显示器上显示任务栏"
        case .localWindows: return "每条任务栏只显示本屏窗口"
        case .login: return "登录时自动启动 WindowBar"
        case .hideDock: return "运行 WindowBar 时隐藏系统 Dock"
        }
    }

    static func register(in defaults: UserDefaults = .standard) {
        defaults.register(defaults: Dictionary(uniqueKeysWithValues: allCases.filter { $0 != .login }.map { ($0.rawValue, true) }))
    }

    var enabled: Bool { self == .login ? LoginItem.enabled : UserDefaults.standard.bool(forKey: rawValue) }
}

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private var controls: [BarOption: NSButton] = [:]
    private let styleMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let styleChanged: () -> Void
    private let apply: (BarOption, Bool) -> Void

    init(styleChanged: @escaping () -> Void = {}, apply: @escaping (BarOption, Bool) -> Void) {
        self.styleChanged = styleChanged
        self.apply = apply
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.delegate = self
        panel.title = "WindowBar 设置"
        panel.isReleasedWhenClosed = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        func section(_ title: String, _ options: [BarOption]) {
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(20, after: last) }
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 13, weight: .semibold)
            stack.addArrangedSubview(heading)
            for option in options {
                let box = NSButton(checkboxWithTitle: option.label, target: self, action: #selector(changed(_:)))
                controls[option] = box
                stack.addArrangedSubview(box)
            }
        }
        section("窗口按钮", [.titles, .separate, .clickMinimizes])
        section("消息提醒", [])
        styleMenu.addItems(withTitles: NotificationStyle.allCases.map(\.title))
        styleMenu.setAccessibilityLabel("消息提醒样式")
        styleMenu.target = self
        styleMenu.action = #selector(selectStyle)
        stack.addArrangedSubview(styleMenu)
        let note = NSTextField(labelWithString: "闪烁模式在切到应用后停止；红点模式显示未读标记。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        stack.addArrangedSubview(note)
        section("显示器", [.allDisplays, .localWindows])
        section("系统", [.hideDock, .login])
        stack.setCustomSpacing(20, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(NSButton(title: "恢复默认设置", target: self, action: #selector(reset)))
        let content = NSView()
        panel.contentView = content
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22)
        ])
        panel.setContentSize(NSSize(width: 380, height: ceil(stack.fittingSize.height) + 44))
        panel.center()
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func selectStyle() {
        NotificationStyle.selected = NotificationStyle.allCases[styleMenu.indexOfSelectedItem]
        styleChanged()
    }

    func reload() {
        styleMenu.selectItem(withTitle: NotificationStyle.selected.title)
        for (option, box) in controls { box.state = option.enabled ? .on : .off }
        controls[.login]?.title = LoginItem.status == .requiresApproval
            ? "登录时自动启动（点此打开系统设置以允许）" : BarOption.login.label
    }

    func windowDidBecomeKey(_ notification: Notification) { reload() }

    @objc private func changed(_ sender: NSButton) {
        if let option = controls.first(where: { $0.value === sender })?.key {
            apply(option, sender.state == .on)
            reload()
        }
    }

    @objc private func reset() {
        NotificationStyle.selected = .flash
        styleChanged()
        for option in BarOption.allCases where !option.enabled { apply(option, true) }
        reload()
    }
}
