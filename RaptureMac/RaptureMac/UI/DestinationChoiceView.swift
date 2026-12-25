import AppKit
import SwiftUI

/// Setup's "Where should your notes go?": the places found on this Mac, best
/// first and already selected, plus any other folder. Picking changes nothing
/// until Continue (`DestinationChoiceFlow.settle`).
struct DestinationChoiceView: View {
    @Environment(AppState.self) private var appState

    @Binding var choice: FolderOffer?
    var working = false

    @State private var offers: [FolderOffer] = []
    @State private var other: FolderOffer?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if appState.setupCameBackAfterRestart {
                SetupGoodNews("It's on. Rapture can read your Messages now.")
            }
            WindowTitle("Where should your notes go?", "Every note is a file in this folder. You can change it later.")

            Picker("Where should your notes go?", selection: selection) {
                ForEach(offers + (other.map { [$0] } ?? [])) { offer in
                    label(offer)
                        .tag(Optional(offer.id))
                        .disabled(!offer.available)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(working)

            Button("Choose Another Folder…", action: chooseOther)
                .disabled(working)

            if working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Moving your notes…").foregroundStyle(.secondary)
                }
            } else if case .failed(let message) = appState.relocationStatus {
                SettingStatus(tone: .problem, text: message)
            }
        }
        .task {
            let detected = await Task.detached(priority: .userInitiated) { DestinationDetector.detect() }.value
            offers = FolderOffer.offers(
                current: appState.settings.settings.outputFolder,
                standard: AppSupportDirectory.defaultOutputFolder,
                detected: detected,
                answered: !appState.state.state.destinationChoicePending
            )
            if choice == nil { choice = FolderOffer.suggestion(in: offers) }
        }
    }

    private func label(_ offer: FolderOffer) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(offer.title)
                if offer.id == FolderOffer.suggestion(in: offers)?.id, offer.kind != .current {
                    Text("Suggested")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }
            Text(offer.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
    }

    private var selection: Binding<String?> {
        Binding(
            get: { choice?.id },
            set: { id in
                guard let picked = (offers + (other.map { [$0] } ?? [])).first(where: { $0.id == id }), picked.available else { return }
                choice = picked
            }
        )
    }

    private func chooseOther() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let known = offers.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL && $0.available }) {
            choice = known
            return
        }
        let picked = FolderOffer(
            kind: .picked, title: url.lastPathComponent,
            detail: "The folder you picked, \(FolderWords.place(of: url)).", url: url, available: true)
        other = picked
        choice = picked
    }
}
