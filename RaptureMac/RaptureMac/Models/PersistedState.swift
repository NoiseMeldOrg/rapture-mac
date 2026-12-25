import Foundation

struct PersistedState: Codable, Sendable, Equatable {
    var chatDbWatermark: Int64
    var selfHandlesCacheTs: Date?
    var lastError: String?
    var recentSentEchoes: [EchoEntry]
    var recentCaptureHashes: [CaptureHashEntry]
    var automationPrePromptShown: Bool
    var todayCount: Int
    var todayDate: Date?
    var lastCaptureAt: Date?
    var relayFiledRecords: [RelayFiledEntry]
    var triagedRecords: [TriagedEntry]
    var triageIntroShown: Bool
    /// Next spool item sequence number. Monotonic across the app's lifetime —
    /// must never reset when the spool drains, or item names would be reused and
    /// break both `SpoolFiledLedger` identity and same-second flush ordering.
    var spoolNextSeq: Int
    var spoolFiledRecords: [SpoolFiledEntry]
    var handoffRecords: [HandoffEntry]
    var enrichedLinkRecords: [EnrichedLinkEntry]
    var transcriptDispatchRecords: [TranscriptDispatchEntry]
    var meetingRecords: [MeetingEntry]
    /// Unresolved errors, one per `ErrorSource`. Replaces the single
    /// `lastError` string (still decoded from older files, see below).
    var errorRecords: [ErrorRecord]
    /// True once the app has applied the `launchAtLogin` default to the
    /// system login item. Before 1.0.126 the default was stored as "on" but
    /// never registered, so capture silently stopped after every reboot.
    var launchAtLoginSeeded: Bool
    /// Notes still waiting for attachments to download (see `AttachmentRetrier`).
    var pendingAttachmentRetries: [PendingAttachmentRetry]
    /// The user settled the default-folder question: they chose "Keep the
    /// default" in the first-run choice, or dismissed the menu nudge. Never
    /// nag again. (Destination onboarding M2 sets it; M3 reads it.)
    var defaultDestinationNudgeDismissed: Bool
    /// A brand-new install still owes the user the "where should notes go?"
    /// question. Set only for a fresh install; cleared once the window has
    /// been answered or closed. Persisted because granting Full Disk Access
    /// forces a relaunch before the question can be asked.
    var destinationChoicePending: Bool
    /// The user dismissed the offer to gather Rapture's folders out of a
    /// vault root (M3).
    var vaultRootRescueDismissed: Bool
    /// How far the first-run setup got. Nil for everyone who was using the app
    /// before setup existed: it never opens on its own for them.
    var setup: SetupProgress?
    /// Links still to fetch when an update restarted the app. Empty otherwise.
    var pendingLinkJobs: [PendingLinkJob]

    init(
        chatDbWatermark: Int64 = 0,
        selfHandlesCacheTs: Date? = nil,
        lastError: String? = nil,
        recentSentEchoes: [EchoEntry] = [],
        recentCaptureHashes: [CaptureHashEntry] = [],
        automationPrePromptShown: Bool = false,
        todayCount: Int = 0,
        todayDate: Date? = nil,
        lastCaptureAt: Date? = nil,
        relayFiledRecords: [RelayFiledEntry] = [],
        triagedRecords: [TriagedEntry] = [],
        triageIntroShown: Bool = false,
        spoolNextSeq: Int = 1,
        spoolFiledRecords: [SpoolFiledEntry] = [],
        handoffRecords: [HandoffEntry] = [],
        enrichedLinkRecords: [EnrichedLinkEntry] = [],
        transcriptDispatchRecords: [TranscriptDispatchEntry] = [],
        meetingRecords: [MeetingEntry] = [],
        errorRecords: [ErrorRecord] = [],
        launchAtLoginSeeded: Bool = false,
        pendingAttachmentRetries: [PendingAttachmentRetry] = [],
        defaultDestinationNudgeDismissed: Bool = false,
        destinationChoicePending: Bool = false,
        vaultRootRescueDismissed: Bool = false,
        setup: SetupProgress? = nil,
        pendingLinkJobs: [PendingLinkJob] = []
    ) {
        self.chatDbWatermark = chatDbWatermark
        self.selfHandlesCacheTs = selfHandlesCacheTs
        self.lastError = lastError
        self.recentSentEchoes = recentSentEchoes
        self.recentCaptureHashes = recentCaptureHashes
        self.automationPrePromptShown = automationPrePromptShown
        self.todayCount = todayCount
        self.todayDate = todayDate
        self.lastCaptureAt = lastCaptureAt
        self.relayFiledRecords = relayFiledRecords
        self.triagedRecords = triagedRecords
        self.triageIntroShown = triageIntroShown
        self.spoolNextSeq = spoolNextSeq
        self.spoolFiledRecords = spoolFiledRecords
        self.handoffRecords = handoffRecords
        self.enrichedLinkRecords = enrichedLinkRecords
        self.transcriptDispatchRecords = transcriptDispatchRecords
        self.meetingRecords = meetingRecords
        self.errorRecords = errorRecords
        self.launchAtLoginSeeded = launchAtLoginSeeded
        self.pendingAttachmentRetries = pendingAttachmentRetries
        self.defaultDestinationNudgeDismissed = defaultDestinationNudgeDismissed
        self.destinationChoicePending = destinationChoicePending
        self.vaultRootRescueDismissed = vaultRootRescueDismissed
        self.setup = setup
        self.pendingLinkJobs = pendingLinkJobs
    }

