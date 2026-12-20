import AppKit
import MenuBarPrivate

/// The center HUD and its menu bar strip, in Accessibility coordinates.
package struct IslandArea: Equatable {
    package let gap: CGRect
    package let bar: CGRect

    /// A safe area alone could be a fixed notch. AppKit supplies the actual
    /// center HUD obstruction, so no display size or cutout proportions are assumed.
    package init?(display: CGRect, primaryTop: CGFloat, topInset: CGFloat, centerHUD: CGRect) {
        let top = CGRect(x: display.minX, y: display.maxY - topInset, width: display.width, height: topInset)
        guard topInset > 0, !centerHUD.isEmpty, top.intersects(centerHUD) else { return nil }
        let y = primaryTop - display.maxY
        bar = CGRect(x: display.minX, y: y, width: display.width, height: topInset)
        gap = CGRect(x: centerHUD.minX, y: y, width: centerHUD.width, height: topInset)
    }

    @MainActor
    static var current: IslandArea? {
        let screens = NSScreen.screens
        guard let primaryTop = screens.first?.frame.maxY else { return nil }
        for screen in screens where screen.safeAreaInsets.top > 0 {
            if let area = IslandArea(
                display: screen.frame, primaryTop: primaryTop, topInset: screen.safeAreaInsets.top,
                centerHUD: MenuBarPrivate.centerHUDFrame(for: screen))
            {
                return area
            }
        }
        return nil
    }
}

/// One complete HUD read. A compact activity covers the camera; a second
/// activity can appear beside it before macOS publishes its AXLiveActivity role.
package struct IslandSnapshot {
    package private(set) var visible = false
    package private(set) var awaitingRole = false
    package var observed = true

    package init() {}

    /// Returns whether to watch this item. Skip just the persistent permission
    /// indicator, never another activity beside it. Missing names don't match.
    @discardableResult
    package mutating func include(
        _ frame: CGRect, in area: IslandArea, subrole: String?, label: String?, protectionName: String?
    ) -> Bool {
        guard !frame.isEmpty, frame.intersects(area.bar) else { return false }
        let activity = subrole == "AXLiveActivity"
        if activity, let protectionName, !protectionName.isEmpty, label == protectionName { return false }
        let beside = !frame.intersects(area.gap)
        let across = frame.minX < area.gap.minX && frame.maxX > area.gap.maxX
        guard beside || across else { return false }
        let pending = (subrole ?? "").isEmpty || (activity && label == nil)
        if pending { awaitingRole = true }
        if across || activity { visible = true }
        return across || activity || pending
    }
}
