import Foundation
import GRDB
import OSLog
import ServiceManagement

@MainActor
final class Pipeline {
    nonisolated static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "Pipeline")
    nonisolated static let fdaRetryInterval: TimeInterval = 2

    private let appState: AppState
    private let sender = AppleScriptSender()
    private let notifications = NotificationDispatcher()
    // One shared AI service across all four composers, so the engine cooldown,
    // 401 latch, and Settings status see every capture. Construction is inert
    // (no model contact, no keychain read, no network until a capture runs
    // with the toggle on). Exposed for the Settings UI (status, key save,
    // enable flow) via `.environment(...)`.
    private(set) lazy var aiTriage = AITriageService(
        appState: appState,
        appleEngine: AppleFoundationEngine(),
        anthropicEngine: AnthropicEngine(credentials: appState.credentials) { [weak appState] in
            appState?.settings.settings.claudeModel ?? AnthropicWire.defaultModel
        }
    )
    private lazy var writer = FileWriter(ai: aiTriage)
    private lazy var echoGuard = EchoGuard(stateStore: appState.state)
    private lazy var contentDedupCache = ContentDedupCache(stateStore: appState.state)
    private lazy var triageLedger = TriageLedger(stateStore: appState.state)
    private lazy var meetingLedger = MeetingLedger(stateStore: appState.state)
    private lazy var attachmentRetrier = AttachmentRetrier(appState: appState)
    private lazy var spoolStore = SpoolStore(directory: appState.isolatedSpoolDirectory, stateStore: appState.state)
    private lazy var spoolFiledLedger = SpoolFiledLedger(stateStore: appState.state)
    private lazy var handoffLedger = HandoffLedger(stateStore: appState.state)
    // One shared manager across all four filing seams, so the one-shot
    // revoked-grant reporting and the dedup ledger see every capture.
    private lazy var handoffManager = HandoffManager(
        appState: appState,
        client: appState.eventKit,
        ledger: handoffLedger
    )
    // The post-enrichment transcript dispatcher (see TranscriptDispatch/):
    // hands enriched YouTube captures to the user's own local Claude Code CLI.
    // Construction is inert (no subprocess until an eligible capture enriches
    // with the toggle on). Exposed for the Settings UI (Retry button) via
    // `.environment(...)`.
    private(set) lazy var transcriptDispatch = TranscriptDispatchService(
        appState: appState,
        ledger: TranscriptDispatchLedger(stateStore: appState.state),
        launcher: ClaudeProcessSessionLauncher(loginPath: appState.loginPath)
    )
    // One shared enrichment service across all four filing seams, so the dedup
    // ledger, in-flight coalescing, and cooldown see every link capture.
    // Construction is inert (no network until a link files with the toggle on).
    private(set) lazy var linkEnrichment = LinkEnrichmentService(
        appState: appState,
        fetcher: URLSessionLinkFetcher(),
        ledger: EnrichedLinkLedger(stateStore: appState.state),
        triageLedger: triageLedger,
        transcriptDispatch: transcriptDispatch
    )
    private lazy var replier = Replier(
        sender: sender,
        echoGuard: echoGuard,
        notifications: notifications,
        stateStore: appState.state,
        appState: appState
    )

    private var dbPool: DatabasePool?
    private var watcher: ChatDBWatcher?
    private var resolver: SelfHandleResolver?
    private var selfChatResolver: SelfChatResolver?
    private var batchProcessor: BatchProcessor?
    private var fdaPollTask: Task<Void, Never>?
    private var consumerTask: Task<Void, Never>?
    private var relayWatcher: RelayWatcher?
    private var relayProcessor: RelayProcessor?
    private var relayConsumerTask: Task<Void, Never>?
    private var triageWatcher: TriageWatcher?
    private var triageProcessor: TriageProcessor?
    private var triageConsumerTask: Task<Void, Never>?
    private var destinationMonitor: DestinationMonitor?
    private var backupHealthMonitor: BackupHealthMonitor?
    private var started = false
    /// Goes up each time the Messages part starts or stops. Whatever was
    /// waiting on the database when it was switched off sees that it is no
    /// longer current and does nothing.
    private var messagesRun = 0
    /// Activity gets one line per outage; the error itself is renewed.
    private var toldAboutUnreadableMessages = false

    /// The Messages database. Only tests pass another one.
    private let messagesDatabase: URL

    init(appState: AppState, messagesDatabase: URL = ChatDB.url) {
        self.appState = appState
        self.messagesDatabase = messagesDatabase
    }

    func start() async {
        // The unit-test bundle is hosted inside Rapture.app, so this runs during
        // `xcodebuild test`. Never start the live capture pipeline there: opening chat.db
        // raises a Full Disk Access TCC prompt that disrupts the headless test host
        // (xcodebuild logs "Restarting after unexpected exit"). See ProcessInfo.isRunningXCTests.
        guard !ProcessInfo.processInfo.isRunningXCTests else { return }
        guard !started else { return }
        started = true
        // A new user picks the folder in setup. Making the default one here
        // would have macOS ask about the Documents folder before the welcome.
        if !SetupFlow.holdsDefaultFolder(appState: appState) {
            appState.settings.ensureDefaultOutputFolder()
        }
        seedLaunchAtLogin()
        // Relay capture needs no chat.db, so it starts before (and independent of)
        // the FDA-gated iMessage path: relayed notes still file while FDA is pending.
        startRelay()
        // Triage likewise needs no FDA: the backlog drains and external arrivals
        // convert even while iMessage capture is still waiting on permission.
        startTriage()
        // Destination availability + spool flush; independent of FDA like the two
        // above (a spool from a previous run must drain even before FDA lands).
        startDestinationMonitor()
        // Backup-health watchdog; read-only local git state, no FDA, no network.
        startBackupHealthMonitor()
        // Transcript dispatch drain loop; no FDA, no networking of its own
        // (spawns the user's local claude CLI at most).
        transcriptDispatch.start()
        // Links an update left for after its restart.
        linkEnrichment.resume()
        await applyMessagesSetting()
    }

    /// The Messages part alone, on the test's own database.
    func startMessagesForTests() async {
        guard messagesDatabase != ChatDB.url else { return }
        started = true
        await applyMessagesSetting()
    }

    /// Starts or stops the Messages part to match `Settings.readMessages`.
    /// Called at launch and whenever the setting changes. Off means the
    /// Messages database is never opened. Turning it on again continues from
    /// the watermark, so texts sent in between are saved, as after a pause.
    func applyMessagesSetting() async {
        guard started else { return }
        stopMessages()
        guard appState.settings.settings.readMessages else {
            appState.permissionState = .notNeeded
            appState.automationPermissionState = .unknown
            appState.clearError(source: .messagesDatabase)
            appState.clearError(source: .reply)
            return
        }
        if appState.permissionState == .notNeeded { appState.permissionState = .unknown }
        await attemptStart(run: messagesRun)
    }

    /// Stops reading Messages. A batch that is being saved is not interrupted:
    /// stopping the watcher ends its stream, and the consumer leaves its loop
    /// after the batch in hand.
    private func stopMessages() {
        messagesRun += 1
        fdaPollTask?.cancel()
        watcher?.stop()
        attachmentRetrier.cancelAll()
        resolver?.stop()
        selfChatResolver?.stop()
        fdaPollTask = nil
        consumerTask = nil
        watcher = nil
        resolver = nil
        selfChatResolver = nil
        batchProcessor = nil
        dbPool = nil
    }

    func stop() {
        consumerTask?.cancel()
        stopMessages()
        relayConsumerTask?.cancel()
        triageConsumerTask?.cancel()
        relayWatcher?.stop()
        triageWatcher?.stop()
        destinationMonitor?.stop()
        backupHealthMonitor?.stop()
        linkEnrichment.stop()
        transcriptDispatch.stop()
        relayConsumerTask = nil
        triageConsumerTask = nil
        relayWatcher = nil
        relayProcessor = nil
        triageWatcher = nil
        triageProcessor = nil
        destinationMonitor = nil
        backupHealthMonitor = nil
        started = false
    }

    /// Applies the `launchAtLogin` default (on) to the system login item once.
    /// Before 1.0.126 the default was saved but never registered, so capture
    /// stopped after every reboot until the user found the toggle. Runs once
    /// per install (then the system's own Login Items list is the truth), and
    /// never for DEBUG builds, which must not become login items.
    private func seedLaunchAtLogin() {
        guard !appState.state.state.launchAtLoginSeeded else { return }
        appState.state.update { $0.launchAtLoginSeeded = true }
        guard !AppSupportDirectory.isDebugContainer,
              appState.settings.settings.launchAtLogin,
              LaunchAtLoginController.status == .notRegistered
        else { return }
        do {
            try LaunchAtLoginController.setEnabled(true)
            appState.activity.record(.info, source: .app, "Rapture now opens when you log in, so your notes keep being saved after a restart. Change it in Settings > General.")
        } catch {
            Self.log.error("login item registration failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func startRelay() {
        let processor = RelayProcessor(
            appState: appState,
            filer: RelayFiler(ai: aiTriage),
            ledger: RelayFiledLedger(stateStore: appState.state),
            triageLedger: triageLedger,
            handoff: handoffManager,
            enrichment: linkEnrichment,
            meetingLedger: meetingLedger
        )
        relayProcessor = processor

        let relayWatcher = RelayWatcher(folder: RelayWatcher.defaultRelayFolder)
        self.relayWatcher = relayWatcher

        let appState = self.appState
        let stream = relayWatcher.batches(
            enabledProvider: {
                await MainActor.run { appState.settings.settings.relayEnabled }
            },
            alreadySaved: { [weak processor] files in
                await MainActor.run { processor?.alreadySaved(files) ?? [] }
            },
            onStatus: { status in
                await MainActor.run { appState.relayStatus = status }
            },
            onWaitingSince: { date in
                await MainActor.run { appState.relayWaitingSince = date }
            }
        )

        relayConsumerTask = Task { [weak self] in
            for await batch in stream {
                guard let self else { break }
                // Skipped, not lost: each scan reports everything still there.
                guard self.appState.work.acceptsNewWork else { continue }
                // Setup may still be open. A note never waits for its answer.
                self.appState.settings.ensureDefaultOutputFolder()
                await self.appState.work.during(.notes) {
                    await self.relayProcessor?.process(batch: batch)
                }
            }
        }
    }

    private func startTriage() {
        let processor = TriageProcessor(
            appState: appState,
            ledger: triageLedger,
            handoff: handoffManager,
            ai: aiTriage,
            enrichment: linkEnrichment,
            meetingLedger: meetingLedger
        )
        triageProcessor = processor

        let triageWatcher = TriageWatcher()
        self.triageWatcher = triageWatcher

        let appState = self.appState
        let stream = triageWatcher.batches(
            folderProvider: {
                await MainActor.run { appState.settings.settings.outputFolder }
            },
            modeProvider: {
                await MainActor.run { appState.settings.settings.triageMode }
            },
            onStatus: { status in
                await MainActor.run {
                    // A poll-tick status must not clobber an in-flight drain display;
                    // only a mode flip to raw (.off) may interrupt it — the user needs
                    // to see that the engine stopped.
                    if case .triaging = appState.triageStatus, status != .off { return }
                    appState.triageStatus = status
                }
            }
        )

        triageConsumerTask = Task { [weak self] in
            for await batch in stream {
                guard let self else { break }
                guard self.appState.work.acceptsNewWork else { continue }
                await self.appState.work.during(.notes) {
                    await self.triageProcessor?.process(batch: batch)
                }
            }
        }
    }

    private func startDestinationMonitor() {
        let monitor = DestinationMonitor(
            appState: appState,
            spool: spoolStore,
            flusher: SpoolFlusher(ai: aiTriage),
            ledger: spoolFiledLedger,
            handoff: handoffManager,
            enrichment: linkEnrichment
        )
        destinationMonitor = monitor
        monitor.start()
    }

    private func startBackupHealthMonitor() {
        let monitor = BackupHealthMonitor(appState: appState, reader: SystemGitStateReader())
        backupHealthMonitor = monitor
        monitor.start()
    }

    private func attemptStart(run: Int) async {
        do {
            let pool = try ChatDB.open(at: messagesDatabase)
            try await Self.smokeTest(pool: pool)
            await beginCapture(with: pool, run: run)
        } catch {
            guard run == messagesRun else { return }
            if ChatDB.looksLikePermissionError(error) {
                Self.log.warning("FDA not granted yet: \(error.localizedDescription, privacy: .public)")
            } else {
                Self.log.error("Unexpected open failure: \(error.localizedDescription, privacy: .public)")
            }
            appState.permissionState = .fullDiskAccessRequired
            startFDAPolling(run: run)
        }
    }

    private func startFDAPolling(run: Int) {
        fdaPollTask?.cancel()
        fdaPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.fdaRetryInterval))
                guard let self, !Task.isCancelled else { return }
                do {
                    let pool = try ChatDB.open(at: messagesDatabase)
                    try await Self.smokeTest(pool: pool)
                    await self.beginCapture(with: pool, run: run)
                    return
                } catch {
                    if !ChatDB.looksLikePermissionError(error) {
                        Self.log.error("FDA retry hit non-permission error: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
    }

    private func beginCapture(with pool: DatabasePool, run: Int) async {
        guard run == messagesRun else { return }
        dbPool = pool
        appState.permissionState = .ok
        // An error left over from before a restart is settled by this open.
        appState.clearError(source: .messagesDatabase)

        await seedWatermarkIfNeeded(pool: pool)
        guard run == messagesRun else { return }

        let resolver = SelfHandleResolver(dbPool: pool)
        await resolver.start()
        guard run == messagesRun else { return resolver.stop() }
        self.resolver = resolver

        let selfChatResolver = SelfChatResolver(dbPool: pool) { [weak resolver] in
            resolver?.currentHandlesSnapshot() ?? []
        }
        await selfChatResolver.start()
        guard run == messagesRun else { return selfChatResolver.stop() }
        self.selfChatResolver = selfChatResolver

        let batchProcessor = BatchProcessor(
            appState: appState,
            writer: writer,
            replier: replier,
            echoGuard: echoGuard,
            contentDedupCache: contentDedupCache,
            spool: spoolStore,
            handoff: handoffManager,
            enrichment: linkEnrichment,
            selfHandlesProvider: { [weak resolver] in
                resolver?.currentHandlesSnapshot() ?? []
            },
            selfChatGuidProvider: { [weak selfChatResolver] in
                selfChatResolver?.currentSelfChatGuid()
            },
            advanceWatermark: { [weak self] rowid in
                self?.advanceWatermark(to: rowid)
            },
            attachmentRetrier: attachmentRetrier,
            refreshSelfHandles: { [weak resolver] in
                await resolver?.refreshNow() ?? []
            }
        )
        self.batchProcessor = batchProcessor
        // Attachments still missing from before a quit: keep trying.
        attachmentRetrier.resume()

        let watcher = ChatDBWatcher(dbPool: pool)
        self.watcher = watcher

        let appState = self.appState
        let stream = watcher.events(
            watermarkProvider: {
                await MainActor.run { appState.state.state.chatDbWatermark }
            },
            onHealth: { [weak self] error in
                await MainActor.run { [weak self] in
                    guard self?.messagesRun == run else { return }
                    guard let error else {
                        self?.toldAboutUnreadableMessages = false
                        appState.clearError(source: .messagesDatabase)
                        if appState.permissionState == .fullDiskAccessRequired {
                            appState.permissionState = .ok
                        }
                        return
                    }
                    if ChatDB.looksLikePermissionError(error) {
                        // Full Disk Access was taken away (often by a manual
                        // reinstall): show the permission flow again.
                        appState.permissionState = .fullDiskAccessRequired
                    }
                    appState.recordError(
                        "Your Mac didn't let Rapture read your Messages.",
                        source: .messagesDatabase, technical: error.localizedDescription
                    )
                    if self?.toldAboutUnreadableMessages == false {
                        self?.toldAboutUnreadableMessages = true
                        appState.activity.record(.warning, source: .iMessage, "Rapture can't read your Messages, so new texts are not being saved.")
                    }
                }
            }
        )

        consumerTask = Task { [weak self] in
            for await batch in stream {
                guard let self, run == self.messagesRun else { break }
                // Skipped, not lost: the watermark stays, so the next poll (or
                // the first one after an update) reports the same texts.
                guard self.appState.work.acceptsNewWork else { continue }
                self.appState.settings.ensureDefaultOutputFolder()
                await self.appState.work.during(.notes) {
                    await self.batchProcessor?.process(batch: batch)
                }
            }
        }
    }

    private func advanceWatermark(to rowid: Int64) {
        appState.state.update {
            if rowid > $0.chatDbWatermark {
                $0.chatDbWatermark = rowid
            }
        }
    }

    private func seedWatermarkIfNeeded(pool: DatabasePool) async {
        let current = appState.state.state.chatDbWatermark
        guard current == 0 else { return }
        do {
            let max = try await ChatDBWatcher.maxRowid(in: pool)
            appState.state.update { $0.chatDbWatermark = max }
            Self.log.info("seeded watermark to max ROWID = \(max)")
        } catch {
            Self.log.error("Watermark seed failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated private static func smokeTest(pool: DatabasePool) async throws {
        _ = try await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT 1")
        }
    }
}
