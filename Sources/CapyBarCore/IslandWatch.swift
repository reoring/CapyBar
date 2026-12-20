import AppKit
import MenuBarPrivate

@MainActor
package protocol IslandSource: AnyObject {
    var hasIsland: Bool { get }
    func observeStarts(_ started: @escaping @MainActor @Sendable () -> Void)
    func observeActivity(changed: @escaping @MainActor () -> Void) -> IslandSnapshot
    func stopObservingItems()
    func stop()
}

/// An assertion hides even the AX elements. A creation signal opens the bar
/// first; only the activities that macOS actually draws keep it open.
@MainActor
public final class IslandWatch {
    private let source: any IslandSource
    private let scheduler: any OneShotScheduler
    private let onChange: @MainActor (Bool) -> Void
    private var pending: ScheduledAction?
    private var listening = false
    private var waiting = false
    private var generation = 0
    private var screenObserver: NSObjectProtocol?

    public convenience init(onChange: @escaping @MainActor (Bool) -> Void) {
        self.init(source: SystemIsland(), scheduler: TaskScheduler(), onChange: onChange)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayChanged() }
        }
    }

    package init(
        source: any IslandSource, scheduler: any OneShotScheduler, onChange: @escaping @MainActor (Bool) -> Void
    ) {
        self.source = source
        self.scheduler = scheduler
        self.onChange = onChange
    }

    isolated deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    /// Subscribe before the initial check. A freshly drawn secondary activity
    /// can take over a second to acquire its AXLiveActivity subrole.
    public func start() -> Bool {
        listening = source.hasIsland
        guard listening else { return false }
        let session = generation
        source.observeStarts { [weak self] in
            guard let self, session == generation else { return }
            let opening = !waiting
            waitForLayout()
            if opening { onChange(true) }
        }
        waitForLayout()
        return true
    }

    private func waitForLayout() {
        waiting = true
        pending?.cancel()
        check(after: .milliseconds(1500))
    }

    /// Don't let an AX event during the opening animation shorten the grace
    /// period. Later removals and replacements are coalesced into one read.
    public func refresh() {
        guard waiting, pending == nil else { return }
        check(after: .milliseconds(350))
    }

    private func check(after delay: Duration, allowRetry: Bool = true) {
        pending = scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            pending = nil
            let snapshot = source.observeActivity { [weak self] in self?.refresh() }
            if snapshot.awaitingRole && allowRetry {
                // The secondary pill already has a frame but can still be
                // missing its role after the first layout. Never poll it.
                check(after: .seconds(2), allowRetry: false)
            } else if !snapshot.visible {
                skip()
                onChange(false)
            }
        }
    }

    /// Hide Again skips this presentation, not the next activity.
    public func skip() {
        waiting = false
        pending?.cancel()
        pending = nil
        source.stopObservingItems()
    }

    package func displayChanged() {
        if listening != source.hasIsland {
            resync()
        } else {
            refresh()
        }
    }

    /// A new MenuBarAgent needs a new PID filter. Wake can also replace the
    /// stream or restore an activity whose creation happened while asleep.
    public func resync() {
        let wasWaiting = waiting
        stop()
        if start() != wasWaiting { onChange(waiting) }
    }

    public func stop() {
        generation += 1
        listening = false
        skip()
        source.stop()
    }
}

package struct IslandSnapshot {
    package private(set) var visible = false
    package private(set) var awaitingRole = false

    package init() {}

    /// Returns whether this element needs AX observation. A partially drawn
    /// activity must be observed too: its removal can race the delayed read.
    @discardableResult
    package mutating func include(
        _ frame: CGRect, in area: IslandArea, subrole: String?, label: String?, protectionName: String?
    ) -> Bool {
        guard !frame.isEmpty, frame.intersects(area.bar) else { return false }
        let pending = subrole?.isEmpty != false || (subrole == "AXLiveActivity" && label == nil)
        if pending { awaitingRole = true }
        if area.shouldWait(for: frame, subrole: subrole, label: label, protectionName: protectionName) {
            visible = true
            return true
        }
        return pending
    }
}

/// The camera gap and its menu bar strip, in Accessibility coordinates.
package struct IslandArea {
    package let gap: CGRect
    package let bar: CGRect

    package init(gap: CGRect, bar: CGRect) {
        self.gap = gap
        self.bar = bar
    }

    /// MenuBarAgent owns every item. Only exclude the system's persistent
    /// permission indicator, never a whole Island containing that indicator.
    package func shouldWait(for frame: CGRect, subrole: String?, label: String?, protectionName: String?) -> Bool {
        guard !gap.isEmpty, frame.intersects(bar) else { return false }
        if subrole == "AXLiveActivity" {
            if let protectionName, !protectionName.isEmpty, label == protectionName { return false }
            // The second activity can sit beside the camera, not across it.
            if !frame.intersects(gap) { return true }
        }
        return frame.minX < gap.minX && frame.maxX > gap.maxX
    }
}

