# Security

## What CapyBar can access

CapyBar needs one permission, Accessibility, to find menu bar icons and open their menus. On macOS 27.3 and later it is called **System & App Protection Override**, and CapyBar needs it for all apps: if you allow only selected apps, it leaves every icon visible.

CapyBar will never use this permission to read your files, messages or what you type in other apps.

- **Accessibility.** Needed to read menu bar items (`AXExtrasMenuBar`) and press them (`AXPress`). If an app ignores the press, or you right-click a hidden icon, CapyBar sends one real click to that icon and puts the pointer back. To list icons macOS folded behind the menu bar's overflow arrow, it also reads which processes own a place in MenuBarAgent's bar; it never opens those apps' elements or menus. When you click an app CapyBar hides (in the panel, or the VPN row), CapyBar reads that one app's menu (titles, enabled, checked) to show a copy of it inside CapyBar; the copy is dropped when it closes, and titles are never logged or stored. Choosing an entry in the copy performs that menu item in the app (`AXPress` on the app's own menu item). CapyBar does not read window contents, keystrokes or other text in other apps.
- **Clicks, while icons are hidden.** To open Notification Center from the clock, CapyBar watches left clicks with an event tap, which Accessibility allows. Only a click on the clock is held, for at most 1.5 s; every other click passes at once. The tap is up only while the pointer is over the menu bar; to know when, a second, listen-only tap follows the pointer. It only sees where the pointer is and never holds anything. Nothing is recorded or stored. [Details](docs/HOW_IT_WORKS.md#clicking-the-clock).
- **Dynamic Island.** With hiding configured on a Dynamic Island display, CapyBar uses the private LoggingSupport framework to listen for one live system log event: MenuBarAgent creating a Live Activity item. It filters by process, subsystem, category and message format, without reading the message arguments or searching log history. This requires existing system log access (normally an administrator account); CapyBar never requests elevation. It checks the roles and positions of items in the Island through Accessibility and compares Live Activity labels with the localized name for the Mac control indicator. It doesn't open activities, log their labels or store them. While icons are hidden, macOS also hides the indicator; this doesn't change any app's permissions.
- **No Screen Recording.** The panel shows app icons, not captures of the menu bar.
- **No network by default.** No analytics or accounts. The only request CapyBar ever makes is the update check: when you choose Check for Updates or turn on automatic checks, it downloads `version.json` from the latest GitHub release over HTTPS, without cookies.
- **Microphone and camera use, read locally.** To show the dot on the capybara and the row in the panel, CapyBar asks Core Audio and Core Media IO whether any app is using a microphone or camera. It never opens one itself, so it needs no permission for them and can't hear or see anything. Nothing from it is stored or sent.
- **Network state, read locally.** To show VPN status, CapyBar reads which VPNs are set up and whether one is connected from macOS's System Configuration. Nothing from it is stored or sent.
- **Stored data.** Only the apps it has seen, which of them are hidden, their order, which way opens each app's menu, your shortcut if you set one and a few settings, in `UserDefaults` (`app.capybar.CapyBar`). *Open at login* is a standard login item.

Releases are built by GitHub Actions from the tagged commit, with a build provenance attestation. To check a download: `gh attestation verify CapyBar.zip -R stepn1k/CapyBar`. From 0.6 the app is signed with a Developer ID (team `JWZV3K7K8X`) and notarized by Apple: `spctl --assess --verbose=2 /Applications/CapyBar.app`. The signing keys are GitHub secrets that only the release job on `main` can read.

CapyBar calls a private macOS framework (`MenuBarClientCore`), checked before first use and turned off if Apple changed it. See [How it works](docs/HOW_IT_WORKS.md#private-api-safety).

## Reporting a vulnerability

Please do not open a public issue. Use **[Report a vulnerability](../../security/advisories/new)** on the Security tab of this repository. I will reply as soon as I can.
