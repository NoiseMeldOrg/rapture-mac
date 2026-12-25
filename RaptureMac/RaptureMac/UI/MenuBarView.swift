import AppKit
import SwiftUI

/// The menu: whether it works, the last note, where notes are, and very little
/// else. When something is wrong, the way out is a button right under the
/// words that say so.
struct MenuBarView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    /// Vaults and sync folders found on this Mac; re-read each time the menu opens.
    @State private var detected: [DetectedDestination] = []
    /// A vault-root rescue to offer; re-checked each time the menu opens.
    @State private var rescueOffer: VaultRootRescue.Offer?

    var body: some View {
        let status = appState.statusLine

        VStack(alignment: .leading, spacing: 10) {
            statusBlock(status: status)
            triageIntroNotice
            destinationNudge
            vaultRootRescueNotice
            Divider()
            lastNote
            actions(status: status)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(width: 320, alignment: .leading)
        .task {
            let folder = appState.settings.settings.outputFolder
            let (found, offer) = await Task.detached(priority: .userInitiated) { () -> ([DetectedDestination], VaultRootRescue.Offer?) in
                (DestinationDetector.detect(), folder.flatMap { VaultRootRescue.offer(for: $0) })
            }.value
            detected = found
            rescueOffer = offer
        }
    }

    // MARK: - Destination notices (onboarding M3)

    /// Still on the default folder while a vault exists: offer to move.
    /// Never switches anything itself; dismissing settles it for good.
    @ViewBuilder
    private var destinationNudge: some View {
        let state = appState.state.state
        if let vault = DestinationNudge.vaultToOffer(
            outputFolder: appState.settings.settings.outputFolder,
            defaultFolder: AppSupportDirectory.defaultOutputFolder,
            detected: detected,
            dismissed: state.defaultDestinationNudgeDismissed,
            choicePending: state.destinationChoicePending
        ) {
            notice(
                symbol: "books.vertical",
                title: "Keep your notes in “\(vault.name)”?",
                detail: "You use Obsidian on this Mac. Rapture can save your notes there, with the rest.",
                action: "Move My Notes…",
                onAction: { Task { await DestinationChangeFlow.change(to: vault.path, appState: appState) } },
                onDismiss: { appState.state.update { $0.defaultDestinationNudgeDismissed = true } }
            )
        }
    }

    /// Rapture's folders loose in a vault root: offer to gather them.
    @ViewBuilder
    private var vaultRootRescueNotice: some View {
        if let offer = rescueOffer, !appState.state.state.vaultRootRescueDismissed {
            let container = rescueContainerName(in: offer.root)
            notice(
                symbol: "tray.2",
                title: "Tidy up Rapture's folders?",
                detail: "\(offer.items.prefix(3).joined(separator: ", "))\(offer.items.count > 3 ? " and more" : "") sit loose between your own notes. Put them together in “\(container)”? Your own files stay where they are.",
                action: "Tidy Up",
                onAction: {
                    Task {
                        await appState.rescueVaultRoot(offer, containerName: container)
                        rescueOffer = nil
                    }
                },
                onDismiss: { appState.state.update { $0.vaultRootRescueDismissed = true } }
            )
        }
    }

    private func rescueContainerName(in root: URL) -> String {
        let name = Containment.defaultContainerName
        let entries = DestinationChangeFlow.liveList(root.appendingPathComponent(name))
        return Containment.checkContainer(entries: entries) == .adopt
            ? name
            : DestinationChangeFlow.nextFreeName(after: name, in: root, listDirectory: DestinationChangeFlow.liveList)
    }

    /// A quiet offer or piece of news with a way to dismiss it.
    @ViewBuilder
    private func notice(
        symbol: String, title: String, detail: String, action: String? = nil,
        onAction: @escaping () -> Void = {}, onDismiss: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 16)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let action {
                    Button(action, action: onAction)
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss: \(title)")
        }
        .padding(.top, 2)
    }

    // MARK: - Is it working?

    @ViewBuilder
    private func statusBlock(status: MenuBarStatus.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: status.iconName)
                .frame(width: 16)
                .foregroundStyle(statusTint(status.kind))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(status.primary)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = status.detail {
                    caption(detail)
                }
                if status.kind == .capturing {
                    ForEach(asides, id: \.self) { caption($0, warning: true) }
                }
                if case .triaging(let done, let total) = appState.triageStatus {
                    caption("Sorting your notes: \(done) of \(total).")
                }
                if status.fix != nil || status.kind == .error {
                    HStack(spacing: 8) {
                        if let fix = status.fix {
                            FixButton(fix: fix)
                        }
                        if status.kind == .error {
                            Button("Dismiss") { appState.dismissAllErrors() }
                        }
                    }
                    .controlSize(.small)
                    .padding(.top, 2)
                    if status.kind == .error, appState.errors.count > 1 {
                        caption("\(NoteWords.count(appState.errors.count - 1, "more problem", "more problems")) in Activity.")
                    }
                }
            }
        }
    }

    private func statusTint(_ kind: MenuBarStatus.Kind) -> Color {
        switch kind {
        case .capturing: return .green
        case .paused: return .secondary
        default: return .orange
        }
    }

    private func caption(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(warning ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Things worth knowing while notes are being saved: they don't change
    /// the answer to "is it working?", so they sit under it.
    private var asides: [String] {
        var result: [String] = []
        if appState.queuedCaptureCount > 0 {
            result.append(MenuBarStatus.waitingDetail(queuedCount: appState.queuedCaptureCount))
        }
        if let since = appState.relayWaitingSince, Date().timeIntervalSince(since) >= Self.relayStuckWarning {
            result.append(MenuBarStatus.stuckInICloud(minutes: Int(Date().timeIntervalSince(since) / 60)))
        }
        // Off unless the person asked for it in Settings → Advanced.
        if let backup = BackupHealthPresentation.menuWarning(
            appState.backupHealth, enabled: appState.settings.settings.vaultBackupWarningsEnabled) {
            result.append(backup)
        }
        return result
    }

    /// One-time news for people who used the app when it wrote plain .txt
    /// files. Dismissal persists via `triageIntroShown`.
    @ViewBuilder
    private var triageIntroNotice: some View {
        if !appState.state.state.triageIntroShown {
            notice(
                symbol: "sparkles",
                title: "New: your notes have titles and folders",
                detail: "Rapture now sorts them into Notes, Links and Meetings. To go back to plain text files, open Settings > Advanced.",
                onDismiss: { appState.state.update { $0.triageIntroShown = true } }
            )
        }
    }

    // MARK: - The last note

    @ViewBuilder
    private var lastNote: some View {
        if let last = appState.activity.lastNote, let path = last.path {
            let note = URL(fileURLWithPath: path)
            let title = NoteWords.title(of: note)
            HStack(alignment: .center, spacing: 8) {
                Button { NoteOpener.open(note) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "doc.text")
                            .frame(width: 16)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("Last note, \(NoteWords.ago(last.at)). \(todayWords)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open this note")
                .accessibilityLabel("Open the last note: \(title), \(NoteWords.ago(last.at))")

                Button { NoteOpener.showInFinder(note) } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
                .accessibilityLabel("Show the last note in Finder")
            }
            Divider()
        }
    }

    private var todayWords: String {
        let count = appState.state.state.displayedTodayCount(at: Date())
        return count == 0 ? "" : "\(count) today."
    }

    // MARK: - Items

    @ViewBuilder
    private func actions(status: MenuBarStatus.Line) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let folder = appState.settings.settings.outputFolder {
                Button { NSWorkspace.shared.open(folder) } label: {
                    rowLabel("Open Notes Folder", symbol: "folder", detail: FolderWords.name(of: folder))
                }
                .buttonStyle(.plain)
                .help(folder.path(percentEncoded: false))
            }

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "activity")
            } label: {
                rowLabel("Activity…", symbol: "clock.arrow.circlepath")
            }
            .buttonStyle(.plain)

            // While "Paused." is the status, Resume is the button under it.
            if status.kind != .paused, status.kind != .nothingOn {
                let paused = appState.settings.settings.paused
                Button {
                    appState.settings.update { $0.paused.toggle() }
                } label: {
                    rowLabel(paused ? "Resume Rapture" : "Pause Rapture", symbol: paused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.plain)
            }

            Button {
                openSettings()
            } label: {
                rowLabel("Settings…", symbol: "gearshape")
            }
            .buttonStyle(.plain)
            .keyboardShortcut(",", modifiers: .command)

            Button(action: { NSApp.terminate(nil) }) {
                rowLabel("Quit Rapture", symbol: "power")
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    @ViewBuilder
    private func rowLabel(_ text: String, symbol: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 16)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(text)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    /// An iPhone note waiting this long for iCloud gets a menu warning.
    static let relayStuckWarning: TimeInterval = 10 * 60

    /// Settings always opens on General from the menu, rather than on
    /// whichever tab was last left open.
    private func openSettings() {
        appState.settingsTab = .general
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "settings")
    }
}
