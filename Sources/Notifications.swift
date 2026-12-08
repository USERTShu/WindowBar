import AppKit
import ApplicationServices

enum NotificationStyle: String, CaseIterable {
    case flash, dot, off

    var title: String {
        switch self {
        case .flash: return "Windows 式闪烁"
        case .dot: return "macOS 式红点"
        case .off: return "关闭提醒"
        }
    }

    static var selected: Self {
        get { Self(rawValue: UserDefaults.standard.string(forKey: "NotificationStyle") ?? "") ?? .flash }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "NotificationStyle") }
    }
}

struct AppAttention {
    private(set) var badges: [pid_t: String] = [:]
    private(set) var flashing: Set<pid_t> = []

    private var pendingBanners: Set<pid_t> = []
    private var visibleBannerIDs: Set<String> = []

    func indicator(for pid: pid_t, style: NotificationStyle) -> NotificationStyle {
        switch style {
        case .off: return .off
        case .flash: return flashing.contains(pid) ? .flash : .off
        case .dot: return badges[pid] != nil || pendingBanners.contains(pid) ? .dot : .off
        }
    }

    @discardableResult mutating func acknowledge(_ pid: pid_t?) -> Bool {
        guard let pid else { return false }
        let wasFlashing = flashing.remove(pid) != nil
        let hadBanner = pendingBanners.remove(pid) != nil
        return wasFlashing || hadBanner
    }

    mutating func update(_ next: [pid_t: String]?, front: pid_t?, banners: Set<String>? = nil, feishu: pid_t? = nil) {
        if let next {
            for (pid, label) in next where badges[pid] != label {
                if let previous = badges[pid].flatMap(Int.init), let count = Int(label), count <= previous { continue }
                flashing.insert(pid)
            }
            // Once an app publishes its badge it owns the read/clear state.
            pendingBanners.subtract(next.keys)
            badges = next
        }
        pendingBanners = pendingBanners.filter { $0 == feishu }
        if let banners {
            if let feishu, !banners.subtracting(visibleBannerIDs).isEmpty {
                flashing.insert(feishu)
                if badges[feishu] == nil { pendingBanners.insert(feishu) }
            }
            visibleBannerIDs = banners
        }
        flashing.formIntersection(Set(badges.keys).union(pendingBanners))
        acknowledge(front)
    }
}

enum UnreadLabel {
    // Status labels can be strings, attributed strings, or numeric AX values.
    static func text(_ value: Any?) -> String? {
        if let value = value as? NSAttributedString { return value.string }
        if let value = value as? String { return value }
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { return value.stringValue }
        return nil
    }

    // Only accept a bare count or a count explicitly labeled as unread here.
    // Status item descriptions can also contain unrelated numbers (e.g. a time).
    private static let countPattern = try! NSRegularExpression(pattern:
        #"(?i)^(?:[（(]?([0-9]+\+?)[)）]?|(?:飞书|飛書|feishu|lark)[\s:：,，·-]*[（(]?([0-9]+\+?)[)）]?|(?:.*?[,，:：\s])?([0-9]+\+?)\s*(?:条|條|則|个|個)?\s*(?:未读|未讀|unread)(?:消息|訊息|信息|\s+messages?)?|(?:.*?[,，:：\s])?(?:未读|未讀|unread)(?:消息|訊息|信息|\s+messages?)?[\s:：]*([0-9]+\+?))$"#)

    static func count(in value: Any?) -> String? {
        guard let raw = text(value) else { return nil }
        let s = raw.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(s.startIndex..., in: s)
        guard let match = countPattern.firstMatch(in: s, range: range) else { return nil }
        for index in 1..<match.numberOfRanges {
            if let range = Range(match.range(at: index), in: s) { return String(s[range]) }
        }
        return nil
    }

    static func badge(_ value: Any?) -> String? {
        guard let raw = text(value), !raw.isEmpty else { return nil }
        if let number = count(in: raw) { return number == "0" ? nil : number }
        return raw
    }
}

enum DockBadges {
    // Launch Services reports a registered badge separately from the Dock's AX item.
    enum RegisteredBadge: Equatable {
        case count(String), empty, unavailable
        private static let labelField = try! NSRegularExpression(pattern: #""label"\s*=\s*"([^"]*)""#)

        static func parse(_ output: String) -> Self {
            let field = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let assignment = field.firstIndex(of: "="),
                  field[..<assignment].trimmingCharacters(in: .whitespaces) == "\"StatusLabel\"" else { return .unavailable }
            let payload = field[field.index(after: assignment)...].trimmingCharacters(in: .whitespaces)
            if payload == "[ NULL ]" || payload == "kCFNULL" { return .empty }
            guard let match = labelField.firstMatch(in: payload, range: NSRange(payload.startIndex..., in: payload)),
                  let range = Range(match.range(at: 1), in: payload) else { return .unavailable }
            let label = String(payload[range])
            if label.isEmpty { return .empty }
            guard let count = UnreadLabel.count(in: label) else { return .unavailable }
            return count == "0" ? .empty : .count(count)
        }

        static func read(pid: pid_t) -> Self {
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
            task.arguments = ["info", "-only", "StatusLabel", "-app", String(pid)]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            do { try task.run() } catch { return .unavailable }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return .unavailable }
            return parse(String(decoding: data, as: UTF8.self))
        }
    }

