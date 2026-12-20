# How CapyBar works

## Hiding

macOS 27 has a private "assessment mode" (`MBAssessmentModeAssertion` in `MenuBarClientCore`): while it is active, the menu bar shows icons only for an allowlist of apps. CapyBar holds that assertion with every running app on the list except the ones you hid.

The assertion lives exactly as long as the CapyBar process, which is why quitting or crashing restores everything. If MenuBarAgent restarts, the Mac wakes, or the session comes back from another user, CapyBar sends it again, retrying while MenuBarAgent is not ready (see [Reliability](RELIABILITY.md)).

MenuBarAgent matches allowlisted apps by bundle ID through LaunchServices, so CapyBar's own icon stays visible only when the running copy is the one LaunchServices resolves. That is why CapyBar hides nothing unless it runs from `/Applications`; a copy opened anywhere else moves itself there and starts again.

While any assertion is held, macOS also hides some of its own items, such as Focus and Now Playing, whatever the allowlist says. No setting of the assertion keeps them.

## Dynamic Island

<img src="dynamic-island.png" width="290" alt="CapyBar shows “Dynamic Island is active” with a Hide Again button.">

The assertion suppresses Live Activities even for allowed apps. CapyBar uses AppKit's center HUD frame to distinguish Dynamic Island from a fixed notch. At startup and after wake, it checks the Island immediately. If it's empty or shows only the blue System & App Protection Override indicator, there's no pause. CapyBar recognizes that indicator by its localized Accessibility label. A second activity beside it still counts.

While hiding is configured on an Island display, CapyBar subscribes to one event in the current MenuBarAgent's live log: the creation of a Live Activity item. The filter matches the message format, not its contents, and doesn't depend on the app or activity type. The private AppKit selector and LoggingSupport interface are checked before use. If the stream can't start or disconnects, a message in the panel explains how to show activities manually. If Apple changes the event, new activities can go undetected.

Only a creation event needs a 1.5-second pause for macOS to draw the activity. A missing role or label, failed read or failed observation gets one more check two seconds later. If CapyBar still can't follow the item, it keeps the last known state and explains the problem in the panel. Opening the panel checks again. Hiding resumes when the last activity clears. **Hide Again** skips the current activity. **Show All Icons** stays in effect until you turn it off.

## Permission

CapyBar hides icons only with full Accessibility access, and every icon shows again the moment access goes. On macOS 27.0–27.2 it checks `AXIsProcessTrusted()`. macOS 27.3 split the grant into "System & App Protection Override" (every app) and a grant for chosen apps, and `AXIsProcessTrusted()` is true for either. CapyBar reads every app's icons and its clock tap needs the full grant, so on 27.3 it also checks the all-applications target with `AXIsProcessTrustedWithOptions`; a grant for some apps only hides nothing. 27.3 also no longer shows the system's request to an app like CapyBar, so the panel walks you through adding it to the list by hand.

CapyBar hears about changes from the `com.apple.accessibility.api` notification. macOS may post nothing when the list in System Settings changes, so while those steps are on screen CapyBar also checks once a second, and stops when access arrives, the panel closes or you switch to another app.

## Opening a hidden item

A left click on a hidden item first tries to open its menu without bringing the icon back. An app whose status item has a menu may keep it attached to the item while it is closed, where Accessibility shows it as an `AXMenu` child. CapyBar reads it at that moment, for that app only (titles, enabled, checkmark, separators, submenus; at most 4 levels and 300 entries, within 1 s), and shows its own copy at the clicked icon, over the panel. Choosing an entry presses the app's original menu item (`AXPress`), so the app does exactly what its own menu would. The app is never added to the allowlist, so its icon stays hidden. An app whose icon is not hidden (as with the VPN row) gets its real menu at its own icon.

The copy shows the menu as it is while closed, so an app that changes titles or checkmarks only as its menu opens shows them as they were. If the app refuses the press, CapyBar opens the real menu as below; a press that times out counts as done (the app may be showing a dialog), so an entry never runs twice. Apps with nothing readable there (a popover or window instead of a menu, or a menu attached only on click, as Electron trays may do) go straight to the real menu. Each click logs the way it took and why (`menu of` in the `controller` category).

For the real menu, CapyBar briefly adds the app back to the allowlist, waits for the icon to appear and presses it through Accessibility (`AXPress`), falling back to a real click if the app doesn't respond. A right click always goes this way and sends a real right click, so the app's own right-click menu opens; an app that ignores it opens its usual menu. When the menu closes, the icon is hidden again.

When the bar is full, macOS folds some icons behind an overflow arrow, and their apps publish no status item until the icon is drawn. CapyBar finds them through MenuBarAgent's own windows instead: each app with a place in the bar shows up there as an element owned by its process, and CapyBar records only that process ID. Such apps stay in the panel and can be hidden like any other. If a hidden app's icon does not fit when you open it, CapyBar briefly hides every other app's icon (Apple's own items and CapyBar stay) so macOS can draw it, and gives them back once its menu closes. Only if it still does not fit does CapyBar report that the menu bar has no room.

The panel shows app icons, not captures of the menu bar glyphs, so CapyBar never needs Screen Recording.

## Clicking the clock

While the assertion is held, macOS treats the Mac as being in an exam and ignores clicks on the clock, so Notification Center can't open from it. Its own entry points are reserved for Apple's processes, and no setting of the assertion allows notifications, so the only way through is to lift the assertion.

