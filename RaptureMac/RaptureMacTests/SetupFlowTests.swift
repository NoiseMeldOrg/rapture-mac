import XCTest
@testable import Rapture

/// The first-run window's rules: who sees it, what a restart in the middle
/// does, what skipping and closing mean, and that nobody who was already using
/// the app meets it by surprise.
@MainActor
final class SetupFlowTests: XCTestCase {

    private let fm = FileManager.default
    private var root: URL!
    private var sidecarSnapshot: Data??

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("setup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let sidecar = try AppSupportDirectory.url().appendingPathComponent("output-folder.path")
        sidecarSnapshot = .some(fm.fileExists(atPath: sidecar.path) ? try Data(contentsOf: sidecar) : nil)
    }

    override func tearDownWithError() throws {
        let sidecar = try AppSupportDirectory.url().appendingPathComponent("output-folder.path")
        if case .some(let data) = sidecarSnapshot {
            if let data { try data.write(to: sidecar) } else { try? fm.removeItem(at: sidecar) }
        }
        if let root, fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    }

    private func support(_ name: String) -> URL { root.appendingPathComponent(name) }

    private func write(_ json: String, to file: String, in support: URL) throws {
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try json.write(to: support.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    private func atLaunch(_ app: AppState) -> SetupStep? {
        SetupFlow.stepAtLaunch(progress: app.state.state.setup, permission: app.permissionState)
    }

    // MARK: - A new user

    func testANewUserStartsAtTheWelcomeAndWalksEveryStep() {
        let app = AppState(supportDirectory: support("new"))
        app.permissionState = .fullDiskAccessRequired
        XCTAssertEqual(atLaunch(app), .welcome)

        var walked: [SetupStep] = []
        var step: SetupStep? = .welcome
        while let now = step {
            walked.append(now)
            step = SetupFlow.next(after: now, readMessages: true)
        }
        XCTAssertEqual(walked, [.welcome, .fullDiskAccess, .folder, .test, .done])
        XCTAssertEqual(SetupFlow.previous(before: .folder, readMessages: true), .fullDiskAccess)
        XCTAssertNil(SetupFlow.previous(before: .welcome, readMessages: true))

        SetupFlow.finish(appState: app)
        XCTAssertNil(atLaunch(AppState(supportDirectory: support("new"))), "finished is finished")
    }

    func testTheFolderIsNotMadeBeforeTheQuestionButANoteNeverWaits() {
        let app = AppState(supportDirectory: support("folder"))
        XCTAssertTrue(SetupFlow.holdsDefaultFolder(appState: app))
        XCTAssertNil(app.settings.settings.outputFolder)
        // What the pipeline does when something arrives first.
        app.settings.ensureDefaultOutputFolder()
        XCTAssertNotNil(app.settings.settings.outputFolder)
        XCTAssertTrue(app.state.state.destinationChoicePending, "the question is still open")
    }

    // MARK: - A restart in the middle

    func testTurningOnFullDiskAccessComesBackOnTheNextStep() {
        let app = AppState(supportDirectory: support("restart"))
        SetupFlow.go(to: .fullDiskAccess, appState: app)

        let relaunched = AppState(supportDirectory: support("restart"))
        relaunched.permissionState = .ok
        XCTAssertEqual(atLaunch(relaunched), .folder)

        let notYet = AppState(supportDirectory: support("restart"))
        notYet.permissionState = .fullDiskAccessRequired
        XCTAssertEqual(atLaunch(notYet), .fullDiskAccess, "restarted without the permission: same step")
    }

    func testARestartOnAnyOtherStepComesBackToIt() {
        for step in SetupStep.allCases where step != .fullDiskAccess {
            let progress = SetupProgress(step: step, status: .open)
            XCTAssertEqual(SetupFlow.stepAtLaunch(progress: progress, permission: .ok), step)
        }
    }

    func testClosingAfterGoingToSystemSettingsComesBackOnlyOnceItWorked() {
        let app = AppState(supportDirectory: support("closed-waiting"))
        app.permissionState = .fullDiskAccessRequired
        SetupFlow.go(to: .fullDiskAccess, appState: app)
        SetupFlow.close(appState: app, openedSystemSettings: true)
        XCTAssertEqual(app.state.state.setup?.status, .waitingForRestart)

        let without = AppState(supportDirectory: support("closed-waiting"))
        without.permissionState = .fullDiskAccessRequired
        XCTAssertNil(atLaunch(without), "closed means closed")
        let with = AppState(supportDirectory: support("closed-waiting"))
        with.permissionState = .ok
        XCTAssertEqual(atLaunch(with), .folder)
    }

    // MARK: - Closing and skipping

    func testClosingEarlyStopsItOpeningAndTheMenuOffersToContinue() {
        let app = AppState(supportDirectory: support("closed"))
        app.permissionState = .fullDiskAccessRequired
        SetupFlow.close(appState: app, openedSystemSettings: false)
        XCTAssertNil(atLaunch(app))
        XCTAssertNotNil(app.settings.settings.outputFolder, "notes have somewhere to go")
        XCTAssertFalse(app.state.state.destinationChoicePending)
        XCTAssertFalse(app.state.state.defaultDestinationNudgeDismissed, "the menu can still offer a vault")
        XCTAssertEqual(app.statusLine.fix, .continueSetup)

        SetupFlow.resume(appState: app)
        XCTAssertEqual(app.state.state.setup, SetupProgress(step: .welcome, status: .open))
    }

    func testContinueGoesToFullDiskAccessWhenThatWasSkipped() {
        let app = AppState(supportDirectory: support("skipped"))
        app.permissionState = .fullDiskAccessRequired
        SetupFlow.go(to: .test, appState: app)
        SetupFlow.close(appState: app, openedSystemSettings: false)
        SetupFlow.resume(appState: app)
        XCTAssertEqual(app.state.state.setup?.step, .fullDiskAccess)
    }

    func testClosingTheWindowAfterDoneChangesNothing() {
        let app = AppState(supportDirectory: support("done"))
        SetupFlow.finish(appState: app)
        SetupFlow.close(appState: app, openedSystemSettings: true)
        XCTAssertEqual(app.state.state.setup?.status, .finished)
    }

    func testThePermissionWindowOpensByItselfOnlyForSomeoneWhoseTextsWereSaved() {
        func opens(_ progress: SetupProgress?, before: Bool, _ permission: AppState.PermissionState = .fullDiskAccessRequired) -> Bool {
            SetupFlow.opensPermissionWindow(permission: permission, progress: progress, hasReadMessagesBefore: before)
        }
        XCTAssertTrue(opens(nil, before: false), "from before setup: as it always was")
        XCTAssertFalse(opens(SetupProgress(), before: false), "setup asks")
        XCTAssertFalse(opens(SetupProgress(step: .done, status: .finished), before: false), "skipped: not at every launch")
        XCTAssertTrue(opens(SetupProgress(step: .done, status: .finished), before: true), "it was lost")
        XCTAssertFalse(opens(nil, before: true, .ok))
        XCTAssertFalse(opens(nil, before: true, .notNeeded))
    }

    // MARK: - Only the iPhone app

    func testAnIPhoneOnlyUserSkipsFullDiskAccessAndIsNotWarned() {
        let app = AppState(supportDirectory: support("iphone"))
        SetupFlow.setReadMessages(false, appState: app)
        XCTAssertEqual(SetupFlow.steps(readMessages: false), [.welcome, .folder, .test, .done])
        XCTAssertEqual(SetupFlow.next(after: .welcome, readMessages: false), .folder)
        XCTAssertEqual(SetupFlow.previous(before: .folder, readMessages: false), .welcome)

        let relaunched = AppState(supportDirectory: support("iphone"))
        XCTAssertFalse(relaunched.settings.settings.readMessages, "the answer is remembered")
        relaunched.permissionState = .notNeeded // what the pipeline sets for it
        XCTAssertEqual(relaunched.statusLine.kind, .capturing)
        XCTAssertFalse(SetupFlow.opensPermissionWindow(
            permission: relaunched.permissionState, progress: nil, hasReadMessagesBefore: true))
        XCTAssertEqual(
            SetupFlow.stepAtLaunch(progress: SetupProgress(step: .fullDiskAccess, status: .open), permission: .notNeeded), .folder)
    }

    // MARK: - People who already use the app

    func testAnUpdaterNeverSeesSetup() throws {
        let dir = support("updater")
        try write(#"{"chatDbWatermark": 4182, "triageIntroShown": true, "launchAtLoginSeeded": true}"#, to: "state.json", in: dir)
        try write(#"{"outputFolder": "file:///Users/anna/Documents/Rapture%20Notes/", "replyMode": "errorsOnly"}"#, to: "settings.json", in: dir)
        let app = AppState(supportDirectory: dir)
        XCTAssertNil(app.state.state.setup)
        for permission in [AppState.PermissionState.ok, .fullDiskAccessRequired, .unknown] {
            app.permissionState = permission
            XCTAssertNil(atLaunch(app))
        }
        XCTAssertFalse(SetupFlow.holdsDefaultFolder(appState: app))
        XCTAssertTrue(app.settings.settings.readMessages)
        XCTAssertEqual(app.settings.settings.replyMode, .errorsOnly)
    }

    func testAnUpdaterWhoseStateFileIsLostIsNotANewUser() throws {
        let dir = support("lost-state")
        try write(#"{"outputFolder": "file:///Users/anna/Documents/Rapture%20Notes/"}"#, to: "settings.json", in: dir)
        let app = AppState(supportDirectory: dir)
        XCTAssertNil(app.state.state.setup)
        XCTAssertFalse(app.state.state.destinationChoicePending)
    }

    func testSomeoneStillInTheOldFirstRunWindowsContinuesInSetup() throws {
        let dir = support("old-first-run")
        try write(#"{"chatDbWatermark": 0, "destinationChoicePending": true}"#, to: "state.json", in: dir)
        let app = AppState(supportDirectory: dir)
        app.permissionState = .fullDiskAccessRequired
        XCTAssertEqual(atLaunch(app), .fullDiskAccess)
        app.permissionState = .ok
        XCTAssertEqual(atLaunch(app), .folder)
    }

    /// Installed a recent version, sends notes only with the iPhone app, never
    /// turned on Full Disk Access: the old folder question is still open.
    func testAnIPhoneOnlyUserOfAnOlderVersionNeverSeesSetup() throws {
        let saved = #""lastCaptureAt": "2026-12-24T10:00:00Z", "relayFiledRecords": [{"relayFilename": "2026-12-24T10-00-00Z Garden.txt", "filedAt": "2026-12-24T10:00:00Z"}]"#
        let cases = [
            ("notes", "file:///Users/anna/Garden%20Notes/", saved),
            ("notes-in-default", AppSupportDirectory.defaultOutputFolder.absoluteString, saved),
            ("picked-folder", "file:///Users/anna/Garden%20Notes/", #""todayCount": 0"#),
        ]
        for (name, folder, state) in cases {
            let dir = support("iphone-user-\(name)")
            try write("{\"chatDbWatermark\": 0, \"destinationChoicePending\": true, \(state)}", to: "state.json", in: dir)
            try write("{\"outputFolder\": \"\(folder)\"}", to: "settings.json", in: dir)
            let app = AppState(supportDirectory: dir)
            for permission in [AppState.PermissionState.fullDiskAccessRequired, .ok] {
                app.permissionState = permission
                XCTAssertNil(atLaunch(app), name)
            }
            app.permissionState = .fullDiskAccessRequired
            XCTAssertNotEqual(app.statusLine.kind, .setupUnfinished, "\(name): it is set up")
            XCTAssertTrue(SetupFlow.opensPermissionWindow(
                permission: .fullDiskAccessRequired, progress: app.state.state.setup, hasReadMessagesBefore: false),
                "\(name): the window they know, with its iPhone-only button")

            // Even if they run setup, their folder is there and chosen.
            let offers = FolderOffer.offers(
                current: app.settings.settings.outputFolder, standard: URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes"),
                detected: [place("Vault", .obsidian)], answered: !app.state.state.destinationChoicePending)
            XCTAssertEqual(FolderOffer.suggestion(in: offers)?.url, app.settings.settings.outputFolder, name)
        }
    }

    func testAFolderInUseIsAlwaysListedAndChosen() {
        let own = URL(fileURLWithPath: "/Users/anna/Garden Notes", isDirectory: true)
        let offers = FolderOffer.offers(
            current: own, standard: URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes"),
            detected: [place("Vault", .obsidian)], answered: false)
        XCTAssertEqual(offers.first?.url, own)
        XCTAssertEqual(FolderOffer.suggestion(in: offers)?.kind, .current)
    }

    /// Notes from the iPhone app are saved while setup waits for Full Disk Access.
    func testTheMenuDoesNotCallItUnfinishedOnceANoteWasSaved() {
        let app = AppState(supportDirectory: support("saved-in-setup"))
        app.permissionState = .fullDiskAccessRequired
        app.state.recordSuccess()
        XCTAssertEqual(app.statusLine.kind, .fullDiskAccessNeeded)
        XCTAssertEqual(app.statusLine.fix, .continueSetup)
    }

    func testAnUnknownStepFromANewerVersionLeavesTheRestOfTheFileAlone() throws {
        let json = #"{"chatDbWatermark": 77, "setup": {"step": "holograms", "status": "open"}, "todayCount": 4}"#
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        XCTAssertNil(state.setup)
        XCTAssertEqual(state.chatDbWatermark, 77)
        XCTAssertEqual(state.todayCount, 4)
    }

    func testRunningSetupAgainChangesNothingByItself() async throws {
        let notes = root.appendingPathComponent("My Notes", isDirectory: true)
        try fm.createDirectory(at: notes, withIntermediateDirectories: true)
        let app = AppState(supportDirectory: support("again"))
        app.settings.update { $0.outputFolder = notes; $0.replyMode = .off }
        app.state.update { $0.setup = nil; $0.destinationChoicePending = false; $0.chatDbWatermark = 9 }
        app.permissionState = .ok
        let before = app.settings.settings

        SetupFlow.runAgain(appState: app)
        XCTAssertEqual(app.state.state.setup?.step, .welcome)
        XCTAssertEqual(app.statusLine.kind, .capturing, "the menu doesn't call a working app unfinished")

        // Continue on the folder step, with a vault on this Mac.
        let vault = DetectedDestination(name: "Vault", path: root.appendingPathComponent("Vault"), source: .obsidian, reachable: true)
        let offers = FolderOffer.offers(
            current: notes, standard: root.appendingPathComponent("Rapture Notes"), detected: [vault],
            answered: !app.state.state.destinationChoicePending)
        let first = try XCTUnwrap(FolderOffer.suggestion(in: offers))
        XCTAssertEqual(first.kind, .current)
        let settled = await DestinationChoiceFlow.settle(first, appState: app)
        XCTAssertTrue(settled)
        SetupFlow.finish(appState: app)
        XCTAssertEqual(app.settings.settings, before)
    }

    // MARK: - Where notes go

    private func place(_ name: String, _ source: DetectedDestination.Source, reachable: Bool = true) -> DetectedDestination {
        DetectedDestination(name: name, path: URL(fileURLWithPath: "/tmp/places/\(name)"), source: source, reachable: reachable)
    }

    func testTheBestPlaceComesFirst() {
        let standard = URL(fileURLWithPath: "/Users/anna/Documents/Rapture Notes")
        let all = [place("Vault", .obsidian), place("iCloud Drive", .iCloudDrive), place("Dropbox", .dropbox)]
        let offers = FolderOffer.offers(current: nil, standard: standard, detected: all, answered: false)
        XCTAssertEqual(offers.map(\.title), ["Vault", "Rapture Notes", "iCloud Drive", "Dropbox"])
        XCTAssertEqual(FolderOffer.suggestion(in: offers)?.title, "Vault")

        let plain = FolderOffer.offers(current: nil, standard: standard, detected: [place("iCloud Drive", .iCloudDrive)], answered: false)
        XCTAssertEqual(FolderOffer.suggestion(in: plain)?.title, "Rapture Notes")

        let unplugged = FolderOffer.offers(current: nil, standard: standard, detected: [place("Vault", .obsidian, reachable: false)], answered: false)
        XCTAssertEqual(FolderOffer.suggestion(in: unplugged)?.title, "Rapture Notes", "a vault on a missing drive can't be used")
        XCTAssertEqual(unplugged.map(\.title), ["Rapture Notes", "Vault"], "but it is shown")
        for offer in offers + unplugged { PlainWords.check(offer.detail) }
    }

    func testAVaultGetsItsOwnFolderInsideWithoutAQuestion() async throws {
        let vault = root.appendingPathComponent("Vault", isDirectory: true)
        try fm.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        // The usual name is taken by something else.
        try fm.createDirectory(at: vault.appendingPathComponent("Rapture Inbox/Taxes"), withIntermediateDirectories: true)
        let app = AppState(supportDirectory: support("vault"))
        let offer = FolderOffer(kind: .vault, title: "Vault", detail: "", url: vault, available: true)
        let settled = await DestinationChoiceFlow.settle(offer, appState: app, prompt: { _, _, _ in
            XCTFail("the list already said so"); return .cancel
        }, consent: { _, _, _ in .move })
        XCTAssertTrue(settled)
        XCTAssertEqual(app.settings.settings.outputFolder?.lastPathComponent, "Rapture Inbox 2")
        XCTAssertFalse(app.state.state.destinationChoicePending)

        let again = await DestinationChoiceFlow.settle(offer, appState: app, consent: { _, _, _ in .cancel })
        XCTAssertTrue(again, "going back and on again is harmless")
        XCTAssertEqual(app.settings.settings.outputFolder?.lastPathComponent, "Rapture Inbox 2")
    }

    func testCancellingKeepsThePersonOnTheStep() async throws {
        let picked = root.appendingPathComponent("Stuff", isDirectory: true)
        try fm.createDirectory(at: picked.appendingPathComponent("Taxes"), withIntermediateDirectories: true)
        let app = AppState(supportDirectory: support("cancel"))
        let offer = FolderOffer(kind: .picked, title: "Stuff", detail: "", url: picked, available: true)
        let settled = await DestinationChoiceFlow.settle(offer, appState: app, prompt: { _, _, _ in .cancel }, consent: { _, _, _ in .move })
        XCTAssertFalse(settled)
        XCTAssertTrue(app.state.state.destinationChoicePending)
        XCTAssertNil(app.settings.settings.outputFolder)
    }

    // MARK: - The test note

    func testOnlyANoteThatArrivesAfterwardsCountsAsTheTest() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func event(_ kind: ActivityEvent.Kind, _ source: ActivityEvent.Source, _ offset: TimeInterval, _ summary: String) -> ActivityEvent {
            ActivityEvent(id: UUID(), at: start.addingTimeInterval(offset), kind: kind, source: source, summary: summary, path: nil)
        }
        // Newest first, as the log keeps them.
        let events = [
            event(.filed, .iMessage, 9, "second"),
            event(.filed, .iMessage, 5, "first"),
            event(.reminderCreated, .app, 4, "a reminder"),
            event(.failed, .iMessage, 3, "a failure"),
            event(.filed, .iMessage, -1, "older"),
        ]
        XCTAssertEqual(SetupFlow.arrival(in: events, since: start)?.summary, "first")
        XCTAssertNil(SetupFlow.arrival(in: Array(events.suffix(3)), since: start))
        XCTAssertNil(SetupFlow.arrival(in: [event(.filed, .folder, 2, "an old text file in the folder")], since: start),
                     "sorting a file that was there says nothing about the iPhone")
        XCTAssertNil(SetupFlow.arrival(in: [event(.filed, .queue, 2, "a note that waited for its drive")], since: start))
        XCTAssertEqual(SetupFlow.arrival(in: [event(.meetingFiled, .iPhoneApp, 2, "a meeting")], since: start)?.summary, "a meeting")
        XCTAssertEqual(SetupFlow.arrival(in: [event(.queued, .iMessage, 1, "waits")], since: start)?.summary, "waits",
                       "kept for a missing drive: it arrived")
    }
}
