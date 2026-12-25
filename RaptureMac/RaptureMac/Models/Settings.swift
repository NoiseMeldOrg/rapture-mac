import Foundation

struct Settings: Codable, Sendable, Equatable {
    var outputFolder: URL?
    var allowedHandles: [String]
    var allowSMS: Bool
    var launchAtLogin: Bool
    var paused: Bool
    var replyMode: ReplyMode
    /// When on, an *empty* output folder with no `CLAUDE.md` is seeded with a generic
    /// template `CLAUDE.md` (assistant rules for the triaged tree — the only file
    /// seeded since the M5 template rewrite; the app creates note subfolders itself
    /// as captures file). Off by default and strictly non-destructive — see
    /// `OutputFolderScaffold`.
    var seedScaffold: Bool
    /// When on, the app watches the iCloud relay folder the Rapture iOS app writes into
    /// and files arrivals into the output folder. On by default: it is a no-op until the
    /// folder exists, and enabling the destination on the iPhone is the real opt-in.
    var relayEnabled: Bool
    /// How captures are filed: `.full` (Markdown capture contract, classified into
    /// subfolders — the product default, including for updaters) or `.raw` (plain `.txt`
    /// at the root, the pre-triage behavior). Never add raw values to `TriageMode`
    /// without lenient decoding here: an unknown value throws and would reset every
    /// setting to defaults.
    var triageMode: TriageMode
    /// When on, an unambiguous "remind me to…"-style dictation additionally creates an
    /// Apple Reminder (the note always files regardless). Off by default; enabling it
    /// drives the Reminders TCC request from Settings.
    var remindersHandoffEnabled: Bool
    /// When on, a stated appointment with date+time additionally creates a 1-hour
    /// Calendar event. Off by default; enabling it drives the Calendars TCC request.
    var calendarHandoffEnabled: Bool
    /// `calendarIdentifier` of the Reminders list receiving handoffs; nil = system default.
    var remindersListID: String?
    /// `calendarIdentifier` of the calendar receiving handoffs; nil = system default.
    var calendarID: String?
    /// When on, voice-note captures are classified/titled/formatted by an AI
    /// engine (Apple on-device when available, else the user's Anthropic key)
    /// before composing. Off by default. The API key itself lives in the
    /// Keychain (`KeychainStore`), NEVER in this file.
    var aiTriageEnabled: Bool
    /// When on, link captures are enriched best-effort after filing: YouTube
    /// transcripts / article extracts fetched into `Links/Media/`, the note
    /// renamed to the real title. Off by default; independent of `aiTriageEnabled`.
    var linkEnrichmentEnabled: Bool
    /// When on, a loud menu-bar warning appears if the notes folder's git backup
    /// has fallen behind (uncommitted/unpushed work older than a grace threshold).
    /// Off by default. Governs the **menu-bar warning only** — the passive Settings
    /// status line shows whenever the destination is a git repo, regardless. Reads
    /// local git state read-only; adds no networking (see `VaultBackup/`).
    var vaultBackupWarningsEnabled: Bool
    /// Apple Intelligence first (default) or Claude with the user's key.
    var aiEnginePreference: AIEnginePreference
    /// The Claude model used whenever the Claude engine runs.
    var claudeModel: ClaudeModel
    /// When on, an enriched YouTube capture is additionally handed to the user's
    /// own locally installed Claude Code CLI to run the external transcript
    /// pipeline (see `TranscriptDispatch/`). On by default because it does
    /// nothing until `transcriptPipelineFolder` is set AND link enrichment is
    /// on; the app itself adds no networking.
    var autoTranscribeYouTube: Bool
    /// Same meaning for Facebook and X video posts: after one enriches, hand it
    /// to the same locally installed Claude Code CLI to run the social post
    /// transcript pipeline. On by default for the same reason: it does nothing
    /// until `transcriptPipelineFolder` is set AND link enrichment is on.
    /// Instagram and Threads videos are never handed off.
    var autoTranscribeSocialVideos: Bool
    /// The folder the transcript session runs in (the user's own pipeline
    /// repo). A plain path; a leading `~` is expanded when it is read. Nil or
    /// blank = not set, which means auto-transcribe is off — a new install has
    /// no folder, and the app never guesses one. Resolve it only through
    /// `TranscriptDispatch.pipelineFolderStatus(setting:)`.
    var transcriptPipelineFolder: String?
    /// When on, the app reads Messages and saves the texts you send yourself
    /// (and the ones from `allowedHandles`). On by default. Off means the app
    /// never opens the Messages database, needs no Full Disk Access and says
    /// nothing about it: for people who use only the iPhone app.
    var readMessages: Bool
    /// Names for entries of `allowedHandles`, keyed by the stored handle. Only
    /// for showing in Settings; the filter never reads them.
    var allowedNames: [String: String]

