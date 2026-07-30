<p align="center">
  <img src="Cadence/Assets.xcassets/AppIcon.appiconset/icon_1024x1024.png" width="128" height="128" alt="Cadence app icon">
</p>

<h1 align="center">Cadence</h1>
<p align="center">A native macOS study/schedule dashboard built on top of the notes you already own.</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS%2014%2B-black?style=flat-square">
  <img alt="UI" src="https://img.shields.io/badge/UI-SwiftUI-orange?style=flat-square">
  <img alt="Data" src="https://img.shields.io/badge/data-SwiftData%20%2B%20GRDB-blue?style=flat-square">
  <img alt="AI" src="https://img.shields.io/badge/AI-local%20MLX%20%2B%20BYOK-8A2BE2?style=flat-square">
  <img alt="Status" src="https://img.shields.io/badge/status-v1%20shipped%2C%20CloudKit%20pending-yellow?style=flat-square">
</p>

Cadence indexes a folder of course notes, resources, and metadata — it never owns your data. Everything the app knows can be read, edited, or reconstructed with nothing more than a text editor and `git`. Notes are still written in [Obsidian](https://obsidian.md); Cadence is the dashboard layered on top: schedule, deadlines, spaced-repetition review, hybrid search, and a vault-grounded AI chat, all reading from and writing back to plain files.

Built with SwiftUI + SwiftData, targeting macOS 14+.

<p align="center"><b>
  <a href="#philosophy">Philosophy</a> ·
  <a href="#features">Features</a> ·
  <a href="#ai-layer">AI layer</a> ·
  <a href="#project-structure">Project structure</a> ·
  <a href="#tech-stack">Tech stack</a> ·
  <a href="#get-it-running">Get it running</a> ·
  <a href="#testing">Testing</a> ·
  <a href="#documentation">Documentation</a> ·
  <a href="#known-gaps">Known gaps</a>
</b></p>

---

## Philosophy

> Plain files are the source of truth. The app's SwiftData store is a cache/index, always rebuildable from the files on disk.

Concretely:

- **Notes are edited in [Obsidian](https://obsidian.md), not in Cadence.** The app never builds its own markdown editor — it indexes your vault and deep-links back into Obsidian via `obsidian://` URIs.
- **User-authored state round-trips to disk — both directions.** Courses, deadlines, and review topics are written to `course.yaml` / `deadlines.json` / `topics.json` inside each course folder on every commit pass, and read back by `VaultImporter`: automatically when the store is empty at launch, and on demand from Settings. Clone the vault onto another Mac and the app rebuilds itself from the files. Where a file and the app disagree, the file wins. See [`docs/on-disk-format.md`](docs/on-disk-format.md).
- **File-derived data is a disposable cache.** `NoteIndex` and `ResourceItem` (SwiftData) and the FTS5/vector index (GRDB/SQLite) are never a system of record — they're rebuilt from the vault at will and are deliberately excluded from CloudKit sync.
- **Version history is free.** The vault is a git repo; every meaningful change is auto-committed locally, with optional periodic or manual push to a remote. No force-push, ever, anywhere.

## Features

| Area | What it does |
|---|---|
| **Today** | Landing screen — today's classes, deadlines due/overdue, reviews due. |
| **Schedule** | Mon–Fri weekly grid of course sessions, optional term dates (a finished course stops appearing and stops notifying) and a vault-level no-class-days list, "next class in Xh Ym" live countdown, tap-to-detail, one-time `.ics` drag-and-drop import, full manual CRUD. |
| **Deadlines** | Add/edit/complete assignments and exams per course; sorted list + month-calendar view; countdown text; overdue flagging; optional points earned/possible. Every deadline syncs to a dedicated macOS Calendar via EventKit. |
| **Resources** | Per-course file shelf backed by each course's `Resources/` folder — two-way sync via an FSEvents watcher, so dropping a file in Finder or the app shelf shows up either way. Quick Look preview. |
| **Library** | One browse-and-search surface over your vault: a note list grouped by course, a search field with a Keyword (FTS5) / Meaning (hybrid keyword + vector) toggle, and course/tag/kind/date filters in semantic mode. The detail pane renders the note itself — read-only — alongside its outline, backlinks, and metadata, with "Open in Obsidian" deep links for editing. |
| **Review** | Spaced-repetition queue (SM-2) over `Topic`s that point at (never duplicate) a note; Again/Hard/Good/Easy grading; deep-links into the source note. |
| **Analytics** | Per-course breakdown — topics logged, reviews completed, deadlines hit/late/missed/pending, and a percentage across graded work. Plain counts, not gamified. |
| **AI Chat** | A toggleable sidebar panel: Q&A grounded in your vault (RAG) plus your schedule/deadlines/review queue, backed by the Cadence Coach tool loop. Conversations are saved as markdown under `<vault>/Cadence/Chats/` — switch between them from the history button, rename by double-clicking the title, delete from the list. They're git-ignored by default — delete `Cadence/Chats/.gitignore` if you'd rather version them. |
| **Command Palette** | ⌘K from anywhere: jump to any section or course, toggle the chat panel, open settings. Subsequence matching, so partial input works. |
| **Menu Bar** | `MenuBarExtra` glance: next class + due-today count, no need to open the app. |
| **Notifications** | Local alert before each class; a daily digest of what's due. Off by default, no permission prompt until you opt in. |
| **Version Control** | Debounced local auto-commit on every change; configurable periodic auto-push; manual "Push Now"; git-init offer; actionable error surfacing. Credentials are never touched by the app — it relies entirely on your existing git/SSH setup. |
| **iCloud** *(not yet enabled)* | The SwiftData store is already split into a CloudKit-eligible model group (courses/deadlines/review progress) vs. a local-only cache, so basic CloudKit sync is a config flip away — but `cloudKitDatabase` isn't set on the container yet and there's no iCloud entitlement in the project, so nothing syncs today. |

The app ships **empty** — no seeded school/course data anywhere. Everything is populated by the user, either via `.ics` import or manual entry.

## AI layer

Cadence's AI features are a hybrid, fully-local-by-default architecture — see [`docs/ai-features-spec.md`](docs/ai-features-spec.md) for the full design:

- **Embeddings** run in-process via `mlx-swift-lm` (Apple MLX) — every note save is chunked, tagged, and embedded on-device, no network hop.
- **Chat** is BYOK/BYOM: point it at a local oMLX server (an external inference app, not launched or supervised by Cadence — no API key, nothing leaves your Mac) or a cloud OpenAI-compatible provider (Groq, OpenAI, or a custom endpoint) using your own API key, stored in the Keychain — never in a plaintext preference file.
- **Retrieval** is hybrid: SQL pre-filter (course/tag/type/date) → FTS5 keyword match + `sqlite-vec` cosine similarity → reciprocal-rank-fusion merge, grouped by source file.
- **The AI can propose writes, but never make them unilaterally.** The Cadence Coach tool loop (§3.6) is built: 22 typed tools — reads auto-run, writes produce a `PendingWrite` draft and pause. Nothing reaches disk or SwiftData until you approve the draft in the chat panel, at which point the write goes through the same File/Version layers the UI uses. Approving or rejecting resumes the model so it learns the outcome and can continue a multi-step task. Every tool call the Coach makes is shown as an activity chip — nothing happens invisibly.
- The MLX embedding path requires **Apple Silicon**.

## Project structure

```
Cadence/
  App/            Entry point, SwiftData container, sidebar shell (CadenceApp, RootView, PersistenceController)
  Models/         SwiftData models — Course, Deadline, Topic, NoteIndex, ResourceItem — plus value types (SessionBlock, SessionType, Weekday)
  Services/       Business logic: vault/git, indexing, calendar sync, notifications, SM-2, analytics, export
    AI/           Chat client, embedder, chunking/tagging, hybrid retrieval, RAG prompt building
  Views/          One folder per sidebar section (Today, Schedule, Deadlines, Review, Library, Resources, Analytics), plus Settings (a ⌘, scene, not a sidebar row), Chat, and shared Components
  Support/        Theme.swift (design tokens: color, type, spacing, radius, interaction states) and Components.swift (CadenceCard, CardHeader, SectionLabel, StatusPill, EmptyStateView, …)
CadenceTests/     Swift Testing unit tests — mirrors Services/Models, pure logic only
docs/             Feature spec, AI spec, on-disk file-format spec (see below)
design/           A standalone design-token system (Modernist) that informed Theme.swift's palette by hand — not wired into the app at build time
```

### Architecture layers

1. **UI** — SwiftUI views, one per sidebar section, reading live SwiftData `@Query` results.
2. **File** — reads/writes under the vault root; drag-and-drop handlers for the Resource Shelf.
3. **Watch** — `VaultFSEventsWatcher` (FSEvents) detects external changes (Obsidian saves, Finder drops) and triggers re-index/re-commit.
4. **Index** — `swift-markdown` + Yams parse notes into `NoteIndex` rows and a GRDB FTS5 table; the AI chunk/embedding pipeline rides the same watcher.
5. **Version** — `GitService` shells out to the system `git` binary; `CommitCoordinator` debounces every reported change into one export-then-commit pass; `VersionControlModel` drives periodic/manual push.
6. **Sync** — designed for CloudKit, scoped to the user-authored model group only (`Course`/`Deadline`/`Topic`), never the file-derived cache — but not yet switched on (see "Known gaps").
7. **External Link** — `NSWorkspace.shared.open()` into `obsidian://` deep links.
8. **AI** — model provider (chat + embeddings), indexing hooks, hybrid retrieval, and (Tier 3, not yet built) a tool loop with a write-safety gate.

Two SwiftData `ModelConfiguration`s back one container: a CloudKit-eligible group (`Course`, `Deadline`, `Topic`) and a local-only, always-rebuilt-from-disk group (`NoteIndex`, `ResourceItem`). Cross-group joins are loose string keys (`courseCode`, `filePath`), never `@Relationship` — SwiftData relationships can't cross a configuration boundary.

## Tech stack

| Layer | Choice |
|---|---|
| UI | SwiftUI, macOS 14+ |
| Local data / index | SwiftData (two-configuration container, one CloudKit-eligible) |
| Full-text + vector search | [GRDB](https://github.com/groue/GRDB.swift) (SQLite FTS5) + [sqlite-vec](https://github.com/asg017/sqlite-vec) |
| Markdown parsing | [swift-markdown](https://github.com/apple/swift-markdown) |
| YAML (frontmatter, `course.yaml`) | [Yams](https://github.com/jpsim/Yams) |
| Note editing | Obsidian (external app) — Cadence indexes and deep-links, never edits |
| Version history | System `git` binary via `Process` |
| Notifications | `UserNotifications` |
| Menu bar | `MenuBarExtra` |
| Calendar sync | `EventKit` |
| AI embeddings | [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) (in-process, Apple Silicon) |
| AI chat | oMLX or any OpenAI-compatible endpoint, via `URLSession` |

## Get it running

This is a plain `.xcodeproj` — no Swift Package Manager manifest at the root, no `swift build`/`swift test`. Full step-by-step instructions (including troubleshooting) live in [`docs/BUILDING.md`](docs/BUILDING.md); the essentials are below.

**Requirements:** macOS 14+ to run, a full Xcode 15+ install to build (`xcodebuild` fails against Command Line Tools alone), no Apple Developer account needed — the project signs "to run locally" automatically. Apple Silicon is recommended; the MLX-backed embedding pipeline requires it and Intel build/run is untested.

### Option A — Xcode (recommended)

```sh
open Cadence.xcodeproj
```

Dependencies (GRDB, swift-markdown, Yams, mlx-swift-lm and its transitive graph) resolve automatically via Swift Package Manager the first time the project opens — this can take a few minutes. Then:

| Action | Shortcut |
|---|---|
| Build | ⌘B |
| Run | ⌘R |
| Test (`CadenceTests`) | ⌘U |

### Option B — command line, build + install to `/Applications`

```sh
# One-time: point xcodebuild at a full Xcode install, not just the CLT.
sudo xcode-select -s /Applications/Xcode.app

# Build a Release binary into a local ./build folder.
xcodebuild -project Cadence.xcodeproj -scheme Cadence -configuration Release \
  -derivedDataPath build clean build

# Install it like any other Mac app.
cp -R build/Build/Products/Release/Cadence.app /Applications/
```

The build is locally signed but not notarized by Apple, so the very first launch needs one Gatekeeper bypass — either right‑click `Cadence.app` in Finder → **Open** → **Open**, or:

```sh
xattr -cr /Applications/Cadence.app
open /Applications/Cadence.app
```

After that first launch, Cadence opens normally like any other installed app — no repeat prompt.

On first launch, Cadence prompts you to choose a vault folder (or create one) — there is no default path, no seeded school data. The app runs **unsandboxed** by deliberate design (see `VaultManager.swift`), which is what lets the git shell-out and free-form vault file access work without security-scoped bookmark ceremony.

### Code style

SwiftFormat runs automatically on every Swift file edit via a Claude Code `PostToolUse` hook (`.claude/settings.json`) — there's nothing to run manually. Conventions (no force-unwraps outside tests, `async/await` over completion handlers, no hardcoded school-specific data) are documented in [`CLAUDE.md`](CLAUDE.md).

## Testing

46 Swift Testing files under `CadenceTests/`, run via ⌘U. Coverage is deliberately concentrated on **pure, `nonisolated`, injectable-clock logic** — SM-2 scheduling math, ICS parsing, note/resource reconciliation, deadline/review queue math, commit-message building, hybrid search — the pieces most likely to hide subtle bugs and the easiest to test without standing up a live vault, EventKit permission, or a `ModelContainer`.

Not covered by unit tests (by design, not oversight): the SwiftData model definitions themselves, and the thin `@MainActor`/`@Observable` orchestrators that wrap a system framework directly (`CalendarSyncManager`, `NotificationManager`, `VaultFSEventsWatcher`, `VersionControlModel`, `NotesIndexModel`) — these are manual-verification-only, with their actual decision logic split out into a pure, tested sibling file (e.g. `DeadlineCalendarSync.swift` for `CalendarSyncManager`, `ClassNotificationPlanner.swift`/`DigestContentBuilder.swift` for `NotificationManager`).

## Documentation

- [`CLAUDE.md`](CLAUDE.md) — instructions and conventions for AI-assisted development on this repo (also a good orientation doc for a new human contributor).
- [`docs/cadence-tracker-spec.md`](docs/cadence-tracker-spec.md) — the original v1 feature spec and sprint-by-sprint build plan. Note: the doc's internal copy still says "Courant Tracker" in places — the app was renamed to **Cadence** after this was written; treat Cadence as canonical.
- [`docs/ai-features-spec.md`](docs/ai-features-spec.md) — the AI/RAG feature spec (chunking, hybrid search, chat, and the Tier 3 write-safety design not yet built).
- [`docs/on-disk-format.md`](docs/on-disk-format.md) — the exact, frozen file formats (`course.yaml`, `deadlines.json`, `topics.json`, `reviews.jsonl`) that make "plain files are the source of truth" real, including which write/read directions currently exist.
- [`docs/roadmap.md`](docs/roadmap.md) — the post-v1 goal list: what's verified done, what's in progress, and the open design questions behind each item.
- [`docs/BUILDING.md`](docs/BUILDING.md) — detailed build, test, and `/Applications` install instructions, plus troubleshooting for stuck dependency resolution and Gatekeeper.
- [`design/readme.md`](design/readme.md) — the standalone "Modernist" design-token system that `Support/Theme.swift`'s dark palette was hand-derived from (not consumed at build time).

## Known gaps

- **CloudKit sync isn't enabled.** The model layer is split for it (see "Sync" above) but `PersistenceController` never sets `cloudKitDatabase`, and there's no iCloud entitlement in the project — this is the one piece of spec §3.11/§8 Sprint 8 that's modeled but not switched on.
- **A topic isn't re-linked when its note is renamed.** `Topic.notePath` is the only link and a rename has no on-disk identity to follow, so the topic keeps pointing at the old path. Needs a stable note identity to fix properly.
- **Some AI features are still unbuilt:** deadline extraction from syllabi, note→topic suggestions, and backlink-aware review questions (AI spec §3.3, §3.4, §3.7).
- **No periodic `.ics` re-sync and no CLI companion** — Tier 2 items in the main spec, not yet built.
- **A holiday doesn't suppress that day's class notification.** Class alerts are repeating weekly triggers, which can't skip a single occurrence — term bounds are honoured (a finished course sends nothing), but a one-off no-class day inside a live term still fires. Needs a switch to individually-dated triggers.
- **No final-grade projection.** Deadlines carry points earned/possible, but category weights ("homework is 30%") live on the course and don't exist yet, so Cadence reports a percentage across graded work rather than a projected grade.
- **Two separate git repos, never to be confused:** this dev repo (the app's own source) and the user's vault repo (a completely separate, user-configured folder the *app* manages at runtime). See `CLAUDE.md` for the full rule.
