import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private let controller = CubbyController()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opened straight from Downloads: CapyBar can hide nothing from there, so it
        // moves itself into Applications and starts again from there, no questions asked.
        var moveFailure: String?
        if AppMover.isDownloadedCopy(bundleID: controller.ownID) {
            guard let failure = AppMover.moveAndRelaunch(bundleID: controller.ownID) else {
                NSApp.terminate(nil)
                return
            }
            moveFailure = failure.message
        }
        statusItem = StatusItemController(controller: controller)
        controller.start()
        if let moveFailure { controller.reportMoveFailure(moveFailure) }
        // Off unless the user turned on automatic checks. Not right at launch, so a
        // login-time start does not race the network coming up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { Updater.shared.checkIfDue() }
        // Show where CapyBar lives and what to do first. A moment later, so the status
        // item has its place in the menu bar to anchor the panel to.
        if controller.isFirstRun {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.statusItem?.showPanel()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        statusItem?.finishPanelActivation()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The assertion would die with the process anyway; releasing it explicitly
        // gives every icon back without waiting for MenuBarAgent to notice.
        controller.stop()
    }

    private func showSettings() {
        statusItem?.showPanel(withSettings: true)
    }
}
