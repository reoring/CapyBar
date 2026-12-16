import AppKit

// NSApplication holds its delegate weakly; a top-level constant keeps it alive for the
// whole run. (A local inside a closure may be released right after its last use.)
let appDelegate = AppDelegate()
NSApplication.shared.delegate = appDelegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.mainMenu = editMenu()
NSApplication.shared.run()

/// Never shown, since CapyBar has no menu bar of its own, but its key equivalents are how
/// ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z reach the panel's search field, as in any text field.
@MainActor
private func editMenu() -> NSMenu {
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let main = NSMenu()
    // The first item is the app's own menu; Edit comes after it.
    main.addItem(withTitle: "CapyBar", action: nil, keyEquivalent: "").submenu = NSMenu(title: "CapyBar")
    main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    return main
}
