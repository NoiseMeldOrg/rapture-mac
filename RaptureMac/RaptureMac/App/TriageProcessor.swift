import Foundation
import OSLog

/// Consumes `TriageWatcher` batches: converts each settled external `.txt` at the
/// destination root into its contract Markdown note. Fourth actor on the output
/// tree, so every file is processed under `appState.captureGate` — per **file**,
/// not per batch: a large backlog drain interleaves with live iMessage/relay
/// batches instead of starving them (the gate is FIFO, snapshots re-derivable).
///
/// Per-file order is read → compose → write `.md` → move attachment folder →
/// record ledger → delete source. The delete is the app's only file deletion
/// inside the user's destination, and it is legal only because the source's full
/// content was durably written into a note verified in the same operation (a
/// ledger hit likewise drains its source only while the recorded note still
/// exists — a re-dropped source whose note was deleted re-triages instead).
@MainActor
final class TriageProcessor {
    nonisolated static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "TriageProcessor")

    /// A persistent failure must not re-report every poll tick; each failed name
    /// waits this long before retrying. Same rationale as `RelayProcessor`.
    nonisolated static let failureRetryBackoff: TimeInterval = 60

    /// Sanity cap: a capture is dictated or typed text; anything this large is not
    /// a note. Reported once and left in place, never deleted.
    nonisolated static let maxTxtBytes = 10 * 1024 * 1024

    private let appState: AppState
    private let ledger: TriageLedger
    private let destinationGuard: DestinationGuard
    /// Reminders/Calendar handoff, fired once per freshly-triaged note (never
    /// on ledger-hit ghost drains). Silent — hand-drops have no reply path.
    private let handoff: (any HandoffProcessing)?
    /// AI triage seam (M4); voice-note captures only. This seam composes inline
    /// (no writer), so it consults the service directly before compose.
    private let ai: (any AITriageProviding)?
    /// Link enrichment (M5), enqueued once per freshly-triaged link note
    /// (never on ledger-hit ghost drains). Direct call — no writer echo here.
    private let enrichment: (any LinkEnriching)?
    /// A root `.txt` carrying the iOS meeting marker (a raw-mode meeting file,
    /// met again after the user switched triage on) files as a meeting: no AI,
    /// no handoffs, and recorded here so later summaries replace it.
    private let meetingLedger: MeetingLedger?
    private let clock: @Sendable () -> Date
    /// Test override; nil means "read the CURRENT zone at each use", matching the
    /// writers (a system time-zone change mid-run must not date backlog notes with
    /// a zone captured at startup).
    private let timeZoneOverride: TimeZone?

    private var lastFailureAt: [String: Date] = [:]
    private var reportedOversized: Set<String> = []

    init(
        appState: AppState,
        ledger: TriageLedger,
        destinationGuard: DestinationGuard = DestinationGuard(),
        handoff: (any HandoffProcessing)? = nil,
        ai: (any AITriageProviding)? = nil,
        enrichment: (any LinkEnriching)? = nil,
        meetingLedger: MeetingLedger? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone? = nil
    ) {
        self.appState = appState
        self.ledger = ledger
        self.destinationGuard = destinationGuard
        self.handoff = handoff
        self.ai = ai
        self.enrichment = enrichment
        self.meetingLedger = meetingLedger
        self.clock = clock
        self.timeZoneOverride = timeZone
    }

    /// Pure backoff decision, testable without a processor.
    nonisolated static func shouldAttempt(name: String, lastFailureAt: [String: Date], now: Date) -> Bool {
        guard let last = lastFailureAt[name] else { return true }
        return now.timeIntervalSince(last) >= failureRetryBackoff
    }

    func process(batch: TriageScanBatch) async {
        let total = batch.candidates.count
        var done = 0
        for candidate in batch.candidates {
            // An update is waiting: the rest stay in the folder until after it.
            guard appState.work.acceptsNewWork else { break }
            // Never overwrite a mid-drain mode flip: the watcher posts .off exactly
            // once (its dedup won't re-post), so clobbering it here would leave the
            // UI claiming the engine is active after the user disabled it.
            if total > 1, appState.triageStatus != .off {
                appState.triageStatus = .triaging(done: done, total: total)
            }
            await appState.captureGate.withLock {
                await self.processLocked(candidate)
            }
            done += 1
        }
        if total > 1, case .triaging = appState.triageStatus {
            // Reset only our own progress display; never clobber a mode flip (.off)
            // the watcher posted mid-drain.
            appState.triageStatus = .watching
        }
    }

    private func processLocked(_ candidate: TriageCandidate) async {
        // Re-read everything inside the lock: unlike the relay folder, the watched
        // folder is the thing that relocates, and the mode may have flipped since
        // the snapshot. Deferral is free — the next scan re-delivers.
        let settings = appState.settings.settings
        guard !settings.paused, !appState.isRelocating,
              settings.triageMode == .full,
              let folder = settings.outputFolder else { return }

        // TOCTOU shadow-folder guard: the volume can unplug between the watcher's
        // scan and this lock; the mkdir below must never run against an absent
        // volume. Sources live on that volume anyway — deferral is free.
        guard destinationGuard.check(folder) != .volumeAbsent else { return }

        let name = candidate.filename
        // Stale-snapshot guard: a candidate from a pre-relocation scan points at
        // the old root; a vanished file simply isn't work anymore.
        let sourceURL = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return }

        guard Self.shouldAttempt(name: name, lastFailureAt: lastFailureAt, now: clock()) else { return }

        if let size = fileSize(of: sourceURL), size > Self.maxTxtBytes {
            if !reportedOversized.contains(name) {
                reportedOversized.insert(name)
                recordTriageError("“\(name)” is too big to sort, so it stays where it is.")
            }
            return
        }

        // Read off the main actor: a dataless File-Provider file blocks the read
        // until its download completes, and that wait must not freeze the UI.
        // Task.detached rather than an inherited Task because the synchronous read
        // is the entire body and must not start on the main actor.
        let data: Data
        do {
            data = try await PatientRead.data(at: sourceURL)
        } catch {
            fail(name: name, reason: "“\(name)” couldn't be opened. \(NoteWords.sentence(error.localizedDescription))")
            return
        }

        let hash = TriageLedger.hash(of: data)
        if let entry = ledger.entry(sourceFilename: name, contentHash: hash) {
            let noteURL = folder.appendingPathComponent(entry.mdRelativePath)
            if FileManager.default.fileExists(atPath: noteURL.path) {
                // Sync ghost of an already-triaged capture: drain it. Safe only
                // because the note it became still exists.
                await removeSource(sourceURL)
                return
            }
            // The note is gone (user deleted it) and the source is back: re-triage.
        }

        let text = String(decoding: data, as: UTF8.self)

        // Conservative footer rule: a trailing Attachments block counts only when a
        // referenced sibling folder actually exists on disk; otherwise the block is
        // body text and is preserved verbatim.
        var bodyText = text
        var sourceAttachmentFolder: URL?
        var footerFilenames: [String] = []
        if let footer = CaptureContract.parseFooter(text) {
            // Sorted so a (hand-authored) multi-folder footer picks deterministically
            // across launches; app-written footers only ever reference one folder.
            let folders = Set(footer.attachments.map(\.folder)).sorted()
            if let existing = folders.first(where: {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }) {
                bodyText = footer.bodyWithoutFooter
                sourceAttachmentFolder = folder.appendingPathComponent(existing, isDirectory: true)
                footerFilenames = footer.attachments.filter { $0.folder == existing }.map(\.filename)
            }
        }

        let info = CaptureContract.parseSourceFilename(name)
        let capturedAt = info.capturedAt ?? modificationDate(of: sourceURL) ?? clock()
        // Meetings skip classification and AI entirely (the body stays
        // verbatim, and a long transcript would only fail the AI tier).
        let meeting = MeetingMarker.parse(bodyText)
        let classification = meeting == nil
            ? TriageClassifier.classify(bodyText)
            : TriageClassifier.Classification(type: .meeting, rawMedia: nil)

        // AI refinement (M4): voice notes only; links stay deterministic. The
        // footer-stripped body is what the AI sees (attachment links aren't
        // prose), anchored to the capture's own timestamp.
        var aiOut: AITriageOutput?
        if classification.type == .voiceNote, let ai {
            aiOut = await ai.analyze(text: bodyText, capturedAt: capturedAt)
        }

        let noteType = aiOut?.classification ?? classification.type
        // Title precedence: relay-derived title (iPhone provenance) > AI > deterministic.
        let title: String
        if let meeting {
            title = info.relayTitle
                ?? MeetingMarker.headingTitle(of: meeting.body)
                ?? MeetingFiler.fallbackTitle
        } else {
            title = info.relayTitle
                ?? aiOut?.title
                ?? (classification.type == .voiceNote
                    ? TitleDeriver.voiceNoteTitle(from: bodyText)
                    : TitleDeriver.linkTitle(for: classification.rawMedia ?? "", type: classification.type))
        }

        do {
            let subfolder = folder.appendingPathComponent(noteType.subfolder, isDirectory: true)
            try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
            let base = CaptureContract.filenameBase(title: title, capturedAt: capturedAt, timeZone: timeZoneOverride ?? .current)
            let (mdURL, attachmentFolderName) = FileWriter.uniqueDestination(in: subfolder, baseName: base, fileExtension: "md")

            var attachments: [CaptureContract.FooterAttachment] = []
            if let sourceAttachmentFolder {
                // Move (not copy): same volume, atomic, and the folder must follow
                // its note so the rewritten footer links stay valid.
                let destination = subfolder.appendingPathComponent(attachmentFolderName, isDirectory: true)
                try FileManager.default.moveItem(at: sourceAttachmentFolder, to: destination)
                attachments = footerFilenames.map {
                    CaptureContract.FooterAttachment(folder: attachmentFolderName, filename: $0)
                }
            }

            let note = CaptureContract.Note(
                capturedAt: capturedAt,
                source: info.source,
                type: noteType,
                rawMedia: classification.rawMedia,
                body: meeting?.body ?? aiOut?.formattedBody ?? bodyText,
                rawBody: aiOut?.formattedBody != nil ? bodyText : nil,
                meetingId: meeting?.header.meetingId
            )
            do {
                try AtomicFile.write(Data(CaptureContract.compose(note, attachments: attachments).utf8), to: mdURL)
            } catch {
                // Compensate: the attachment folder moved but the note write failed —
                // put it back so the next attempt sees an intact source.
                if let sourceAttachmentFolder {
                    let destination = subfolder.appendingPathComponent(attachmentFolderName, isDirectory: true)
                    try? FileManager.default.moveItem(at: destination, to: sourceAttachmentFolder)
                }
                throw error
            }

            ledger.record(
                sourceFilename: name,
                contentHash: hash,
                mdRelativePath: CaptureContract.relativePath(of: mdURL, in: folder)
            )
            if let meeting, let meetingLedger {
                let id = meeting.header.meetingId
                var entry = meetingLedger.entry(meetingId: id) ?? MeetingEntry(
                    meetingId: id, noteRelativePath: "", part: meeting.header.part,
                    relayFilenames: [], appliedSummaryHashes: [], updatedAt: clock())
                entry.noteRelativePath = CaptureContract.relativePath(of: mdURL, in: folder)
                entry.noteHash = MeetingFiler.fileHash(mdURL)
                entry.part = meeting.header.part
                meetingLedger.upsert(entry)
            }
            await removeSource(sourceURL)
            lastFailureAt[name] = nil
            clearTriageError()
            Self.log.info("triaged \(name, privacy: .public) → \(mdURL.lastPathComponent, privacy: .public)")
            appState.activity.record(.filed, source: .folder, mdURL.deletingPathExtension().lastPathComponent, path: mdURL)
            // Enrichment (M5): link captures only — enqueue is non-blocking, so
            // calling it while this processor holds the capture gate is safe.
            if let enrichment, let rawMedia = classification.rawMedia,
               classification.type == .youtubeLink || classification.type == .articleLink {
                enrichment.noteFiled(
                    noteURL: mdURL, in: folder,
                    echo: LinkNoteEcho(type: classification.type, rawMedia: rawMedia, capturedAt: capturedAt))
            }
            if let handoff, meeting == nil {
                // Never for meetings: a transcript is other people talking,
                // not the user's own "remember to". Footer-stripped body (attachment links aren't prose); capturedAt
                // is the capture's own stamp — a backlog note saying "tomorrow"
                // anchors to when it was dictated, not to this drain. The AI
                // result rides along so its sharper candidates replace the
                // deterministic detector's for this capture.
                _ = await handoff.process(text: bodyText, capturedAt: capturedAt, ai: aiOut)
            }
        } catch {
            fail(name: name, reason: "“\(name)” couldn't be sorted. \(NoteWords.sentence(error.localizedDescription))")
        }
    }

    // MARK: - Helpers

    /// The one file the app ever deletes in the user's destination is a `.txt`
    /// whose full content was just durably written to a verified note. Removal
    /// goes through `FileSafety.coordinatedRemoveFile` because the destination
    /// can live on iCloud Drive, where an uncoordinated delete races the file
    /// provider (the relay hit exactly that race, 2026-07-23). Detached because
    /// the coordination wait must not block the main actor.
    /// `FileSafety.removeIfEmpty` remains the app's only *directory*-delete
    /// primitive. A failed delete retries via the ledger-hit path next scan.
    private func removeSource(_ url: URL) async {
        let outcome = await Task.detached(priority: .utility) {
            FileSafety.coordinatedRemoveFile(at: url)
        }.value
        if case .failed(let reason) = outcome {
            Self.log.warning("couldn't remove triaged source \(url.lastPathComponent, privacy: .public): \(reason, privacy: .public)")
        }
    }

    private func fail(name: String, reason: String) {
        Self.log.error("\(reason, privacy: .public)")
        if lastFailureAt[name] == nil {
            appState.activity.record(.failed, source: .folder, reason)
        }
        lastFailureAt[name] = clock()
        recordTriageError(reason)
    }

    private func fileSize(of url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func recordTriageError(_ message: String) {
        appState.triageLastError = message
        appState.recordError(message, source: .triage)
    }

    /// Only when no other file is still failing.
    private func clearTriageError() {
        if let folder = appState.settings.settings.outputFolder {
            lastFailureAt = lastFailureAt.filter {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.key).path)
            }
        }
        guard lastFailureAt.isEmpty else { return }
        appState.clearError(source: .triage)
        guard appState.triageLastError != nil else { return }
        appState.triageLastError = nil
    }
}
