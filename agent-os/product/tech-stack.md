# Tech Stack

> Last Updated: 2026-07-13
> Version: 2.0.0

## Platform & Language

- macOS 14+ (Sonoma) menu-bar app — `LSUIElement=YES`, no Dock icon
- Swift 5.9+, Xcode 26+
- SwiftUI + `MenuBarExtra(.window)` style
- MVVM with async/await + `@Observable`

## Why macOS 14 deployment target

- `MenuBarExtra(.window)` polish (macOS 13+, refined in 14)
- `SMAppService.mainApp` for launch-at-login (macOS 13+, polished in 14)
- Observation framework `@Observable` (macOS 14+)
- Mirrors the iOS app's preference for modern APIs over wide compatibility

## Apple frameworks

- **AppKit (bridged):** `NSOpenPanel` for folder picker
- **Foundation:** `FileManager`, `Process` (for `osascript`), atomic writes, `URLSession` (the two opt-in outbound features only)
- **ServiceManagement:** `SMAppService.mainApp` for launch-at-login
- **UserNotifications:** `UNUserNotificationCenter` for catch-up fallback when reply mode is off
- **EventKit:** Reminders/Calendar handoff (opt-in, triage engine M3). Confined to `SystemEventKitClient`.
- **FoundationModels (macOS 26+, weak-linked):** the on-device AI triage engine (opt-in, M4). Confined to `AppleFoundationEngine`; deployment target stays macOS 14.
- **Security (Keychain):** one generic-password item — the optional Anthropic API key (`KeychainStore`).
- **OSLog:** structured logging via `Logger`

## Third-party (SPM)

- **GRDB.swift** — Swift SQLite wrapper, read-only against `~/Library/Messages/chat.db`. Chosen over raw `sqlite3` for safer async API and prepared-statement handling. https://github.com/groue/GRDB.swift
- **Sparkle** — the standard open-source macOS updater (shipped v1.0.80). EdDSA-verified feed, system profiling disabled.

That's it. No Sendblue SDK (no cloud mode in v1), no AI/LLM SDK, no scraping library — the BYO-key Anthropic engine and the link-enrichment fetcher are plain `URLSession` code in this repo (`TriageAI/`, `Enrichment/`), and PRIVACY.md names every networking file.

## Persistence

- `~/Library/Application Support/Rapture for Mac/settings.json` — user preferences
- `~/Library/Application Support/Rapture for Mac/state.json` — runtime state (chat.db watermark, self-handle cache timestamp, recent echo entries)
- `~/Library/Application Support/Rapture for Mac/output-folder.path` — plain-text absolute path of the current output folder (implemented via `OutputFolderSidecar`). Public contract for downstream consumers (Claude Code SessionStart hook, OpenClaw / Hermes skills, custom scripts). Rapture rewrites this atomically whenever the user picks or changes the output folder in Settings → General (and on first-launch default initialization), so consumers track folder changes without reading `settings.json`.
- **Atomic writes:** `.tmp` → `rename(2)` for all four files
- **Output folder:** user-chosen via `NSOpenPanel`, stored as a plain absolute-path `URL` in `settings.json`. The app is **not** sandboxed, so no security-scoped bookmark is needed. Defaults to `~/Documents/Rapture Notes/`: a new user picks the folder in setup, and a note that arrives before the answer makes the default one, so capture never waits. Changing the folder relocates the existing notes tree to the new location automatically (`AppState.setOutputFolder` → `OutputFolderMigrator`): same-volume atomic rename, cross-volume copy-verify-delete, merge-never-clobber on collisions, source left intact on failure. The capture pipeline is quiesced via `CaptureGate` during the move. The one directory-removal primitive lives in `FileSafety.removeIfEmpty` (removes only a verified-empty directory; dotfiles count as content), so no path can delete a folder that still holds data.
- **DEBUG-build isolation:** the Application Support container name and the default output folder are `#if DEBUG`-conditional (`Rapture for Mac (Debug)` / `~/Documents/Rapture Notes (Debug)/`), so development and manual relocate-testing never share state with — or default into — the installed app's real `settings.json`/`state.json`/sidecar or notes. See `agent-os/specs/2026-06-26-0916-output-folder-data-safety-hardening/`. A Debug build also has its own bundle identifier, `noisemeld.RaptureMac.debug`, and display name, "Rapture (Debug)" (both set in the Debug build configuration, locked by `DebugBuildIdentityTests`). macOS records privacy grants under the bundle identifier, and a Debug launch under the shared identifier replaced the installed app's Full Disk Access grant with a denial on 2026-11-15.
- **Transcript pipeline folder:** `Settings.transcriptPipelineFolder` is the folder the auto-transcribe session (`claude -p`, see `TranscriptDispatch/`) runs in. It is a plain path chosen in Settings → Advanced → Video transcripts with Claude Code, with a leading `~` expanded when read, and `TranscriptDispatchService` reads it at every dispatch. Absent means not set, and not set means the feature is off. App code holds no default, fallback, or migration path: the app is public, so no machine-specific path belongs in it.
- **Opt-in starter scaffold:** `Settings.seedScaffold` (off by default) seeds a generic template `CLAUDE.md` (assistant rules for the triaged tree) into an *empty, `CLAUDE.md`-less* output folder via `OutputFolderScaffold` (strictly idempotent and non-destructive). The app creates the note subfolders itself as captures file. `Settings` decodes leniently (`decodeIfPresent`) so older `settings.json` files without the field still load.

