# Scribe

Organize your meetings, notes, and follow-ups on macOS. Record in Hex; review the finished transcript in Scribe.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/2-summary-dark.png">
  <img src="docs/screenshots/2-summary.png" alt="Scribe's meeting library with a selected call, its decisions, and action items" width="1280">
</picture>

## What's new in v0.4.0

**Upgrading from v0.3.0?** Hex now handles recording and transcription. Your saved meetings stay available in Scribe. Before your next call, [set up Hex import](docs/guide.md#import-meetings-from-hex) to receive the finished transcript with speaker labels and timestamps.

- **Google Calendar:** Connect multiple accounts and choose which calendars to show. Go to **Upcoming ▸ Recent** to [link a saved transcript](docs/guide.md#open-a-transcript-from-a-calendar-event) to an event from the past seven days.
- **Library:** Search saved meeting content and [organize related meetings](docs/guide.md#organize-related-meetings) into folders.
- **Linear:** [Draft tickets](docs/guide.md#create-linear-tickets) from selected summary bullets. Review each draft before creating issues and keep links in the meeting summary.
- **Todos:** [Close tasks](docs/guide.md#todos) you won't do while keeping them separate from completed work.

<details>
<summary>More screenshots</summary>

### Notes

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/3-note-highlight-dark.png">
  <img src="docs/screenshots/3-note-highlight.png" alt="A note highlights its surrounding transcript" loading="lazy" width="1280">
</picture>

### Transcripts

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/5-library-dark.png">
  <img src="docs/screenshots/5-library.png" alt="A timestamped transcript beside the meeting list" loading="lazy" width="1280">
</picture>

### Todos

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/7-todos-dark.png">
  <img src="docs/screenshots/7-todos.png" alt="Tasks with owners, due dates, and meeting links" loading="lazy" width="1280">
</picture>

### Ask your meetings

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/6-ask-meetings-dark.png">
  <img src="docs/screenshots/6-ask-meetings.png" alt="An answer with citations to saved meetings" loading="lazy" width="1280">
</picture>

### Settings

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/4-settings-dark.png">
  <img src="docs/screenshots/4-settings.png" alt="Connections settings for Hex, Google Calendar, and Linear" loading="lazy" width="1280">
</picture>

Screenshots use demo data.

</details>

## Get started

Alpha software. Requires macOS 14.2+. To import new meetings, use Hex with its local API enabled.

```sh
xcodegen generate
open Scribe.xcodeproj
```

Build and run in Xcode. Enable **Settings ▸ Connections ▸ Import meetings from Hex** before starting a meeting in Hex. Once the transcript appears in your library, you can add notes, request a summary, or [ask questions across meetings](docs/guide.md#ask-across-saved-meetings) with citations.

For Google Calendar, [set up a Desktop OAuth client](docs/guide.md#set-up-google-sign-in) and save both its client ID and client secret in Scribe.

## Privacy

Scribe stores meetings and todos in a local SQLite database. Import does not transfer audio or call an AI provider. Questions, summaries and ticket drafts can send meeting text to your selected AI provider. Creating tickets shares their contents, including any quotes you keep, with Linear.

Google Calendar access is read-only. Transcript links stay on your Mac. Scribe stores Google refresh tokens and the OAuth client secret in Keychain. The [Linear API key](docs/guide.md#create-linear-tickets) is stored in an unencrypted local file.

[Setup, development, and release guide](docs/guide.md) · [MIT License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
