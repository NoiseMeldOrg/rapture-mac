import Foundation
import OSLog

/// Dispatches enriched YouTube captures, and Facebook and X video posts, to
/// the user's own local Claude Code CLI, which runs the transcript pipeline
/// defined in the pipeline folder's AGENTS.md and appends the resulting
/// transcript link to the source note. Rapture contains no pipeline logic; it
/// only hands off.
///
/// The pipeline folder is `Settings.transcriptPipelineFolder`, read fresh at
/// every enqueue and every spawn, so a change in Settings applies with no
/// restart. Not set means the feature is off. A folder that is not set or not
/// found is never a silent stop: Settings shows the state, and each skipped
/// dispatch writes one log line (no per-capture alert).
///
/// Strictly best-effort and strictly serial: one session at a time, FIFO, and
/// the capture/enrichment path never waits on it (`captureEnriched` is
/// enqueue-only). Trouble surfaces only via
/// `AppState.transcriptDispatchLastError` (Settings), never the menu bar — the
/// note itself filed and enriched fine. The user's daily cron sweep remains
/// the safety net for anything this misses.
@Observable
@MainActor
final class TranscriptDispatchService: TranscriptDispatching {
    nonisolated static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "TranscriptDispatchService")

    /// Completion is detected by re-reading the note, so the loop polls faster
    /// than the vault watchdog but still cheaply (a file read at most).
    nonisolated static let pollInterval: TimeInterval = 15
    /// A wedged session is killed after this budget and the entry marked failed.
    nonisolated static let sessionTimeout: TimeInterval = 15 * 60
    /// Single-strike pause after any failure: each dispatch is a
    /// 15-minute-budget subprocess, so a systemically broken `claude` must not
    /// chew through a backlog.
    nonisolated static let failureCooldown: TimeInterval = 10 * 60

    private let appState: AppState
    private let ledger: TranscriptDispatchLedger
    private let launcher: any TranscriptSessionLaunching
    private let clock: @Sendable () -> Date

    private var pollTask: Task<Void, Never>?
    private var cooldownUntil: Date?
    @ObservationIgnored private var holdsWork = false
    /// The queued entry (and reason) the last "waiting" log line was written
    /// for, so a parked queue logs once, not once per 15-second tick.
    @ObservationIgnored private var lastParkedLogKey: String?
    /// How many skip log lines were written. Internal so tests can lock
    /// "one line per skipped dispatch".
    @ObservationIgnored private(set) var skippedDispatchLogCount = 0

    init(
        appState: AppState,
        ledger: TranscriptDispatchLedger,
        launcher: any TranscriptSessionLaunching,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.appState = appState
        self.ledger = ledger
        self.launcher = launcher
        self.clock = clock
    }

    /// The pipeline folder as it stands right now (setting + disk).
    private func pipelineFolderStatus() -> TranscriptDispatch.PipelineFolderStatus {
        TranscriptDispatch.pipelineFolderStatus(setting: appState.settings.settings.transcriptPipelineFolder)
    }

    func start() {
        ledger.seedIfNeeded(now: clock())
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.reconcile()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.pollInterval))
                if Task.isCancelled { break }
                await self?.tick()
            }
        }
    }

    /// Cancels the loop but deliberately leaves an in-flight child alone —
    /// reconciliation resolves its entry honestly on the next launch.
    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - TranscriptDispatching (called inside the capture gate; never blocks)

    func captureEnriched(fingerprint: String, url: String, noteRelativePath: String) {
        guard let kind = TranscriptDispatch.kind(fingerprint: fingerprint, url: url) else { return }
        guard isEnabled(kind) else { return }
        // No usable pipeline folder, no dispatch — and nothing is queued, so a
        // folder chosen later never starts a burst of old sessions. The app
        // ships publicly with this toggle on and no folder: say why in the
        // log (Settings shows the same state), never in an alert.
        if let reason = pipelineFolderStatus().skipReason {
            skippedDispatchLogCount += 1
            Self.log.notice("skipped transcript dispatch for \(fingerprint, privacy: .public): \(reason, privacy: .public)")
            return
        }

        if let existing = ledger.entry(fingerprint: fingerprint) {
            // A fresh capture of a previously failed video is an implicit
            // retry; point the entry at the newest note. Done/pending/
            // dispatched entries are the idempotency guarantee — no-op.
            if existing.status == .failed {
                ledger.update(fingerprint: fingerprint) {
                    $0.status = .pending
                    $0.lastError = nil
                    $0.noteRelativePath = noteRelativePath
                }
            }
            return
        }
        ledger.append(TranscriptDispatchEntry(
            fingerprint: fingerprint,
            url: url,
            noteRelativePath: noteRelativePath,
            status: .pending,
            createdAt: clock()
        ))
    }

    /// Each kind has its own toggle; a pipeline folder serves both.
    private func isEnabled(_ kind: TranscriptDispatch.Kind) -> Bool {
        let settings = appState.settings.settings
        switch kind {
        case .youtube: return settings.autoTranscribeYouTube
        case .socialVideo: return settings.autoTranscribeSocialVideos
        }
    }

    /// The Settings "Retry failed" button.
    func retryFailed() {
        ledger.retryFailed()
        appState.transcriptDispatchLastError = nil
        cooldownUntil = nil
    }

    // MARK: - Drain loop

    /// One check. Internal (not private) so tests drive it deterministically.
    /// The early return while an entry is `dispatched` IS the one-at-a-time
    /// guarantee.
    func tick() async {
        if let inFlight = ledger.records.first(where: { $0.status == .dispatched }) {
            await resolveInFlight(inFlight)
            return
        }
        // A session that was started is followed to its end above. A new one
        // would hold up an update that is waiting; it stays in the list.
        guard appState.work.acceptsNewWork else { return }
        if let until = cooldownUntil {
            guard clock() >= until else { return }
            cooldownUntil = nil
        }
        guard let next = oldestPending() else { return }
        // Read the folder now, not at launch: a change in Settings applies to
        // the very next spawn. If it went away after this entry was queued,
        // the entry waits (parked, not failed — the toggle-off rule) and
        // resumes when the folder is set or back.
        let status = pipelineFolderStatus()
        guard case .ready(let pipelineFolder) = status else {
            let key = next.fingerprint + "|" + (status.skipReason ?? "")
            if lastParkedLogKey != key {
                lastParkedLogKey = key
                skippedDispatchLogCount += 1
                Self.log.notice("transcript dispatch for \(next.fingerprint, privacy: .public) is waiting: \(status.skipReason ?? "", privacy: .public)")
            }
            return
        }
        lastParkedLogKey = nil
        await spawn(next, in: pipelineFolder)
    }

    /// Startup pass: at most zero `dispatched` entries may survive into the
    /// loop (the ≤1-in-flight invariant assumes the launcher owns any live
    /// child, and a fresh launcher owns none). Never auto-respawn — a half-run
    /// pipeline retried blind could create a duplicate Google Doc; a visible
    /// failed row with a Retry button is the honest outcome.
    func reconcile() async {
        for entry in ledger.records where entry.status == .dispatched {
            if let text = await noteText(for: entry), TranscriptDispatch.containsTranscriptMarker(text) {
                ledger.update(fingerprint: entry.fingerprint) {
                    $0.status = .done
                    $0.lastError = nil
                }
            } else {
                ledger.update(fingerprint: entry.fingerprint) {
                    $0.status = .failed
                    $0.lastError = "Rapture was restarted in the middle. Try it again from Settings > Advanced."
                }
            }
        }
    }

    /// The session's process is work in hand from just before it starts until
    /// its outcome is recorded: quitting would leave it running on its own,
    /// with nobody to note that it finished.
    private func holdWork() {
        guard !holdsWork else { return }
        holdsWork = true
        appState.work.begin(.transcript)
    }

    private func releaseWork() {
        guard holdsWork else { return }
        holdsWork = false
        appState.work.end(.transcript)
    }

    private func resolveInFlight(_ entry: TranscriptDispatchEntry) async {
        if let text = await noteText(for: entry), TranscriptDispatch.containsTranscriptMarker(text) {
            launcher.terminate()
            ledger.update(fingerprint: entry.fingerprint) {
                $0.status = .done
                $0.lastError = nil
            }
            appState.transcriptDispatchLastError = nil
            cooldownUntil = nil
            releaseWork()
            Self.log.info("transcript landed for \(entry.fingerprint, privacy: .public)")
            return
        }
        if !launcher.isRunning() {
            fail(entry, message: launcher.lastFailureDetail() ?? "Claude Code finished without adding a transcript.")
            return
        }
        if let dispatchedAt = entry.dispatchedAt, clock().timeIntervalSince(dispatchedAt) > Self.sessionTimeout {
            launcher.terminate()
            fail(entry, message: "It took longer than \(Int(Self.sessionTimeout / 60)) minutes.")
        }
        // Otherwise: still working. Wait for the next tick.
    }

    private func spawn(_ entry: TranscriptDispatchEntry, in pipelineFolder: URL) async {
        guard let folder = appState.settings.settings.outputFolder else { return }
        let noteURL = folder.appendingPathComponent(entry.noteRelativePath)
        guard let text = await noteText(at: noteURL) else {
            fail(entry, message: "Its note wasn't found. It may have been moved or renamed.")
            return
        }
        // Already carries a transcript link (the cron sweep beat us, or a
        // human added one) → done without spending a session.
        if TranscriptDispatch.containsTranscriptMarker(text) {
            ledger.update(fingerprint: entry.fingerprint) { $0.status = .done }
            return
        }

        // Mark BEFORE launching: a crash between the two leaves a `dispatched`
        // entry that reconciliation flips to a visible `failed` — never two
        // live sessions for one video (at-most-once beats at-least-once here;
        // the retry path is one click).
        holdWork()
        ledger.update(fingerprint: entry.fingerprint) {
            $0.status = .dispatched
            $0.dispatchedAt = clock()
            $0.attempts += 1
        }
        let transcriptRelative = TranscriptDispatch.transcriptRelativePath(forNoteRelativePath: entry.noteRelativePath)
        let prompt = TranscriptDispatch.pipelinePrompt(
            forURL: entry.url,
            noteAbsolutePath: noteURL.path,
            transcriptAbsolutePath: folder.appendingPathComponent(transcriptRelative).path,
            transcriptLine: TranscriptDispatch.transcriptLine(
                transcriptFilename: (transcriptRelative as NSString).lastPathComponent)
        )
        do {
            try await launcher.launch(prompt: prompt, workingDirectory: pipelineFolder)
            Self.log.info("dispatched \(entry.fingerprint, privacy: .public)")
        } catch {
            let message: String
            if let sessionError = error as? TranscriptSessionError, case .spawnFailed(let detail) = sessionError {
                message = detail
            } else {
                message = error.localizedDescription
            }
            fail(entry, message: "Claude Code couldn't start: \(message)")
        }
    }

    private func fail(_ entry: TranscriptDispatchEntry, message: String) {
        ledger.update(fingerprint: entry.fingerprint) {
            $0.status = .failed
            $0.lastError = message
        }
        appState.transcriptDispatchLastError = "The last video wasn't transcribed. \(NoteWords.sentence(message))"
        cooldownUntil = clock().addingTimeInterval(Self.failureCooldown)
        releaseWork()
        Self.log.warning("dispatch failed for \(entry.fingerprint, privacy: .public): \(message, privacy: .public)")
    }

    /// The oldest pending entry whose toggle is on. An entry whose toggle was
    /// turned off waits (parked, not failed) and never blocks one that is on.
    private func oldestPending() -> TranscriptDispatchEntry? {
        ledger.records
            .filter { entry in
                guard entry.status == .pending else { return false }
                guard let kind = TranscriptDispatch.kind(fingerprint: entry.fingerprint, url: entry.url) else {
                    // Not a kind this build knows (a hand edit, a newer build):
                    // fall back to the YouTube toggle, the pre-social behavior.
                    return isEnabled(.youtube)
                }
                return isEnabled(kind)
            }
            .min { $0.createdAt < $1.createdAt }
    }

    private func noteText(for entry: TranscriptDispatchEntry) async -> String? {
        guard let folder = appState.settings.settings.outputFolder else { return nil }
        return await noteText(at: folder.appendingPathComponent(entry.noteRelativePath))
    }

    /// Reads must not block the main actor (dataless File-Provider files can
    /// stall until download) — the enrichment/TriageProcessor discipline.
    private func noteText(at url: URL) async -> String? {
        let data = try? await Task.detached(priority: .utility) {
            try Data(contentsOf: url)
        }.value
        return data.map { String(decoding: $0, as: UTF8.self) }
    }
}
