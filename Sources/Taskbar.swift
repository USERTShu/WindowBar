import AppKit

private let ink = NSColor(srgbRed: 0.075, green: 0.09, blue: 0.115, alpha: 1)
private let accent = NSColor(srgbRed: 0.43, green: 0.79, blue: 1, alpha: 1)

private func label(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
    let result = NSTextField(labelWithString: "")
    result.font = .systemFont(ofSize: size, weight: weight)
    result.textColor = .white
    result.lineBreakMode = .byTruncatingTail
    return result
}

private func symbolButton(_ symbol: String, _ description: String) -> NSButton {
    let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: description)!, target: nil, action: nil)
    button.isBordered = false
    button.contentTintColor = .white
    button.toolTip = description
    button.setAccessibilityLabel(description)
    return button
}

private let windowDragType = NSPasteboard.PasteboardType("local.windowbar.taskbar.window-order")

private final class WindowButton: NSButton, NSDraggingSource {
    private var pressPoint: NSPoint?
    private(set) var draggedEntries: [WindowEntry] = []
    private(set) var windows: [WindowEntry]
    private var showTitle = true
    private var caption = ""
    private(set) var indication = NotificationStyle.off
    var flashLit = true { didSet { if flashLit != oldValue { needsDisplay = true } } }

    private var badgeText: String?

    func indicate(_ style: NotificationStyle, badge: String?) {
        indication = style
        let count = UnreadLabel.count(in: badge)
        badgeText = count.map { ($0.count > 3 || (Int($0) ?? 0) > 99) ? "99+" : $0 }
        setAccessibilityValue(badge == nil ? nil : count.map { "未读 \($0)" } ?? "应用有新提醒")
        needsDisplay = true
    }
    var onCommand: ((WindowCommand, WindowEntry) -> Void)?
    let app: NSRunningApplication
    private var icon: NSImage?
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(app: NSRunningApplication, windows: [WindowEntry], showTitle: Bool) {
        self.app = app
        self.windows = windows
        self.icon = app.icon
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        refresh(windows, showTitle: showTitle)
    }
    required init?(coder: NSCoder) { fatalError() }

    func refresh(_ updated: [WindowEntry], showTitle: Bool) {
        windows = updated
        self.showTitle = showTitle
        let appName = app.localizedName ?? "应用"
        caption = updated.count > 1 ? "\(appName) (\(updated.count))" : updated.first?.title ?? appName
        let name = updated.map { $0.title + ($0.minimized ? "（已最小化）" : "") }.joined(separator: "、")
        toolTip = updated.isEmpty ? "\(appName) · 打开应用" : [app.localizedName, name].compactMap { $0 }.joined(separator: " · ")
        setAccessibilityLabel(toolTip)
        needsDisplay = true
    }

    func windowMenu(actions: Bool) -> NSMenu {
        WindowMenus.menu(for: windows, actions: actions, perform: onCommand ?? { _, _ in })
    }