    init(
        outputFolder: URL? = nil,
        allowedHandles: [String] = [],
        allowSMS: Bool = false,
        launchAtLogin: Bool = true,
        paused: Bool = false,
        replyMode: ReplyMode = .all,
        seedScaffold: Bool = false,
        relayEnabled: Bool = true,
        triageMode: TriageMode = .full,
        remindersHandoffEnabled: Bool = false,
        calendarHandoffEnabled: Bool = false,
        remindersListID: String? = nil,
        calendarID: String? = nil,
        aiTriageEnabled: Bool = false,
        linkEnrichmentEnabled: Bool = false,
        vaultBackupWarningsEnabled: Bool = false,
        aiEnginePreference: AIEnginePreference = .appleFirst,
        claudeModel: ClaudeModel = .sonnet55,
        autoTranscribeYouTube: Bool = true,
        autoTranscribeSocialVideos: Bool = true,
        transcriptPipelineFolder: String? = nil,
        readMessages: Bool = true,
        allowedNames: [String: String] = [:]
    ) {
        self.outputFolder = outputFolder
        self.allowedHandles = allowedHandles
        self.allowSMS = allowSMS
        self.launchAtLogin = launchAtLogin
        self.paused = paused
        self.replyMode = replyMode
        self.seedScaffold = seedScaffold
        self.relayEnabled = relayEnabled
        self.triageMode = triageMode
        self.remindersHandoffEnabled = remindersHandoffEnabled
        self.calendarHandoffEnabled = calendarHandoffEnabled
        self.remindersListID = remindersListID
        self.calendarID = calendarID
        self.aiTriageEnabled = aiTriageEnabled
        self.linkEnrichmentEnabled = linkEnrichmentEnabled
        self.vaultBackupWarningsEnabled = vaultBackupWarningsEnabled
        self.aiEnginePreference = aiEnginePreference
        self.claudeModel = claudeModel
        self.autoTranscribeYouTube = autoTranscribeYouTube
        self.autoTranscribeSocialVideos = autoTranscribeSocialVideos
        self.transcriptPipelineFolder = transcriptPipelineFolder
        self.readMessages = readMessages
        self.allowedNames = allowedNames
    }

