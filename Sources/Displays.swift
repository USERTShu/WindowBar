import AppKit

struct Display {
    let id: CGDirectDisplayID
    let bounds: CGRect  // Global points in the top-left coordinate system used by AX.
    let barFrame: CGRect
    let workArea: CGRect  // Same AX coordinates as bounds; excludes native Dock and menu bar.

    static func connected() -> [Display] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        return screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let frame = screen.frame
            let visible = screen.visibleFrame
            return Display(id: number.uint32Value, bounds: CGRect(
                x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height),
                barFrame: CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: 44),
                workArea: CGRect(x: visible.minX, y: primary.frame.maxY - visible.maxY,
                                 width: visible.width, height: visible.height))
        }
    }

    static func owner(of frame: CGRect?, among displays: [Display], previous: CGDirectDisplayID?) -> CGDirectDisplayID? {
        var best: CGDirectDisplayID?
        var bestArea: CGFloat = 0
        if let frame {
            for display in displays {
                let overlap = display.bounds.intersection(frame)
                guard !overlap.isEmpty else { continue }
                let area = overlap.width * overlap.height
                if area > bestArea || (area == bestArea && display.id == previous) {
                    best = display.id
                    bestArea = area
                }
            }
        }
        if let best { return best }
        if displays.contains(where: { $0.id == previous }) { return previous }
        return displays.count == 1 ? displays[0].id : nil
    }
}
