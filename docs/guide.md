# Scribe guide

[Back to README](../README.md)

## Layout

```
App/                      thin app target: composition root (AppModel), MenuBarExtra, the main window, views
  Providers.swift         AI and search provider registries
Packages/ScribeKit/       shared meeting models, repositories, notes, AI, calendar, and preferences
  Sources/Persistence/    local SQLite library, Hex completion events and final transcript importer
project.yml               XcodeGen spec for Scribe.xcodeproj
```

## Develop

```bash
xcodegen generate
```

```bash
open Scribe.xcodeproj
```

```bash
cd Packages/ScribeKit && swift test
```

Run app-model tests with `xcodebuild test -project Scribe.xcodeproj -scheme Scribe -destination 'platform=macOS'`. These tests use isolated preferences and an in-memory secret store.

Debug builds can render the main screens with demo data, without permissions or API keys. Run the built app binary with `--screenshots <dir>`, for example `build/DerivedData/Build/Products/Debug/Scribe.app/Contents/MacOS/Scribe --screenshots build/screenshots`.

The `scribe` developer CLI includes `db` to inspect a database and `gate` to score questions with the Jev search gate through its API. See `swift run scribe help <subcommand>` in `Packages/ScribeKit`.

`swift run scribe ui demo` runs the Debug app in `--ui-testing` mode with a synthetic saved meeting and offline AI and Linear services. It checks notes, Q&A, manual summaries, Linear tickets, filing and todos. The terminal needs Accessibility access.

After building Debug, run `swift scripts/check-calendar-ui.swift` from the repo root to check Google Calendar setup, configuration save, and navigation between Upcoming and Recent. This starts a separate app instance with fake providers and temporary meeting data. It does not open Google sign-in or use real credentials. The terminal needs Accessibility access.

One drawing generates the app icon at `App/AppIcon.icon` and the menu bar mark, `ScribeMark` in `App/Assets.xcassets`. After changing the drawing, run `swift scripts/make-icons.swift`.

Debug builds use your Apple Development certificate, so macOS keeps their permissions and Keychain access across rebuilds. Create a certificate in Xcode ▸ Settings ▸ Accounts.

Settings ▸ About shows the version, build number, and source commit. On each build, `scripts/stamp-version.sh` reads these values from git and writes them to the app's Info.plist.

- The version comes from the latest `vX.Y.Z` tag. Later commits use the next patch's prerelease version. Three commits after `v0.2.0` produce `0.2.1-dev.3`. `ScribeVersion` stores the full version. `CFBundleShortVersionString` stores the tag's numeric `X.Y.Z`, as macOS requires.
- `CFBundleVersion` stores the commit count from `git rev-list --count HEAD`. It increases with each commit on `main`.
- `ScribeGitSHA` stores the short commit SHA.

The values in `project.yml` are placeholders.

## Import meetings from Hex

Run Hex from `/Applications/Hex.app` and turn on its local API in Hex settings. Scribe uses the CLI bundled with Hex. It does not enable the API for you.

Turn on **Settings ▸ Connections ▸ Import meetings from Hex** before starting a meeting in Hex. The connection status appears below the switch. If Hex is closed or busy, or its CLI is unavailable, Scribe retries automatically. Once connected, new, completed meetings appear in Scribe’s library. Turning import off keeps saved meetings. Turning it on again starts a new import period; meetings started while it was off are skipped.

Hex handles all recording and transcription. Scribe needs no microphone or system audio access. Importing or opening a meeting does not generate a title or summary. Scribe sends meeting text to the selected AI provider when you ask a question, request a summary or generate ticket drafts. Older saved meetings remain accessible with import turned off.

Upgrading keeps your existing library and Hex import preference. It does not delete old audio files or downloaded transcription models. Deleting an individual meeting still removes its old Scribe recording files after confirmation.

## Correct a transcript

Check **Possibly misheard** in the summary, or ask for a correction in chat. Review the proposed spelling and edit it if needed. **Fix** replaces all matching words or phrases in this transcript and saves the correction to your vocabulary. Select **Dismiss** to skip a suggestion.

## Google Calendar

Choose **Settings ▸ Connections ▸ Google Calendar** to connect Google accounts. Select the calendars to show for each account. **Upcoming** shows timed events for the next seven days, including meetings in progress. All-day events, cancelled events, and events you declined are not shown. Times use your Mac's time zone. The page refreshes when opened and once per minute while open. Use **Refresh** to check again.

### Open a transcript from a calendar event

