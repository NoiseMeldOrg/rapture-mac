import AppKit
import Combine
import Foundation
import Network
import OSLog
import Sparkle

/// Connects Sparkle, the updater, to the rest of the app. Sparkle finds,
/// downloads, checks and installs a new version and shows its own windows;
/// `UpdateCoordinator` holds the rules for when a window may appear and how the
/// restart waits for the work in hand. The feed address, the public key and the
/// signature checks are Sparkle's and are set in `Scripts/set_sparkle_info.sh`.
@Observable
@MainActor
final class UpdaterController {
    @ObservationIgnored private nonisolated static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "Updater")

    let updates: UpdateCoordinator
    @ObservationIgnored private let bridge: SparkleBridge
    @ObservationIgnored private let updater: SPUUpdater
    @ObservationIgnored private let driver: OneClickUserDriver
    @ObservationIgnored private var cancellables: Set<AnyCancellable> = []
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var isWaitingForNetwork = false
    @ObservationIgnored private var hasStarted = false

    /// True when a manual check is allowed (false while one is already running, or when
    /// the updater is inert because no real EdDSA key is configured — see below).
    private(set) var canCheckForUpdates = false

    /// Placeholder written by `Scripts/set_sparkle_info.sh` until a maintainer generates the
    /// real key. Sparkle treats an invalid/missing `SUPublicEDKey` as an error the moment
    /// the updater starts. So we only start the updater once a real key is embedded;
    /// until then auto-update stays inert (you couldn't verify an update without the key anyway).
    private static let keyPlaceholder = "REPLACE_WITH_SPARKLE_EDDSA_PUBLIC_KEY"

    /// Whether a usable EdDSA public key is baked into this build (drives the Settings UI).
    let isConfigured: Bool

    /// False in unit tests even when configured, so all updater operations
    /// short-circuit safely: no check, no window, no network.
    @ObservationIgnored private let isAllowed: Bool

    /// Shortly after launch, so the app's own start comes first.
    nonisolated static let delayAfterStart: TimeInterval = 3
    /// If the Mac doesn't report being online by then, start anyway: a wrong
    /// report must never keep someone from getting updates.
    nonisolated static let onlinePatience: TimeInterval = 10 * 60

    init(updates: UpdateCoordinator) {
        self.updates = updates
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        isConfigured = !key.isEmpty && key != Self.keyPlaceholder
        isAllowed = isConfigured && !ProcessInfo.processInfo.isRunningXCTests

        bridge = SparkleBridge(updates: updates)
        driver = OneClickUserDriver(windows: SPUStandardUserDriver(hostBundle: .main, delegate: bridge))
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: bridge)

        updates.checksAutomatically = { [weak self] in self?.automaticallyChecksForUpdates ?? false }
        updates.showWindow = { [weak self] in self?.showUpdate() }
        guard isAllowed else { return }
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in self?.canCheckForUpdates = value }
            .store(in: &cancellables)
    }

    // MARK: - Starting

    /// Called once the app is up and neither setup nor a permission step is on
    /// screen. Waits until the Mac is online (at login the network often comes
    /// later), then starts Sparkle and looks for a new version at once. After
    /// that Sparkle looks once a day by itself. With automatic checks off it
    /// only gets ready for "Check Now".
    ///
    /// - Parameter late: long after launch, because a window stayed open. What
    ///   it finds is then a mark, not a window.
    func startWhenReady(late: Bool = false) {
        guard isAllowed, !isWaitingForNetwork, !hasStarted else { return }
        isWaitingForNetwork = true
        let readyAt = late ? .distantPast : Date()
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.delayAfterStart))
                self?.start(readyAt: readyAt)
            }
        }
        network.start(queue: .global(qos: .utility))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.onlinePatience))
            self?.start(readyAt: readyAt)
        }
    }

    private func start(readyAt: Date) {
        guard !hasStarted else { return }
        hasStarted = true
        network.cancel()
        do {
            try updater.start()
        } catch {
            Self.log.error("the updater didn't start: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard automaticallyChecksForUpdates else { return }
        bridge.startCheckBegan(readyAt: readyAt)
        // Sparkle asks for this right after starting, and nowhere else.
        updater.checkForUpdatesInBackground()
    }

    /// "Reopen Rapture" while an update is ready or on its way. The update's
    /// own restart opens the app again; a second one could come too early, and
    /// then nothing opens. False when there is no update to do it.
    func restartsForAnUpdate() -> Bool {
        if updates.phase != .idle { return true }
        guard let installNow = bridge.installNow else { return false }
        installNow()
        return true
    }

    // MARK: - For the person

    /// "Update" in the menu and in Settings: the window with what's new, or,
    /// when the update is already downloaded, straight to the restart.
    func showUpdate() {
        guard isAllowed else { return }
        // "Check Now" while setup is still open, say. The person asked, so
        // there is no reason to wait.
        if !hasStarted {
            hasStarted = true
            network.cancel()
            try? updater.start()
        }
        if let installNow = bridge.installNow {
            installNow()
        } else {
            updater.checkForUpdates()
        }
    }

    /// "Check Now".
    func checkForUpdates() { showUpdate() }

    /// Whether Sparkle checks for updates on its own schedule. Persisted by Sparkle.
    var automaticallyChecksForUpdates: Bool {
        get { isAllowed ? updater.automaticallyChecksForUpdates : false }
        set {
            guard isAllowed else { return }
            updater.automaticallyChecksForUpdates = newValue
            updates.automaticChecksChanged(on: newValue)
        }
    }

    /// When Sparkle last checked the appcast, for display in Settings → General.
    var lastUpdateCheckDate: Date? {
        isAllowed ? updater.lastUpdateCheckDate : nil
    }
}

/// Sparkle's questions, answered from `UpdateCoordinator`.
@MainActor
final class SparkleBridge: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private let updates: UpdateCoordinator
    private var readyAt: Date?
    /// Set when a version was downloaded by itself ("Automatically download and
    /// install updates in the future") and is waiting for a quit or a click.
    private(set) var installNow: (() -> Void)?

    init(updates: UpdateCoordinator) { self.updates = updates }

    func startCheckBegan(readyAt: Date) { self.readyAt = readyAt }

    // MARK: - Finding one

    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Sparkle would open its window by itself, often behind other apps. The
    /// coordinator decides instead: a window on start, a mark later.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !state.userInitiated else { return }
        updates.found(update.displayVersionString, secondsAfterStart: readyAt.map { Date().timeIntervalSince($0) })
        readyAt = nil
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        readyAt = nil
        updates.nothingNew()
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        let version = updateItem.displayVersionString
        switch choice {
        case .install: updates.chose(.install, version: version)
        case .skip:
            updates.chose(.skip, version: version)
            updates.updateWasDropped()
        case .dismiss: updates.chose(.later, version: version)
        @unknown default: updates.chose(.later, version: version)
        }
    }

    // MARK: - Installing it

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        updates.holdRestart(until: installHandler)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        installNow = immediateInstallHandler
        updates.willInstallOnQuit(item.displayVersionString)
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        updates.updateWasDropped()
        updates.goBackToWork()
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        updates.goBackToWork()
    }
}

/// Only here for the one question that needs an app delegate: may the app quit
/// now? Yes, unless an update installs right after and a note is still in hand.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var updates: UpdateCoordinator?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let updates = Self.updates, !Self.macIsShuttingDown else { return .terminateNow }
        return updates.holdQuit { sender.reply(toApplicationShouldTerminate: true) } ? .terminateLater : .terminateNow
    }

    /// Quit in the menu. While the app already waits to quit, macOS may not ask
    /// a second time, so this one goes straight through.
    static func quit() {
        if let updates, updates.isHoldingQuit { updates.quitNow() } else { NSApp.terminate(nil) }
    }

    /// Logging out, restarting and shutting down go ahead as they always did.
    private static var macIsShuttingDown: Bool {
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue
        return [OSType(kAELogOut), OSType(kAEReallyLogOut), OSType(kAEShowRestartDialog), OSType(kAERestart), OSType(kAEShowShutdownDialog), OSType(kAEShutDown)].contains(reason ?? 0)
    }
}
