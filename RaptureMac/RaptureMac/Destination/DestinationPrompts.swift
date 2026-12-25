import AppKit

/// The real dialogs behind `DestinationChangeFlow` and the relocation consent
/// (`NSAlert`, the `AutomationPrompt` pattern). Never used under tests: every
/// caller that tests exercise takes the prompts as injected closures.
@MainActor
enum DestinationPrompts {

    static func containment(folder: URL, suggestedName: String, problem: String?) -> DestinationChangeFlow.ContainmentAnswer {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Make a folder for Rapture's notes?"
        var info = "“\(folder.lastPathComponent)” has your own files in it. With a folder of its own, Rapture's notes don't mix with them."
        if let problem { info = problem + "\n\n" + info }
        alert.informativeText = info
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = suggestedName
        alert.accessoryView = field
        alert.addButton(withTitle: "Make the Folder")
        alert.addButton(withTitle: "Save Them Here Anyway")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .contain(name: field.stringValue)
        case .alertSecondButtonReturn: return .useFolder
        default: return .cancel
        }
    }

    static func consent(plan: OutputFolderMigrator.Plan, from old: URL, to new: URL) async -> AppState.RelocationChoice {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        let notes = plan.noteCount == 1 ? "1 note" : "\(plan.noteCount) notes"
        alert.messageText = "Move your notes too?"
        var info = "You have \(notes) in “\(FolderWords.name(of: old))”. New notes go to “\(FolderWords.name(of: new))”."
        if plan.collisionCount > 0 {
            info += "\n\n\(NoteWords.count(plan.collisionCount, "file has", "files have")) the same name as one that is already there. Both are kept: Rapture adds a number to the name."
        }
        info += "\n\nNotes you leave stay where they are, and Rapture no longer keeps track of them."
        alert.informativeText = info
        alert.addButton(withTitle: plan.noteCount == 1 ? "Move It" : "Move Them")
        alert.addButton(withTitle: plan.noteCount == 1 ? "Leave It There" : "Leave Them There")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .move
        case .alertSecondButtonReturn: return .leaveBehind
        default: return .cancel
        }
    }
}
