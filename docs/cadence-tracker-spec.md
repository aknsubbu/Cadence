# Courant Tracker — Feature Spec & Build Plan

**Platform:** Native macOS app (SwiftUI + SwiftData), Mac-only for v1, basic iCloud sync as fast-follow
**Philosophy:** Plain files are the source of truth. The app is a smart index/dashboard layered on top of a folder structure — never a data silo. Everything should survive `grep`, `git diff`, and the app itself disappearing.

---

## 1. Data Philosophy & Folder Structure

**Vault/root folder location is a user setting, not hardcoded.** On first launch, the app prompts the user to choose (or create) a folder — no assumption of `~/Courses/` or any fixed name/path. This is stored as a security-scoped bookmark (macOS sandboxing requirement) and changeable later from Settings. Example layout shown below uses `~/Courses/` purely as an illustration:

```
~/Courses/                          ← git repo root, also an Obsidian vault
  FundAlgo/
    Notes/                         ← markdown notes (edited in Obsidian)
    Resources/                     ← PDFs, links, lecture slides
    deadlines.json                 ← exported/synced deadline data
    course.yaml                    ← course metadata (instructor, times, location)
  ProgLang/
    Notes/
    Resources/
    ...
  ML/
    Notes/
    Resources/
    ...
```

- The app's SwiftData store is a **cache/index**, rebuildable at any time from these files.
- Course/topic/deadline data also exports as flat markdown/JSON into this same tree — nothing important lives only inside the app's database.
- `git init` at `~/Courses/` gives free version history on every note/resource change.

---

## 2. Tech Stack

| Layer | Choice |
|---|---|
| UI | SwiftUI (macOS 14+) |
| Local data / index | SwiftData |
| Full-text search | GRDB (SQLite FTS5) |
| Markdown parsing | `swift-markdown` (Apple) |
| File-system watching | FSEvents |
| Note editing | **Obsidian** (external app, vault = course folders) — see §6 |
| Deep-linking into notes | `obsidian://` URI scheme (+ optional Advanced URI plugin) |
| Version history | System `git` binary, shelled out via `Process` |
| Notifications | `UserNotifications` framework |
| Menu bar | `NSStatusItem` / SwiftUI `MenuBarExtra` |
| Calendar sync (required) | `EventKit` |

---

## 3. Feature List by Tier

### Tier 1 — v1 (Core / MVP)

**3.1 Weekly Schedule View**
- Visual Mon–Fri grid showing all session blocks (lecture + recitation per course)
- Time, room, instructor shown per block
- Today's classes visually highlighted
- "Next class in Xh Ym" live countdown indicator
- Tap a class block → detail view (location, instructor, notes)
- **No pre-seeded data.** App ships empty; schedule is populated entirely by the user, either:
  - **Drag-and-drop `.ics` import (v1 scope: one-time only)** — drop a calendar file onto the schedule view, app parses recurring events into `Course` records once. No ongoing link back to the source file — if the school updates a room/time mid-semester, the user edits that course's details directly in the app
  - Manual entry as a fallback for anyone whose school doesn't export `.ics`
  - Full in-app editing of any imported or manually-entered course (time, room, instructor, etc.) at any point
- **Deferred to v2:** periodic re-sync against a linked `.ics` source (would require deciding polling vs. subscribed calendar URL, conflict handling if the user has already hand-edited a course, etc.)
- Designed generically (course name, instructor, location, day/time — no school-specific assumptions anywhere in the data model or UI copy) so the app works for any student at any school

**3.2 Today View**
- Single-screen view: today's classes + today's pending tasks (deadlines due, reviews due)
- Acts as the app's default/landing screen

**3.3 Deadline Tracker**
- Add assignments/exams per course with due date
- Sorted list with countdown ("Due in 3 days")
- Mark complete; overdue items flagged red
- **macOS Calendar sync (EventKit) — required, not optional.** Every deadline created in-app automatically creates/updates a corresponding event in a dedicated system Calendar (e.g. "Courant Tracker"), so deadlines are visible system-wide (Calendar app, notifications, Siri, watch complications, etc.) without leaving the app's own world

**3.4 Resource Shelf (folder-backed)**
- Per-course shelf of links, files, PDFs
- Folder is source of truth: drag-and-drop into the shelf writes to `Resources/`; anything dropped into `Resources/` via Finder shows up in the shelf (two-way, via FSEvents watcher)
- Quick Look preview for files in the shelf