    enum CodingKeys: String, CodingKey {
        case outputFolder, allowedHandles, allowSMS, launchAtLogin, paused, replyMode, seedScaffold, relayEnabled, triageMode
        case remindersHandoffEnabled, calendarHandoffEnabled, remindersListID, calendarID, aiTriageEnabled
        case linkEnrichmentEnabled, vaultBackupWarningsEnabled, autoTranscribeYouTube, autoTranscribeSocialVideos
        case transcriptPipelineFolder
        case aiEnginePreference, claudeModel
        case readMessages, allowedNames
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outputFolder = try c.decodeIfPresent(URL.self, forKey: .outputFolder)
        allowedHandles = try c.decodeIfPresent([String].self, forKey: .allowedHandles) ?? []
        allowSMS = try c.decodeIfPresent(Bool.self, forKey: .allowSMS) ?? false
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? true
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        replyMode = try c.decodeIfPresent(ReplyMode.self, forKey: .replyMode) ?? .all
        // Absent in pre-existing settings.json → default off, so older files round-trip.
        seedScaffold = try c.decodeIfPresent(Bool.self, forKey: .seedScaffold) ?? false
        // Absent in pre-existing settings.json → default on (relay capture is opt-out).
        relayEnabled = try c.decodeIfPresent(Bool.self, forKey: .relayEnabled) ?? true
        // Absent in pre-existing settings.json → full triage: updaters get the new
        // default too (locked product decision); .raw is the explicit escape hatch.
        // Decoded via raw String so an unknown value (newer build's case, hand-edit,
        // corruption) degrades to .full instead of throwing — a throw here would
        // silently reset EVERY setting to defaults via SettingsStore's nil fallback.
        let triageModeRaw = try c.decodeIfPresent(String.self, forKey: .triageMode)
        triageMode = triageModeRaw.flatMap(TriageMode.init(rawValue:)) ?? .full
        // Absent in pre-existing settings.json → both handoffs off (explicit opt-in;
        // enabling drives the TCC request from Settings, never from the pipeline).
        remindersHandoffEnabled = try c.decodeIfPresent(Bool.self, forKey: .remindersHandoffEnabled) ?? false
        calendarHandoffEnabled = try c.decodeIfPresent(Bool.self, forKey: .calendarHandoffEnabled) ?? false
        remindersListID = try c.decodeIfPresent(String.self, forKey: .remindersListID)
        calendarID = try c.decodeIfPresent(String.self, forKey: .calendarID)
        // Absent in pre-existing settings.json → AI off (explicit opt-in).
        aiTriageEnabled = try c.decodeIfPresent(Bool.self, forKey: .aiTriageEnabled) ?? false
        // Absent in pre-existing settings.json → enrichment off (explicit opt-in).
        linkEnrichmentEnabled = try c.decodeIfPresent(Bool.self, forKey: .linkEnrichmentEnabled) ?? false
        // Absent in pre-existing settings.json → backup warnings off (explicit opt-in).
        vaultBackupWarningsEnabled = try c.decodeIfPresent(Bool.self, forKey: .vaultBackupWarningsEnabled) ?? false
        // Absent in pre-existing settings.json → default on (opt-out, like relayEnabled:
        // a no-op until a pipeline folder is set and enrichment is on).
        autoTranscribeYouTube = try c.decodeIfPresent(Bool.self, forKey: .autoTranscribeYouTube) ?? true
        // Absent → default on, for the same reason (a no-op until a pipeline folder is
        // set and enrichment is on).
        autoTranscribeSocialVideos = try c.decodeIfPresent(Bool.self, forKey: .autoTranscribeSocialVideos) ?? true
        // Absent → not set → auto-transcribe stays off. There is deliberately
        // no default path and no migration: the folder is the user's choice.
        transcriptPipelineFolder = try c.decodeIfPresent(String.self, forKey: .transcriptPipelineFolder)
        // Absent → Apple Intelligence first, the pre-1.0.131 behavior: no
        // one's notes start going to the cloud unless they choose Claude.
        // Raw-string decode so an unknown value degrades instead of throwing.
        aiEnginePreference = (try c.decodeIfPresent(String.self, forKey: .aiEnginePreference))
            .flatMap(AIEnginePreference.init(rawValue:)) ?? .appleFirst
        claudeModel = (try c.decodeIfPresent(String.self, forKey: .claudeModel))
            .flatMap(ClaudeModel.init(rawValue:)) ?? .sonnet55
        // Absent → on: everyone who used the app before this setting existed
        // keeps saving the texts they send themselves.
        // A damaged value counts as absent; throwing here would reset every
        // setting to its default. The same for the names, which are display only.
        readMessages = (try? c.decodeIfPresent(Bool.self, forKey: .readMessages)) ?? true
        allowedNames = (try? c.decodeIfPresent([String: String].self, forKey: .allowedNames)) ?? [:]
    }
}
