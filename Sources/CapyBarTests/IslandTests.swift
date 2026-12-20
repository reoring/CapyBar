import CapyBarCore
import Foundation

@MainActor
private final class FakeIsland: IslandSource {
    let area = IslandArea(
        gap: CGRect(x: 726.5, y: 0, width: 59, height: 40),
        bar: CGRect(x: 0, y: 0, width: 1512, height: 40))
    let protectionName = "System & App Protection Override"
    var items: [(frame: CGRect, label: String?)] = []
    var changed: (@MainActor () -> Void)?
    var hasIsland = true
    var started: (@MainActor @Sendable () -> Void)?

    func observeStarts(_ started: @escaping @MainActor @Sendable () -> Void) {
        self.started = started
    }

    var drawing: CGRect?

    func observeActivity(changed: @escaping @MainActor () -> Void) -> IslandSnapshot {
        var snapshot = IslandSnapshot()
        for item in items {
            snapshot.include(
                item.frame, in: area, subrole: "AXLiveActivity", label: item.label, protectionName: protectionName)
        }
        if let drawing {
            snapshot.include(drawing, in: area, subrole: nil, label: nil, protectionName: protectionName)
        }
        self.changed = changed
        return snapshot
    }

    func stopObservingItems() { changed = nil }

    func stop() {
        started = nil
        stopObservingItems()
    }
}

@MainActor
func islandTests() {
    section("Dynamic Island")
    // The 14-inch PROLED panel, in points, with an active compact presentation.
    let source = FakeIsland()
    let area = source.area
    let item = CGRect(x: 696.5, y: 6, width: 119.5, height: 34)
    let side = CGRect(x: 797, y: 6, width: 34, height: 34)
    func waits(_ frame: CGRect, in region: IslandArea) -> Bool {
        region.shouldWait(for: frame, subrole: nil, label: nil, protectionName: nil)
    }
    check(waits(item, in: area), "a compact Island still delays hiding without a subrole")
    check(!waits(area.gap, in: area), "the idle camera gap alone does not delay hiding")
    check(!waits(item, in: IslandArea(gap: .zero, bar: area.bar)), "no cutout on an external display")
    check(
        !waits(item, in: IslandArea(gap: area.gap.insetBy(dx: -70, dy: 0), bar: area.bar)),
        "an ordinary notch is not an activity")
    check(!waits(side, in: area), "an ordinary icon beside the camera does not count")
    let external = item.offsetBy(dx: 0, dy: 993)
    check(
        !area.shouldWait(for: external, subrole: "AXLiveActivity", label: nil, protectionName: nil),
        "a menu item on a different display does not count")
    let japanese = "システムとアプリの保護の上書き"
    check(
        !area.shouldWait(for: item, subrole: "AXLiveActivity", label: japanese, protectionName: japanese),
        "the permission indicator is recognized in the system language")
    check(
        area.shouldWait(for: item, subrole: "AXLiveActivity", label: nil, protectionName: nil),
        "unknown labels never match a missing system name")
    check(
        area.shouldWait(for: item, subrole: "AXLiveActivity", label: japanese + " Timer", protectionName: japanese),
        "a similar activity name is not the permission indicator")
    let clock = ManualClock()
    var changes: [Bool] = []
    let watch = IslandWatch(source: source, scheduler: clock) { changes.append($0) }
    source.items = [(item, source.protectionName)]
    check(watch.start(), "give the Island time to draw before hiding on launch")
    clock.advance(by: .seconds(2))
    check(changes == [false], "the permission indicator alone does not keep icons visible")

    source.started?()
    check(changes == [false, true], "a start while hidden opens the bar before a new AX item exists")
    clock.advance(by: .milliseconds(800))
    watch.refresh()
    clock.advance(by: .milliseconds(400))
    check(changes.last == true, "a premature AX refresh does not end the opening animation")
    source.drawing = side
    clock.advance(by: .milliseconds(800))
    check(changes == [false, true], "the side pill can still lack its AX subrole after 1.5 seconds")
    source.drawing = nil
    source.items.append((side, "Clock"))
    clock.advance(by: .seconds(3600))
    check(changes == [false, true] && clock.waiting == 0, "a delayed timer beside the indicator stays without polling")

    source.items = []
    source.changed?()
    source.started?()
    source.items = [(item, "Delivery"), (side, "Music")]
    clock.advance(by: .seconds(2))
    source.items.removeFirst()
    source.changed?()
    clock.advance(by: .seconds(1))
    check(changes == [false, true], "replacement and overlapping activities keep one continuous pause")
    source.items = [(item, source.protectionName)]
    source.changed?()
    source.changed?()
    clock.advance(by: .seconds(1))
    check(changes == [false, true, false], "resume once when only the permission indicator remains")

    changes.removeAll()
    source.started?()
    source.items = [(item, "An unknown app")]
    clock.advance(by: .seconds(2))
    let late = source.changed
    source.changed?()
    watch.skip()
    late?()
    clock.advance(by: .seconds(2))
    check(changes == [true], "Hide Again cancels pending and late AX events")
    source.started?()
    source.items = []
    clock.advance(by: .seconds(2))
    check(changes == [true, true, false], "the next start still works and a suppressed activity cannot stick")

    changes.removeAll()
    source.drawing = side
    source.started?()
    clock.advance(by: .seconds(30))
    check(changes == [true, false] && clock.waiting == 0, "an unidentified item cannot cause endless retries")
    source.drawing = nil
    changes.removeAll()
    let oldStart = source.started
    watch.resync()
    clock.advance(by: .seconds(2))
    oldStart?()
    check(changes == [true, false], "a restarted agent rejects events from the old stream")
    source.started?()
    source.hasIsland = false
    watch.displayChanged()
    clock.advance(by: .seconds(2))
    check(changes.suffix(2) == [true, false] && source.started == nil, "closing the lid ends the Island pause")
    source.hasIsland = true
    watch.displayChanged()
    source.items = [(item, "Sports")]
    clock.advance(by: .seconds(2))
    check(changes.last == true, "opening the lid discovers an existing activity")
    let stale = source.started
    changes.removeAll()
    watch.stop()
    stale?()
    watch.refresh()
    clock.advance(by: .seconds(2))
    check(changes.isEmpty, "no automatic pause after access is revoked")
    source.hasIsland = false
    check(!watch.start() && source.started == nil, "no log subscription or delay without an Island")
}
