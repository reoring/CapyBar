import AppKit
import ApplicationServices

/// One entry of CapyBar's copy of another app's status item menu.
public struct MenuCopyEntry: Sendable {
    public let title: String
    public let isEnabled: Bool
    public let isChecked: Bool
    public let isSeparator: Bool
    public let children: [MenuCopyEntry]
    /// Which original element `MenuCopy.press` acts on.
    public let handle: Int
}

package struct MenuItemInfo {
    package let title: String
    package let isEnabled: Bool
    package let isChecked: Bool

    package init(title: String, isEnabled: Bool, isChecked: Bool) {
        self.title = title
        self.isEnabled = isEnabled
        self.isChecked = isChecked
    }
}

/// A snapshot of the clicked icon's closed menu. Titles live only for this interaction
/// and must never be logged or stored.
///
/// `@unchecked Sendable`: immutable after `read`, and Accessibility calls on an element are
/// safe from any thread; the copy is read and pressed off the main thread and shown on it.
public struct MenuCopy: @unchecked Sendable {
    public let entries: [MenuCopyEntry]
    /// Entries past `maxEntries` or below `maxDepth` were left out.
    public let truncated: Bool
    /// The original element of every entry, indexed by `MenuCopyEntry.handle`.
    let elements: [AXUIElement]

    /// Levels of submenus kept, the top level included.
    static let maxDepth = 4
    static let maxEntries = 300
    static let readBudget: Duration = .seconds(1)
    static let pressTimeout: Float = 1

    public static func isOffered(isPaused: Bool, isHidden: Bool) -> Bool {
        !isPaused && isHidden
    }

    /// On macOS 27, opening a menu while another app is in front can bring
    /// CapyBar forward and immediately cancel the menu. Only a brief, empty
    /// tracking session warrants checking whether that switch took place.
    package static func mayHaveLostTracking(
        wasFrontmost: Bool, selected: Bool, elapsed: TimeInterval, event: NSEvent.EventType?
    ) -> Bool {
        guard !wasFrontmost, !selected, elapsed < 0.1 else { return false }
        // Respect even a very quick Escape or click during tracking.
        switch event {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown: return false
        default: return true
        }
    }

    /// Checked on the next turn, after AppKit has had a chance to activate us.
    package static func canRetry(panelShown: Bool, isFrontmost: Bool, buttons: Int) -> Bool {
        panelShown && isFrontmost && buttons == 0
    }

    public enum Miss: String, Error, Sendable {
        case notFound = "item-not-found"
        case noMenu = "no-menu"
        case empty = "empty-menu"
        case timedOut = "timed-out"
    }

    /// Reads a closed menu over Accessibility IPC. Run off the main thread.
    public static func read(_ item: MenuBarItem) -> Result<MenuCopy, Miss> {
        let deadline = ContinuousClock.now + readBudget
        func expired() -> Bool { ContinuousClock.now >= deadline }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            MenuBarScanner.elementsAttribute(element, kAXChildrenAttribute, before: deadline)
        }
        func submenu(_ element: AXUIElement) -> AXUIElement? {
            for child in children(element) {
                if expired() { break }
                if MenuBarScanner.stringAttribute(child, kAXRoleAttribute, before: deadline) == kAXMenuRole {
                    return child
                }
            }
            return nil
        }
        func info(_ element: AXUIElement) -> MenuItemInfo {
            let mark = MenuBarScanner.stringAttribute(element, kAXMenuItemMarkCharAttribute, before: deadline)
            return MenuItemInfo(
                title: MenuBarScanner.stringAttribute(element, kAXTitleAttribute, before: deadline) ?? "",
                isEnabled: MenuBarScanner.rawAttribute(element, kAXEnabledAttribute, before: deadline) as? Bool
                    ?? false,
                isChecked: !(mark ?? "").isEmpty)
        }

        guard ItemPresser.isSameApp(item), let element = ItemPresser.resolve(item, before: deadline) else {
            return .failure(expired() ? .timedOut : .notFound)
        }
        guard let menu = submenu(element) else { return .failure(expired() ? .timedOut : .noMenu) }
        guard let built = build(menu: menu, items: children, info: info, submenu: submenu, isExpired: expired)
        else { return .failure(.timedOut) }
        guard built.entries.contains(where: { !$0.isSeparator }) else { return .failure(.empty) }
        return .success(MenuCopy(entries: built.entries, truncated: built.truncated, elements: built.elements))
    }

    /// A timeout may mean the action opened a dialog. Retrying could perform it twice.
    public func press(_ handle: Int) -> AXError {
        guard elements.indices.contains(handle) else { return .illegalArgument }
        let element = elements[handle]
        AXUIElementSetMessagingTimeout(element, Self.pressTimeout)
        return AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    /// Skip untitled items except separators. Discard the whole tree on timeout
    /// so the caller can open the original menu instead.
    package static func build<Element>(
        menu: Element,
        items: (Element) -> [Element],
        info: (Element) -> MenuItemInfo,
        submenu: (Element) -> Element?,
        isExpired: () -> Bool = { false }
    ) -> (entries: [MenuCopyEntry], elements: [Element], truncated: Bool)? {
        var elements: [Element] = []
        var truncated = false
        func entries(of menu: Element, depth: Int) -> [MenuCopyEntry]? {
            if isExpired() { return nil }
            var result: [MenuCopyEntry] = []
            for element in items(menu) {
                if isExpired() { return nil }
                guard elements.count < maxEntries else {
                    truncated = true
                    break
                }
                let item = info(element)
                let sub = submenu(element)
                // A submenu read cut short by the deadline must not pass as "no submenu".
                if isExpired() { return nil }
                let isSeparator = item.title.isEmpty && sub == nil && !item.isEnabled
                if item.title.isEmpty, !isSeparator { continue }
                elements.append(element)
                let handle = elements.count - 1
                var children: [MenuCopyEntry] = []
                if let sub {
                    if depth + 1 < maxDepth {
                        guard let kids = entries(of: sub, depth: depth + 1) else { return nil }
                        children = kids
                    } else {
                        truncated = true
                    }
                }
                result.append(
                    MenuCopyEntry(
                        title: item.title,
                        // A submenu left out or empty has nothing to choose.
                        isEnabled: item.isEnabled && (sub == nil || !children.isEmpty),
                        isChecked: item.isChecked, isSeparator: isSeparator, children: children, handle: handle))
            }
            return isExpired() ? nil : result
        }
        guard let top = entries(of: menu, depth: 0) else { return nil }
        return (top, elements, truncated)
    }
}
