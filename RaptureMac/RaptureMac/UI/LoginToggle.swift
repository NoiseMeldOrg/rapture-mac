import AppKit
import ServiceManagement
import SwiftUI

/// "Open Rapture when I log in", in Settings and at the end of setup. The
/// system's own login item is the truth; `launchAtLogin` only records it.
struct LoginToggle: View {
    @Environment(AppState.self) private var appState
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Open Rapture when I log in", isOn: binding)
            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if LaunchAtLoginController.status == .requiresApproval {
                Text("Your Mac wants you to allow this first.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Open System Settings") { NSWorkspace.shared.open(SystemSettingsPage.loginItems) }
                    .controlSize(.small)
            } else {
                Text("Notes are saved only while Rapture is open.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { LaunchAtLoginController.isEnabled },
            set: { newValue in
                do {
                    try LaunchAtLoginController.setEnabled(newValue)
                    appState.settings.update { $0.launchAtLogin = newValue }
                    problem = nil
                } catch {
                    problem = "Your Mac didn't change it. \(NoteWords.sentence(error.localizedDescription))"
                }
            }
        )
    }
}