**3.5 Notes (via Obsidian integration)**
- Vault = `~/Courses/` — same folders the app already watches
- App does **not** build its own editor; writing happens in Obsidian
- App parses notes (via `swift-markdown`) to extract: headers, `[[wikilinks]]`, YAML frontmatter (`course`, `tags`, `review`)
- SwiftData index mirrors this metadata for fast querying
- **Deep-link buttons** throughout the app (review queue, search results, resource shelf) open the exact note in Obsidian:
  - Basic: `obsidian://open?vault=Courses&file=...`
  - Precise (optional dependency on Advanced URI community plugin): jump to a specific heading/line
- Full-text search across all notes via GRDB FTS5
- Backlinks view: "linked from" list per note, computed from indexed wikilink graph

**3.6 Spaced-Repetition Review Queue**
- Log a concept as a `Topic`, tagged to a course, pointing at (not duplicating) its note file
- SM-2 style interval scheduling; review UI in-app (Again/Hard/Good/Easy)
- Reviewing a topic surfaces a button to jump into the actual note in Obsidian

**3.7 Menu Bar Quick Glance**
- `MenuBarExtra` showing next class + count of items due today
- No need to open the full app for a quick check

**3.8 Notifications**
- Local notification 15 min before each class
- Daily digest (e.g. 8am): reviews due today, deadlines this week

**3.9 Analytics (basic)**
- Per-course view: topics logged, reviews completed, deadlines hit vs. missed
- Simple bar-style breakdown, not gamified

**3.10 Appearance**
- Dark mode as default theme

**3.11 iCloud Sync (basic)**
- SwiftData + CloudKit for the app's index/state (schedule, deadlines, review status)
- Not intended to sync the notes/files themselves (those stay in the git-tracked folder) — scope is explicitly "basic" per your call

**3.12 Version Control: Commit & Push (kept separate)**

*Automatic commits (continuous, local only):*
- Every meaningful change (note save, settings change, deadline added/completed, course edited, etc.) triggers a debounced `git add -A && git commit` on the vault folder
- Purely local — no network involved, no remote required for this to work
- Commit messages auto-generated from what changed (e.g. "Edit course: Fund Algo — Jul 22")

*Push (separate, network-involved, two ways to trigger):*
- **Periodic auto-push** — a background timer (interval configurable in Settings, e.g. every 30 min) runs `git push` against the configured remote, if one exists and there are unpushed commits
- **Manual Push button** — an explicit toolbar/menu bar action that immediately runs a normal `git push`, regardless of the periodic timer — for "I want this on GitHub right now" moments. This is **not** `git push --force`; it's the same safe push as the periodic one, just user-triggered on demand instead of waiting for the timer
- Both push paths require a git remote to be configured (see Settings, §3.13) — the app surfaces a clear prompt if none is set up rather than failing silently
- Push failures (no network, auth issues, remote has diverged/rejected) surface a visible, actionable error — the app should never silently fall back to force-pushing to resolve a conflict; conflict resolution is left to the user via their normal git tooling

**3.13 Settings**
- **Vault/root folder picker** — configurable at any time, not fixed to any default name or path; changing it re-points the FSEvents watcher and re-indexes from the new location
- **Git remote setup** — field to point the vault repo at a remote (e.g. `git@github.com:you/courses.git`); authentication itself is handled by the system's existing git/SSH credential setup, not entered into the app directly
- **Auto-push interval** — how often the periodic background push runs (or disabled, if the user prefers manual-only via the Force Push button)
- Toggle for calendar sync target (which system Calendar deadlines write to)
- Notification timing preferences (minutes before class, digest time)
- Obsidian vault name (used to construct `obsidian://` links) — separate from the folder path itself, since Obsidian identifies vaults by name

---

### Tier 2 — Fast-follows (after v1 is stable)