## Permissions

| Permission | Required for | UX |
|---|---|---|
| Full Disk Access | Reading `~/Library/Messages/chat.db` | Step two of the setup window (or the stand-alone help window) → deep-link to System Settings → poll every 2s. Not needed when `readMessages` is off |
| Automation → Messages.app | `osascript` send via Messages | Pre-prompt → OS prompt on first send |
| User-selected folder | Output destination | `NSOpenPanel` with `canCreateDirectories=true`; path persisted in `settings.json` (no bookmark — app is unsandboxed) |

## Sandboxing

**Off.** Sandboxing would block:

- Reading `chat.db` (system-protected path)
- Writing to arbitrary user folders (Dropbox, Drive, etc.)
- AppleScript control of Messages.app
- Spawning `osascript` as a child process

All easier outside the sandbox. Distribution is signed + notarized DMG, not Mac App Store.

## Distribution

- **License:** Apache-2.0. Matches `claude-channel-rapture`; mirrors the FOSS posture across the Rapture product line.
- **Source:** [`NoiseMeldOrg/rapture-mac`](https://github.com/NoiseMeldOrg/rapture-mac) (public).
- **Binaries:** Developer ID-signed + notarized DMG attached to GitHub Releases. End users drag the `.app` into Applications.
- **Code signing:** Developer ID Application, team `P8PLTH44DF` (shared with rapture-ios)
- **Hardened runtime:** ON (required for notarization)
- **Notarization:** `notarytool` via App Store Connect API key `GX6DYX9S2M` (shared with rapture-ios; see `~/.appstoreconnect/private_keys/`)
- **Stapling:** `xcrun stapler staple` the notarized DMG

### Mac App Store

Not in v1, not in v1.1, and not by choice. The MAS sandbox blocks `chat.db` reads regardless of TCC grants and blocks the `osascript` subprocess used for in-thread `✓ Saved` replies. A future "cloud-only" SKU built from a subset of the codebase could plausibly ship in MAS (no chat.db, no AppleScript), but that's a v2 product question, not a v1 design constraint.

## Versioning

Plan: mirror rapture-ios's git-commit-count auto-versioning via a Run Script build phase. Implementation deferred to Phase 14.

## Development tooling

- **Xcode 26+**
- **GitHub:** `NoiseMeldOrg/rapture-mac` (private)
- **Testing:** XCTest. No UI tests in v1 — the pipeline is testable via unit tests against fixture chat.db rows.
- **CI/CD:** none in v1

## Out of scope for v1

- **Networking (inbound / cloud):** no Hummingbird, cloudflared, Sendblue, webhook listener, MMS download. Entirely deferred to v1.1 with VPS-relay architecture. Outbound is enumerated and narrow: Sparkle updates (opt-out), the BYO-key Anthropic engine (`TriageAI/AnthropicEngine.swift`, opt-in), and the link-enrichment fetcher (`Enrichment/URLSessionLinkFetcher.swift`, opt-in, triage-engine M5) — all plain `URLSession`, all named in PRIVACY.md's grep claim.
- **Keychain:** one generic-password item — the user's optional Anthropic API key (triage-engine M4, `Persistence/KeychainStore.swift`; DEBUG builds use an isolated service name). Never in settings.json. This supersedes the original "no secrets in v1" line.
- **Analytics:** no PostHog / TelemetryDeck.
- **Auto-update:** Sparkle — shipped v1.0.80, no longer out of scope.