    override func menu(for event: NSEvent) -> NSMenu? { windows.isEmpty ? nil : windowMenu(actions: true) }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        draggedEntries = windows
        pressPoint = event.locationInWindow
        highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !windows.isEmpty, let start = pressPoint else { return }
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= 5 else { return }
        pressPoint = nil
        highlight(false)
        let payload = NSPasteboardItem()
        payload.setString("move", forType: windowDragType)
        let item = NSDraggingItem(pasteboardWriter: payload)
        let preview = NSImage(size: bounds.size)
        if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: bitmap)
            preview.addRepresentation(bitmap)
        }
        item.setDraggingFrame(bounds, contents: preview)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let clicked = pressPoint != nil && bounds.contains(convert(event.locationInWindow, from: nil))
        pressPoint = nil
        highlight(false)
        draggedEntries = []
        if clicked { sendAction(action, to: target) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        draggedEntries = []
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let active = windows.contains { $0.focused && !$0.minimized }
        let fill = active ? NSColor(srgbRed: 0.16, green: 0.30, blue: 0.40, alpha: 1)
            : NSColor(white: hovered || isHighlighted ? 0.26 : 0.165, alpha: 1)
        if indication == .flash && flashLit {
            NSColor(srgbRed: 0.68, green: 0.36, blue: 0.075, alpha: 1).setFill()
        } else { fill.setFill() }
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        if active {
            accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: 7, y: 0, width: bounds.width - 14, height: 2), xRadius: 1, yRadius: 1).fill()
        }
        icon?.draw(in: NSRect(x: showTitle ? 8 : (bounds.width - 22) / 2, y: (bounds.height - 22) / 2, width: 22, height: 22), from: .zero,
                   operation: .sourceOver, fraction: !windows.isEmpty && windows.allSatisfy(\.minimized) ? 0.65 : 1, respectFlipped: true, hints: nil)
        var captionStart: CGFloat = 37
        if indication == .dot {
            let text = (badgeText ?? "") as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: attrs)
            let height: CGFloat = text.length > 0 ? 14 : 9
            let width = max(height, ceil(size.width) + 6)
            let iconX = showTitle ? 8 : (bounds.width - 22) / 2
            let x = min(iconX + 15, bounds.width - width - 1)
            let y = isFlipped ? bounds.midY - 15 : bounds.midY + 15 - height
            let rect = NSRect(x: x, y: y, width: width, height: height)
            let shape = NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2)
            NSColor.systemRed.setFill()
            shape.fill()
            ink.setStroke()
            shape.lineWidth = 1
            shape.stroke()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
            captionStart = max(captionStart, rect.maxX + 3)
        }
        guard showTitle else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: 12, weight: active ? .semibold : .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style,
            .foregroundColor: NSColor.white.withAlphaComponent(!windows.isEmpty && windows.allSatisfy(\.minimized) ? 0.65 : 0.96)]
        let height = ceil(font.ascender - font.descender + font.leading)
        (caption as NSString).draw(in: NSRect(x: captionStart, y: floor((bounds.height - height) / 2),
            width: max(0, bounds.width - captionStart - 8), height: height + 1), withAttributes: attrs)
    }
}

final class Taskbar: NSView {
    var onMenu: ((NSView) -> Void)?
    var onPermission: (() -> Void)?
    var onSelect: ((WindowEntry) -> Void)?
    var onMove: (([WindowEntry], [WindowEntry], Bool) -> Void)?
    private let insertionMark = CALayer()
    private var nextDragPageTime: TimeInterval = 0
    var onCommand: ((WindowCommand, WindowEntry) -> Void)?
    private var showTitles = true
    private let menuButton = symbolButton("square.grid.2x2.fill", "任务栏菜单")
    private let back = symbolButton("chevron.left", "上一页窗口")
    private let forward = symbolButton("chevron.right", "下一页窗口")
    private let clock = label(12, weight: .medium)
    private let day = label(10)
    private let hint = label(12)
    private let permission = NSButton(title: "开启辅助功能…", target: nil, action: nil)
    private let timeFormat = DateFormatter()
    private let dateFormat = DateFormatter()
    private var buttons: [WindowButton] = []
    private var offset = 0
    private var capacity = 1
    private var lastFocused: WindowEntry?
    private var flashTimer: Timer?
    private var flashLit = true

    deinit { flashTimer?.invalidate() }

    func hasVisibleReminder(for pid: pid_t) -> Bool {
        buttons.contains { $0.app.processIdentifier == pid && !$0.isHidden && $0.indication != .off }
    }