    private static let feishuIDs: Set<String> = ["com.electron.lark", "com.bytedance.lark", "com.bytedance.feishu"]
    private static let feishuNames: Set<String> = ["飞书", "飛書", "feishu", "lark"]

    static func isFeishu(_ app: NSRunningApplication) -> Bool {
        feishuIDs.contains(app.bundleIdentifier?.lowercased() ?? "")
    }

    private static func fileURL(_ raw: Any?) -> URL? {
        if let url = raw as? URL { return url }
        guard let path = raw as? String else { return nil }
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(string: path)
    }

    struct AppIndex {
        let appsByPath: [String: [NSRunningApplication]]
        let appsByID: [String: [NSRunningApplication]]
        let appsByName: [String: [NSRunningApplication]]
        let feishu: [NSRunningApplication]

        init(_ apps: [NSRunningApplication]) {
            appsByPath = Dictionary(grouping: apps, by: { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path ?? "" })
            appsByID = Dictionary(grouping: apps, by: { $0.bundleIdentifier ?? "" })
            appsByName = Dictionary(grouping: apps, by: { $0.localizedName ?? "" })
            feishu = apps.filter(DockBadges.isFeishu)
        }

        func owners(url raw: Any?, name: String?) -> [NSRunningApplication] {
            if let url = DockBadges.fileURL(raw), url.isFileURL {
                let path = url.resolvingSymlinksInPath().standardizedFileURL.path
                if let exact = appsByPath[path] { return exact }
                if let id = Bundle(url: url)?.bundleIdentifier {
                    if id == "com.electron.lark-notifier" { return feishu }
                    return appsByID[id] ?? []
                }
            }
            guard let name else { return [] }
            if let exact = appsByName[name], exact.count == 1 { return exact }
            return DockBadges.feishuNames.contains(name.lowercased()) ? feishu : []
        }
    }

    // Feishu can publish its unread number through the menu-bar item when its
    // Dock artwork doesn't expose AXStatusLabel. Inspect the extra, not chats.
    private static func feishuMenuCount(_ app: NSRunningApplication) -> String? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.2)
        guard let bar = Windows.control(root, kAXExtrasMenuBarAttribute),
              let items = Windows.attribute(bar, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for item in items {
            for key in ["AXStatusLabel", kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                if let count = UnreadLabel.count(in: Windows.attribute(item, key)), count != "0" { return count }
            }
        }
        return nil
    }

    static func read(for apps: [NSRunningApplication], dock: NSRunningApplication?,
                     previous: [pid_t: String] = [:], canReadAX: Bool = true) -> [pid_t: String]? {
        guard !apps.isEmpty else { return [:] }
        var result = previous.filter { pid, _ in apps.contains { $0.processIdentifier == pid } }
        let index = AppIndex(apps)
        var sampledDock = false
        if canReadAX, let dock {
            let root = AXUIElementCreateApplication(dock.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.2)
            let children = Windows.attribute(root, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let lists = children.filter { Windows.attribute($0, kAXRoleAttribute) as? String == kAXListRole }
            for list in lists {
                guard let items = Windows.attribute(list, kAXChildrenAttribute) as? [AXUIElement] else { continue }
                if !sampledDock { result.removeAll(); sampledDock = true }
                for item in items {
                    AXUIElementSetMessagingTimeout(item, 0.2)
                    guard Windows.attribute(item, kAXSubroleAttribute) as? String == kAXApplicationDockItemSubrole else { continue }
                    var value: CFTypeRef?
                    let status = AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &value)
                    let url = Windows.attribute(item, kAXURLAttribute)
                    let name = Windows.attribute(item, kAXTitleAttribute) as? String
                    for app in index.owners(url: url, name: name) {
                        let pid = app.processIdentifier
                        if status == .cannotComplete {
                            result[pid] = result[pid] ?? previous[pid]
                        } else if let label = UnreadLabel.badge(value) {
                            result[pid] = label
                        } else if isFeishu(app), result[pid] == nil {
                            let description = Windows.attribute(item, kAXDescriptionAttribute)
                            if let count = UnreadLabel.count(in: description), count != "0" { result[pid] = count }
                        }
                    }
                }
            }
        }

        var sampledFeishu = false
        for app in index.feishu {
            let pid = app.processIdentifier
            switch RegisteredBadge.read(pid: pid) {
            case .count(let count):
                result[pid] = count
                sampledFeishu = true
                continue
            case .empty:
                if !sampledDock { result[pid] = nil }
                sampledFeishu = true
            case .unavailable:
                break
            }
            if canReadAX, (!sampledDock || result[pid] == nil), let count = feishuMenuCount(app) {
                result[pid] = count
                sampledFeishu = true
            }
        }
        return sampledDock || sampledFeishu ? result : nil
    }
}
