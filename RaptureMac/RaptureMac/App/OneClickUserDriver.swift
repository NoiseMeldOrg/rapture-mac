import AppKit
import Sparkle

/// Sparkle's own update windows, with one step taken out. After "Install
/// Update" has downloaded and checked a new version, Sparkle asks a second time
/// ("Ready to Install"). The person already said yes, so this answers for them.
/// The window goes away, and Rapture says itself what it is waiting for.
///
/// The alerts "You're up to date" and "Update Error" are opened a little
/// differently, see `openAlert`. Everything else is passed on unchanged.
@MainActor
final class OneClickUserDriver: NSObject, SPUUserDriver {
    private let windows: SPUStandardUserDriver

    init(windows: SPUStandardUserDriver) {
        self.windows = windows
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        windows.dismissUpdateInstallation()
        reply(.install)
    }

    /// Sparkle calls from inside the main queue, and its alerts wait there for
    /// a click. Until then nothing else on the main queue runs, so no note was
    /// saved while such an alert was open, for hours if nobody was at the Mac.
    /// Opened from the run loop instead, the main queue goes on behind it.
    private func openAlert(_ open: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(open) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        openAlert { [windows] in windows.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        openAlert { [windows] in windows.showUpdaterError(error, acknowledgement: acknowledgement) }
    }

    // MARK: - Passed on

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        windows.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        windows.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        windows.showUpdateFound(with: appcastItem, state: state, reply: reply)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        windows.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        windows.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        windows.showDownloadInitiated(cancellation: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        windows.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        windows.showDownloadDidReceiveData(ofLength: length)
    }

    func showDownloadDidStartExtractingUpdate() {
        windows.showDownloadDidStartExtractingUpdate()
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        windows.showExtractionReceivedProgress(progress)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        windows.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        windows.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func showUpdateInFocus() {
        windows.showUpdateInFocus()
    }

    func dismissUpdateInstallation() {
        windows.dismissUpdateInstallation()
    }
}