1. Enable **Settings ▸ Connections ▸ Import meetings from Hex** before you start the meeting in Hex. Wait for the completed meeting to appear in the Scribe library.
2. Choose **Upcoming ▸ Recent** for events that ended in the past seven days. If the scheduled event is still in progress, use **Upcoming**.
3. Choose **Link transcript…** beside the event. Search by the saved meeting title, check the date and time, select the meeting, and choose **Link and open**.

Use **Open transcript** to return to the transcript. The menu beside it lets you change or remove the link. Scribe saves the link locally for that event only. Disconnecting the Google account removes its links and keeps your saved meetings. Scribe does not change Google Calendar or automatically match events by title or time.

### Set up Google sign-in

This source build needs your own Google OAuth configuration:

1. In [Google Cloud Console](https://console.cloud.google.com/), create or select a project and enable **Google Calendar API**.
2. Configure the OAuth consent screen. For an external app in Testing, add the Google accounts you will connect as test users. Add the read-only Calendar list and event scopes (`https://www.googleapis.com/auth/calendar.calendarlist.readonly` and `https://www.googleapis.com/auth/calendar.events.readonly`), plus `openid` and `email`.
3. Create an OAuth client with application type **Desktop app**. Do not use a Web application client.
4. In Scribe's calendar settings, enter both the client ID and client secret from the same Desktop app client. Choose **Save configuration**, then **Add Google account**. If you previously saved only the ID and got HTTP 400 after consent, add the matching secret, save again, and retry sign-in.
5. Complete sign-in in your browser. Scribe receives the result through a temporary local loopback listener. The primary calendar is selected by default. You can select other calendars or add another account.

Use **Add Google account** to sign in again if access expires. External Google apps in Testing can have refresh tokens that expire after seven days. A distributed app needs its own OAuth consent and verification setup. Disconnect all accounts before changing the OAuth client configuration.

Scribe stores refresh tokens and the client secret in Keychain. It stores account emails, calendar names, selections, and the IDs of linked events and meetings in local preferences. Event titles and times stay in memory. **Disconnect** removes the account's refresh token, calendar data, and transcript links. It does not delete saved meetings or revoke the Google grant. To revoke access, remove Scribe in your Google account's third-party connections settings.

## Create Linear tickets

1. In **Settings ▸ Connections ▸ Linear**, enter a personal API key with permission to read teams and projects and create issues. Choose **Save**.
2. Open a meeting summary and select **Create Linear tickets**. Check the workspace name. To switch workspaces, replace the key in Settings.
3. Select one bullet per ticket. Choose **Generate drafts** to send the meeting title, selected bullets and transcript to your AI provider.
4. Select a team and an optional project for the batch. Edit the drafts and check the quotes and speaker names. Remove anything the team should not see.
5. Choose **Create** to send the drafts to Linear. Scribe saves links in the meeting summary. If creation stops, check Linear before you retry the remaining drafts.

Scribe stores one key in `~/Library/Application Support/Scribe/Linear/api-key`. The file is unencrypted. Other apps running under your account may be able to read it. **Remove** deletes the local key. To revoke it, use Linear.

## Todos

Choose **Todos** in the sidebar to manage tasks without starting a meeting. Enter a title to add a task. Click a task to edit its owner, notes, and due date. Choose **Mark Completed** for work you finished, or **Close — not doing** for work you will not do. Both leave the open queue. Use **Reopen** in **Completed** or **Closed** to bring a task back. **Today** includes overdue open tasks. Search matches task text, owners, and meeting titles.

Scribe imports meeting summary action items, including actions from summaries saved before this version. Use the plus button in a saved meeting to add a linked todo yourself. Source links open the original meeting. Deleting a meeting keeps its todos with the old meeting title but no live link.

Regenerating a summary preserves task edits and completion. It does not restore deleted imports. Matching uses the meeting, task wording, and owner, ignoring case and repeated whitespace. Different wording can create a new task. Manually added meeting tasks use the same matching rule. Completing a task does not change the saved summary.

Exact `YYYY-MM-DD` dates become due dates. Other wording, such as "Friday" or "next week", stays as an unconfirmed suggestion until you choose a date. Unconfirmed suggestions do not count as overdue. Scribe stores todos locally in SQLite without extra AI requests or audio storage.

## Organize related meetings

To file one meeting or edit its tags, open the meeting and click the folder icon in the toolbar.

To organize several meetings, click **Organize** above the search field. **Auto-organize unfiled meetings** checks the whole library, even when a filter is active. It moves clear title matches into existing folders and creates folders for recurring names supported by title patterns or summaries. It recognizes names with different spacing, such as "North Star" and "NorthStar". It leaves conflicting matches for review.

To choose meetings yourself, review suggested groups based on titles, notes, summaries, and final transcripts. Clear any meetings you want to exclude, and edit the folder name. Click **Create & file** to move the selected meetings. Closing the window leaves the remaining suggestions unchanged.

Scribe also checks new Hex imports against existing folders on this Mac. It uses folder names, titles, transcript terms, and named speakers. For example, if **Project Atlas** contains “Atlas kickoff”, Scribe can file “Atlas engineering review” there. If multiple folders match or the evidence is weak, the meeting stays unfiled. Moving a meeting to **Unfiled** excludes it from auto-organization and future suggestions. No AI request is needed.

## Ask across saved meetings

Choose **Ask your meetings** in the sidebar to ask about decisions, owners, or discussions across all saved transcripts, notes, and summaries. This searches the whole library, independent of the selected folder or tag. Answers stream from the selected AI provider. Expand **Source quotes** to inspect the saved excerpts; click a citation or meeting title to open its meeting.

Try “How did the launch date change across meetings?” Scribe first searches for your keywords. It then uses names and shared terms from the strongest matches to find related meetings, even when their titles differ. It can miss a follow-up that uses entirely different terms. Check the dated source quotes to confirm that meetings refer to the same topic.

Scribe sends up to 12 excerpts from matching and related meetings, plus conversation context, to the configured AI provider. It does not search audio or the web. If nothing matches, Scribe returns a no-results message without an AI request. The next question uses any transcript corrections or meeting deletions. Conversations stay in memory until you clear them or quit Scribe.

## Meeting titles

Scribe keeps the imported title until you change it. Edit the title of a saved meeting and choose **Save**, or press Return.

## Adding a provider

1. Write an adapter conforming to `LLMProvider` or `WebSearchTool` in `Intelligence/`.
2. Register it in `App/Providers.swift`.

## Release

1. Set `DEVELOPMENT_TEAM` in `Config/Signing.xcconfig`.
2. Store your notary credentials once:

   ```bash
   xcrun notarytool store-credentials scribe-notary --apple-id you@example.com --team-id TEAMID
   ```

3. Tag the release. Pick `patch`, `minor` or `major` by semver. The script tags `HEAD` with the next version and prints the push command:

   ```bash
   scripts/bump.sh minor
   ```

4. Build, notarize and staple. This refuses to run unless `HEAD` is a version tag:

   ```bash
   scripts/release.sh
   ```

5. Push the commit and its tag. `bump.sh` makes annotated tags, so `--follow-tags` pushes them with `main`:

   ```bash
   git push origin main --follow-tags
   ```

The app is unsandboxed, uses the hardened runtime, and is signed with Developer ID.

### Installing a local build without Developer ID

Until the Developer ID certificate exists, `scripts/release.sh` can't sign. To put a Release build in `/Applications` on your own Mac, build it unsigned and sign it with your Apple Development certificate. That's the same certificate Debug builds use, so macOS keeps Scribe's permissions and Keychain access. From the repo root:

1. Build Release without signing:

   ```bash
   xcodebuild -project Scribe.xcodeproj -scheme Scribe -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build/ReleaseCheck build CODE_SIGNING_ALLOWED=NO
   ```

2. Copy it into a new folder named after the commit:

   ```bash
   ditto build/ReleaseCheck/Build/Products/Release/Scribe.app build/release-$(git rev-parse --short HEAD)/Scribe.app
   ```

3. Sign it with your Apple Development certificate. Run `security find-identity -v -p codesigning` to list certificates:

   ```bash
   codesign --force --deep --options runtime --timestamp=none --sign "Apple Development" build/release-$(git rev-parse --short HEAD)/Scribe.app
   ```

4. Quit the running Scribe:

   ```bash
   osascript -e 'quit app "Scribe"'
   ```

5. Delete the old copy:

   ```bash
   rm -rf /Applications/Scribe.app
   ```

6. Copy in the new one:

   ```bash
   ditto build/release-$(git rev-parse --short HEAD)/Scribe.app /Applications/Scribe.app
   ```

7. Open it:

   ```bash
   open /Applications/Scribe.app
   ```

This build isn't notarized, so it's only for your own Mac. Gatekeeper blocks it anywhere else.

## Known gaps / next

- Anthropic `pause_turn`, used for long server-tool turns, isn't continued automatically yet.
- Long meetings send about the most recent 120,000 characters of transcript. Extend `TranscriptContextProvider` to add chunking or retrieval.
- Transcription, summaries, and extracted action items can contain errors. Check important details against the transcript.

## License

Scribe is licensed under the [MIT License](../LICENSE). Third-party code retains its respective licenses; see [third-party notices](../THIRD_PARTY_NOTICES.md).
