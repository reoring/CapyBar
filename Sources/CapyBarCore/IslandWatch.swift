import Foundation

/// The delay for a newly created item is not a delay on startup or wake.
package enum IslandTiming {
    package static let opening: Duration = .milliseconds(1500)
    package static let layoutChange: Duration = .milliseconds(350)
    package static let retry: Duration = .seconds(2)
    static let readBudget: Duration = .milliseconds(250)
}

package enum IslandConnection { case noDisplay, listening, unavailable }
package enum IslandSignal: Sendable { case started, disconnected, displayChanged }

@MainActor
package protocol IslandSource: AnyObject {
    func connect(_ signal: @escaping @MainActor @Sendable (IslandSignal) -> Void) -> IslandConnection
    /// Nil means the read failed, not that the Island is empty.
    func observeActivity(changed: @escaping @MainActor () -> Void) -> IslandSnapshot?
    func stopObservingItems()
    func stop()
}

/// An assertion hides even the AX elements. A creation signal opens the bar
/// first; only the activities that macOS actually draws keep it open.
@MainActor
public final class IslandWatch {
    public struct State: Equatable, Sendable {
        public fileprivate(set) var waiting = false
        public fileprivate(set) var startsUnavailable = false
        public fileprivate(set) var updatesUnavailable = false

        public init() {}
    }

    private let source: any IslandSource
    private let scheduler: any OneShotScheduler
    private let onChange: @MainActor (State) -> Void
    private var state = State()
    private var pending: ScheduledAction?
    private var generation = 0
    private var running = false

    public convenience init(onChange: @escaping @MainActor (State) -> Void) {
        self.init(source: SystemIsland(), scheduler: TaskScheduler(), onChange: onChange)
    }

    package init(
        source: any IslandSource, scheduler: any OneShotScheduler, onChange: @escaping @MainActor (State) -> Void
    ) {
        self.source = source
        self.scheduler = scheduler
        self.onChange = onChange
    }

    /// Subscribe before reading so an activity starting during the read isn't missed.
    /// The caller applies the initial state; callbacks report subsequent changes only.
    public func start() -> State {
        guard !running else { return state }
        running = true
        connect()
        return state
    }

    private func connect() {
        let session = generation
        let connection = source.connect { [weak self] signal in
            guard let self, session == generation else { return }
            receive(signal)
        }
        guard connection != .noDisplay else {
            state = State()
            return
        }
        state.startsUnavailable = connection == .unavailable
        inspect(allowRetry: true)
    }

    private func receive(_ signal: IslandSignal) {
        let previous = state
        switch signal {
        case .started:
            guard !state.startsUnavailable else { return }
            state.waiting = true
            pending?.cancel()
            schedule(after: IslandTiming.opening)
        case .disconnected:
            // AX can still follow the activity already on screen.
            state.startsUnavailable = true
        case .displayChanged:
            resync()
            return
        }
        if state != previous { onChange(state) }
    }

    /// A panel opening or layout change can recover a failed read. Neither
    /// should shorten the grace period of an activity that's still appearing.
    public func refresh() {
        guard state.waiting || state.updatesUnavailable, pending == nil else { return }
        schedule(after: IslandTiming.layoutChange)
    }

    private func schedule(after delay: Duration, allowRetry: Bool = true) {
        pending = scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            pending = nil
            let previous = state
            inspect(allowRetry: allowRetry)
            if state != previous { onChange(state) }
        }
    }

    private func inspect(allowRetry: Bool) {
        let session = generation
        let snapshot = source.observeActivity { [weak self] in
            guard let self, session == generation else { return }
            refresh()
        }
        // Keep the last known decision during an AX outage. In particular, a
        // failed refresh must not hide a live activity or unhide an idle bar.
        if let snapshot {
            state.waiting = snapshot.visible || (allowRetry && snapshot.awaitingRole)
            if !state.waiting { source.stopObservingItems() }
        }
        let unavailable = snapshot == nil || (state.waiting && snapshot?.observed == false)
        if allowRetry && (unavailable || snapshot?.awaitingRole == true) {
            schedule(after: IslandTiming.retry, allowRetry: false)
        } else {
            state.updatesUnavailable = unavailable
        }
    }

    /// Hide Again skips this presentation, not the next activity.
    public func skip() -> State {
        pending?.cancel()
        pending = nil
        source.stopObservingItems()
        state.waiting = false
        state.updatesUnavailable = false
        return state
    }

    /// Rebind the PID filter after a restart, wake or change of display.
    public func resync() {
        guard running else { return }
        let previous = state
        disconnect()
        connect()
        if state != previous { onChange(state) }
    }

    public func stop() {
        running = false
        disconnect()
        state = State()
    }

    private func disconnect() {
        // Releasing a live log stream itself fires the invalidation callback.
        generation += 1
        pending?.cancel()
        pending = nil
        source.stop()
    }
}
