import AppKit
import SwiftUI
import XCTest
@testable import Rapture

/// Draws every screen, in every state that matters, from sample data. Skipped
/// unless a folder is given, so a normal test run draws nothing:
///
///     TEST_RUNNER_RAPTURE_PICTURES_DIR=/tmp/pictures \
///     TEST_RUNNER_CFFIXED_USER_HOME=/tmp/sample-home \
///     xcodebuild … test -only-testing:RaptureMacTests/UIPictureTests
///
/// The second line gives the app an empty home folder, so the places it finds
/// (vaults, synced folders) are the sample's and not this Mac's.
@MainActor
final class UIPictureTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try XCTSkipIf(UIPicture.folder == nil, "pictures are opt-in")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - Sample data

    private struct Sample {
        let app: AppState
        let ai: AITriageService
        let transcripts: TranscriptDispatchService
        let updater: UpdaterController
    }

    private func sample(new: Bool = false, aiProblem: String? = nil) throws -> Sample {
        let support = root.appendingPathComponent(UUID().uuidString)
        let events = FakeEventKitClient()
        events.fakeTargets = [
            .reminder: [HandoffTarget(id: "a", title: "Reminders"), HandoffTarget(id: "b", title: "Family")],
            .event: [HandoffTarget(id: "c", title: "Home"), HandoffTarget(id: "d", title: "Work")]
        ]
        let app = AppState(supportDirectory: support, eventKit: events, credentials: FakeCredentialStore())
        app.permissionState = .ok
        app.relayStatus = .watching
        app.triageStatus = .watching
        if !new {
            app.settings.update { $0.outputFolder = URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes", isDirectory: true) }
            let note = try note("2026-12-25 Rent is due on the 5th")
            app.activity.record(.filed, source: .iMessage, "2026-12-25 Rent is due on the 5th", path: note)
            app.state.update {
                $0.setup = nil
                $0.destinationChoicePending = false
                $0.todayCount = 3
                $0.todayDate = Date()
                $0.lastCaptureAt = Date()
            }
        }
        let engine = FakeAITriageEngine(kind: .apple)
        if let aiProblem { engine.availabilityResult = .unavailable(reason: aiProblem) }
        return Sample(
            app: app,
            ai: AITriageService(appState: app, appleEngine: engine),
            transcripts: TranscriptDispatchService(
                appState: app, ledger: TranscriptDispatchLedger(stateStore: app.state), launcher: FakeTranscriptSessionLauncher()),
            // No pauses, so a wait has already lasted its thirty seconds.
            updater: UpdaterController(updates: UpdateCoordinator(work: app.work, sleep: { _ in })))
    }

    private func note(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name + ".md")
        try "x".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func dress(_ view: some View, _ s: Sample) -> some View {
        view.environment(s.app).environment(s.ai).environment(s.transcripts).environment(s.updater)
    }

    // MARK: - Menu

    private func menu(_ name: String, dark: Bool = false, _ s: Sample) async throws {
        let view = dress(MenuBarView(), s)
        try await UIPicture.save(view, size: UIPicture.fittingSize(view, width: 320), name: name, dark: dark)
    }

    func testMenu() async throws {
        try await menu("menu-1-working", sample())
        try await menu("menu-1-working-dark", dark: true, sample())
        try await menu("menu-2-new-user", {
            let s = try sample(new: true)
            s.app.settings.update { $0.outputFolder = URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes") }
            s.app.state.update { $0.setup?.status = .finished; $0.destinationChoicePending = false }
            return s
        }())

        var s = try sample()
        s.app.permissionState = .fullDiskAccessRequired
        try await menu("menu-3-no-full-disk-access", s)
        try await menu("menu-3-no-full-disk-access-dark", dark: true, s)

        s = try sample(new: true)
        s.app.permissionState = .fullDiskAccessRequired
        try await menu("menu-3-setup-not-finished", s)

        s = try sample()
        s.app.automationPermissionState = .required
        s.app.recordError("Your Mac is blocking the “✅ Saved” replies.", source: .reply)
        try await menu("menu-4-replies-blocked", s)

        s = try sample()
        s.app.settings.update { $0.paused = true }
        try await menu("menu-5-paused", s)

        s = try sample()
        s.app.destinationOffline = true
        s.app.queuedCaptureCount = 3
        try await menu("menu-6-drive-missing", s)

        s = try sample()
        s.app.recordError("You don’t have permission to save the file “2026-12-25 Rent is due.md” in the folder “Notes”.", at: Date().addingTimeInterval(-300))
        s.app.recordError("1 photo or file for “Whiteboard” hasn't reached this Mac yet. Rapture keeps trying.", source: .attachments)
        try await menu("menu-7-save-error", s)

        s = try sample()
        s.app.relayStatus = .waitingForDownload(count: 1)
        s.app.relayWaitingSince = Date().addingTimeInterval(-15 * 60)
        try await menu("menu-8-iphone-note-stuck", s)

        s = try sample()
        s.app.settings.update { $0.readMessages = false }
        s.app.permissionState = .notNeeded
        s.app.state.update { $0.relayFiledRecords = [RelayFiledEntry(relayFilename: "a.txt", filedAt: Date())] }
        s.app.relayStatus = .waitingForFolder
        try await menu("menu-8-icloud-off", s)

        s = try sample()
        s.app.permissionState = .unknown
        try await menu("menu-0-starting", s)

        s = try sample()
        s.app.settings.update { $0.vaultBackupWarningsEnabled = true }
        s.app.backupHealth = .atRisk(since: Date().addingTimeInterval(-3 * 86_400), uncommitted: 27, unpushed: 0)
        try await menu("menu-9-backup-behind", s)

        s = try sample()
        s.app.state.update { $0.triageIntroShown = false }
        try await menu("menu-10-updater-notice", s)

        s = try sample()
        s.app.settings.update { $0.readMessages = false; $0.relayEnabled = false }
        s.app.permissionState = .notNeeded
        try await menu("menu-11-nothing-on", s)

        s = try sample()
        s.app.settings.update { $0.outputFolder = AppSupportDirectory.defaultOutputFolder }
        try await menu("menu-12-obsidian-offer", s)
    }

    // MARK: - Settings

    /// The chosen tab has no name in these pictures: macOS draws the tabs into
    /// the title bar, and a drawn window has none. In the app the name is there.
    func testSettings() async throws {
        for (tab, name) in [(SettingsTab.general, "general"), (.phone, "phone"), (.extras, "extras"), (.advanced, "advanced")] {
            for dark in [false, true] {
                let s = try sample()
                s.app.settingsTab = tab
                s.app.backupHealth = .notARepo
                s.app.settings.update {
                    $0.allowedHandles = ["+15555550123", "friend@example.com"]
                    $0.allowedNames = ["+15555550123": "Sam Rivera"]
                }
                try await UIPicture.save(
                    dress(SettingsView(), s), size: CGSize(width: 640, height: 600),
                    name: "settings-\(name)" + (dark ? "-dark" : ""), dark: dark)
            }
        }
        let on = try sample()
        on.app.settings.update {
            $0.aiTriageEnabled = true; $0.linkEnrichmentEnabled = true
            $0.remindersHandoffEnabled = true; $0.calendarHandoffEnabled = true
        }
        on.app.handoffLastError = HandoffEnableFlow.notAllowed(.reminder)
        try await UIPicture.save(dress(SettingsTriageView(), on), size: CGSize(width: 600, height: 720), name: "settings-extras-all-on")
        on.app.backupHealth = .atRisk(since: Date().addingTimeInterval(-3 * 86_400), uncommitted: 27, unpushed: 2)
        try await UIPicture.save(dress(SettingsAdvancedView(), on), size: CGSize(width: 600, height: 1500), name: "settings-advanced-full")

        let noAI = try sample(aiProblem: AIWords.appleIntelligenceOff)
        noAI.app.settings.update { $0.aiTriageEnabled = true }
        try await UIPicture.save(dress(SettingsTriageView(), noAI), size: CGSize(width: 600, height: 560), name: "settings-extras-not-available")
        noAI.app.settings.update { $0.triageMode = .raw }
        try await UIPicture.save(dress(SettingsTriageView(), noAI), size: CGSize(width: 600, height: 560), name: "settings-extras-plain-text")

        let trouble = try sample()
        trouble.app.permissionState = .fullDiskAccessRequired
        trouble.app.automationPermissionState = .required
        trouble.app.relayStatus = .waitingForDownload(count: 2)
        trouble.app.relayWaitingSince = Date().addingTimeInterval(-15 * 60)
        try await UIPicture.save(dress(SettingsPhoneView(), trouble), size: CGSize(width: 600, height: 700), name: "settings-phone-problems")

        let messagesOff = try sample()
        messagesOff.app.settings.update { $0.readMessages = false }
        messagesOff.app.permissionState = .notNeeded
        try await UIPicture.save(dress(SettingsPhoneView(), messagesOff), size: CGSize(width: 600, height: 620), name: "settings-phone-messages-off")

        let offline = try sample()
        offline.app.destinationOffline = true
        offline.app.queuedCaptureCount = 2
        offline.app.relocationStatus = .failed("There isn't enough space there. Your notes need 2 GB and 1 GB is free.")
        try await UIPicture.save(dress(SettingsGeneralView(), offline), size: CGSize(width: 600, height: 560), name: "settings-general-problems")
        try await UIPicture.save(dress(SettingsIntegrationsView().padding(20), sample()), size: CGSize(width: 600, height: 900), name: "settings-assistants")
    }

    // MARK: - Setup

    private func setup(_ name: String, _ step: SetupStep, dark: Bool = false, settle: Duration = .milliseconds(900), _ change: (AppState) -> Void = { _ in }) async throws {
        let s = try sample(new: true)
        SetupFlow.go(to: step, appState: s.app)
        change(s.app)
        try await UIPicture.save(dress(SetupView(), s), size: SetupView.size, name: name, dark: dark, settle: settle)
    }

    func testSetup() async throws {
        for dark in [false, true] {
            let end = dark ? "-dark" : ""
            try await setup("setup-1-welcome" + end, .welcome, dark: dark)
            try await setup("setup-2-full-disk-access" + end, .fullDiskAccess, dark: dark) { $0.permissionState = .fullDiskAccessRequired }
            try await setup("setup-3-folder" + end, .folder, dark: dark) { $0.setupCameBackAfterRestart = true }
            try await setup("setup-4-test-waiting" + end, .test, dark: dark)
            try await setup("setup-5-done" + end, .done, dark: dark) { $0.settings.update { $0.outputFolder = URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes") } }
        }
        try await setup("setup-1-welcome-iphone-only", .welcome) { $0.settings.update { $0.readMessages = false }; $0.permissionState = .notNeeded }
        try await setup("setup-2-full-disk-access-on", .fullDiskAccess)
        try await setup("setup-3-folder-again", .folder) {
            $0.settings.update { $0.outputFolder = URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes") }
            $0.state.update { $0.destinationChoicePending = false }
        }
        try await setup("setup-4-test-iphone-only", .test) { $0.settings.update { $0.readMessages = false }; $0.permissionState = .notNeeded }
        try await setup("setup-4-test-not-allowed", .test) { $0.permissionState = .fullDiskAccessRequired }
        try await setup("setup-5-done-not-allowed", .done) {
            $0.permissionState = .fullDiskAccessRequired
            $0.settings.update { $0.outputFolder = URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes") }
        }

        // The note arrives while the window is open.
        let s = try sample(new: true)
        s.app.settings.update { $0.outputFolder = URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes") }
        let arrived = try note("2026-12-25 Hey Rapture, it works")
        s.app.activity.record(.filed, source: .iMessage, "2026-12-25 Hey Rapture, it works", path: arrived)
        SetupFlow.go(to: .test, appState: s.app)
        try await UIPicture.save(
            dress(SetupView(testStartedAt: Date().addingTimeInterval(-10)), s), size: SetupView.size, name: "setup-4-test-it-works")
    }

    // MARK: - Updates

    /// A version is ready; `waiting` is after Install, with a note in hand.
    private func updateSample(waiting: Bool) throws -> Sample {
        let s = try sample()
        s.updater.updates.checksAutomatically = { true }
        s.updater.updates.found("1.0.999", secondsAfterStart: nil)
        if waiting {
            s.app.work.begin(.notes)
            XCTAssertTrue(s.updater.updates.holdRestart(until: {}))
        }
        return s
    }

    func testUpdates() async throws {
        for dark in [false, true] {
            let end = dark ? "-dark" : ""
            // The icon as it is, and with the mark, large enough to judge.
            let bar = HStack(spacing: 28) {
                Image("MenuBarIcon")
                Image(nsImage: UpdateMark.icon)
            }
            .foregroundStyle(.primary)
            .padding(12)
            try await UIPicture.save(bar, size: CGSize(width: 110, height: 44), name: "update-1-icon-and-mark" + end, dark: dark)
            try await menu("update-2-menu-ready" + end, dark: dark, updateSample(waiting: false))
            try await menu("update-3-menu-waiting" + end, dark: dark, updateSample(waiting: true))

            let long = try updateSample(waiting: true)
            while !long.updater.updates.offersQuit { await Task.yield() }
            var window = dress(UpdateWaitView(), long)
            try await UIPicture.save(window, size: UIPicture.fittingSize(window, width: 440), name: "update-5-way-out" + end, dark: dark)
            long.app.work.begin(.folderMove)
            window = dress(UpdateWaitView(), long)
            try await UIPicture.save(window, size: UIPicture.fittingSize(window, width: 440), name: "update-6-way-out-of-a-move" + end, dark: dark)

            // A warning about notes comes before the update.
            let warned = try updateSample(waiting: false)
            warned.app.permissionState = .fullDiskAccessRequired
            try await menu("update-4-menu-warning-first" + end, dark: dark, warned)
        }
    }

    // MARK: - Windows and alerts

    func testWindows() async throws {
        var s = try sample()
        s.app.permissionState = .fullDiskAccessRequired
        var view = dress(PermissionsView(), s)
        try await UIPicture.save(view, size: UIPicture.fittingSize(view, width: 520), name: "window-full-disk-access")
        s = try sample()
        s.app.automationPermissionState = .required
        view = dress(PermissionsView(), s)
        try await UIPicture.save(view, size: UIPicture.fittingSize(view, width: 520), name: "window-replies-permission")

        s = try sample(new: true)
        try await UIPicture.save(dress(ActivityView(), s), size: CGSize(width: 620, height: 420), name: "window-activity-empty")
        s = try sample()
        let path = try note("2026-12-25 Ideas for the garden")
        s.app.activity.record(.filed, source: .iPhoneApp, "2026-12-25 Ideas for the garden", path: path)
        s.app.activity.record(.reminderCreated, source: .app, "Made a reminder: Call the bank", undo: .init(kind: .reminder, identifier: "x"))
        s.app.activity.record(.queued, source: .iMessage, "“Pick up the parcel” is safe on this Mac and waits for your notes folder.")
        s.app.activity.record(.failed, source: .iMessage, "“Buy milk” couldn't be saved. The disk is full. Rapture tries again every minute.")
        s.app.activity.record(.attachmentMissing, source: .iMessage, "1 photo or file for “Whiteboard” hasn't reached this Mac yet. Rapture keeps trying.")
        s.app.activity.record(.meetingFiled, source: .iPhoneApp, "2026-12-25 Budget planning (meeting transcript)", path: path)
        s.app.recordError("The disk is full", source: .capture)
        s.app.recordError("“Budget planning” is saved, but its recording isn't here yet. Rapture keeps trying.", source: .relay)
        try await UIPicture.save(dress(ActivityView(), s), size: CGSize(width: 620, height: 860), name: "window-activity")
        try await UIPicture.save(dress(ActivityView(), s), size: CGSize(width: 620, height: 860), name: "window-activity-dark", dark: true)
    }

    func testAlerts() throws {
        try UIPicture.saveAlert(name: "alert-replies", answer: .alertFirstButtonReturn) { _ = AutomationPrompt.showPrePrompt() }
        try UIPicture.saveAlert(name: "alert-replies-blocked", answer: .alertSecondButtonReturn) { AutomationPrompt.showDenied() }
        try UIPicture.saveAlert(name: "alert-reminders", answer: .alertSecondButtonReturn) { _ = HandoffPrompt.showPrePrompt(kind: .reminder) }
        try UIPicture.saveAlert(name: "alert-calendar", answer: .alertSecondButtonReturn) { _ = HandoffPrompt.showPrePrompt(kind: .event) }
        try UIPicture.saveAlert(name: "alert-reminders-blocked", answer: .alertSecondButtonReturn) { HandoffPrompt.showDenied(kind: .reminder) }
        try UIPicture.saveAlert(name: "alert-subfolder", answer: .alertThirdButtonReturn) {
            _ = DestinationPrompts.containment(folder: URL(fileURLWithPath: "/Users/anna/Documents/My Notes"), suggestedName: "Rapture Inbox", problem: nil)
        }
        let plan = OutputFolderMigrator.Plan(noteCount: 12, collisionCount: 1)
        try UIPicture.saveAlert(name: "alert-move-notes", answer: .alertThirdButtonReturn) {
            Task { _ = await DestinationPrompts.consent(plan: plan, from: URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes"), to: URL(fileURLWithPath: "/Users/anna/Documents/My Notes/Rapture Inbox")) }
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        }
    }
}
