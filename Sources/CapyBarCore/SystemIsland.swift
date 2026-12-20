import AppKit
import MenuBarPrivate
import os

private let logger = Log.logger("island")

/// The system bindings for one IslandWatch. A display change can add the
/// built-in screen even when there was no Island to observe at launch.
@MainActor
final class SystemIsland: IslandSource {
    private var area: IslandArea?
    private var screenObserver: NSObjectProtocol?
    private var starts: NSObject?
    private var observer: AXObserver?
    private var changed: (@MainActor () -> Void)?

    isolated deinit { stop() }

    func connect(_ signal: @escaping @MainActor @Sendable (IslandSignal) -> Void) -> IslandConnection {
        area = IslandArea.current
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.area != IslandArea.current else { return }
                signal(.displayChanged)
            }
        }
        guard area != nil else { return .noDisplay }
        guard let pid = MenuBarAgentWatch.currentPID() else { return .unavailable }
        starts = MenuBarPrivate.observeActivityStarts(
            pid: pid,
            handler: { Task { @MainActor in signal(.started) } },
            invalidated: { Task { @MainActor in signal(.disconnected) } })
        return starts == nil ? .unavailable : .listening
    }

    func stop() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        starts = nil
        area = nil
        stopObservingItems()
    }

    func stopObservingItems() {
        if let observer { CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(observer)) }
        observer = nil
        changed = nil
    }

    func observeActivity(changed: @escaping @MainActor () -> Void) -> IslandSnapshot? {
        stopObservingItems()
        guard let area, let pid = MenuBarAgentWatch.currentPID() else { return nil }
        let app = MenuBarScanner.application(pid)
        let deadline = ContinuousClock.now + IslandTiming.readBudget
        let windows = MenuBarScanner.elementsAttribute(app, kAXChildrenAttribute, before: deadline)
        let hud = windows.first {
            MenuBarScanner.stringAttribute($0, kAXIdentifierAttribute, before: deadline) == "ax-center-hud-window"
        }
        guard let hud else { return nil }

        // Watch the container before reading its children so a replacement
        // between the read and registering the item isn't lost.
        var snapshot = IslandSnapshot()
        snapshot.observed = observeHUD(hud, pid: pid, changed: changed)
        guard let items = MenuBarScanner.readElements(hud, kAXChildrenAttribute, before: deadline) else { return nil }
        if items.isEmpty { return snapshot }
        let protectionName = Self.protectionName
        for item in items {
            guard let role = MenuBarScanner.stringAttribute(item, kAXRoleAttribute, before: deadline) else {
                return nil
            }
            guard role == kAXMenuBarItemRole else { continue }
            guard let frame = MenuBarScanner.frame(of: item, before: deadline) else { return nil }
            let subrole = MenuBarScanner.stringAttribute(item, kAXSubroleAttribute, before: deadline)
            let label =
                subrole == "AXLiveActivity"
                ? MenuBarScanner.stringAttribute(item, kAXDescriptionAttribute, before: deadline) : nil
            guard snapshot.include(frame, in: area, subrole: subrole, label: label, protectionName: protectionName)
            else { continue }
            if !listen(item, kAXUIElementDestroyedNotification) { snapshot.observed = false }
            // Some items do not support all of these. Layout and destruction
            // remain the primary signals; keep any optional ones that worked.
            for note in Self.itemChanges { _ = listen(item, note) }
        }
        return snapshot
    }

    private static let itemChanges = [
        kAXTitleChangedNotification, kAXValueChangedNotification, kAXResizedNotification, kAXMovedNotification,
    ]

    private func observeHUD(_ hud: AXUIElement, pid: pid_t, changed: @escaping @MainActor () -> Void) -> Bool {
        let result = AXObserverCreate(
            pid,
            { _, _, _, context in
                guard let context else { return }
                MainActor.assumeIsolated {
                    Unmanaged<SystemIsland>.fromOpaque(context).takeUnretainedValue().changed?()
                }
            }, &observer)
        guard result == .success, let observer else {
            logger.error("Could not observe Dynamic Island: AX error \(result.rawValue, privacy: .public)")
            return false
        }
        self.changed = changed
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        let layout = listen(hud, kAXLayoutChangedNotification)
        let destroyed = listen(hud, kAXUIElementDestroyedNotification)
        return layout && destroyed
    }

    private func listen(_ element: AXUIElement, _ notification: String) -> Bool {
        guard let observer else { return false }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let result = AXObserverAddNotification(observer, element, notification as CFString, context)
        guard result == .success || result == .notificationAlreadyRegistered else {
            logger.info(
                "Island: \(notification, privacy: .public) unavailable, AX error \(result.rawValue, privacy: .public)"
            )
            return false
        }
        return true
    }

    /// The item has no AXIdentifier. Its AXDescription is the localized Live
    /// Activity name from the system agent's InfoPlist, not the agent's app name.
    private static var protectionName: String? {
        let agents = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.accessibility.AXVisualSupportAgent")
        guard let url = agents.first?.bundleURL else { return nil }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "NSLiveActivityDisplayName") as? String
    }
}