    private func updateIndicators(_ attention: AppAttention) {
        let style = NotificationStyle.selected
        for button in buttons {
            let pid = button.app.processIdentifier
            let indicator = attention.indicator(for: pid, style: style)
            button.indicate(indicator, badge: indicator == .off ? nil : attention.badges[pid] ?? "•")
        }
        let animate = buttons.contains { $0.indication == .flash } && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate && flashTimer == nil {
            let timer = Timer(timeInterval: 0.65, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.flashLit.toggle()
                for button in self.buttons where button.indication == .flash { button.flashLit = self.flashLit }
            }
            RunLoop.main.add(timer, forMode: .common)
            flashTimer = timer
        } else if !animate {
            flashTimer?.invalidate()
            flashTimer = nil
            flashLit = true
        }
        for button in buttons where button.indication == .flash { button.flashLit = flashLit }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = ink.cgColor
        insertionMark.backgroundColor = accent.cgColor
        insertionMark.zPosition = 1
        insertionMark.isHidden = true
        insertionMark.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(insertionMark)
        registerForDraggedTypes([windowDragType])
        appearance = NSAppearance(named: .darkAqua)
        menuButton.target = self
        menuButton.action = #selector(openMenu)
        back.target = self
        back.action = #selector(previousPage)
        forward.target = self
        forward.action = #selector(nextPage)
        permission.target = self
        permission.action = #selector(allow)
        permission.bezelStyle = .rounded
        clock.alignment = .center
        day.alignment = .center
        day.textColor = .lightGray
        hint.textColor = .lightGray
        timeFormat.dateFormat = "HH:mm"
        dateFormat.dateFormat = "M/d EEE"
        [menuButton, back, forward, clock, day, hint, permission].forEach { addSubview($0) }
        tick()
    }
    required init?(coder: NSCoder) { fatalError() }

    func tick() {
        let now = Date()
        clock.stringValue = timeFormat.string(from: now)
        day.stringValue = dateFormat.string(from: now)
    }

    func update(_ entries: [WindowEntry], trusted: Bool, loading: Bool = false, attention: AppAttention = AppAttention(), appAlerts: [NSRunningApplication] = []) {
        showTitles = BarOption.titles.enabled
        var groups: [[WindowEntry]] = []
        var groupIndex: [pid_t: Int] = [:]
        for entry in entries {
            let pid = entry.app.processIdentifier
            if !BarOption.separate.enabled, let index = groupIndex[pid] {
                groups[index].append(entry)
            } else {
                groupIndex[pid] = groups.count
                groups.append([entry])
            }
        }
        var old = buttons
        func makeButton(_ app: NSRunningApplication, _ group: [WindowEntry]) -> WindowButton {
            let existing = old.firstIndex { button in
                if let entry = group.first { return button.windows.first?.matches(entry) == true }
                return button.windows.isEmpty && button.app.processIdentifier == app.processIdentifier
            }
            if let existing {
                let button = old.remove(at: existing)
                button.refresh(group, showTitle: showTitles)
                return button
            }
            let button = WindowButton(app: app, windows: group, showTitle: showTitles)
            button.onCommand = onCommand
            button.target = self
            button.action = #selector(selectWindow(_:))
            addSubview(button)
            return button
        }
        buttons = groups.map { makeButton($0[0].app, $0) } + appAlerts.map { makeButton($0, []) }
        old.forEach { $0.removeFromSuperview() }
        updateIndicators(attention)
        permission.isHidden = trusted
        hint.isHidden = !buttons.isEmpty
        hint.stringValue = trusted ? (loading ? "正在读取窗口…" : "暂无打开的窗口") : "允许辅助功能后，即可按窗口切换"
        needsLayout = true
        layoutSubtreeIfNeeded()
        let active = groups.firstIndex { $0.contains { $0.focused && !$0.minimized } }
        if let active, lastFocused?.matches(groups[active][0]) != true, !(offset..<(offset + capacity)).contains(active) {
            offset = (active / capacity) * capacity
            needsLayout = true
        }
        lastFocused = active.map { groups[$0][0] }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        menuButton.frame = NSRect(x: 0, y: 0, width: 48, height: h)
        clock.frame = NSRect(x: w - 72, y: h / 2 - 1, width: 68, height: 17)
        day.frame = NSRect(x: w - 72, y: h / 2 - 16, width: 68, height: 15)
        permission.frame = NSRect(x: 50, y: (h - 28) / 2, width: 122, height: 28)
        let start: CGFloat = permission.isHidden ? 50 : permission.frame.maxX + 8
        let space = max(1, w - start - 78)
        let stride: CGFloat = showTitles ? 101 : 44
        let overflow = CGFloat(buttons.count) * stride - 4 > space
        let available = space - (overflow ? 48 : 0)
        capacity = max(1, Int((available + 4) / stride))
        offset = min(offset, max(0, buttons.count - capacity))
        let shown = min(capacity, buttons.count)
        let width = min(showTitles ? 202 : 40, floor((available + 4) / CGFloat(max(1, shown))) - 4)
        for (i, button) in buttons.enumerated() {
            button.isHidden = i < offset || i >= offset + shown
            if !button.isHidden {
                button.frame = NSRect(x: start + CGFloat(i - offset) * (width + 4), y: 5, width: width, height: h - 10)
            }
        }
        back.isHidden = !overflow
        forward.isHidden = !overflow
        back.isEnabled = offset > 0
        forward.isEnabled = offset + shown < buttons.count
        back.frame = NSRect(x: start + available, y: 0, width: 24, height: h)
        forward.frame = back.frame.offsetBy(dx: 24, dy: 0)
        let hintX = start + 6
        hint.frame = NSRect(x: hintX, y: (h - 18) / 2, width: max(0, w - hintX - 80), height: 18)
    }

