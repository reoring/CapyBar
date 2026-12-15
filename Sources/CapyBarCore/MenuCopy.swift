import AppKit
import ApplicationServices

/// One entry of CapyBar's copy of another app's status item menu.
public struct MenuCopyEntry: Sendable, Equatable {
    public let title: String
    public let isEnabled: Bool
    public let isChecked: Bool
    public let isSeparator: Bool
    public let children: [MenuCopyEntry]
    /// Which original element `MenuCopy.press` acts on.
    public let handle: Int

    package init(
        title: String, isEnabled: Bool, isChecked: Bool, isSeparator: Bool, children: [MenuCopyEntry], handle: Int
    ) {
        self.title = title
        self.isEnabled = isEnabled
        self.isChecked = isChecked
        self.isSeparator = isSeparator
        self.children = children
        self.handle = handle
    }
}

/// What one menu item says about itself.
package struct MenuItemInfo {
    package var title: String
    package var isEnabled: Bool
    package var isChecked: Bool

    package init(title: String, isEnabled: Bool, isChecked: Bool) {
        self.title = title
        self.isEnabled = isEnabled
        self.isChecked = isChecked
    }
}

/// A hidden app's status item menu, read through Accessibility without opening it, so
/// CapyBar can show it under the capybara and the icon never comes back into the menu bar.
/// Choosing an entry presses the app's own menu item.
///
/// Read only for the item the user clicked, at click time; the titles live only as long as
/// the copy and are never logged or stored. Apps that build their menu only when it opens,
/// or show a popover instead of a menu, have nothing to read: the caller falls back to
/// revealing the icon.
///
/// `@unchecked Sendable`: immutable after `read`, and Accessibility calls on an element are
/// safe from any thread; the copy is read and pressed off the main thread and shown on it.
public struct MenuCopy: @unchecked Sendable {
    public let entries: [MenuCopyEntry]
    /// Entries past `maxEntries` or below `maxDepth` were left out.
    public let truncated: Bool
    /// The original element of every entry, indexed by `MenuCopyEntry.handle`.
    let elements: [AXUIElement]

    public var count: Int { elements.count }

    /// Levels of submenus kept, the top level included.
    static let maxDepth = 4
    /// Entries kept over all levels.
    static let maxEntries = 300
    /// The longest a whole read may take before the caller falls back to revealing.
    static let readBudget: Duration = .seconds(1)
    /// Pressing a menu item runs its action inside the app, which may open a dialog and
    /// not answer until it closes.
    static let pressTimeout: Float = 1

    /// A left click tries the copy, and the panel stays open for it, only while CapyBar hides
    /// the icon: not while every icon shows, and not while this one is revealed.
    public static func isOffered(isPaused: Bool, isHidden: Bool, isRevealed: Bool) -> Bool {
        !isPaused && isHidden && !isRevealed
    }

    public enum Miss: String, Error, Sendable {
        case notFound = "item-not-found"
        case noMenu = "no-menu"
        case empty = "empty-menu"
        case timedOut = "timed-out"
    }

    /// Reads the menu attached to `item`'s element (an `AXMenu` child), if the app keeps one
    /// there while it is closed. Nothing is pressed or opened to read it. Blocks on IPC to
    /// the app, so never call it on the main thread.
    public static func read(_ item: MenuBarItem) -> Result<MenuCopy, Miss> {
        guard ItemPresser.isSameApp(item), let element = ItemPresser.resolve(item) else {
            return .failure(.notFound)
        }
        guard let menu = submenu(of: element) else { return .failure(.noMenu) }
        let deadline = ContinuousClock.now + readBudget
        guard
            let built = build(
                menu: menu,
                items: { MenuBarScanner.elementsAttribute($0, kAXChildrenAttribute).map(bounded) },
                info: info(of:),
                submenu: { submenu(of: $0, before: deadline) },
                isExpired: { ContinuousClock.now >= deadline })
        else { return .failure(.timedOut) }
        guard built.entries.contains(where: { !$0.isSeparator }) else { return .failure(.empty) }
        return .success(MenuCopy(entries: built.entries, truncated: built.truncated, elements: built.elements))
    }

    /// Performs the entry's original menu item in its app and returns what Accessibility
    /// said. `.success` and `.cannotComplete` (a timeout: the app is busy doing it, maybe
    /// behind a dialog) both count as done, as pressing the real menu then could do it
    /// twice; any other error lets the user open the real menu instead.
    public func press(_ handle: Int) -> AXError {
        guard elements.indices.contains(handle) else { return .illegalArgument }
        let element = elements[handle]
        AXUIElementSetMessagingTimeout(element, Self.pressTimeout)
        return AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    /// Turns a menu into entries, walking at most `maxDepth` levels and keeping at most
    /// `maxEntries`. A title-less, disabled item without a submenu is a separator; any
    /// other title-less item (an image, an unnamed submenu) is skipped. Nil when
    /// `isExpired` turns true: a partial menu would hide entries. Generic so tests can walk
    /// a fake tree.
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
            return result
        }
        guard let top = entries(of: menu, depth: 0) else { return nil }
        return (top, elements, truncated)
    }

    // MARK: - Accessibility reads (short timeouts: the app may be hung)

    private static func bounded(_ element: AXUIElement) -> AXUIElement {
        AXUIElementSetMessagingTimeout(element, MenuBarScanner.messagingTimeout)
        return element
    }

    /// The `AXMenu` child of a status item or menu item.
    /// Stops looking at `deadline`, so a slow app can't stall it child by child.
    static func submenu(of element: AXUIElement, before deadline: ContinuousClock.Instant? = nil) -> AXUIElement? {
        for child in MenuBarScanner.elementsAttribute(element, kAXChildrenAttribute).map(bounded) {
            if let deadline, ContinuousClock.now >= deadline { return nil }
            if MenuBarScanner.stringAttribute(child, kAXRoleAttribute) == kAXMenuRole { return child }
        }
        return nil
    }

    static func info(of element: AXUIElement) -> MenuItemInfo {
        MenuItemInfo(
            title: MenuBarScanner.stringAttribute(element, kAXTitleAttribute) ?? "",
            isEnabled: MenuBarScanner.rawAttribute(element, kAXEnabledAttribute) as? Bool ?? false,
            isChecked: !(MenuBarScanner.stringAttribute(element, kAXMenuItemMarkCharAttribute) ?? "").isEmpty)
    }
}
