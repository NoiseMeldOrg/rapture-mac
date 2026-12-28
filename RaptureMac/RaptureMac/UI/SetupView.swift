import AppKit
import SwiftUI

/// The first-run window: welcome, Full Disk Access, where notes go, a real
/// test, done. One job per step; every step can be skipped or closed.
/// `SetupFlow` holds the rules.
struct SetupView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var openedSystemSettings = false
    @State private var offersReopen = false
    /// The place picked on the folder step, or nil until the list is read.
    @State private var folderChoice: FolderOffer?
    @State private var movingNotes = false
    /// When the test step opened: only a later note counts as the test.
    @State private var testStartedAt: Date

    init(testStartedAt: Date = Date()) {
        _testStartedAt = State(initialValue: testStartedAt)
    }

    static let size = CGSize(width: 560, height: 520)

    private var step: SetupStep { appState.state.state.setup?.step ?? .welcome }
    private var readMessages: Bool { appState.settings.settings.readMessages }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                content
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .task { NSApp.activate(ignoringOtherApps: true) }
        .onAppear { appState.openGuides.insert(.setup) }
        .onDisappear {
            appState.openGuides.remove(.setup)
            SetupFlow.close(appState: appState, openedSystemSettings: openedSystemSettings)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            SetupWelcomeStep()
        case .fullDiskAccess:
            SetupFullDiskAccessStep(openedSettings: $openedSystemSettings, offersReopen: $offersReopen)
        case .folder:
            DestinationChoiceView(choice: $folderChoice, working: movingNotes)
        case .test:
            SetupTestStep(startedAt: testStartedAt)
        case .done:
            SetupDoneStep()
        }
    }

    // MARK: - Buttons

    private var footer: some View {
        HStack {
            if let previous = SetupFlow.previous(before: step, readMessages: readMessages) {
                Button("Back") { go(to: previous) }
                    .disabled(movingNotes)
            }
            Spacer()
            Text(progressWords)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            buttons
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch step {
        case .welcome:
            primary("Continue") { goOn() }
        case .fullDiskAccess:
            if appState.permissionState == .ok {
                primary("Continue") { goOn() }
            } else {
                Button("Skip for Now") { goOn() }
                if offersReopen {
                    Button("Reopen Rapture") { AppRelauncher.relaunch() }
                }
                primary("Open System Settings") {
                    FullDiskAccessGuide.openSystemSettings()
                    openedSystemSettings = true
                }
            }
        case .folder:
            primary("Continue") { saveFolder() }
                .disabled(folderChoice == nil || movingNotes)
        case .test:
            if SetupFlow.arrival(in: appState.activity.recent, since: testStartedAt) == nil {
                // Not the default button: Return would end the test unseen.
                Button("Skip the Test") { goOn() }
            } else {
                primary("Continue") { goOn() }
            }
        case .done:
            primary("Done") {
                SetupFlow.finish(appState: appState)
                dismissWindow(id: "setup")
            }
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .keyboardShortcut(.defaultAction)
    }

    private var progressWords: String {
        let steps = SetupFlow.steps(readMessages: readMessages)
        let number = (steps.firstIndex(of: step) ?? 0) + 1
        return "Step \(number) of \(steps.count)"
    }

    private func goOn() {
        guard let next = SetupFlow.next(after: step, readMessages: readMessages) else { return }
        go(to: next)
    }

    private func go(to next: SetupStep) {
        if step == .folder { appState.setupCameBackAfterRestart = false }
        if next == .test { testStartedAt = Date() }
        SetupFlow.go(to: next, appState: appState)
    }

    /// Keeps the folder, or moves to the picked one. Stays on the step when
    /// the person cancels a question about moving notes, or when it fails.
    private func saveFolder() {
        guard let choice = folderChoice else { return }
        movingNotes = true
        Task {
            if await DestinationChoiceFlow.settle(choice, appState: appState) { goOn() }
            movingNotes = false
        }
    }
}

// MARK: - 1. Welcome

struct SetupWelcomeStep: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            WindowTitle("Welcome to Rapture", "Say something to your iPhone, and it shows up as a note on your Mac.")

            HStack(alignment: .top, spacing: 0) {
                scene("iphone", "You speak", "to your iPhone")
                arrow
                scene("desktopcomputer", "Your Mac saves it", "while Rapture is open")
                arrow
                scene("doc.text", "It's a note", "in a folder you pick")
            }
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 8) {
                Text("How will you send notes?")
                    .font(.headline)
                Picker("How will you send notes?", selection: choice) {
                    Text("I text myself with Siri").tag(true)
                    Text("I only use the Rapture app on my iPhone").tag(false)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(help)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var choice: Binding<Bool> {
        Binding(
            get: { appState.settings.settings.readMessages },
            set: { SetupFlow.setReadMessages($0, appState: appState) }
        )
    }

    private var help: String {
        appState.settings.settings.readMessages
            ? "“Hey Siri, text me…” works even while your iPhone is locked. Notes from the Rapture app work too."
            : "The first 30 notes from the iPhone app are free. After that, it needs the app's one-time unlock. Texting yourself is free. Rapture won't read your Messages."
    }

    private func scene(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tint)
                .frame(height: 42)
                .accessibilityHidden(true)
            Text(title)
                .fontWeight(.medium)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var arrow: some View {
        Image(systemName: "arrow.right")
            .foregroundStyle(.secondary)
            .frame(height: 42)
            .accessibilityHidden(true)
    }
}

// MARK: - 2. Full Disk Access

struct SetupFullDiskAccessStep: View {
    @Environment(AppState.self) private var appState
    @Binding var openedSettings: Bool
    @Binding var offersReopen: Bool

    var body: some View {
        if appState.permissionState == .ok {
            VStack(alignment: .leading, spacing: 20) {
                WindowTitle("Let Rapture read your Messages")
                SetupGoodNews("It's on. Rapture can read your Messages.")
            }
        } else {
            VStack(alignment: .leading, spacing: 20) {
                WindowTitle(
                    "Let Rapture read your Messages",
                    "A text to yourself also arrives in Messages on this Mac. To save it as a note, Rapture needs a Mac permission called Full Disk Access. Rapture uses it only to read Messages."
                )
                FullDiskAccessGuide(openedSettings: $openedSettings, offersReopen: $offersReopen)
            }
        }
    }
}

/// A green line that says a step worked.
struct SetupGoodNews: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

// MARK: - 4. The test

struct SetupTestStep: View {
    let startedAt: Date
    @Environment(AppState.self) private var appState

    /// How long to wait before offering help.
    static let patience: TimeInterval = 60
    @State private var offersHelp = false

    static let words = "Hey Rapture, it works"

    private var readsTexts: Bool { appState.settings.settings.readMessages }
    private var textsBlocked: Bool { readsTexts && appState.permissionState == .fullDiskAccessRequired }
    /// The one-time question that follows the very first saved text.
    private var asksAboutReplies: Bool {
        readsTexts && appState.settings.settings.replyMode != .off && !appState.state.state.automationPrePromptShown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let arrival = SetupFlow.arrival(in: appState.activity.recent, since: startedAt) {
                WindowTitle("It works", "Your note went from your iPhone to your Mac.")
                SetupArrivalCard(event: arrival)
            } else if textsBlocked {
                WindowTitle("The test has to wait", "Rapture can't read your Messages yet, so a text to yourself won't arrive.")
                Button("Turn On Full Disk Access…") { SetupFlow.go(to: .fullDiskAccess, appState: appState) }
            } else {
                WindowTitle(
                    "Try it now",
                    readsTexts
                        ? "Say this to your iPhone:"
                        : "On your iPhone, open Rapture. In Settings > Destinations, turn on Rapture Mac. Then record this:")
                Text(readsTexts ? "“Hey Siri, text me: \(Self.words).”" : "“\(Self.words).”")
                    .font(.title3)
                    .fontWeight(.medium)
                    .textSelection(.enabled)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                if readsTexts {
                    Text("Or send yourself a message that says: \(Self.words).")
                        .fixedSize(horizontal: false, vertical: true)
                }
                waiting
                if offersHelp { help }
            }
        }
        .task(id: startedAt) {
            try? await Task.sleep(for: .seconds(Self.patience))
            if !Task.isCancelled { offersHelp = true }
        }
        .onChange(of: SetupFlow.arrival(in: appState.activity.recent, since: startedAt)?.id) { _, id in
            if id != nil { AccessibilityNotification.Announcement("It works. Your note arrived.").post() }
        }
    }

    @ViewBuilder
    private var waiting: some View {
        if let error = ProblemWords.mostUrgent(appState.errors.filter { $0.at >= startedAt }) {
            let words = ProblemWords(error)
            VStack(alignment: .leading, spacing: 6) {
                SettingStatus(tone: .problem, text: "\(words.title) \(words.detail)")
                if let fix = words.fix { FixButton(fix: fix) }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for your note…")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            if asksAboutReplies {
                SettingHelp("When it arrives, Rapture asks if it should text you back.")
            }
        }
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nothing yet?")
                .font(.headline)
            if readsTexts {
                bullet("Open Messages on this Mac and sign in with the Apple Account you use on your iPhone.")
                bullet("Siri texted someone else? On your iPhone, open Settings > Siri > My Information and choose your own card.")
                Button("Open Messages") {
                    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") {
                        NSWorkspace.shared.open(app)
                    }
                }
            } else {
                bullet("Use the same Apple Account on both, with iCloud Drive turned on.")
                bullet("Keep Rapture open on your iPhone for a moment, on Wi-Fi. iCloud can take a few minutes.")
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The note that arrived, with a way to open it.
struct SetupArrivalCard: View {
    let event: ActivityEvent
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "doc.text")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let note {
                    Text(NoteWords.title(of: note))
                        .font(.headline)
                    if let folder = appState.settings.settings.outputFolder {
                        Text("Saved in \(FolderWords.name(of: folder)).")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Open the Note") { NoteOpener.open(note) }
                        .padding(.top, 4)
                } else {
                    // Its folder's drive is away: kept on this Mac until then.
                    Text(event.summary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private var note: URL? { event.path.map { URL(fileURLWithPath: $0) } }
}

// MARK: - 5. Done

struct SetupDoneStep: View {
    @Environment(AppState.self) private var appState

    private var textsBlocked: Bool {
        appState.settings.settings.readMessages && appState.permissionState == .fullDiskAccessRequired
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            WindowTitle(
                textsBlocked ? "Almost done" : "You're all set",
                "Rapture lives in the menu bar, at the top of your screen. Click its icon to see your last note, or to check that it's working."
            )
            menuBarPicture

            if textsBlocked {
                VStack(alignment: .leading, spacing: 8) {
                    SettingStatus(tone: .problem, text: "Rapture can't read your Messages yet, so texts to yourself are not saved.")
                    Button("Turn On Full Disk Access…") { SetupFlow.go(to: .fullDiskAccess, appState: appState) }
                }
            }

            LoginToggle()

            if let folder = appState.settings.settings.outputFolder {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your notes are in \(FolderWords.name(of: folder)).")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open My Notes Folder") { NSWorkspace.shared.open(folder) }
                }
            }
        }
    }

    /// The right end of a menu bar, with Rapture's icon picked out.
    private var menuBarPicture: some View {
        HStack(spacing: 14) {
            Spacer()
            Image("MenuBarIcon")
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.tint.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Image(systemName: "switch.2")
            Text(Date(), format: .dateTime.weekday(.abbreviated).hour().minute())
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}
