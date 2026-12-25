import Foundation

/// The first-run "where should your notes go?" answers (onboarding M2), asked
/// inside setup. Capture never waits on this: a note that arrives before the
/// answer makes the default folder, and moves with the rest when the user
/// picks a place.
@MainActor
enum DestinationChoiceFlow {

    /// Setup's Continue on the folder step. Returns true when the question is
    /// settled and setup may go on; false when the person cancelled a question
    /// about moving notes, or the folder could not be used.
    ///
    /// A vault or a synced folder holds other files, so Rapture's folder goes
    /// inside it without asking for a name: the list already said so. A folder
    /// picked by hand gets the full question.
    static func settle(
        _ offer: FolderOffer,
        appState: AppState,
        prompt: DestinationChangeFlow.ContainmentPrompt = DestinationPrompts.containment,
        consent: @escaping AppState.RelocationConsent = DestinationPrompts.consent
    ) async -> Bool {
        let current = appState.settings.settings.outputFolder
        switch offer.kind {
        case .current:
            keepCurrent(appState: appState)
            return true
        case .standard where current == nil || DestinationNudge.isDefault(current, defaultFolder: offer.url):
            appState.settings.ensureDefaultOutputFolder()
            keepDefault(appState: appState)
            return true
        case .standard, .picked:
            return await choose(offer.url, appState: appState, prompt: prompt, consent: consent)
        case .vault, .synced:
            // The first name can be taken; the second suggestion is free.
            var tries = 0
            return await choose(
                offer.url, appState: appState,
                prompt: { _, suggested, _ in
                    tries += 1
                    return tries > 2 ? .cancel : .contain(name: suggested)
                },
                consent: consent)
        }
    }

    /// Setup run again, and the folder stays as it is.
    static func keepCurrent(appState: AppState) {
        appState.state.update { $0.destinationChoicePending = false }
    }

    /// "Keep the default" is a real answer: the question is settled for good,
    /// and the default-folder nudge never appears.
    static func keepDefault(appState: AppState) {
        appState.state.update {
            $0.destinationChoicePending = false
            $0.defaultDestinationNudgeDismissed = true
        }
    }

    /// Closing the window without answering: don't ask again at every launch,
    /// but leave the question open so the menu nudge can raise it later.
    static func dismiss(appState: AppState) {
        appState.state.update { $0.destinationChoicePending = false }
    }

    /// A place was picked: containment and move consent run as in Settings.
    /// The question counts as answered only when notes go to that place now
    /// (Cancel inside the flow, or a failed move, leaves it open).
    static func choose(
        _ url: URL,
        appState: AppState,
        prompt: DestinationChangeFlow.ContainmentPrompt = DestinationPrompts.containment,
        consent: @escaping AppState.RelocationConsent = DestinationPrompts.consent
    ) async -> Bool {
        guard let target = await DestinationChangeFlow.change(to: url, appState: appState, prompt: prompt, consent: consent),
              let now = appState.settings.settings.outputFolder,
              OutputFolderMigrator.normalize(now).path == OutputFolderMigrator.normalize(target).path
        else { return false }
        appState.state.update { $0.destinationChoicePending = false }
        return true
    }
}
