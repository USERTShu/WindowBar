import AppKit
import ApplicationServices

// WindowServer reports visible window frames in the same global points as AX.
// Use them to avoid resizing minimized windows and windows on inactive Spaces.
struct VisibleWindows {
    private var frames: [pid_t: [CGRect]] = [:]

    init(level: Int = 0) {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for row in rows {
            guard row[kCGWindowLayer as String] as? Int == level,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
            frames[pid, default: []].append(frame)
        }
    }

    func coveredScreens(_ screens: [Display], regularApps: Set<pid_t>) -> Set<CGDirectDisplayID> {
        let visible = frames.filter { regularApps.contains($0.key) }.values.flatMap { $0 }
        return Set(screens.compactMap { screen in
            visible.contains { WindowLayout.fittedFrame($0, on: screen) != nil } ? screen.id : nil
        })
    }

    func contains(pid: pid_t, frame: CGRect) -> Bool {
        frames[pid]?.contains { WindowLayout.sameFrame($0, frame) } == true
    }
}

// Accessed on the serial window-reader queue, including shutdown.
final class WindowLayout {
    private struct Adjustment {
        let original: CGRect
        let fitted: CGRect
        let limit: CGFloat
        let display: CGDirectDisplayID
    }
    private var adjustments: [AXUIElement: Adjustment] = [:]

    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 &&
        abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    static func fittedFrame(_ frame: CGRect, on display: Display) -> CGRect? {
        let work = display.workArea
        let bottom = work.maxY - display.barFrame.height
        // Accept native zoom and the margins used by macOS window tiling.
        // A normal window that merely touches the bottom stays user-sized.
        guard abs(frame.minY - work.minY) <= 16, abs(frame.maxY - work.maxY) <= 16,
              frame.minX >= work.minX - 16, frame.maxX <= work.maxX + 16,
              frame.maxY > bottom, bottom - frame.minY > 0 else { return nil }
        return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: bottom - frame.minY)
    }

    private func resize(_ window: AXUIElement, to frame: CGRect) -> Bool {
        var size = frame.size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
    }

    // Returns displays where a visible maximized window refuses to fit.
    func update(_ entries: [WindowEntry], screens: [Display]) -> Set<CGDirectDisplayID> {
        let live = Set(entries.map(\.element))
        adjustments = adjustments.filter { live.contains($0.key) }
        let visible = VisibleWindows()
        var blocked: Set<CGDirectDisplayID> = []
        for entry in entries where !entry.minimized && !entry.app.isHidden {
            let window = entry.element
            guard let frame = entry.bounds else { continue }
            if let saved = adjustments[window] {
                let screen = screens.first { $0.id == saved.display && $0.id == entry.displayID }
                if let screen, abs(saved.limit - (screen.workArea.maxY - screen.barFrame.height)) <= 1 {
                    // Some applications commit AXSize asynchronously or round to
                    // a character-cell size. Keep the actual result for restoration.
                    let lateFit = saved.fitted.maxY > saved.limit + 1 &&
                        abs(frame.maxY - saved.limit) <= 1 && frame.origin == saved.fitted.origin &&
                        frame.width == saved.fitted.width
                    if lateFit || Self.sameFrame(frame, saved.fitted) {
                        if lateFit {
                            adjustments[window] = Adjustment(original: saved.original, fitted: frame,
                                                             limit: saved.limit, display: screen.id)
                        }
                        if frame.maxY > saved.limit + 1 && visible.contains(pid: entry.app.processIdentifier, frame: frame) {
                            blocked.insert(screen.id)
                        }
                        continue
                    }
                } else if Self.sameFrame(frame, saved.fitted) {
                    restore(window, saved)
                    adjustments[window] = nil
                    continue
                }
                adjustments[window] = nil // A manual move or resize supersedes our change.
            }
            guard let screen = screens.first(where: { $0.id == entry.displayID }),
                  let target = Self.fittedFrame(frame, on: screen),
                  visible.contains(pid: entry.app.processIdentifier, frame: frame) else { continue }
            if Windows.attribute(window, "AXFullScreen") as? Bool == true { continue }
            // Recheck after enumeration so a drag or a Space change isn't
            // overwritten by a frame observed earlier in the scan.
            guard let current = Windows.frame(of: window), Self.sameFrame(current, frame) else { continue }
            var writable = DarwinBoolean(false)
            let writableSize = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &writable)
            var actual = frame
            if writableSize == .success, writable.boolValue, resize(window, to: target) {
                actual = Windows.frame(of: window) ?? frame
            }
            adjustments[window] = Adjustment(original: frame, fitted: actual, limit: target.maxY, display: screen.id)
            if actual.maxY > target.maxY + 1 { blocked.insert(screen.id) }
        }
        return blocked
    }

    private func restore(_ window: AXUIElement, _ saved: Adjustment) {
        guard !Self.sameFrame(saved.original, saved.fitted),
              let current = Windows.frame(of: window), Self.sameFrame(current, saved.fitted),
              Windows.attribute(window, "AXFullScreen") as? Bool != true else { return }
        _ = resize(window, to: saved.original)
    }

    func restoreAll() {
        for (window, saved) in adjustments { restore(window, saved) }
        adjustments.removeAll()
    }
}
