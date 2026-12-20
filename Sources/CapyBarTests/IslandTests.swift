import CapyBarCore
import Foundation

// Points measured on a 14-inch PROLED display. The side item can have a
// frame well before it has a role or a name.
private let display = CGRect(x: 0, y: 0, width: 1512, height: 993)
private let hud = CGRect(x: 726.5, y: 953, width: 59, height: 32)
private let compact = CGRect(x: 696.5, y: 6, width: 119.5, height: 34)
private let side = CGRect(x: 797, y: 6, width: 34, height: 34)
private let area = IslandArea(display: display, primaryTop: display.maxY, topInset: 40, centerHUD: hud)!
private let indicator = "System & App Protection Override"

@MainActor
private final class FakeIsland: IslandSource {
    var connection = IslandConnection.listening
    var signal: (@MainActor @Sendable (IslandSignal) -> Void)?
    var changed: (@MainActor () -> Void)?
    var items: [(CGRect, String)] = []
    var drawing: CGRect?
    var readable = true
    var observed = true

    func connect(_ signal: @escaping @MainActor @Sendable (IslandSignal) -> Void) -> IslandConnection {
        self.signal = signal
        return connection
    }

    func observeActivity(changed: @escaping @MainActor () -> Void) -> IslandSnapshot? {
        guard readable else { return nil }
        var snapshot = IslandSnapshot()
        snapshot.observed = observed
        for (frame, label) in items {
            snapshot.include(frame, in: area, subrole: "AXLiveActivity", label: label, protectionName: indicator)
        }
        if let drawing {
            snapshot.include(drawing, in: area, subrole: nil, label: nil, protectionName: indicator)
        }
        self.changed = observed ? changed : nil
        return snapshot
    }

    func stopObservingItems() { changed = nil }

    func stop() {
        signal = nil
        stopObservingItems()
    }
}

@MainActor
private final class Session {
    let source = FakeIsland()
    let clock = ManualClock()
    var changes: [IslandWatch.State] = []
    lazy var watch = IslandWatch(source: source, scheduler: clock) { [unowned self] in changes.append($0) }

    init(items: [(CGRect, String)] = []) {
        source.items = items
        changes.append(watch.start())
    }

    var pauses: [Bool] { changes.map(\.waiting) }
    var current: IslandWatch.State { changes.last! }
}

@MainActor
func islandAreaTests() {
    section("Dynamic Island: display and items")
    let notch = IslandArea(display: display, primaryTop: display.maxY, topInset: 40, centerHUD: .zero)
    check(notch == nil, "a safe area without a center HUD is not an Island")
    let wide = IslandArea(
        display: display, primaryTop: display.maxY, topInset: 40, centerHUD: hud.insetBy(dx: -70, dy: 0))
    check(wide != nil, "a system-reported HUD does not depend on a cutout width threshold")
    let secondary = IslandArea(display: display, primaryTop: display.maxY + 1080, topInset: 40, centerHUD: hud)
    check(secondary?.bar.minY == 1080, "an Island below the primary display uses AX coordinates")

    func read(
        _ frame: CGRect, role: String? = "AXLiveActivity", label: String? = nil, name: String? = nil
    ) -> IslandSnapshot {
        var snapshot = IslandSnapshot()
        snapshot.include(frame, in: area, subrole: role, label: label, protectionName: name)
        return snapshot
    }
    check(!read(area.gap, role: nil).awaitingRole, "an empty cutout does not delay hiding")
    check(!read(compact.offsetBy(dx: 0, dy: 993)).visible, "an item on another display is ignored")
    check(read(compact, role: nil).visible, "a compact activity stays visible without a subrole")
    check(!read(side, role: "AXMenuExtra").visible, "an ordinary icon beside the camera does not count")
    check(read(compact).visible, "missing labels never match a missing system name")
    let japanese = "システムとアプリの保護の上書き"
    check(!read(compact, label: japanese, name: japanese).visible, "skip the localized permission indicator")
    check(read(compact, label: japanese + " Timer", name: japanese).visible, "similar names still count")
}

