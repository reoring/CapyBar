import AppKit
import CapyBarCore
import SwiftUI
import os

private let logger = Log.logger("panel")

@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {

    /// A click on our icon while the popover is open first closes it (transient
    /// behaviour, on mouse-down) and then reaches our action on mouse-up; clicks this
    /// soon after a close are ignored so the panel does not reopen at once.
    static let reopenGuard: TimeInterval = 0.3

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let controller: CubbyController
    private var lastClose = Date.distantPast
    private var outsideClicks: OutsideClickWatcher?
    private var icon: CapybaraIconAnimator?
    /// The app that was in front when the panel opened gets the keyboard back on close.
    private var previousApp: NSRunningApplication?
    private var awaitingActivation = false
    /// Watches key-downs while the panel is open (see `panelKey`).
    private var keyMonitor: Any?
    private let searchField = SearchTextField()
    /// Where each icon sits in the panel, by entry ID, so a menu copy opens at its icon.
    private var cellFrames: [String: CGRect] = [:]

    init(controller: CubbyController) {
        self.controller = controller
        super.init()

        statusItem.autosaveName = "CapyBar"
        if let button = statusItem.button {
            icon = CapybaraIconAnimator(button: button)
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let panel = NSHostingController(
            rootView: PanelView(
                controller: controller,
                open: { [weak self] entry, secondary in self?.openEntry(entry, secondary: secondary) },
                openVPN: { [weak self] in self?.openVPN() },
                openCapture: { [weak self] in self?.openCapture() },
                cellMoved: { [weak self] id, frame in self?.cellFrames[id] = frame },
                searchField: searchField))
        // Without this NSPopover lays itself out for its default 320×320 content and keeps
        // the bottom edge when SwiftUI shrinks it, so the panel hangs far below the icon.
        panel.sizingOptions = [.preferredContentSize]
        popover.contentViewController = panel
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self

        // While the user adds CapyBar in System Settings, the steps stay on screen: a
        // transient popover would close the moment System Settings comes to the front.
        controller.onAddingAccessChange = { [weak self] isAdding in
            self?.popover.behavior = isAdding ? .applicationDefined : .transient
        }
        controller.onTrustGranted = { [weak self] in
            guard let self else { return }
            // An open panel now shows its notes instead of the request: they are seen.
            if popover.isShown { controller.panelOpened(fromKeyboard: false) }
            showPanel(withSettings: true)
        }
        HotkeyCenter.shared.onPress = { [weak self] in self?.hotkeyPressed() }
        controller.takeKeyboard = { [weak self] in self?.takeKeyboard() }
        controller.showPanel = { [weak self] in self?.showReason() }
        controller.showMenuCopy = { [weak self] entries, request, choose in
            self?.showMenuCopy(entries, request: request, choose: choose)
        }
        controller.closePanel = { [weak self] in
            guard let self, popover.isShown else { return }
            closeThen {}
        }
        controller.onHotkeyChange = { [weak self] in self?.updateToolTip() }
        controller.onVPNChange = { [weak self] in self?.statusChanged() }
        controller.onCaptureChange = { [weak self] in self?.statusChanged() }
        statusChanged()
        connectSearchField()

        outsideClicks = OutsideClickWatcher(
            insideFrames: { [weak self] in
                guard let self else { return [] }
                // Our own windows too: an alert or sheet may reach past the panel.
                return [popover.contentViewController?.view.window?.frame, statusItem.button?.window?.frame]
                    .compactMap { $0 } + NSApp.windows.filter(\.isVisible).map(\.frame)
            },
            onOutsideClick: { [weak self] in
                guard let self else { return }
                // Clicks in System Settings are the steps being followed: keep watching.
                if controller.isAddingAccess {
                    outsideClicks?.start()
                } else {
                    popover.performClose(nil)
                }
            }
        )
    }

    func popoverWillShow(_ notification: Notification) {
        // The panel may stay in the background, especially when it reopens after an error.
        popover.contentViewController?.view.window?.allowsToolTipsWhenApplicationIsInactive = true
        icon?.face(true)
        startKeyMonitor()
    }

    func popoverWillClose(_ notification: Notification) {
        awaitingActivation = false
        icon?.face(false)
    }

    func popoverDidClose(_ notification: Notification) {
        outsideClicks?.stop()
        stopKeyMonitor()
        searchField.stopEditing()
        lastClose = Date()
        controller.showsSettings = false
        controller.panelClosed()
        controller.isRecordingHotkey = false
        giveKeyboardBack()
    }

    /// Hands the keyboard back to the app that had it before the panel opened, unless
    /// the user has moved to another app meanwhile (clicking it or ⌘Tab is what closed
    /// the panel then): that app keeps it.
    private func giveKeyboardBack() {
        defer { previousApp = nil }
        guard NSApp.isActive, let previousApp, !previousApp.isTerminated else { return }
        previousApp.activate()
    }

    /// The shortcut toggles the panel. Opening it takes the keyboard, so the search
    /// field can be typed into at once; closing gives the keyboard back.
    private func hotkeyPressed() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        showPanel(fromKeyboard: true)
    }

    // MARK: - Keyboard

    /// The panel's keys go through an AppKit monitor rather than SwiftUI focus, which a
    /// popover does not reliably give: every key-down CapyBar receives while the panel
    /// is open is checked here first.
    private func startKeyMonitor() {
        stopKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return panelKey(event) ? nil : event
        }
    }

    private func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Returns true when the panel used the key; false lets it go on to the search field.
    private func panelKey(_ event: NSEvent) -> Bool {
        // The shortcut recorder in settings has its own monitor; alerts get their keys.
        guard popover.isShown, !controller.isRecordingHotkey,
            event.window == nil || event.window === popover.contentViewController?.view.window
        else { return false }
        // An input method in the middle of something gets every key: Return, Space and the
        // arrows choose among its candidates. What it leaves alone comes back (`fieldCommand`).
        if searchField.isComposing { return typeInField() }
        let route = PanelKeyRoute(
            keyCode: event.keyCode, characters: event.characters ?? "",
            modifiers: KeyCombo.Modifiers(event.modifierFlags))
        if controller.acceptsTyping, controller.navigator.sendsToField(route) {
            searchField.takeFocus()
            return typeInField()
        }
        return perform(controller.handlePanelKey(route, isRepeat: event.isARepeat))
    }

    /// Lets the key go on to the search field, and reads the field once it is done with it.
    private func typeInField() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.searchField.report() }
        return false
    }

    /// The search field reports what it holds; keys it leaves alone come back to the panel.
    private func connectSearchField() {
        searchField.onEdit = { [weak self] text, isComposing in
            self?.controller.editSearch(text, isComposing: isComposing)
        }
        searchField.onCommand = { [weak self] selector in self?.fieldCommand(selector) ?? false }
        controller.discardComposition = { [weak self] in self?.searchField.discardComposition() }
    }

    /// A key an input method left alone (an arrow, Return, Escape once it is done), as the
    /// command the field was asked for. True when the panel took it.
    private func fieldCommand(_ selector: Selector) -> Bool {
        let keys: [Selector: PanelNavigator.Key] = [
            #selector(NSResponder.moveUp(_:)): .up,
            #selector(NSResponder.moveDown(_:)): .down,
            #selector(NSResponder.moveLeft(_:)): .left,
            #selector(NSResponder.moveRight(_:)): .right,
            #selector(NSResponder.insertNewline(_:)): .returnKey,
            #selector(NSResponder.insertTab(_:)): .tab,
            #selector(NSResponder.insertBacktab(_:)): .backTab,
            #selector(NSResponder.cancelOperation(_:)): .escape,
        ]
        guard let key = keys[selector] else { return false }
        return perform(controller.handlePanelKey(.key(key)))
    }

    /// Does what a key asked the panel for. Returns true when the panel used the key.
    private func perform(_ effect: PanelNavigator.Effect) -> Bool {
        switch effect {
        case .ignored:
            return false
        case .handled:
            return true
        case .open(let index):
            if controller.panelEntries.indices.contains(index) {
                openEntry(controller.panelEntries[index], secondary: false)
            }
            return true
        case .activate(.vpn):
            openVPN()
            return true
        case .activate(.capture):
            openCapture()
            return true
        case .activate(.update):
            Updater.shared.openDownloadPage()
            return true
        case .activate, .moveRow:
            return true
        case .close:
            popover.performClose(nil)
            return true
        }
    }

    /// Hovering the capybara reminds of the shortcut, and says what the shield and the
    /// dot stand for while they show.
    private func updateToolTip() {
        let title = controller.hotkey.map { "CapyBar (\($0.displayString))" } ?? "CapyBar"
        statusItem.button?.toolTip = ([title] + statusLines).joined(separator: "\n")
    }

    private var statusLines: [String] {
        var lines: [String] = []
        if let vpn = controller.vpn, vpn.isConnected { lines.append("\(vpn.name) connected") }
        if let line = controller.capture.statusLine { lines.append(line) }
        return lines
    }

    /// The shield while a VPN is connected, the dot while the microphone or camera is in use.
    private func statusChanged() {
        icon?.shield = controller.vpn?.isConnected == true
        icon?.dot = controller.capture.dot
        let lines = statusLines
        statusItem.button?.setAccessibilityValue(lines.isEmpty ? nil : lines.joined(separator: ", "))
        updateToolTip()
    }

    /// Opens an entry; `secondary` for a right click (see `CubbyController.open`). The
    /// controller closes the panel, unless the menu copy opens over it.
    private func openEntry(_ entry: CubbyController.PanelEntry, secondary: Bool) {
        // A second click while a copy is coming: the panel stays as it is.
        guard controller.acceptsOpen else { return }
        controller.open(entry, secondary: secondary)
    }

    /// The VPN row in the panel: like an icon, it closes the panel and opens the menu.
    private func openVPN() {
        guard controller.acceptsOpen else { return }
        closeThen { controller.openVPNApp() }
    }

    /// The camera and microphone row: closes the panel first, so its closing can't
    /// count as a click outside the menu that opens.
    private func openCapture() {
        guard controller.acceptsOpen else { return }
        closeThen { controller.openCaptureControls() }
    }

    /// Closes the panel, then acts. The panel is marked closed before the action: AppKit
    /// may report the close after the action has already posted why it failed, and that
    /// reason must wait for the panel, not vanish.
    private func closeThen(_ action: () -> Void) {
        popover.performClose(nil)
        controller.panelClosed()
        action()
    }

    private var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    /// A status-item popover can take the keyboard while another app stays in front.
    /// Request activation before showing it, while AppKit still sees us as inactive.
    private func requestActivation() {
        guard !isFrontmost else { return }
        awaitingActivation = true
        NSApp.activate()
    }

    /// Shows the panel under the capybara and starts watching for clicks outside it.
    private func present(fromKeyboard: Bool, under button: NSStatusBarButton, activate: Bool) {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        if activate { requestActivation() }
        controller.panelOpened(fromKeyboard: fromKeyboard)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        outsideClicks?.start()
        if activate { focusPanel() }
    }

    /// Recording a shortcut also needs the keyboard in a panel shown after an error.
    private func takeKeyboard() {
        requestActivation()
        focusPanel()
    }

    private func focusPanel() {
        popover.contentViewController?.view.window?.makeKey()
        searchField.takeFocus()
    }

    /// Activation can finish after the first makeKey(). Retry once for this opening
    /// only, leaving an alert or a menu that opened in the meantime alone.
    func finishPanelActivation() {
        guard awaitingActivation else { return }
        awaitingActivation = false
        guard popover.isShown, let window = popover.contentViewController?.view.window,
            window.isVisible, !window.isKeyWindow, window.attachedSheet == nil,
            NSApp.modalWindow == nil, controller.menuCopySession == nil
        else { return }
        window.makeKey()
    }

    /// Opens the panel, on the app list when asked to or when nothing is hidden yet. It
    /// takes the keyboard, so typing searches however it was opened; from the shortcut
    /// the first icon is also selected.
    func showPanel(withSettings: Bool = false, fromKeyboard: Bool = false) {
        controller.refreshItems()
        Updater.shared.checkIfDue()
        if withSettings || controller.wantsSettingsOnOpen { controller.showsSettings = true }
        guard !popover.isShown, let button = statusItem.button else { return }
        present(fromKeyboard: fromKeyboard, under: button, activate: true)
    }

    /// Brings the panel back to say why a click on an icon failed. It leaves the keyboard
    /// with whatever app the user is in by now, and a click anywhere else closes it. One
    /// turn of the run loop later, so the close that the click caused has fully ended;
    /// if the panel is open again by then, the reason is already on screen.
    private func showReason() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !popover.isShown, let button = statusItem.button else { return }
            present(fromKeyboard: false, under: button, activate: false)
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        // On macOS 27 a status item click can arrive without a current event; treat it as
        // a left click.
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isRightClick {
            showMenu(from: sender)
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard Date().timeIntervalSince(lastClose) > Self.reopenGuard else { return }
        showPanel()
    }

    private func showMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        // The shortcut shows at the right of this item, grey, like every menu shortcut:
        // the quiet place where Mac users look for one.
        if !controller.isPaused, !controller.panelEntries.isEmpty || controller.hotkey != nil {
            let search = menu.addItem(
                withTitle: "Search Hidden Icons", action: #selector(searchChosen), keyEquivalent: "")
            search.target = self
            if let hotkey = controller.hotkey {
                search.keyEquivalent = hotkey.menuKeyEquivalent
                search.keyEquivalentModifierMask = hotkey.modifierFlags
            }
            menu.addItem(.separator())
        }
        if controller.isPaused {
            menu.addItem(withTitle: "Hide Icons Again", action: #selector(resume), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: "Show All Icons", action: #selector(pause), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Settings…", action: #selector(settingsChosen), keyEquivalent: ",").target = self
        let updater = Updater.shared
        if let update = updater.available {
            menu.addItem(
                withTitle: "Download CapyBar \(update.version)", action: #selector(downloadUpdate), keyEquivalent: ""
            ).target = self
        } else {
            let item = menu.addItem(
                withTitle: updater.isChecking ? "Checking for Updates…" : "Check for Updates…",
                action: #selector(checkForUpdates), keyEquivalent: "")
            item.target = self
            item.isEnabled = !updater.isChecking
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Uninstall CapyBar…", action: #selector(uninstallChosen), keyEquivalent: "")
            .target = self
        // Apart from Quit, so a slip from the frequent item never lands on the rare one.
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit CapyBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // Let the system place the menu under the status item. A manual popUp(at:) from
        // the button's bounds lands inside the menu bar (the button is shorter than the
        // bar), so AppKit clips the first item behind a scroll arrow.
        // performClick tracks the menu synchronously; detach it afterwards so a left
        // click opens the panel again.
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    // Tracking blocks until dismissal. Let other main-queue work run meanwhile.
    private func nextTurn(_ action: @escaping @MainActor () -> Void) {
        RunLoop.main.perform { MainActor.assumeIsolated { action() } }
    }

    private func showMenuCopy(
        _ entries: [MenuCopyEntry], request: UUID, choose: @escaping @MainActor (Int) -> Void
    ) {
        nextTurn { [self] in
            guard let session = controller.menuCopySession, session.request == request else { return }
            let menu = menuCopy(entries, choose: choose)
            let interrupted = popUp(menu, at: session.itemID)
            guard interrupted, session.fromPanel else { return controller.menuCopyClosed(request) }

            // Give AppKit a turn to finish the switch, then try the same menu once.
            nextTurn { [self] in
                guard controller.menuCopySession?.request == request else { return }
                defer { controller.menuCopyClosed(request) }
                guard
                    MenuCopy.canRetry(
                        panelShown: popover.isShown, isFrontmost: isFrontmost, buttons: NSEvent.pressedMouseButtons)
                else { return }
                logger.info("Showing the menu again after activation interrupted tracking")
                _ = popUp(menu, at: session.itemID)
            }
        }
    }

    /// True if a switch to CapyBar may have cut menu tracking short.
    private func popUp(_ menu: NSMenu, at itemID: String) -> Bool {
        guard popover.isShown, let view = popover.contentViewController?.view else {
            guard let button = statusItem.button else { return false }
            statusItem.menu = menu
            button.performClick(nil)
            statusItem.menu = nil
            return false
        }
        // Clicks in the copy, or the one that dismisses it, belong to the copy, not the panel.
        outsideClicks?.stop()
        // Frames are from SwiftUI, top-left origin; the menu's top-left goes at the cell's bottom-left.
        // No known cell (filtered out or moved during the read): drop in near the panel's top.
        let at = cellFrames[itemID].map { CGPoint(x: $0.minX, y: $0.maxY) } ?? CGPoint(x: view.bounds.midX, y: 40)
        let y = view.isFlipped ? at.y : view.bounds.height - at.y
        let wasFrontmost = isFrontmost
        let start = ProcessInfo.processInfo.systemUptime
        let selected = menu.popUp(positioning: nil, at: NSPoint(x: at.x, y: y), in: view)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        guard popover.isShown else { return false }
        outsideClicks?.start()
        return MenuCopy.mayHaveLostTracking(
            wasFrontmost: wasFrontmost, selected: selected, elapsed: elapsed,
            event: NSApp.currentEvent.flatMap { $0.timestamp >= start ? $0.type : nil })
    }

    private func menuCopy(_ entries: [MenuCopyEntry], choose: @escaping @MainActor (Int) -> Void) -> NSMenu {
        let menu = NSMenu()
        // The app decides what is enabled, not CapyBar's responder chain.
        menu.autoenablesItems = false
        for entry in entries {
            if entry.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let item = menu.addItem(withTitle: entry.title, action: nil, keyEquivalent: "")
            item.isEnabled = entry.isEnabled
            item.state = entry.isChecked ? .on : .off
            if entry.children.isEmpty {
                item.target = self
                item.action = #selector(copyChosen(_:))
                item.tag = entry.handle
                item.representedObject = choose
            } else {
                item.submenu = menuCopy(entry.children, choose: choose)
            }
        }
        return menu
    }

    @objc private func copyChosen(_ sender: NSMenuItem) {
        let choose = sender.representedObject as? @MainActor (Int) -> Void
        closeThen { choose?(sender.tag) }
    }

    @objc private func pause() { controller.isPaused = true }
    @objc private func resume() { controller.isPaused = false }
    @objc private func settingsChosen() { showPanel(withSettings: true) }
    /// Like the shortcut: the panel opens with the keyboard, ready for typing.
    @objc private func searchChosen() {
        // The menu is still closing; open once it is gone so the panel can take the keyboard.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            showPanel(fromKeyboard: true)
            // A panel that was already open skips `panelOpened`; this shows its field too.
            _ = controller.handlePanelKey(.openSearch)
        }
    }
    @objc private func checkForUpdates() { Updater.shared.checkNow() }
    @objc private func downloadUpdate() { Updater.shared.openDownloadPage() }

    @objc private func uninstallChosen() {
        // An accessory app's alert would open behind the frontmost app.
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Uninstall CapyBar?"
        alert.informativeText = "All icons come back to the menu bar. CapyBar and its settings move to the Trash."
        // No default button, so Return can't trash the app by accident; Esc still cancels.
        let trash = alert.addButton(withTitle: "Move to Trash")
        trash.hasDestructiveAction = true
        trash.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            // On success CapyBar has already quit.
            guard let failure = await controller.uninstall() else { return }
            NSApp.activate()
            let error = NSAlert()
            error.alertStyle = .critical
            error.messageText = failure
            error.runModal()
        }
    }
}