    private func dropTarget(at point: NSPoint) -> (button: WindowButton, after: Bool)? {
        let endX = back.isHidden ? clock.frame.minX : back.frame.minX
        guard bounds.contains(point), point.x >= menuButton.frame.maxX, point.x < endX else { return nil }
        let visible = buttons.filter { !$0.isHidden && !$0.windows.isEmpty }
        if let next = visible.first(where: { point.x < $0.frame.midX }) { return (next, false) }
        return visible.last.map { ($0, true) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        nextDragPageTime = 0
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        insertionMark.isHidden = true
        guard let source = sender.draggingSource as? WindowButton, source.superview === self else { return [] }
        let point = convert(sender.draggingLocation, from: nil)
        if !back.isHidden, forward.frame.contains(point) || back.frame.contains(point) {
            let now = ProcessInfo.processInfo.systemUptime
            if now >= nextDragPageTime {
                if forward.frame.contains(point) { nextPage() } else { previousPage() }
                layoutSubtreeIfNeeded()
                nextDragPageTime = now + 0.65
            }
            return []
        }
        guard let target = dropTarget(at: point) else { return [] }
        let x = target.after ? target.button.frame.maxX + 1 : target.button.frame.minX - 3
        insertionMark.frame = CGRect(x: x, y: 5, width: 2, height: bounds.height - 10)
        insertionMark.isHidden = false
        return .move
    }

    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    override func draggingExited(_ sender: NSDraggingInfo?) { insertionMark.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { insertionMark.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        insertionMark.isHidden = true
        guard let source = sender.draggingSource as? WindowButton, source.superview === self,
              let target = dropTarget(at: convert(sender.draggingLocation, from: nil)) else { return false }
        onMove?(source.draggedEntries, target.button.windows, target.after)
        return true
    }

    @objc private func openMenu() { onMenu?(menuButton) }
    @objc private func allow() { onPermission?() }
    @objc private func previousPage() { offset = max(0, offset - capacity); needsLayout = true }
    @objc private func nextPage() { offset += capacity; needsLayout = true }
    @objc private func selectWindow(_ sender: WindowButton) {
        if sender.windows.isEmpty {
            if let url = sender.app.bundleURL {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        } else if sender.windows.count == 1 { onSelect?(sender.windows[0]) }
        else {
            sender.windowMenu(actions: false).popUp(positioning: nil,
                at: NSPoint(x: 0, y: sender.isFlipped ? 0 : sender.bounds.maxY), in: sender)
        }
    }
}
