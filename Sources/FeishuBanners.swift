import AppKit
import ApplicationServices

// Notification Center exposes live banners as AX groups on macOS. Only keep
// identifiers; the source label is inspected in memory and never logged.
enum FeishuBanners {
    static func matchesSource(_ description: String, names: [String]) -> Bool {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return names.contains { name in
            guard !name.isEmpty, let prefix = text.range(of: name, options: [.anchored, .caseInsensitive]) else { return false }
            guard let separator = text[prefix.upperBound...].first else { return true }
            return separator.isWhitespace || ",，:：".contains(separator)
        }
    }

    static func read(center: NSRunningApplication?, app: NSRunningApplication?) -> Set<String>? {
        guard let app else { return [] }
        guard let center else { return nil }
        let root = AXUIElementCreateApplication(center.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard let windows = Windows.attribute(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let names = [app.localizedName ?? "", "飞书", "飛書", "Feishu", "Lark",
                     "飞书加急通知", "飛書緊急訊息", "Feishu Buzz Notifications", "Lark Buzz Notifications"]
        var nodes = windows.filter { Windows.attribute($0, kAXSubroleAttribute) as? String != kAXUnknownSubrole }
        var seen = Set<AXUIElement>()
        var result = Set<String>()
        while let node = nodes.popLast(), seen.count < 160 {
            guard seen.insert(node).inserted else { continue }
            AXUIElementSetMessagingTimeout(node, 0.15)
            let id = Windows.attribute(node, kAXIdentifierAttribute) as? String
            if id == "AXNotificationListItems" { continue } // Opening history is not a delivery.
            let kind = Windows.attribute(node, kAXSubroleAttribute) as? String
            if kind == "AXNotificationCenterBanner" || kind == "AXNotificationCenterAlert" ||
                kind == "AXNotificationCenterBannerStack" || kind == "AXNotificationCenterAlertStack" {
                let description = Windows.attribute(node, kAXDescriptionAttribute) as? String ??
                    (Windows.attribute(node, "AXAttributedDescription") as? NSAttributedString)?.string
                if let id, !id.isEmpty, let description, matchesSource(description, names: names) { result.insert(id) }
                continue
            }
            if let children = Windows.attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                nodes.append(contentsOf: children)
            }
        }
        return result
    }
}
