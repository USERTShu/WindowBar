import AppKit
import ApplicationServices

final class BarPanel: NSPanel {
    let bar = Taskbar(frame: .zero)
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panels: [CGDirectDisplayID: BarPanel] = [:]
    private var displays: [Display] = []
    private let selection = WindowSelection()
    private let reader = DispatchQueue(label: "local.windowbar.window-list", qos: .userInitiated)
    private var entries: [WindowEntry] = []
    private let layout = WindowLayout()
    private var blockedScreens: Set<CGDirectDisplayID> = []
    private var revealTimer: Timer?
    private var menuTracking = 0
    private var attention = AppAttention()
    private let badgeReader = DispatchQueue(label: "local.windowbar.badges", qos: .utility)
    private var readingBadges = false
    private var lastBadgePoll = -Double.infinity
    private var reading = false
    private var lastTrust: Bool?
    private let verifyApp = ProcessInfo.processInfo.environment["WINDOWBAR_VERIFY_APP"]
    private var lastVerification = ""
    private var timer: Timer?
    private lazy var settings = SettingsWindow(styleChanged: { [weak self] in
        guard let self else { return }
        if NotificationStyle.selected == .off { self.attention = AppAttention() }
        self.render(trusted: AXIsProcessTrusted())
        self.refresh()
    }) { [weak self] option, enabled in
        self?.apply(option, enabled)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        BarOption.register()
        LoginItem.enableOnFirstLaunch()
        NSLog("WindowBar started: accessibility=%@, loginItemStatus=%ld", AXIsProcessTrusted() ? "on" : "off", LoginItem.status.rawValue)
        let events = NotificationCenter.default
        events.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        events.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
        syncScreens()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                      NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didWakeNotification] {
            center.addObserver(self, selector: #selector(refresh), name: event, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let timer = Timer(timeInterval: 1.25, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    private func makePanel(frame: CGRect) -> BarPanel {
        let panel = BarPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        panel.contentView = panel.bar
        panel.bar.onSelect = { [weak self] entry in
            self?.selection.toggle(entry, minimizeIfActive: BarOption.clickMinimizes.enabled) { [weak self] in self?.refresh() }
        }
        panel.bar.onMove = { [weak self] source, target, after in
            guard let self else { return }
            Windows.move(source, relativeTo: target, after: after, in: &self.entries)
            self.render(trusted: AXIsProcessTrusted())
        }
        panel.bar.onCommand = { [weak self] command, entry in
            self?.selection.perform(command, on: entry) { [weak self] in self?.refresh() }
        }
        panel.bar.onMenu = { [weak self] in self?.openMenu(from: $0) }
        panel.bar.onPermission = { [weak self] in self?.requestAccess() }
        panel.bar.update([], trusted: AXIsProcessTrusted(), loading: true)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        return panel
    }

    private func syncScreens() {
        displays = Display.connected()
        let visible = BarOption.allDisplays.enabled ? displays[...] : displays.prefix(1)
        for id in Array(panels.keys) where !visible.contains(where: { $0.id == id }) {
            panels.removeValue(forKey: id)?.close()
        }
        for screen in visible {
            if let panel = panels[screen.id] {
                if panel.frame != screen.barFrame { panel.setFrame(screen.barFrame, display: true) }
            } else {
                panels[screen.id] = makePanel(frame: screen.barFrame)
            }
        }
    }

    @objc private func menuOpened() { menuTracking += 1 }
    @objc private func menuClosed() { menuTracking = max(0, menuTracking - 1) }

    private func updateOcclusion(_ screens: Set<CGDirectDisplayID>) {
        blockedScreens = screens
        if !screens.isEmpty && revealTimer == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.revealAtEdge() }
            RunLoop.main.add(timer, forMode: .common)
            revealTimer = timer
        } else if screens.isEmpty {
            revealTimer?.invalidate()
            revealTimer = nil
        }
        revealAtEdge()
    }

    private func revealAtEdge() {
        guard menuTracking == 0 else { return }
        let pointer = NSEvent.mouseLocation
        for (id, panel) in panels {
            let frame = panel.frame
            let hovered = frame.contains(pointer)
            let reveal = hovered && (panel.isVisible || pointer.y <= frame.minY + 3)
            if !blockedScreens.contains(id) || reveal {
                if !panel.isVisible { panel.orderFrontRegardless() }
            } else if panel.isVisible { panel.orderOut(nil) }
        }
    }

    private func render(trusted: Bool) {
        let local = BarOption.localWindows.enabled
        let windowOwners = Set(entries.map { $0.app.processIdentifier })
        let apps = NSWorkspace.shared.runningApplications
        let alerts = apps.filter {
            !windowOwners.contains($0.processIdentifier) && $0.activationPolicy == .regular &&
                attention.indicator(for: $0.processIdentifier, style: .selected) != .off
        }
        for (id, panel) in panels {
            panel.bar.update(local ? entries.filter { $0.displayID == id } : entries, trusted: trusted, attention: attention,
                             appAlerts: id == displays.first?.id ? alerts : [])
        }
        // Opt-in live check for a single bundle, without logging titles or counts.
        if let verifyApp, let app = apps.first(where: { $0.bundleIdentifier == verifyApp }) {
            let pid = app.processIdentifier
            let style = attention.indicator(for: pid, style: .selected)
            let visible = panels.values.contains { $0.isVisible && $0.bar.hasVisibleReminder(for: pid) }
            let state = "AX=\(trusted) signal=\(attention.badges[pid] != nil || style != .off) mode=\(style.rawValue) visible=\(visible)"
            if state != lastVerification { NSLog("WindowBar reminder check: %@", state); lastVerification = state }
        }
    }

    private func refreshBadges(for apps: [NSRunningApplication], trusted: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !readingBadges, NotificationStyle.selected != .off, now - lastBadgePoll >= 1 else { return }
        lastBadgePoll = now
        readingBadges = true
        let regular = apps.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        let dock = apps.first { $0.bundleIdentifier == "com.apple.dock" }
        let previous = attention.badges
        let feishu = regular.first(where: DockBadges.isFeishu)
        let center = apps.first { $0.bundleIdentifier == "com.apple.notificationcenterui" }
        badgeReader.async {
            let snapshot = DockBadges.read(for: trusted ? regular : regular.filter(DockBadges.isFeishu),
                                           dock: dock, previous: previous, canReadAX: trusted)
            let banners = trusted ? FeishuBanners.read(center: center, app: feishu) : nil
            DispatchQueue.main.async {
                self.readingBadges = false
                guard NotificationStyle.selected != .off, trusted == AXIsProcessTrusted() else { return }
                self.attention.update(snapshot, front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                      banners: banners, feishu: feishu?.processIdentifier)
                self.render(trusted: trusted)
            }
        }
    }

    @objc private func refresh() {
        let trusted = AXIsProcessTrusted()
        if lastTrust != trusted {
            lastTrust = trusted
            if !trusted { attention = AppAttention() }
            if !(trusted ? DockSettings.applyLaunchPreference() : DockSettings.restore()) { NSSound.beep() }
        }
        syncScreens()
        panels.values.forEach { $0.bar.tick() }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if attention.acknowledge(front) {
            render(trusted: trusted)
        }
        let apps = NSWorkspace.shared.runningApplications
        refreshBadges(for: apps, trusted: trusted)
        guard trusted else {
            entries = []
            // Keep maximized content accessible while the user is granting AX access.
            // Basic WindowServer geometry is available without window titles or images.
            let regular = apps.filter { $0.activationPolicy == .regular }
            let screens = displays.filter { panels[$0.id] != nil }
            updateOcclusion(VisibleWindows().coveredScreens(screens, regularApps: Set(regular.map(\.processIdentifier))))
            render(trusted: false)
            return
        }
        guard !reading else { return }
        reading = true
        let previous = entries
        let snapshot = displays
        let barScreens = snapshot.filter { panels[$0.id] != nil }
        reader.async {
            let result = Windows.read(apps: apps, frontPID: front, displays: snapshot, previous: previous)
            let blocked = self.layout.update(result, screens: barScreens)
            DispatchQueue.main.async {
                self.reading = false
                guard snapshot.map(\.id) == self.displays.map(\.id),
                      snapshot.map(\.bounds) == self.displays.map(\.bounds) else {
                    self.refresh()
                    return
                }
                guard AXIsProcessTrusted() else { self.refresh(); return }
                self.updateOcclusion(blocked.intersection(self.panels.keys))
                self.entries = Windows.ordered(result, following: self.entries)
                self.render(trusted: true)
            }
        }
    }

    @objc private func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openMenu(from view: NSView) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        _ = add("设置…", #selector(openSettings))
        _ = add("打开应用程序文件夹", #selector(openApplications))
        menu.addItem(.separator())
        let dock = add("隐藏系统 Dock", #selector(toggleDock))
        dock.state = BarOption.hideDock.enabled ? .on : .off
        if !AXIsProcessTrusted() { _ = add("开启辅助功能…", #selector(requestAccess)) }
        menu.addItem(.separator())
        _ = add("退出 WindowBar", #selector(quit))
        menu.popUp(positioning: nil, at: NSPoint(x: 4, y: view.bounds.maxY + 4), in: view)
    }

    @objc private func openApplications() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
    }

    @objc private func openSettings() {
        settings.reload()
        NSApp.activate(ignoringOtherApps: true)
        settings.showWindow(nil)
        settings.window?.makeKeyAndOrderFront(nil)
    }

    private func apply(_ option: BarOption, _ enabled: Bool) {
        if option == .hideDock && !AXIsProcessTrusted() {
            UserDefaults.standard.set(enabled, forKey: option.rawValue)
            if enabled { requestAccess() }
        } else if option == .login {
            do { try LoginItem.setEnabled(enabled) }
            catch { NSAlert(error: error).runModal() }
        } else if option == .hideDock {
            guard DockSettings.setPreference(enabled) else { NSSound.beep(); return }
        } else {
            UserDefaults.standard.set(enabled, forKey: option.rawValue)
        }
        syncScreens()
        render(trusted: AXIsProcessTrusted())
    }

    @objc private func toggleDock() {
        apply(.hideDock, !BarOption.hideDock.enabled)
        if settings.isWindowLoaded { settings.reload() }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        revealTimer?.invalidate()
        reader.sync { layout.restoreAll() }
        DockSettings.restore()
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate()
application.delegate = delegate
application.run()