@MainActor
func islandTests() {
    section("Dynamic Island: initial check and presentation")
    for items: [(CGRect, String)] in [[], [(compact, indicator)]] {
        let s = Session(items: items)
        s.watch.resync()
        check(s.pauses == [false] && s.clock.waiting == 0, "idle launch and wake never flash all icons")
    }
    do {
        let s = Session(items: [(compact, "Music")])
        s.clock.advance(by: .seconds(3600))
        check(s.pauses == [true] && s.clock.waiting == 0, "an existing activity pauses immediately without polling")
        s.source.items = [(compact, indicator)]
        s.source.changed?()
        s.source.changed?()
        s.clock.advance(by: IslandTiming.layoutChange)
        check(s.pauses == [true, false], "resume once when only the permission indicator remains")
    }
    do {
        let s = Session()
        s.source.items = [(compact, "Sports")]
        s.watch.resync()
        check(s.pauses == [false, true], "wake picks up an existing activity without a creation event")
    }
    do {
        let s = Session(items: [(compact, indicator)])
        s.source.signal?(.started)
        check(s.pauses == [false, true], "a start releases hiding before the AX item exists")
        s.watch.refresh()
        s.clock.advance(by: IslandTiming.opening - .milliseconds(1))
        check(s.current.waiting, "a panel refresh cannot shorten the opening grace period")
        s.source.drawing = side
        s.clock.advance(by: .milliseconds(1))
        check(s.current.waiting, "an unlabeled secondary item gets a second read")
        s.source.drawing = nil
        s.source.items.append((side, "Clock"))
        s.clock.advance(by: IslandTiming.retry)
        check(s.pauses == [false, true] && s.clock.waiting == 0, "a delayed timer stays beside the indicator")
    }
    do {
        let s = Session(items: [(compact, "Music")])
        s.source.items = []
        s.source.changed?()
        s.source.signal?(.started)
        s.source.items = [(compact, "Delivery"), (side, "Sports")]
        s.clock.advance(by: IslandTiming.opening)
        s.source.items.removeFirst()
        s.source.changed?()
        s.clock.advance(by: IslandTiming.layoutChange)
        check(s.pauses == [true], "replacement and overlapping activities keep one continuous pause")
    }
    do {
        let s = Session(items: [(compact, "Stopwatch")])
        let late = s.source.changed
        s.source.changed?()
        check(!s.watch.skip().waiting, "Hide Again ends the current pause immediately")
        late?()
        s.clock.advance(by: IslandTiming.layoutChange)
        check(s.pauses == [true], "a pending or late event cannot undo Hide Again")
        s.source.signal?(.started)
        s.source.items = []
        s.clock.advance(by: IslandTiming.opening)
        check(s.pauses == [true, true, false], "the next start works and a suppressed activity cannot stick")
    }
}

@MainActor
func islandFailureTests() {
    section("Dynamic Island: unavailable signals and recovery")
    do {
        let s = Session(items: [(compact, "Delivery")])
        s.source.connection = .unavailable
        s.watch.resync()
        check(s.current.startsUnavailable && s.current.waiting, "subscription failure preserves a visible activity")
        s.source.items = []
        s.source.changed?()
        s.clock.advance(by: IslandTiming.layoutChange)
        check(!s.current.waiting && s.current.startsUnavailable, "AX still ends the pause without the stream")
        s.source.connection = .listening
        s.watch.resync()
        check(!s.current.startsUnavailable, "a new connection clears the warning")
    }
    do {
        let s = Session()
        let old = s.source.signal
        s.watch.resync()
        old?(.disconnected)
        old?(.started)
        check(s.changes == [IslandWatch.State()], "disconnects and starts from the old PID are ignored")
        s.source.signal?(.disconnected)
        check(s.current.startsUnavailable && !s.current.waiting, "an unexpected disconnect warns without unhiding")
    }
    do {
        let s = Session()
        s.source.observed = false
        s.source.items = [(compact, "Music")]
        s.source.signal?(.started)
        s.clock.advance(by: IslandTiming.opening)
        s.source.observed = true
        s.clock.advance(by: IslandTiming.retry)
        s.source.items = []
        s.source.changed?()
        s.clock.advance(by: IslandTiming.layoutChange)
        check(s.pauses == [false, true, false], "retrying AX observer creation restores automatic hiding")
    }
    do {
        let s = Session(items: [(compact, "Music")])
        s.source.observed = false
        s.watch.refresh()
        s.clock.advance(by: .seconds(30))
        check(
            s.current.waiting && s.current.updatesUnavailable, "failed notification registration offers manual resume")
        check(s.clock.waiting == 0, "persistent AX failure does not start polling")
        s.source.items = []
        s.watch.refresh()
        s.clock.advance(by: IslandTiming.layoutChange)
        check(s.current == IslandWatch.State(), "a panel refresh can recover after the activity ends")
    }
    do {
        let s = Session(items: [(compact, "Music")])
        s.source.readable = false
        s.watch.refresh()
        s.clock.advance(by: .seconds(30))
        check(s.current.waiting && s.current.updatesUnavailable, "a read timeout is not an empty Island")
        check(s.watch.skip() == IslandWatch.State(), "Hide Again remains available during an AX outage")
    }
    do {
        let s = Session()
        s.source.drawing = side
        s.source.signal?(.started)
        s.clock.advance(by: .seconds(30))
        check(s.pauses == [false, true, false] && s.clock.waiting == 0, "an unidentified item gets only one retry")
    }
    do {
        let s = Session(items: [(compact, "Sports")])
        s.source.connection = .noDisplay
        s.source.signal?(.displayChanged)
        check(s.pauses == [true, false], "closing the lid ends the Island pause")
        s.source.connection = .listening
        s.source.signal?(.displayChanged)
        check(s.pauses == [true, false, true], "reopening the lid discovers an existing activity")
        let stale = s.source.signal
        s.watch.stop()
        stale?(.started)
        stale?(.displayChanged)
        s.watch.refresh()
        s.watch.resync()
        check(s.source.signal == nil && s.clock.waiting == 0, "revocation stops display observation too")
    }
}
