import AppKit
import CapyBarCore
import Foundation

@MainActor
func menuCopyTests() {
    section("MenuCopy: activation during tracking")
    func interrupted(
        wasFrontmost: Bool = false, selected: Bool = false, elapsed: TimeInterval = 0.037,
        event: NSEvent.EventType? = nil
    ) -> Bool {
        MenuCopy.mayHaveLostTracking(wasFrontmost: wasFrontmost, selected: selected, elapsed: elapsed, event: event)
    }
    check(interrupted(), "check for activation when the first menu vanished immediately")
    check(!interrupted(wasFrontmost: true), "already in front: a quick dismissal stands")
    check(!interrupted(selected: true), "never reopen after a choice")
    check(interrupted(elapsed: 0.099), "just under 100 ms can still be an interruption")
    check(!interrupted(elapsed: 0.1), "a menu that stayed open is dismissed normally")
    check(!interrupted(event: .keyDown), "a quick Escape dismisses the menu")
    check(!interrupted(event: .leftMouseDown), "a quick left click dismisses the menu")
    check(!interrupted(event: .rightMouseDown), "a quick right click dismisses the menu")
    check(!interrupted(event: .otherMouseDown), "another mouse button dismisses the menu")
    check(interrupted(event: .mouseMoved), "moving the pointer does not dismiss the menu")

    section("MenuCopy: the next turn")
    check(MenuCopy.canRetry(panelShown: true, isFrontmost: true, buttons: 0), "CapyBar came to the front")
    check(!MenuCopy.canRetry(panelShown: true, isFrontmost: false, buttons: 0), "another app is in front")
    check(!MenuCopy.canRetry(panelShown: false, isFrontmost: true, buttons: 0), "the panel closed")
    check(!MenuCopy.canRetry(panelShown: true, isFrontmost: true, buttons: 2), "a mouse button is still down")

    section("MenuCopy.build")

    /// A fake menu tree: menus list their items, an item may hold a submenu.
    struct Tree {
        var items: [String: [String]] = [:]
        var info: [String: MenuItemInfo] = [:]
        var submenus: [String: String] = [:]

        func build(
            _ menu: String = "menu", isExpired: () -> Bool = { false }
        )
            -> (entries: [MenuCopyEntry], elements: [String], truncated: Bool)?
        {
            MenuCopy.build(
                menu: menu,
                items: { items[$0] ?? [] },
                info: { info[$0] ?? MenuItemInfo(title: "", isEnabled: false, isChecked: false) },
                submenu: { submenus[$0] },
                isExpired: isExpired)
        }
    }
    func item(_ title: String, enabled: Bool = true, checked: Bool = false) -> MenuItemInfo {
        MenuItemInfo(title: title, isEnabled: enabled, isChecked: checked)
    }

    do {
        var tree = Tree()
        tree.items["menu"] = ["open", "line", "off", "on", "image", "more", "nameless"]
        tree.info = [
            "open": item("Open"),
            "line": item("", enabled: false),
            "off": item("Disabled", enabled: false),
            "on": item("Checked", checked: true),
            "image": item(""),  // enabled, no title: an image-only item
            "more": item("More"),
            "nameless": item("", enabled: false),
            "deep": item("Deep"),
        ]
        tree.submenus = ["more": "moreMenu", "nameless": "namelessMenu"]
        tree.items["moreMenu"] = ["deep"]
        tree.items["namelessMenu"] = ["deep"]
        guard let built = tree.build() else { return check(false, "a readable menu builds") }
        let titles = built.entries.map(\.title)
        check(
            titles == ["Open", "", "Disabled", "Checked", "More"], "titles in order, untitled non-separators skipped")
        check(built.entries[1].isSeparator, "a title-less, disabled item without a submenu is a separator")
        check(!built.entries[0].isSeparator && built.entries[0].isEnabled, "a plain item is enabled, not a separator")
        check(!built.entries[2].isEnabled, "a disabled item stays disabled")
        check(built.entries[3].isChecked && !built.entries[0].isChecked, "a mark makes an item checked")
        check(built.entries[4].children.map(\.title) == ["Deep"], "a submenu is copied")
        check(built.entries[4].isEnabled, "an item with a submenu stays enabled")
        let deep = built.entries[4].children[0]
        check(built.elements[deep.handle] == "deep", "a handle points at the entry's own element")
        check(built.elements[built.entries[0].handle] == "open", "…at every level")
        check(!built.truncated, "nothing left out")
    }

    do {
        // menu → l0 → l1 → l2 → l3 → l4: only four levels are kept.
        var tree = Tree()
        tree.items["menu"] = ["l0"]
        for level in 0..<5 {
            tree.info["l\(level)"] = item("Level \(level)")
            tree.submenus["l\(level)"] = "m\(level)"
            tree.items["m\(level)"] = ["l\(level + 1)"]
        }
        tree.info["l5"] = item("Level 5")
        guard let built = tree.build() else { return check(false, "a deep menu builds") }
        var depth = 0
        var level = built.entries
        var last: MenuCopyEntry?
        while let first = level.first {
            depth += 1
            last = first
            level = first.children
        }
        check(depth == 4, "submenus are copied four levels deep")
        check(built.truncated, "a deeper submenu is reported as left out")
        check(last?.isEnabled == false, "an item whose submenu was left out can't be chosen")
    }

    do {
        var tree = Tree()
        tree.items["menu"] = (0..<400).map { "i\($0)" }
        for index in 0..<400 { tree.info["i\(index)"] = item("Item \(index)") }
        guard let built = tree.build() else { return check(false, "a long menu builds") }
        check(built.entries.count == 300 && built.elements.count == 300, "at most 300 entries are kept")
        check(built.truncated, "the rest is reported as left out")
    }

    do {
        let tree = Tree()
        check(tree.build("empty")?.entries.isEmpty == true, "an empty menu builds to no entries")
        check(tree.build(isExpired: { true }) == nil, "finding the menu can use up the read budget")

        var expired = false
        let partial = MenuCopy.build(
            menu: "menu", items: { _ in ["a", "b"] }, info: { item($0) },
            submenu: { entry in
                expired = entry == "b"
                return nil
            }, isExpired: { expired })
        check(partial == nil, "a timeout in the last submenu discards the whole menu")

        expired = false
        let empty = MenuCopy.build(
            menu: "menu",
            items: { _ in
                expired = true
                return []
            }, info: { item($0) }, submenu: { _ in nil }, isExpired: { expired })
        check(empty == nil, "an expired read with no children is a timeout, not an empty menu")
    }

    section("MenuCopy.isOffered")
    check(MenuCopy.isOffered(isPaused: false, isHidden: true), "a hidden icon gets the copy")
    check(!MenuCopy.isOffered(isPaused: false, isHidden: false), "a visible icon opens its own menu")
    check(!MenuCopy.isOffered(isPaused: true, isHidden: true), "not while every icon shows")
}