**First task of v2 — Semantic RAG search + local LLM + Siri:**
- **Semantic search via MLX** — run a small on-device embedding model (Apple's MLX framework) over all indexed notes/topics/resources; search becomes conceptual, not just keyword-matched (e.g. "greedy vs optimal substructure" surfaces related notes even without shared exact words)
- **RAG-style Q&A over your own notes** — combine the MLX embedding index with a local LLM (via oMLX-served model) so you can ask the app things like "what did I write about amortized analysis?" and get an answer synthesized from your actual note content, with a deep link back to the source note in Obsidian
- **Siri integration (App Intents / Shortcuts)** — expose actions like "what's my next class," "what's due today," or "ask my notes about X" to Siri and the Shortcuts app, so this becomes queryable hands-free or from other parts of macOS/iOS
- This sits first in v2 specifically because it's the most differentiated capability of the app (matches your background in embeddings/causal ML) and depends only on v1's indexing layer already being solid — no new external dependencies beyond MLX itself

**Other Tier 2 items:**
- **KaTeX-rendered math preview** — WKWebView-based preview pane for LaTeX in notes (algorithm complexity notation, ML formulas)
- **FSRS instead of SM-2** — adaptive spaced-repetition scheduling based on actual recall confidence, not fixed intervals
- **Confidence tagging** on reviews ("shaky" vs "solid") to resurface weak topics more aggressively pre-exam
- **Cram sheet generator** — pulls all logged topics for a course into one scrollable pre-exam view
- **PDF reading progress** — track read/unread + last page for resources
- **Periodic `.ics` re-sync** — upgrade from one-time import to an optionally-linked source that can be re-checked for schedule changes, with conflict handling against any manual edits already made
- **`courant` CLI companion** — `courant today`, `courant add-deadline`, `courant review` from terminal, same SwiftData store
- **Command palette (⌘K)** — jump to course / add deadline / add topic from anywhere in-app
- **Global quick-add hotkey** — floating capture input from anywhere on macOS
- **Focus Mode integration** — auto-trigger macOS "Study" Focus when a review session starts
- **Session/study-time logging** — timer per course, honest picture of hours spent

### Tier 3 — Someday / Maybe

- Desktop widget (WidgetKit) — next class + due-today count on desktop, no app open needed
- Siri Shortcuts integration ("Hey Siri, what's next")
- Graph view of note/topic connections (force-directed `Canvas`)
- Local semantic search via MLX (on-device embeddings) — "find conceptually related notes," not just keyword match
- "What score do I need on the final" grade calculator
- Sunday planning view (week-ahead ritual screen)
- Semester retrospective / end-of-term summary screen
- Study streak counter (subtle, non-gamified)

---

## 4. Data Models (SwiftData)

```swift
Course: name, code, instructor, location, dayOfWeek, startTime, endTime, colorHex

Topic: title, courseCode, notePath, dateAdded, nextReviewDate, interval, easeFactor, reviewCount

Deadline: title, courseCode, dueDate, isComplete

NoteIndex: title, filePath, courseCode, tags, wikilinks[], lastModified   // cache only, rebuildable from files

ResourceItem: fileName, filePath, courseCode, dateAdded, fileType
```

---

## 5. Architecture Layers

1. **UI Layer** — SwiftUI views (Schedule, Today, Deadlines, Resource Shelf, Review Queue, Search, Menu Bar)
2. **File Layer** — reads/writes to `~/Courses/`; drag-and-drop handlers for Resource Shelf
3. **Watch Layer** — FSEvents watcher detects external changes (new files, Obsidian edits) → triggers re-index
4. **Index Layer** — `swift-markdown` parses notes → updates SwiftData `NoteIndex` + GRDB FTS5 table
5. **Version Layer** — shells out to system `git`: debounced local commits on every change; separate periodic-timer or manual-triggered push to remote (regular or force)
6. **Sync Layer** — CloudKit sync for app state (schedule/deadlines/review progress only)
7. **External Link Layer** — `NSWorkspace.shared.open()` calls into `obsidian://` URIs

---

## 6. Why Obsidian (decision log)

- Obsidian's native format is plain markdown + YAML frontmatter in a folder you control — no proprietary database (unlike Apple Notes or Bear)
- Eliminates the need to build a custom live-styling markdown editor (`NSTextStorage` subclass or embedded CodeMirror) — Obsidian already does this well
- `[[wikilinks]]` and `#tags` are plain-text conventions your parser already understands
- Deep-linking via `obsidian://` requires zero API key, zero plugin for basic file-opening; heading-level precision requires the community "Advanced URI" plugin (a small, acceptable dependency)
- Trade-off accepted: custom review UI (e.g. "review this topic" button) lives in the Courant Tracker app as an adjacent screen, not embedded inside the note-writing surface itself. Clicking through to Obsidian is one link/button away.

---

## 8. V1 Build Sprints

Ordered so each sprint only depends on what's already built — no forward dependencies.

### Sprint 0 — Foundation
*Nothing user-facing yet, but everything else depends on this.*
- Xcode project setup, SwiftData container
- Core data models: `Course`, `Deadline`, `Topic`, `NoteIndex`, `ResourceItem`
- Settings screen v0: vault/root folder picker (security-scoped bookmark), stored and re-readable across launches
- Basic app shell: sidebar navigation, empty states for each section

### Sprint 1 — Schedule & Today View
*First real, usable screen.*
- Weekly Mon–Fri grid, manual course entry (add/edit/delete)
- Today's classes highlighted, "next class in Xh Ym" live countdown
- Tap a class block → detail view
- Today View: today's classes + today's pending tasks (deadlines/reviews — stub these as empty until Sprints 2 & 6 exist)
- `.ics` drag-and-drop import (one-time, parses into `Course` records)

### Sprint 2 — Deadline Tracker + Calendar Sync
*Depends on: Sprint 0 data models.*
- Add/edit/complete deadlines per course
- Sorted list, countdown, overdue flagging
- EventKit integration: every deadline creates/updates a system Calendar event (required, not optional)
- Today View now shows real deadline data

### Sprint 3 — Resource Shelf
*Depends on: Sprint 0 vault folder setting.*
- Per-course shelf UI
- Drag-and-drop into shelf → writes to `Resources/` folder
- FSEvents watcher (first implementation) — detects files added directly via Finder, reflects them in the shelf
- Quick Look preview

### Sprint 4 — Notes Indexing & Obsidian Integration
*Depends on: Sprint 0 vault setting, Sprint 3's FSEvents watcher (extended to also watch `Notes/`).*
- `swift-markdown` parsing: extract headers, `[[wikilinks]]`, YAML frontmatter
- `NoteIndex` population/refresh on file change
- GRDB FTS5 full-text search across notes
- Backlinks view (linked-from list per note)
- `obsidian://` deep-link buttons (open note; heading-level jump if Advanced URI dependency is accepted)
- Settings: Obsidian vault name field

### Sprint 5 — Version Control Layer
*Depends on: Sprint 0 vault setting; benefits from Sprints 1–4 existing so there's real data to version.*
- Debounced automatic local commits on any change (notes, settings, deadlines, courses)
- Periodic auto-push (configurable interval) + manual Push button
- Settings: git remote field, auto-push interval
- Error surfacing for failed commits/pushes

### Sprint 6 — Spaced-Repetition Review Queue
*Depends on: Sprint 4 (notes exist to point Topics at).*
- Create `Topic` from a note ("Add as review topic")
- SM-2 interval scheduling
- Review UI (Again/Hard/Good/Easy)
- Deep-link from review card into the note in Obsidian
- Today View now shows real review-due data

### Sprint 7 — Menu Bar & Notifications
*Depends on: Sprints 1, 2, 6 (needs real schedule/deadline/review data to display).*
- `MenuBarExtra`: next class + due-today count
- Local notification 15 min before class
- Daily digest notification (reviews due, deadlines this week)
- Settings: notification timing preferences

### Sprint 8 — Analytics, Appearance & iCloud Polish
*Last, since it summarizes data produced by every earlier sprint.*
- Per-course analytics view (topics logged, reviews completed, deadlines hit vs. missed)
- Dark mode as default theme, final visual pass
- Basic iCloud/CloudKit sync for app state (schedule, deadlines, review status)
- Settings screen finalized end-to-end

---

## 9. Open Decisions Still Needed Before Coding Starts

- [ ] Whether Advanced URI plugin dependency is acceptable, or file-level-only links are fine for v1
- [ ] Analytics: which metrics matter most day-to-day vs. just "nice to see"
- [ ] Which MLX embedding model to target for v2 semantic search (size/speed trade-off on Apple Silicon)
- [ ] Git push auth: rely on user's existing SSH key / system git credential helper (recommended — app never touches credentials directly), confirm this is already set up on your machine before v1 ships the Save button
