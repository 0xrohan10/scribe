# Scribe

Organize your meetings, notes, and follow-ups on macOS. Record in Hex; review the finished transcript in Scribe.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/5-library-dark.png">
  <img src="docs/screenshots/5-library.png" alt="Meeting library organized by folder and tag" width="1280">
</picture>

- Import final transcripts from Hex with their speaker labels and timestamps.
- Edit meeting titles and notes. Request a summary when you want decisions and action items.
- Manage meeting follow-ups and personal tasks in Todos.
- Turn selected summary bullets into editable Linear tickets. Review and create them together.
- Ask questions across saved meetings with citations.
- Organize calls with folders and tags.
- Connect multiple Google accounts and see upcoming events from selected calendars.

<details>
<summary>More screenshots</summary>

### Notes

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/3-note-highlight-dark.png">
  <img src="docs/screenshots/3-note-highlight.png" alt="A note highlights its surrounding transcript" loading="lazy" width="1280">
</picture>

### Summaries

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/2-summary-dark.png">
  <img src="docs/screenshots/2-summary.png" alt="Meeting summary with decisions and action items" loading="lazy" width="1280">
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

Screenshots use demo data.

</details>

## Get started

Alpha software. Requires macOS 14.2+. To import new meetings, use Hex with its local API enabled.

```sh
xcodegen generate
open Scribe.xcodeproj
```

Build and run in Xcode. Enable **Settings ▸ Hex ▸ Import meetings from Hex** before starting a meeting in Hex. Existing Scribe meetings remain available without Hex.

## Privacy

Scribe stores meetings and todos in a local SQLite database. Import does not transfer audio or call an AI provider. Questions, summaries and ticket drafts can send meeting text to your selected AI provider. Creating tickets shares their contents, including any quotes you keep, with Linear.

[Setup, development, and release guide](docs/guide.md) · [MIT License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
