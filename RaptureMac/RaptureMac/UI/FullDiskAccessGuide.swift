import AppKit
import SwiftUI

/// The steps for turning on Full Disk Access, with a picture of the switch to
/// look for. Used by setup and by the stand-alone help window.
struct FullDiskAccessGuide: View {
    /// True once the person went to System Settings from here.
    @Binding var openedSettings: Bool
    /// True a few seconds later, when a restart may be all that is missing.
    @Binding var offersReopen: Bool

    /// Long enough to flip the switch.
    static let reopenDelay: TimeInterval = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Click **Open System Settings** below.")
                step(2, "Find **Rapture** in the list and turn it on.")
                pictureOfTheSwitch
                    .padding(.leading, 28)
                step(3, "Your Mac asks to quit and reopen Rapture. Click **Quit & Reopen**.")
            }

            Text(hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: openedSettings) {
            guard openedSettings, !offersReopen else { return }
            try? await Task.sleep(for: .seconds(Self.reopenDelay))
            if !Task.isCancelled { offersReopen = true }
        }
    }

    private var hint: LocalizedStringKey {
        offersReopen
            ? "Turned it on, but your Mac didn't ask? Click **Reopen Rapture**. If this page comes back, open Messages once, sign in, and try again."
            : "Rapture isn't in the list? Click **+** under the list and choose Rapture in your Applications folder."
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "\(number).circle.fill")
                .foregroundStyle(.tint)
                .frame(width: 20)
                .accessibilityLabel("Step \(number)")
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// What the row in System Settings looks like once it is on.
    private var pictureOfTheSwitch: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 24, height: 24)
            Text("Rapture")
            Spacer()
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 34, height: 20)
                .overlay(alignment: .trailing) {
                    Circle().fill(.white).padding(2)
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 300)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    static func openSystemSettings() {
        NSWorkspace.shared.open(SystemSettingsPage.fullDiskAccess)
    }
}
