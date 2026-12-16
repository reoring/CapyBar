import CapyBarCore
import SwiftUI

struct AccessSetupView: View {
    let setup: AccessSetup
    let advance: () -> Void
    let cancel: () -> Void

    private var failed: Bool { setup.phase == .failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if setup.manual {
                VStack(alignment: .leading, spacing: 7) {
                    if setup.showsCleanup {
                        cleanupSteps
                    } else {
                        setupSteps
                    }
                }
            } else if !setup.needsPrompt {
                if failed {
                    Text("Turn on **CapyBar** in the list.")
                } else {
                    Text("Turn on the switch next to **CapyBar**.")
                }
            }
            PrivacyNote()
            footer
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    private var title: String {
        if failed { return "Couldn’t open System Settings" }
        return setup.showsCleanup ? "Finish setting up CapyBar" : "Allow CapyBar to hide icons"
    }

    private var detail: LocalizedStringKey {
        if failed {
            // Keep each pane name together, even in the manual fallback instructions.
            let pane = setup.manual ? "System & App Protection Override" : "Device Control and Data Access"
            return "Open System Settings from the Apple menu, then go to **Privacy & Security** → **\(pane)**."
        }
        if setup.showsCleanup {
            return "CapyBar has limited access. Clear its list of apps, then set up access again."
        }
        return "CapyBar uses this permission to find menu bar icons and open their menus."
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if failed {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            // Keep primary contrast over the translucent popover.
            Text(detail).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var setupSteps: some View {
        if failed {
            GrantStep(number: 1, text: "Click the Add button (**+**).", spoken: "Click the Add button.")
        } else {
            GrantStep(
                number: 1, text: "Click **+** in System Settings.", spoken: "Click the Add button in System Settings.")
        }
        GrantStep(number: 2, text: "Select **CapyBar** under Recently Requested.")
        GrantStep(number: 3, text: "Choose **Override System Protections**.")
        GrantStep(number: 4, text: "Click **OK** in each section, then **Allow**.")
    }

    @ViewBuilder private var cleanupSteps: some View {
        GrantStep(number: 1, text: "Click ⓘ next to **CapyBar**.", spoken: "Click the Info button next to CapyBar.")
        GrantStep(number: 2, text: "Select an app in CapyBar’s list.")
        GrantStep(
            number: 3, text: "Click **−** to remove it. Repeat for each app.",
            spoken: "Click the minus button to remove it. Repeat for each app.")
        if setup.phase == .clearing {
            GrantStep(number: 4, text: "Click **Done**, then **Set Up Again** below.")
        } else {
            GrantStep(number: 4, text: "Click **Done**, then return to **CapyBar**.")
        }
    }

    private var actionTitle: String {
        if failed { return "Try Again" }
        return setup.needsPrompt ? "Request Access…" : "Open System Settings"
    }

    private var footer: some View {
        Group {
            switch setup.phase {
            case .clearing:
                HStack(spacing: 8) {
                    Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity, minHeight: 18) }
                        .controlSize(.large)
                        .frame(width: 80)
                        .help("Stop setup and close the panel")
                    primaryButton("Set Up Again")
                }
            case .waiting:
                HStack(spacing: 5) {
                    ArcSpinner(size: 12)
                    Text("Waiting for access").font(.system(size: 11))
                    Spacer(minLength: 0)
                    Button("Cancel", action: cancel)
                        .help("Stop waiting and close the panel")
                    Button("Open Again", action: advance)
                        .help("Open System & App Protection Override again")
                }
                .controlSize(.small)
            case .idle, .failed:
                primaryButton(actionTitle)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
    }

    private func primaryButton(_ title: String) -> some View {
        Button(action: advance) {
            Text(title).font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity, minHeight: 18)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
}

private struct PrivacyNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 15, height: 15)
                .foregroundStyle(.green.mix(with: .primary, by: 0.25))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Your privacy is protected").fontWeight(.semibold)
                Text("CapyBar doesn’t read your files, messages, photos, browsing or what you type.")
                    .font(.system(size: 11))
                    .lineSpacing(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct GrantStep: View {
    let number: Int
    let text: LocalizedStringKey
    var spoken: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("\(number)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .frame(width: 18, height: 18)
                .background(.fill.secondary, in: Circle())
                .accessibilityHidden(true)
            Text(text)
                .tracking(-0.2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Step \(number): \(spoken.map { Text($0) } ?? Text(text))"))
    }
}
