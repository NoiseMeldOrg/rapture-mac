import Foundation
import OSLog

/// Second capture source alongside `ChatDBWatcher`: polls the iCloud-synced relay
/// folder the Rapture iOS app writes into and yields batches of files ready to be
/// filed into the output folder.
///
/// Same polling shape as `ChatDBWatcher` (detached utility task, cancellable, an
/// `AsyncStream` consumed on the main actor), but each scan is a full snapshot of
/// the folder rather than a watermark advance. That makes catch-up after sleep or
/// restart automatic, and it makes batches re-derivable: anything the consumer
/// defers (pause, relocation, failure backoff) simply re-appears in the next scan.
///
/// All decision logic lives in pure `nonisolated static` helpers so the pairing
/// rules are unit-testable without a filesystem or a clock.
@MainActor
final class RelayWatcher {
    nonisolated static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "RelayWatcher")

    /// iCloud sync latency (seconds to minutes) dominates end-to-end delivery, so a
    /// 1s poll buys nothing over the chat.db watcher's cadence. 5s keeps the scan
    /// cheap and delivery still feels immediate once a file lands.
    nonisolated static let pollInterval: TimeInterval = 5

    /// How long a fresh `.txt` with no sign of a paired `.m4a` waits before filing
    /// text-only. The iPhone writes audio before the note, but iCloud gives no
    /// cross-file ordering guarantee; two poll ticks cover the common jitter.
    nonisolated static let pairingGrace: TimeInterval = 10

    /// When the paired `.m4a` is visible as an undownloaded placeholder we know
    /// audio exists, so wait longer for the download. Past this cap the note files
    /// text-only and the orphan-audio path recovers the audio later.
    nonisolated static let audioPlaceholderWaitCap: TimeInterval = 120

    /// An `.m4a` with no matching `.txt` (visible or placeholder) for this long is
    /// genuinely orphaned: either its note filed text-only before the audio synced,
    /// or the audio outlived a failed send. It gets filed standalone.
    nonisolated static let orphanAudioGrace: TimeInterval = 600

    /// The synced relay folder inside the Rapture iOS iCloud container. The Mac app
    /// has no iCloud entitlement of its own; it is unsandboxed and reads the local
    /// synced path directly. DEBUG builds watch a separate folder so a dev build
    /// never races the installed app over real relay files (same isolation rationale
    /// as `AppSupportDirectory`).
    nonisolated static var defaultRelayFolder: URL {
        let container = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/iCloud~noisemeld~Rapture", isDirectory: true)
        let name = AppSupportDirectory.isDebugContainer ? "Relay (Debug)" : "Relay"
        return container.appendingPathComponent(name, isDirectory: true)
    }

    private let folder: URL
    private let cloud: CloudFiles
    private let fetcher = RelayFetcher()
    private var pollTask: Task<Void, Never>?

    init(folder: URL, cloud: CloudFiles = .live) {
        self.folder = folder
        self.cloud = cloud
    }

    /// Starts the polling loop. `enabledProvider` is read every tick, so the
    /// Settings toggle needs no watcher restart: disabled ticks post `.off` and skip
    /// the scan. `onStatus` receives deduplicated status changes. `alreadySaved`
    /// picks from undelivered files, given with their dates, those that need not
    /// be brought (see `RelayProcessor.alreadySaved`).
    func batches(
        enabledProvider: @escaping @Sendable () async -> Bool,
        alreadySaved: @escaping @Sendable ([String: Date?]) async -> Set<String> = { _ in [] },
        onStatus: @escaping @Sendable (RelayStatus) async -> Void,
        onWaitingSince: @escaping @Sendable (Date?) async -> Void = { _ in }
    ) -> AsyncStream<RelayScanBatch> {
        // Newest-only buffering: each batch is a full re-derivable snapshot, so a
        // stale queued snapshot is worthless once a newer one exists.
        let (stream, continuation) = AsyncStream<RelayScanBatch>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let folder = self.folder, cloud = self.cloud, fetcher = self.fetcher
        pollTask = Task.detached(priority: .utility) {
            var firstSeen: [String: Date] = [:]
            var firstScan: Date?
            var lastPosted: RelayStatus?
            var lastWaitingSince: Date??

            // When the oldest still-undownloaded relay item was first seen;
            // posted only on change. Lets the menu bar warn about an iPhone
            // note stuck in iCloud instead of waiting silently forever.
            func postWaitingSince(_ date: Date?) async {
                guard lastWaitingSince != .some(date) else { return }
                lastWaitingSince = .some(date)
                await onWaitingSince(date)
            }

            func post(_ status: RelayStatus) async {
                guard status != lastPosted else { return }
                lastPosted = status
                await onStatus(status)
            }

            while !Task.isCancelled {
                if await !enabledProvider() {
                    firstSeen = [:]
                    firstScan = nil
                    await post(.off)
                    await postWaitingSince(nil)
                } else if let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
                    let undelivered = Set(entries.filter { cloud.isUndelivered(folder.appendingPathComponent($0)) })
                    let away = undelivered.union(entries.filter { Self.placeholderTarget($0) != nil })
                    var saved: Set<String> = []
                    if !away.isEmpty {
                        saved = await alreadySaved(Dictionary(away.map { entry in
                            let date = (try? FileManager.default.attributesOfItem(
                                atPath: folder.appendingPathComponent(entry).path))?[.modificationDate] as? Date
                            return (Self.placeholderTarget(entry) ?? entry, date)
                        }, uniquingKeysWith: { first, _ in first }))
                    }
                    let now = Date()
                    let plan = Self.plan(
                        entries: entries.filter { !away.contains($0) || !saved.contains(Self.placeholderTarget($0) ?? $0) },
                        undelivered: undelivered, firstSeen: firstSeen, now: now)
                    firstSeen = plan.newFirstSeen
                    let running = firstScan ?? now
                    firstScan = running
                    fetcher.fetch(
                        plan.placeholdersToNudge,
                        arrivals: Set(plan.newFirstSeen.filter { $0.value > running }.keys),
                        in: folder, cloud: cloud)
                    if plan.placeholdersToNudge.isEmpty {
                        await post(.watching)
                    } else {
                        await post(.waitingForDownload(count: plan.placeholdersToNudge.count))
                    }
                    await postWaitingSince(plan.placeholdersToNudge.compactMap { plan.newFirstSeen[$0] }.min())
                    let batch = RelayScanBatch(
                        candidates: plan.readyTxt.map { ready in
                            RelayCandidate(
                                txtURL: folder.appendingPathComponent(ready.name),
                                audioURL: ready.audioName.map { folder.appendingPathComponent($0) },
                                relayFilename: ready.name,
                                baseName: String(ready.name.dropLast(4))
                            )
                        },
                        orphanAudio: plan.orphanAudio.map { folder.appendingPathComponent($0) }
                    )
                    if !batch.candidates.isEmpty || !batch.orphanAudio.isEmpty {
                        continuation.yield(batch)
                    }
                } else {
                    // Folder absent (or unreadable): it appears only after the first
                    // iPhone send, so this is the normal idle state, not an error.
                    firstSeen = [:]
                    firstScan = nil
                    await post(.waitingForFolder)
                    await postWaitingSince(nil)
                }
                try? await Task.sleep(for: .seconds(Self.pollInterval))
            }
            continuation.finish()
        }
        return stream
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - Pure scan planner

    struct ReadyTxt: Equatable, Sendable {
        let name: String
        /// The paired `.m4a` name when it is fully downloaded; nil files text-only.
        let audioName: String?
    }

    struct RelayScanPlan: Equatable, Sendable {
        var readyTxt: [ReadyTxt]
        var orphanAudio: [String]
        /// Names of files iCloud lists but has not delivered.
        var placeholdersToNudge: [String]
        var newFirstSeen: [String: Date]
    }

    /// Classifies one directory snapshot into work. Pure: all timing decisions flow
    /// from the injected `firstSeen` map and `now`.
    ///
    /// - Parameter undelivered: entries that stand there under their own name
    ///   with nothing in them yet (see `CloudFiles`). They count like the
    ///   `.icloud` placeholders of older macOS versions: never ready.
    nonisolated static func plan(
        entries: [String], undelivered: Set<String> = [], firstSeen: [String: Date], now: Date
    ) -> RelayScanPlan {
        var visibleTxt: Set<String> = []
        var visibleAudio: Set<String> = []
        var placeholderTargets: Set<String> = []

        for entry in entries {
            if let target = placeholderTarget(entry) {
                placeholderTargets.insert(target)
            } else if entry.hasPrefix(".") {
                continue // .DS_Store and other hidden files: ignored, never deleted
            } else if entry.lowercased().hasSuffix(".txt") {
                if undelivered.contains(entry) { placeholderTargets.insert(entry) } else { visibleTxt.insert(entry) }
            } else if entry.lowercased().hasSuffix(".m4a") {
                if undelivered.contains(entry) { placeholderTargets.insert(entry) } else { visibleAudio.insert(entry) }
            }
            // Unknown extensions: ignored, never deleted.
        }

        // Track first-seen for everything still present; names that vanished are
        // pruned by rebuilding the map from the current snapshot.
        var newFirstSeen: [String: Date] = [:]
        for name in visibleTxt.union(visibleAudio).union(placeholderTargets) {
            newFirstSeen[name] = firstSeen[name] ?? now
        }

        var readyTxt: [ReadyTxt] = []
        for txt in visibleTxt.sorted() {
            let audioName = pairedAudioName(forTxt: txt)
            let age = now.timeIntervalSince(newFirstSeen[txt] ?? now)
            if visibleAudio.contains(audioName) {
                readyTxt.append(ReadyTxt(name: txt, audioName: audioName))
            } else if placeholderTargets.contains(audioName) {
                // Audio exists but has not downloaded; wait longer, then give up
                // and file text-only (the orphan path recovers the audio later).
                if age >= audioPlaceholderWaitCap {
                    readyTxt.append(ReadyTxt(name: txt, audioName: nil))
                }
            } else if age >= pairingGrace {
                readyTxt.append(ReadyTxt(name: txt, audioName: nil))
            }
        }

        var orphanAudio: [String] = []
        for m4a in visibleAudio.sorted() {
            let txtName = pairedTxtName(forAudio: m4a)
            guard !visibleTxt.contains(txtName), !placeholderTargets.contains(txtName) else { continue }
            let age = now.timeIntervalSince(newFirstSeen[m4a] ?? now)
            if age >= orphanAudioGrace {
                orphanAudio.append(m4a)
            }
        }

        return RelayScanPlan(
            readyTxt: readyTxt,
            orphanAudio: orphanAudio,
            placeholdersToNudge: placeholderTargets.sorted(),
            newFirstSeen: newFirstSeen
        )
    }

    /// `. <name>.icloud` placeholder → the logical filename it stands for, or nil
    /// for anything that is not an iCloud placeholder (e.g. `.DS_Store`).
    nonisolated static func placeholderTarget(_ filename: String) -> String? {
        guard filename.hasPrefix("."), filename.hasSuffix(".icloud") else { return nil }
        let target = String(filename.dropFirst().dropLast(".icloud".count))
        return target.isEmpty ? nil : target
    }

    nonisolated static func pairedAudioName(forTxt name: String) -> String {
        String(name.dropLast(4)) + ".m4a"
    }

    nonisolated static func pairedTxtName(forAudio name: String) -> String {
        String(name.dropLast(4)) + ".txt"
    }

    /// Parses the capture timestamp from a contract-shaped relay filename
    /// (`YYYY-MM-DDTHH-MM-SSZ <title>.ext`, first 20 characters). Informational
    /// only: a non-contract filename still files with a best-effort basename.
    nonisolated static func parseRelayTimestamp(_ filename: String) -> Date? {
        guard filename.count >= 20 else { return nil }
        var stamp = String(filename.prefix(20))
        guard stamp.hasSuffix("Z") else { return nil }
        // Time separators arrive as "-" (filesystem-safe); restore ":" for ISO8601.
        let timeStart = stamp.index(stamp.startIndex, offsetBy: 13)
        let timeMid = stamp.index(stamp.startIndex, offsetBy: 16)
        guard stamp[timeStart] == "-", stamp[timeMid] == "-" else { return nil }
        stamp.replaceSubrange(timeStart...timeStart, with: ":")
        stamp.replaceSubrange(timeMid...timeMid, with: ":")
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: stamp)
    }
}
