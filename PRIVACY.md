# Privacy

Rapture for Mac is built so this section can be honestly short.

## What stays on your Mac

**Everything, with two opt-in exceptions you control.** Captured messages, their attachments, the app's settings, its runtime state, and its activity history. None of it leaves your computer unless you explicitly turn on **AI triage** running on your own Anthropic API key (which sends voice-note text to Anthropic) or **link enrichment** (which sends the URLs you capture to the sites they point at). Both are off by default. With both off, nothing about your captures ever leaves.

- Captured notes go into the folder *you* picked (default `~/Documents/Rapture Notes/`) as plain Markdown files with a small metadata header, or plain `.txt` files if you pick them in **Settings > Advanced**. Either way they're plain text. You own them. You can move, delete, encrypt, or sync them wherever you want. Triage (classification, titling, filing into `Notes/` and `Links/`) is deterministic string-matching that happens on your Mac by default: no AI, no network, and the verbatim transcription is never discarded. Meetings recorded in the Rapture iPhone app file into `Meetings/`, one note per meeting, and are never sent to any AI engine.
- `~/Library/Application Support/Rapture for Mac/settings.json`: your preferences (notes folder, other people whose texts you save and their names, replies, etc.).
- `~/Library/Application Support/Rapture for Mac/state.json`: runtime bookkeeping (the chat.db ROWID watermark, recent self-handle cache, the errors shown in the menu, how far setup got).
- `~/Library/Application Support/Rapture for Mac/activity.jsonl`: the history behind the **Activity** window and the last note in the menu. Each line records what the app did (a note filed, a failure, a reminder created), when, where the capture came from, a note title or short status, and a file path. It never holds note text, and it is never sent anywhere. The app trims it once it passes about 1 MB.
- `~/Library/Application Support/Rapture for Mac/Failed captures/`: exists only if a note has failed to save for 24 hours. The app then writes that note's text here as a plain file so it isn't lost, and tells you in the menu.

All of these are plain text. You can `cat` them and see exactly what's in there. Your optional Anthropic API key is in **none** of them. It lives in the macOS Keychain.

## AI triage (optional, off by default)

**Settings > Extras > Give my notes better titles and sort them** (AI triage) adds smart classification (Tasks/Ideas/Journal), concise titles, and light text cleanup. It is off by default and picks an engine automatically:

- **Apple Intelligence (macOS 26+, when available):** the capture is processed by Apple's on-device model. Nothing leaves your Mac. No account, no key, no network.
- **Your own Anthropic API key (only if you pasted a key, and either chose Claude in Settings > Advanced or Apple Intelligence isn't available):** Apple Intelligence stays the default. Choosing Claude, or a Mac without Apple Intelligence, sends each voice-note capture's text to Anthropic over HTTPS (`api.anthropic.com`) to classify and title it, under [Anthropic's API terms](https://www.anthropic.com/legal/commercial-terms). The model is Claude Sonnet 5.5 unless you pick Claude Haiku 4.5. This is the only way capture text can ever leave your Mac, it happens only with the toggle on and your own key entered, and Settings says which engine is active. Link captures are never sent — only voice notes, capped at the first 6,000 characters.

Either way: the AI never delays or blocks filing (if it's slow, offline, or erroring, the capture files deterministically and instantly), the verbatim transcription is always preserved in the note under `## Raw`, and no NoiseMeld server is ever involved. The API key is stored as a generic-password item in the macOS Keychain — never in a settings file, never synced.

## Link enrichment (optional, off by default)

**Settings > Extras > Save the text of the links I send** (link enrichment) fetches a YouTube transcript, an article's readable text, or the text of a public Facebook, Instagram, Threads or X post whenever a *link* capture files, saves it as a Markdown artifact in `Links/Media/`, and renames the note to the real video, page or post title. It is independent of AI triage and involves no AI at all, just plain HTTP fetches.

- **What is sent:** only the captured URL (and, for YouTube, the video ID it contains; for X, the post number it contains). Never your note text, never any identifier. Fetching a page tells that site roughly what opening the link in a browser would: your IP address and the URL.
- **Where it goes:** for YouTube links, `youtube.com` (its public oEmbed title endpoint and caption endpoints); for article links, the site the URL points at; for Facebook, Instagram and Threads links, that site; for X links, `cdn.syndication.twimg.com` (X's public embed feed, which gets the post number) and, only if that returns no text, `publish.twitter.com` (X's public oEmbed endpoint, which gets the link). Nothing is sent anywhere else, and no NoiseMeld server is involved.
- **How the app introduces itself to Meta:** for Facebook, Instagram and Threads links, the app identifies itself the way Meta's own link-preview crawler does (the user agent `facebookexternalhit/1.1`), not as a browser. Those sites show a logged-out browser an empty page and show their own link-preview crawler the page. The app never logs in, has no account to send and reads only public posts. A private or removed post, or a login page, gives no text and the note stays as filed.
- **When:** only while the toggle is on, only for link captures, and only in the moments after the note files. Re-capturing a link you already enriched reuses the existing artifact without a new fetch.
- **Failure is quiet:** if a fetch fails (no captions, a paywall, no network), the app retries briefly and then gives up silently. The link note is already filed and complete either way.

## Notes from the Rapture iPhone app

If you enable the **Rapture Mac** destination in the Rapture iOS app, your iPhone hands each capture to your own iCloud, inside a relay folder in Rapture's app container. macOS syncs that folder to your Mac like any other iCloud Drive content. This app watches the synced local copy (`~/Library/Mobile Documents/iCloud~noisemeld~Rapture/Relay/`), files each arrival into your notes folder, and deletes the relay copy.

In transit these captures are ordinary iCloud data moving between your devices, the same way this app's iMessage captures already transit Apple's iMessage infrastructure. Apple handles the transport; we have no visibility into it. No NoiseMeld server is involved, and the Mac app makes no network connections to do this: it reads a folder on your disk and the operating system moves the bytes. The grep check below covers this path too.

## What we collect about you

**Nothing.** No telemetry. No analytics. No crash reporter. No usage pings. No "anonymous" data collection. There is no backend, and nothing for us to receive even if we wanted it.

The app can make exactly **three** kinds of outbound connection, and none of them collects anything about you:

1. The optional **auto-update** check, a few seconds after each start and once a day while the app is open. It only *reads* public files from GitHub and sends no identifiers, no system profile, and no usage data. On by default, fully opt-out. Details in "Auto-update" below.
2. The opt-in **BYO-key AI engine** — only if you turned on AI triage, pasted your own Anthropic API key, and either chose Claude or Apple Intelligence isn't available. It sends capture text to Anthropic to classify it (see "AI triage" above); NoiseMeld receives nothing.
3. The opt-in **link enrichment** fetches, only if you turned on link enrichment, and only to YouTube, the site a captured link points at, or, for X links, two X hosts (see "Link enrichment" above). URLs only, never note text; NoiseMeld receives nothing.

Turn all three off (auto-update off; AI triage and link enrichment are already off by default) and the app makes no network connections at all.

Two opt-out features can *launch another program* without opening a connection themselves: auto-transcribe for YouTube captures, and auto-transcribe for Facebook and X videos (both in Settings > Advanced > Video transcripts with Claude Code). Each hands an enriched capture to your own locally installed Claude Code CLI, exactly as if you had run it in Terminal yourself, in a folder you choose in that same section. For Facebook and X, that happens only when the post holds a video; Instagram and Threads videos are never handed off. Any network use there is that tool's, under your own account and configuration. The app has no built-in folder, so until you choose one the features do nothing, which is why the toggles can default on. NoiseMeld receives nothing either way, and the grep check below is unaffected.

The `rapture` command and the Claude Code skill (Settings > Advanced > AI assistants, or run from the app's folder) read and list the notes in your notes folder on this Mac. They open no connection and send nothing to NoiseMeld. An assistant that you let use them sees your notes, and what it does with them follows its own privacy terms: Claude Code, for example, sends what it reads to Anthropic, as it does with any file. Nothing uses them until you install the skill or run the command yourself.

You can confirm the no-collection posture:

1. **Grep the source.** Outside the Sparkle updater, the only networking in the app is the two opt-in features: `grep -RnE "URLSession\.|URLRequest|NWConnection|NWListener" RaptureMac/RaptureMac/` returns matches **only** in `TriageAI/AnthropicEngine.swift` and `TriageAI/AnthropicWire.swift` (the BYO-key Anthropic call) and `Enrichment/URLSessionLinkFetcher.swift` (the link-enrichment fetches, including the Facebook, Instagram, Threads and X post fetches). Nothing else in the app touches the network.
2. **Look for an endpoint.** The only addresses the app can ever contact are the public update feed (and the GitHub `.dmg` you choose to install), opt-in with your own key `api.anthropic.com`, and, opt-in, YouTube, the sites whose links you capture, and, for X links, `cdn.syndication.twimg.com` and `publish.twitter.com`. There is no analytics or tracking endpoint anywhere to find, signed-entitlements or otherwise.

## Auto-update

Rapture can keep itself current using [Sparkle](https://sparkle-project.org), the standard open-source macOS updater. Besides the two opt-in features above (BYO-key AI, link enrichment), this is the only part of the app that uses the network.

- **When it looks:** a few seconds after each start, and once a day while the app is open. If your Mac is offline at that moment, Rapture waits until macOS says there is a connection. Asking macOS that contacts nobody. While the setup or permission window is open, the first look waits, for up to an hour.
- **What it fetches:** the update feed at `https://raw.githubusercontent.com/NoiseMeldOrg/rapture-mac/main/appcast.xml`, which also holds the "what's new" text, and the new `.dmg` from this repo's GitHub Releases. The `.dmg` is downloaded only if you click **Install Update**, or if you ticked "Automatically download and install updates in the future" in the update window. Both are public files; fetching them tells GitHub roughly what loading the release page in a browser would (your IP, around when). Nothing about your captures, settings, or usage is involved.
- **What it sends about you:** nothing. The request names the app and its version (`Rapture/1.0.153 Sparkle/2.9.3`) and the language your Mac is set to (`Accept-Language: en-US`), as web requests from a Mac do. Sparkle's optional anonymous system-profiling is disabled (`SUEnableSystemProfiling = NO`): no identifiers, no OS/hardware profile, no usage data.
- **Integrity:** every update must pass an **EdDSA signature** check against a public key baked into the app **and** Apple's notarization before it can install. A tampered, unsigned, or downgraded download is rejected.
- **Your off switch:** **Settings > General > "Check for updates automatically."** On by default. Turn it off and Rapture never looks for an update by itself: not at start, not later, and no mark or window appears. **Check Now** still works when you click it, or you can ignore updates entirely and re-download from GitHub yourself.

## Permissions the app asks for

| Permission | Why | What it can see |
|---|---|---|
| Full Disk Access | Required to read `~/Library/Messages/chat.db`, which is the only place macOS stores iMessage history. Not needed, and never asked for, when you turn off **Settings > Phone > Texts I send myself**. | Anything in your home folder. We use exactly one file: `chat.db` (read-only). |
| Automation → Messages | Required to send the `✅ Saved` reply in your iMessage thread via `osascript`. | We can ask Messages.app to send one specific outgoing reply per capture. |
| Output folder | The folder you picked for captures. | Just that folder. We don't write anywhere else. |
| iCloud relay folder | Watched so captures sent from the Rapture iPhone app can be filed. | Only Rapture's own iCloud container. Reading it needs no permission grant, and Full Disk Access is not involved. |
| Reminders *(optional)* | Requested only when you turn on **Settings > Extras > Make a reminder when I say "remind me to…"**. Creates a Reminder when a capture clearly says "remind me to…". | Your Reminders lists (names shown in the target picker). The app only ever *creates* reminders you dictated; it doesn't read, edit, or complete existing ones. Off by default. |
| Calendars *(optional)* | Requested only when you turn on **Settings > Extras > Put appointments in my calendar**. Creates a 1-hour event when a capture states an appointment with a date and time. | Your calendars (names shown in the target picker). The app only ever *creates* events you dictated; it doesn't read, edit, or delete existing ones. Off by default. |

If any of these become uncomfortable, revoke them in **System Settings → Privacy & Security**. The app will surface a permission-needed prompt and stop capturing until you re-grant.

## What we read from `chat.db`

Just the fields needed to filter and decode each message: `ROWID`, `guid`, `text`, `attributedBody`, `date`, `is_from_me`, `cache_has_attachments`, `service`, `handle.id` (the sender's phone or email), `chat.guid`, `chat.style`. For attachments: `filename`, `mime_type`, `transfer_name`.

We do **not** read your contacts (see below), your phone's name, your other databases (HealthKit, Photos, etc.), your browser history, or anything outside the chat.db file. The Full Disk Access grant gives us the *capability* to do so; the code does not. From the keychain, the app reads exactly one item: its **own** stored Anthropic API key (if you saved one in Settings > Advanced) — never any other keychain entry.

**Choosing a person from Contacts.** **Settings > Phone > Choose from Contacts…** opens macOS's own contact picker. An Apple process draws it and holds the Contacts permission itself. Rapture never asks for that permission and cannot see the list. It gets the one phone number or email address you click, with that person's name, and keeps both in `settings.json`.

From your iCloud Drive we read exactly one folder: Rapture's own relay folder described above, containing only the `.txt` and `.m4a` files the Rapture iPhone app wrote for this Mac to file. Nothing else in your iCloud Drive is opened.

## Third-party dependencies

Two:

- **[GRDB.swift](https://github.com/groue/GRDB.swift)**: a Swift wrapper around SQLite, pinned in `Package.resolved`. Used read-only against `chat.db`. GRDB itself has zero network code.
- **[Sparkle](https://github.com/sparkle-project/Sparkle)**: the standard open-source macOS updater. It is the only networked component, and only for the auto-update feature described above (fetch the appcast, download a release you choose to install, verify its signature). It sends no usage data; its anonymous system-profiling is disabled.

That's the entire third-party surface. No analytics SDK, no crash reporter, no logger that phones home, no AI/LLM SDK, no scraping library — the optional BYO-key engine and the optional link-enrichment fetcher are each a few hundred lines of plain `URLSession` code in this repo, not vendor SDKs, and the optional Apple engine is the system FoundationModels framework.

## What the `✅ Saved` reply looks like to your iMessage thread

When the app sends `✅ Saved` to confirm a capture, that message goes through Apple's iMessage infrastructure exactly the way any other iMessage would. Apple handles the transport; we have no visibility into it. The reply lands in your own iMessage thread on your phone, in the same chat as the conversation history.

If you'd rather not send replies, set **Settings > Phone > Text me "✅ Saved"** to **Never** and the app falls back to a `UNUserNotification` for catch-up summaries (still local).

## Reporting concerns

Email `michael@noisemeld.com`. See [SECURITY.md](./SECURITY.md) for the full disclosure flow.

## Changes to this policy

If this changes in a future release, the change is recorded in [CHANGELOG.md](./CHANGELOG.md) and called out in the release notes. We won't change the privacy posture quietly.