    enum CodingKeys: String, CodingKey {
        case chatDbWatermark
        case selfHandlesCacheTs
        case lastError
        case recentSentEchoes
        case recentCaptureHashes
        case automationPrePromptShown
        case todayCount
        case todayDate
        case lastCaptureAt
        case relayFiledRecords
        case triagedRecords
        case triageIntroShown
        case spoolNextSeq
        case spoolFiledRecords
        case handoffRecords
        case enrichedLinkRecords
        case transcriptDispatchRecords
        case meetingRecords
        case errorRecords
        case launchAtLoginSeeded
        case pendingAttachmentRetries
        case defaultDestinationNudgeDismissed
        case destinationChoicePending
        case vaultRootRescueDismissed
        case setup
        case pendingLinkJobs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.chatDbWatermark = try c.decodeIfPresent(Int64.self, forKey: .chatDbWatermark) ?? 0
        self.selfHandlesCacheTs = try c.decodeIfPresent(Date.self, forKey: .selfHandlesCacheTs)
        self.lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        self.recentSentEchoes = try c.decodeIfPresent([EchoEntry].self, forKey: .recentSentEchoes) ?? []
        self.recentCaptureHashes = try c.decodeIfPresent([CaptureHashEntry].self, forKey: .recentCaptureHashes) ?? []
        self.automationPrePromptShown = try c.decodeIfPresent(Bool.self, forKey: .automationPrePromptShown) ?? false
        self.todayCount = try c.decodeIfPresent(Int.self, forKey: .todayCount) ?? 0
        self.todayDate = try c.decodeIfPresent(Date.self, forKey: .todayDate)
        self.lastCaptureAt = try c.decodeIfPresent(Date.self, forKey: .lastCaptureAt)
        self.relayFiledRecords = try c.decodeIfPresent([RelayFiledEntry].self, forKey: .relayFiledRecords) ?? []
        self.triagedRecords = try c.decodeIfPresent([TriagedEntry].self, forKey: .triagedRecords) ?? []
        self.triageIntroShown = try c.decodeIfPresent(Bool.self, forKey: .triageIntroShown) ?? false
        self.spoolNextSeq = try c.decodeIfPresent(Int.self, forKey: .spoolNextSeq) ?? 1
        self.spoolFiledRecords = try c.decodeIfPresent([SpoolFiledEntry].self, forKey: .spoolFiledRecords) ?? []
        self.handoffRecords = try c.decodeIfPresent([HandoffEntry].self, forKey: .handoffRecords) ?? []
        self.enrichedLinkRecords = try c.decodeIfPresent([EnrichedLinkEntry].self, forKey: .enrichedLinkRecords) ?? []
        self.transcriptDispatchRecords = try c.decodeIfPresent([TranscriptDispatchEntry].self, forKey: .transcriptDispatchRecords) ?? []
        self.meetingRecords = try c.decodeIfPresent([MeetingEntry].self, forKey: .meetingRecords) ?? []
        self.launchAtLoginSeeded = try c.decodeIfPresent(Bool.self, forKey: .launchAtLoginSeeded) ?? false
        self.pendingAttachmentRetries = try c.decodeIfPresent([PendingAttachmentRetry].self, forKey: .pendingAttachmentRetries) ?? []
        // Lenient on purpose: a strict key would make StateStore.load fall
        // back to a fresh state and wipe every existing user's ledgers.
        self.defaultDestinationNudgeDismissed = try c.decodeIfPresent(Bool.self, forKey: .defaultDestinationNudgeDismissed) ?? false
        self.destinationChoicePending = try c.decodeIfPresent(Bool.self, forKey: .destinationChoicePending) ?? false
        self.vaultRootRescueDismissed = try c.decodeIfPresent(Bool.self, forKey: .vaultRootRescueDismissed) ?? false
        // An unknown step or status (a newer build's, a hand edit) means "leave
        // this person alone", never a thrown error that would reset the file.
        self.setup = (try? c.decodeIfPresent(SetupProgress.self, forKey: .setup)) ?? nil
        self.pendingLinkJobs = (try? c.decodeIfPresent([PendingLinkJob].self, forKey: .pendingLinkJobs)) ?? []
        if let records = try c.decodeIfPresent([ErrorRecord].self, forKey: .errorRecords) {
            self.errorRecords = records
        } else if let legacy = self.lastError, !legacy.isEmpty {
            // Pre-1.0.126 state: one untimed string. Keep it visible; "now" is
            // the honest upper bound for when it happened.
            self.errorRecords = [ErrorRecord(source: .capture, message: legacy, at: Date())]
        } else {
            self.errorRecords = []
        }
    }

    /// True once the Messages database has been opened at least once: the
    /// watermark is seeded on the first successful open.
    var hasReadMessagesBefore: Bool { chatDbWatermark > 0 }

    /// Returns todayCount when `todayDate` falls on the same calendar day as `now`; 0 otherwise.
    /// Pure so views can render without persisting a midnight rollover.
    func displayedTodayCount(at now: Date, calendar: Calendar = .current) -> Int {
        guard let day = todayDate, calendar.isDate(day, inSameDayAs: now) else { return 0 }
        return todayCount
    }

    /// Pure computation of the rollover-aware increment. Used by StateStore.recordSuccess and the test suite.
    static func incrementing(
        currentDate: Date?,
        currentCount: Int,
        at sample: Date,
        calendar: Calendar = .current
    ) -> (date: Date, count: Int) {
        if let prior = currentDate, calendar.isDate(prior, inSameDayAs: sample) {
            return (sample, currentCount + 1)
        }
        return (sample, 1)
    }
}
