import AppKit
import SwiftUI

/// The Activity window: what the app did, newest first, plus anything still
/// wrong. Read from `ActivityLog` (local file, titles and paths only). Its own
/// window, not a Settings tab: it is a record, not a setting, and a sixth tab
/// no longer fit the Settings tab bar.
struct ActivityView: View {
    @Environment(AppState.self) private var appState
    @State private var confirmClear = false
    @State private var undoError: String?

    var body: some View {
        Form {
            if !appState.errors.isEmpty {
                Section {
                    ForEach(appState.errors.sorted { $0.at > $1.at }, id: \.source) { error in
                        ProblemRow(error: error)
                    }
                    Button("Dismiss All") { appState.dismissAllErrors() }
                } header: {
                    Text("Needs your attention")
                }
            }

            Section {
                if appState.activity.recent.isEmpty {
                    SettingHelp("Nothing yet. Every note, reminder and problem shows up here.")
                } else {
                    if let undoError {
                        SettingStatus(tone: .problem, text: undoError)
                    }
                    let undone = appState.activity.undoneIDs
                    ForEach(appState.activity.recent) { event in
                        ActivityRow(
                            event: event,
                            undone: undone.contains(event.id),
                            onUndo: { undoError = appState.undoHandoff(event) }
                        )
                    }
                }
            } header: {
                Text("What Rapture did")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    SettingHelp("This list stays on this Mac. It keeps titles and places, never the words of a note.")
                    Spacer()
                    Button("Clear the List…") { confirmClear = true }
                        .disabled(appState.activity.recent.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 420, idealHeight: 560)
        .task {
            // LSUIElement quirk: bring the window to front when opened from the menu bar.
            NSApp.activate(ignoringOtherApps: true)
        }
        .confirmationDialog("Clear this list?", isPresented: $confirmClear) {
            Button("Clear the List", role: .destructive) { appState.activity.clear() }
        } message: {
            Text("Your notes stay where they are.")
        }
    }
}

/// One open problem, told the same way as in the menu.
private struct ProblemRow: View {
    let error: ErrorRecord

    var body: some View {
        let words = ProblemWords(error)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(words.title)
                    .fixedSize(horizontal: false, vertical: true)
                SettingHelp(words.detail)
                Text(NoteWords.ago(error.at).capitalizedFirst)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            // "See What Happened…" would only open this window again.
            if let fix = words.fix, fix != .activity {
                FixButton(fix: fix)
            }
        }
    }
}

private struct ActivityRow: View {
    let event: ActivityEvent
    let undone: Bool
    let onUndo: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.symbol(event.kind))
                .foregroundStyle(Self.tint(event.kind))
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(NoteWords.title(of: event.summary))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text("\(event.source.displayName), \(event.at.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if event.undo != nil {
                if undone {
                    Text("Removed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Undo", action: onUndo)
                        .buttonStyle(.borderless)
                        .help(event.undo?.kind == .reminder ? "Delete this reminder" : "Delete this calendar event")
                }
            }
            if let path = event.path, FileManager.default.fileExists(atPath: path) {
                let url = URL(fileURLWithPath: path)
                if !url.hasDirectoryPath {
                    Button("Open") { NoteOpener.open(url) }
                        .buttonStyle(.borderless)
                }
                Button { NoteOpener.showInFinder(url) } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func symbol(_ kind: ActivityEvent.Kind) -> String {
        switch kind {
        case .filed: return "doc.text"
        case .meetingFiled, .meetingUpdated: return "person.2"
        case .queued: return "tray.and.arrow.down"
        case .failed, .gaveUp, .attachmentMissing, .warning: return "exclamationmark.triangle"
        case .attachmentRecovered: return "paperclip"
        case .reminderCreated: return "checklist"
        case .eventCreated: return "calendar"
        case .enriched: return "link"
        case .info: return "info.circle"
        }
    }

    static func tint(_ kind: ActivityEvent.Kind) -> Color {
        switch kind {
        case .failed, .gaveUp, .attachmentMissing, .warning: return .orange
        default: return .secondary
        }
    }
}