@MainActor
private final class SystemIsland: IslandSource {
    private var observer: AXObserver?
    private var starts: NSObject?
    private var changed: (@MainActor () -> Void)?

    isolated deinit { stop() }

    var hasIsland: Bool { Self.islandArea != nil }

    func observeStarts(_ started: @escaping @MainActor @Sendable () -> Void) {
        guard let pid = MenuBarAgentWatch.currentPID() else { return }
        starts = MenuBarPrivate.observeActivityStarts(pid: pid) {
            Task { @MainActor in started() }
        }
    }

    func stop() {
        starts = nil
        stopObservingItems()
    }

    func stopObservingItems() {
        if let observer { CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(observer)) }
        observer = nil
        changed = nil
    }

    func observeActivity(changed: @escaping @MainActor () -> Void) -> IslandSnapshot {
        stopObservingItems()
        var snapshot = IslandSnapshot()
        guard let area = Self.islandArea, let pid = MenuBarAgentWatch.currentPID() else { return snapshot }
        let app = MenuBarScanner.application(pid)
        let deadline = ContinuousClock.now + .milliseconds(250)
        let windows = MenuBarScanner.elementsAttribute(app, kAXChildrenAttribute, before: deadline)
        let hud = windows.first {
            MenuBarScanner.stringAttribute($0, kAXIdentifierAttribute, before: deadline) == "ax-center-hud-window"
        }
        guard let hud else { return snapshot }

        self.changed = changed
        // Watch the container before reading its items so a replacement isn't lost.
        AXObserverCreate(
            pid,
            { _, _, _, context in
                guard let context else { return }
                MainActor.assumeIsolated {
                    Unmanaged<SystemIsland>.fromOpaque(context).takeUnretainedValue().changed?()
                }
            }, &observer)
        if let observer {
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            listen(hud, kAXLayoutChangedNotification)
            listen(hud, kAXUIElementDestroyedNotification)
        }
        let protectionName = Self.protectionName
        for item in MenuBarScanner.elementsAttribute(hud, kAXChildrenAttribute, before: deadline) {
            guard MenuBarScanner.stringAttribute(item, kAXRoleAttribute, before: deadline) == kAXMenuBarItemRole,
                let frame = MenuBarScanner.frame(of: item)
            else { continue }
            let subrole = MenuBarScanner.stringAttribute(item, kAXSubroleAttribute, before: deadline)
            let label =
                subrole == "AXLiveActivity"
                ? MenuBarScanner.stringAttribute(item, kAXDescriptionAttribute, before: deadline) : nil
            guard snapshot.include(frame, in: area, subrole: subrole, label: label, protectionName: protectionName)
            else { continue }
            listen(item, kAXUIElementDestroyedNotification)
            listen(item, kAXTitleChangedNotification)
            listen(item, kAXValueChangedNotification)
            listen(item, kAXResizedNotification)
            listen(item, kAXMovedNotification)
        }
        return snapshot
    }

    private func listen(_ element: AXUIElement, _ notification: String) {
        guard let observer else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(observer, element, notification as CFString, context)
    }

    /// The item has no AXIdentifier. Its AXDescription is the localized Live
    /// Activity name from the system agent's InfoPlist, not the agent's app name.
    private static var protectionName: String? {
        let agents = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.accessibility.AXVisualSupportAgent")
        guard let url = agents.first?.bundleURL else { return nil }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "NSLiveActivityDisplayName") as? String
    }

    /// AppKit's horizontal coordinates match AX, but AX measures y down from
    /// the top of the primary screen, including on a secondary built-in display.
    private static var islandArea: IslandArea? {
        guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
        for screen in NSScreen.screens {
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { continue }
            // Exclude wide, fixed notches. The Island's idle camera gap is
            // 59 × 40 pt on the 14-inch PROLED; use proportions for scaling.
            let width = right.minX - left.maxX
            guard width > 0, width < 2 * left.height else { continue }
            let y = top - screen.frame.maxY
            return IslandArea(
                gap: CGRect(x: left.maxX, y: y, width: width, height: left.height),
                bar: CGRect(x: screen.frame.minX, y: y, width: screen.frame.width, height: left.height))
        }
        return nil
    }
}
