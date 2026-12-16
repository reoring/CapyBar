import CapyBarCore
import Foundation

/// A stand-in for an Accessibility element: who owns it and what is under it.
private final class Node {
    let pid: pid_t?
    let kids: [Node]
    init(_ pid: pid_t?, _ kids: [Node] = []) {
        self.pid = pid
        self.kids = kids
    }
}

@MainActor
func scannerTests() {
    let agent: pid_t = 1
    let alpha: pid_t = 100
    let bravo: pid_t = 200
    let charlie: pid_t = 300

    /// Walks a fake tree and counts which nodes were opened.
    func walk(_ windows: [Node], depth: Int = MenuBarScanner.slotDepth) -> (pids: Set<pid_t>, opened: [pid_t?]) {
        var opened: [pid_t?] = []
        let pids = MenuBarScanner.slotPIDs(
            windows: windows, agentPID: agent, depth: depth,
            children: { node in
                opened.append(node.pid)
                return node.kids
            },
            pid: { $0.pid })
        return (pids ?? [-1], opened)  // never expires here; -1 would fail any check
    }

    // The shapes MenuBarAgent showed on macOS 27.2 with a full bar.
    let menus = Node(alpha, [Node(alpha, [Node(999)])])  // the app's own main menu
    let byApp = Node(
        agent,
        [
            Node(agent, [Node(agent, [Node(agent)])]),  // clock: group, group, system item
            Node(agent, [Node(alpha, [menus])]),  // group holding the app's AXApplication
        ])
    let byButton = Node(
        agent,
        [
            Node(agent, [Node(agent, [Node(bravo)])]),  // folded behind the arrow
            Node(agent, [Node(agent, [Node(alpha)])]),
            Node(agent),  // the overflow arrow itself, owned by MenuBarAgent
        ])

    section("MenuBarScanner.slotPIDs")
    let both = walk([byApp, byButton])
    check(both.pids == [alpha, bravo], "finds apps in both window shapes, not MenuBarAgent itself")
    check(!both.opened.contains(alpha), "never opens an app's element, so its menus are not read")
    check(!both.pids.contains(999), "nothing below an app's element is collected")
    check(walk([]).pids.isEmpty, "no windows, no owners")
    check(walk([byButton, byButton]).pids == [bravo, alpha], "the same app on two displays counts once")

    let tooDeep = Node(agent, [Node(agent, [Node(agent, [Node(agent, [Node(charlie)])])])])
    check(walk([tooDeep]).pids.isEmpty, "stops at the slot depth")
    check(walk([tooDeep], depth: 4).pids == [charlie], "the depth limit is what stops it")

    let unreadable = Node(agent, [Node(nil, [Node(charlie)]), Node(bravo)])
    check(walk([unreadable]).pids == [bravo], "an element without a pid is skipped, not opened")

    var calls = 0
    _ = MenuBarScanner.slotPIDs(
        windows: [byApp, byButton], agentPID: agent,
        children: { node in
            calls += 1
            return node.kids
        },
        pid: { $0.pid })
    check(calls == 10, "opens only MenuBarAgent's windows, groups and arrow: 10 reads for 2 windows")

    var reads = 0
    let expired = MenuBarScanner.slotPIDs(
        windows: [byApp, byButton], agentPID: agent,
        isExpired: { reads >= 3 },
        children: { node in
            reads += 1
            return node.kids
        },
        pid: { $0.pid })
    check(expired == nil, "out of time: nil, never a partial list that would make apps vanish")
    check(reads == 3, "stops reading as soon as the time is up")

    section("MenuBarScanner.foldedOwners")
    let apps: [(pid: pid_t, bundleID: String)] = [
        (alpha, "com.example.alpha"), (bravo, "com.example.bravo"), (charlie, "com.example.charlie"),
    ]
    let scanned = [MenuBarItem(bundleID: "com.example.alpha", pid: alpha, index: 0, label: nil)]
    check(
        MenuBarScanner.foldedOwners(slotPIDs: [alpha, bravo], apps: apps, scanned: scanned)
            == ["com.example.bravo"],
        "an app the sweep found is not reported again")
    check(
        MenuBarScanner.foldedOwners(slotPIDs: [bravo, 4242], apps: apps, scanned: [])
            == ["com.example.bravo"],
        "a pid the caller did not ask about (Apple's, CapyBar's own) is ignored")
    check(
        MenuBarScanner.foldedOwners(slotPIDs: [555], apps: [(556, "com.example.bravo")], scanned: [])
            .isEmpty,
        "matched by pid: a relaunched app is not confused with its old process")
    check(
        MenuBarScanner.foldedOwners(slotPIDs: [], apps: apps, scanned: []).isEmpty,
        "nothing folded when MenuBarAgent lists no one")
}

@MainActor
func accessibilityTrustTests() {
    section("AccessibilityTrust.options")
    let old = AccessibilityTrust.options(prompt: true, allApps: nil)
    check(old.count == 1, "before macOS 27.3 only the prompt option is sent")
    check(old["AXTrustedCheckOptionPrompt"] as? Bool == true, "the prompt option keeps its value")

    let all = AccessibilityTrust.options(prompt: false, allApps: (key: "Target", value: "*"))
    check(all["Target"] as? String == "*", "from 27.3 the check names every app, not a single one")
    check(all["AXTrustedCheckOptionPrompt"] as? Bool == false, "a check alone never asks")

    section("AccessibilityTrust.openSettings")
    let opened = AccessibilityTrust.openSettings { _ in false }
    check(!opened, "a failed open tells the panel to stop waiting for access")
    let retried = AccessibilityTrust.openSettings { url in
        url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    }
    check(retried, "a retry can open the Accessibility list after a failure")
}
