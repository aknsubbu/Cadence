# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is
A native macOS app (SwiftUI + SwiftData) that acts as a study/schedule dashboard layered on top of plain markdown files. Full feature spec lives at `docs/cadence-tracker-spec.md` — **read it before starting work on any sprint**, and re-read the specific sprint section before implementing it.

## Naming note
The Xcode project/target/bundle id is **Cadence** (`aknsubbu.Cadence`), but the spec doc (`docs/cadence-tracker-spec.md`) and some of its internal copy (title, the §3.3 Calendar name) still say "Courant Tracker" — the app was renamed after the spec was written and the doc wasn't fully updated. Treat **Cadence** as the actual product name for any new UI copy/user-facing strings; don't assume the spec's internal "Courant Tracker" references are intentional, and flag it if a sprint's scope depends on which name is correct.

## Current state
The repo is pre-Sprint-0: it contains only the unmodified Xcode template (`CadenceApp.swift`, `ContentView.swift`, `Item.swift` with a placeholder `Item` model). None of the spec's real data models (`Course`, `Topic`, `Deadline`, `NoteIndex`, `ResourceItem`), dependencies (GRDB, swift-markdown), or architecture layers exist yet. Start with spec §8 Sprint 0.

## Non-negotiable philosophy
Plain files are the source of truth. The app's SwiftData store is a cache/index, always rebuildable from the files on disk. Never design a feature where important data exists *only* inside the app's database — if it matters, it should also be readable/editable outside the app (markdown, JSON, or a normal file).

## Two separate git repos — do not confuse them
1. **This dev repo** (`/Users/anandkumarnuranisubramanian/Dev/Cadence`) — the Xcode project's own source code history. Normal software engineering git usage: commit code changes here as you'd expect.
2. **The user's vault repo** — a *completely separate* folder (user-configured location, see Settings) that the *app itself* manages at runtime via shell-out `git` commands (see spec §3.12 — auto-commit on data change, periodic/manual push). This is a feature you're building, not something that touches this dev repo. Never let these two conflate in implementation or in your own reasoning about "what to commit."

## Tech stack (see spec §2 for full table)
- SwiftUI, macOS 14+ target (project's `MACOSX_DEPLOYMENT_TARGET` is currently 26.5 in the pbxproj — confirm against spec intent before shipping)
- SwiftData for local index/state
- GRDB (SQLite FTS5) for full-text search — not yet added as a dependency
- swift-markdown for parsing notes/frontmatter/wikilinks — not yet added as a dependency
- FSEvents for watching user-configured folders
- EventKit for calendar sync (required feature, not optional)
- Obsidian is the note-editing surface (external app) — this app never builds its own markdown editor; it indexes and deep-links into Obsidian via `obsidian://` URIs

## Commands
- This is a plain `.xcodeproj` (no `Package.swift`, no SwiftPM manifest) — build/run/test through Xcode (`open Cadence.xcodeproj`, then ⌘B / ⌘R), not `swift build`/`swift test`.
- `xcodebuild` requires a full Xcode install selected via `xcode-select`; if only Command Line Tools are active, `xcodebuild -list -project Cadence.xcodeproj` and similar will fail — use Xcode.app directly, or ask the user to run `sudo xcode-select -s /Applications/Xcode.app` first.
- SwiftFormat runs automatically on every Swift file edit via the `PostToolUse` hook in `.claude/settings.json` — don't manually re-run `swiftformat` after an `Edit`/`Write`.
- No test target exists yet. When Sprint 4/6 logic (parsing, FTS5, SM-2) lands, add a unit test target rather than relying on manual verification.

## Conventions
- No hardcoded school-specific data anywhere (no NYU/Courant assumptions in code, models, or UI copy) — this app ships empty and is populated entirely by the user via `.ics` drag-and-drop or manual entry
- No force-unwraps (`!`) in non-test code; handle optionals explicitly
- Prefer `async/await` over completion handlers for new code
- All file-system paths for user data come from the configured vault bookmark (see Sprint 0) — never assume a fixed path like `~/Courses/`
- Git remote/push credentials are never entered into or stored by the app — it relies entirely on the system's existing git/SSH setup (see spec §3.12, §9 open decisions)

## Build order
Follow the sprint breakdown in spec §8 in order — each sprint's header states its actual dependencies. Don't jump ahead to a sprint whose dependencies aren't built yet.

## Testing
- Prefer testing indexing/parsing logic (swift-markdown output, FTS5 queries, SM-2 scheduling math) with unit tests over manual verification, since these are the pieces most likely to have subtle bugs
- UI-heavy sprints (schedule grid, resource shelf) can rely more on manual verification in the simulator/live app

## What NOT to do
- Don't add analytics/telemetry beyond what's explicitly in the spec
- Don't introduce a new third-party dependency without flagging it first — the spec already made deliberate trade-off calls (e.g. Obsidian over a custom editor, system `git` over libgit2) and new deps should be a conscious decision, not incidental
- Don't implement `git push --force` anywhere — pushes are always plain, safe pushes (see spec §3.12)