While hiding is on, CapyBar holds a press on the clock back with an event tap (Accessibility allows it; every other click passes untouched). It releases the assertion, waits until MenuBarAgent answers Accessibility again (it does only once the release took effect, and at least 80 ms after it), and then lets the press through, so exactly one click reaches the clock and macOS opens Notification Center itself. A click racing the release was lost, or opened and closed the panel at once. A click anywhere else before the press went through drops it, so the panel never opens after you moved on.

The clock counts over the whole height of the menu bar, and its frame is read again whenever its text changes (MenuBarAgent reports this through Accessibility), so a wider date or time never leaves part of it unclickable. A restarted MenuBarAgent draws a new clock about half a second after the old one goes, so CapyBar looks for it a few more times (for up to 16 s) until it finds it.

Hidden icons show while Notification Center is open, as they would without CapyBar. A click left of its panel hides them again at once, so the bar changes while the panel slides out. A click on the clock closes the panel, and a second one soon after reopens it without hiding in between. A click on another icon in the bar keeps the icons until its menu closes. Other ways of closing (Escape, a swipe) are noticed by reading the window list every 50 ms while the panel is open. After 10 minutes CapyBar hides again in any case. A press is never held longer than 1.5 s.

The tap is up only while the pointer is over the menu bar or just below it, or while a press is held. A tap that outlives the Accessibility grant would make macOS refuse every click it passes on, and `AXIsProcessTrusted()` can keep the old answer after the grant goes (a quick flip of the switch, `tccutil reset`). Scoped like this, moving the pointer away from the bar takes the tap down whatever that answer says, and macOS checks the real grant each time a new tap is made. A second, listen-only tap on its own thread follows the pointer: it can't hold or change a click, Accessibility covers it, and a move never wakes the main thread. Without the grant macOS refuses it, so the clicks tap never goes up either. While Notification Center is open, the same tap notices a click left of its panel. A tap macOS turns off is never turned back on, only replaced by a new one.

## Camera and microphone

Up to macOS 27.2 any assertion also hides macOS's camera and microphone pill (`com.apple.menuextra.audiovideo`, drawn by MenuBarAgent), and no setting of the assertion keeps it. 27.3 is reported to keep it, as `av-module-pill-…`.

CapyBar learns that the microphone is in use from Core Audio: any process but CapyBar recording from a device that hears a microphone. A process tap (capturing what the Mac plays, which macOS shows in purple) doesn't count, nor does input from devices Core Audio doesn't name, since that may be a tap too. A camera is in use when CoreMediaIO says it runs somewhere; virtual cameras (OBS, Camo) are skipped, since they can say so all the time, but the real camera behind one counts. No single signal is reliable, so CapyBar listens to all of them (devices, processes, the default input, each camera), and any of them reads everything again. Listeners are added again after Core Audio restarts, the Mac wakes or the user comes back, so nothing polls and no camera or microphone permission is needed. While one is in use, the capybara shows an orange dot for the microphone or a green one for the camera, and the panel shows a row for it.

Clicking the row closes the panel, releases the assertion, waits for the pill to appear in MenuBarAgent's extras bar (about 0.15 s), presses it through Accessibility and waits for its menu (about 0.1 s): a new Control Center or MenuBarAgent window hanging right under the pill, so an icon the lift brings back late isn't taken for it. Hidden icons stay shown while the menu is open, and the assertion comes back once its window is gone (watched every 0.1 s, for 10 minutes at most). The menu would stay open if the assertion came back at once (measured on 27.2), but icons vanishing while you look at the menu reads as a bug. If the pill doesn't appear within a second, or nothing opens after two presses, CapyBar hides again and says so in the panel. Where the pill is still drawn under the assertion, it is pressed without a lift.

Apple's public `AVCaptureDevice.showSystemUserInterface(_:)` opens nothing for an app that isn't capturing itself, and the private assertion that hides this menu needs an Apple entitlement, so the lift is the only way.

## VPN

CapyBar reads VPNs from the System Configuration dynamic store: configd reports every change to the network keys CapyBar reads, and each VPN service reports its own status, so nothing polls, nothing is sent anywhere and no permission is needed. A VPN that System Settings reports as connected counts first. Otherwise a tunnel counts once it carries the default route or has a real IPv4 address, since macOS keeps idle tunnels of its own (iCloud Private Relay and the like). While one is connected, the capybara shows a shield. The panel's VPN row opens the VPN app's menu like any hidden icon; the app is found from its Network Extension's bundle ID. With no VPN connected, the row shows the first one whose app is installed, as off. **VPN status** in settings turns both off.

## Shortcut and search

The shortcut you record is registered with Carbon's `RegisterEventHotKey`, which delivers only that one combination: no Input Monitoring or Accessibility permission, and no other keystroke is ever seen. While the panel is open, CapyBar reads only its own key presses.

Search matches the names in the panel, ignoring case and accents: prefix first, then word starts, then initials ("im" for iStat Menus), then anywhere. When the selected name starts with what you typed, the rest of it shows in grey after the caret, so you see what Return opens. Tab fills it in; with nothing left to fill, Tab moves on to the next part of the panel.

The search field is an ordinary macOS text field, so typing works in every language: input methods compose (Japanese, Chinese, Korean), dead keys put accents on letters, and ⌥ letters type. The panel handles the arrows, Return, Tab and Escape. Space presses the focused row or inserts a space at the caret in a nonempty search. During composition the input method gets these keys first.

## Private API safety

`MenuBarClientCore` is loaded at runtime, and the classes and method signatures CapyBar needs are checked once, before the first call. If anything is missing or has changed, the feature turns itself off instead of calling into it, and the icons stay visible.
