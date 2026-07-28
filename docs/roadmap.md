# Cadence — Post-v1 Roadmap

Working goal list for the current push. Ordered by the sequence agreed with the user, not
by size. Each goal states what exists today (verified against the code, not the specs),
what "done" means, and the open design question if there is one.

Status legend: `TODO` · `IN PROGRESS` · `DONE` · `DEFERRED`

**Explicitly deferred for now:** AI spec §3.4 (note → review-topic suggestions). Not a
scope judgement — the user wants the agentic/chat foundation solid first.

---

## Phase 1 — Make the agentic layer actually work

### G1. Tool-loop resume seam + visible tool activity — `TODO`

**Today.** `CoachToolRegistry.buildDefault()` (22 tools) *is* wired into
`SidebarChatView` and `CoachToolContext.live` supplies real dependencies, so the claim in
`README.md`'s "Known gaps" that AI is read-only with no tool loop is stale. But the loop
dead-ends on any write:

- `CoachToolLoop.Outcome.pendingWrites` carries only the drafts — not the working message
  array (the assistant's `tool_calls` turn and any read observations from the same batch).
  Its own header documents this as a deliberate Phase-A scope line whose continuation was
  left to "Phase B1"; B1 never closed it.
- `ChatSessionModel.send` handles `.pendingWrites` by invoking `onPendingWrites` and
  appending **no turn at all**. The transcript therefore shows the user's question
  followed by bare review cards, with no assistant text explaining what it is proposing
  or why.
- After the user approves, nothing resumes. The model never learns the write succeeded,
  so it cannot chain steps ("add these three deadlines, then commit") or answer a
  follow-up with the outcome in context.
- `ChatTurn.activity` has a render path (`activityChips`) but no producer — a `TODO` in
  `send` says so. Every tool call the Coach makes is invisible to the user.

**Done means.** `Outcome` reports what happened mid-turn (tool activity + the working
message array). `send` appends a real assistant turn when writes are proposed, populates
`activity`, and can resume the loop after approval so the model sees the result.

**Open question.** Whether resume is automatic on approve, or an explicit "continue"
affordance. Leaning automatic-on-approve of the last outstanding draft, since the
alternative makes multi-step tasks require a click per step.

### G2. Drafts don't survive the panel — `TODO`

`PendingWrite` is a `@Model` in the local-only store group, but no code path ever inserts
one: `SidebarChatView` holds them in `@State`, and `PendingWriteExecutor`'s header states
the executor deliberately does not own that lifecycle ("B2's confirm-card UI owns it").
B2's UI didn't take it either. Closing the panel silently discards an unreviewed proposal.

Small, and independent of G1 — but the same review-gate surface, so worth landing together.

---

## Phase 2 — Chat as a real workspace

### G3. Persisted chat sessions — `TODO`

**Today.** `ChatSessionModel` is explicitly session-only: "no persistence … there is no
save path here at all". History dies on relaunch, and the panel holds exactly one
conversation. The "new conversation" button is destructive — it clears rather than
starting a second thread.

**Done means.** Claude-style: a list of named conversations, switchable, persisted across
relaunch, each with its own transcript. Rename and delete.

**Open questions.**
- **Where do they live?** The project's non-negotiable is that important data is readable
  outside the app. A chat transcript is arguably app scratch rather than vault content —
  but if it is worth keeping across relaunch, the philosophy points at markdown in the
  vault. Needs a deliberate call, not a default. *Leaning: markdown files under a
  vault-level folder, with SwiftData as the index — consistent with how notes already
  work.*
- **Does it sync?** If SwiftData-backed, CloudKit-eligible group or local-only?

### G4. `/` commands for explicit context — `TODO`

**Today.** Context is implicit only: every turn runs one hybrid search over the raw user
text plus a whole-vault summary from `VaultContextBuilder`. There is no way to say "answer
using *this* note" or "load everything about this course".

**Done means.** Typing `/` in the composer opens a completion menu; a resolved directive
pins concrete context onto the turn.

- `/note <path>` — full text of one note
- `/resource <path>` — a specific resource
- `/course <code>` — that course's whole picture: sessions, deadlines, topics, notes,
  resources

**Design constraint (shared with G3).** A directive resolves to injected context that must
be stored *with the turn*. Otherwise reopening a persisted session replays a different
prompt than the user actually saw. Design the persisted turn shape once, covering both
goals.

---

## Phase 3 — Gaps the specs don't know about

### G5. The vault cannot rebuild the app — `TODO`

**The invariant is currently false.** `CLAUDE.md` calls "always rebuildable from the files
on disk" non-negotiable. Clone the vault on a second Mac, open Cadence: empty app.

Closer than it looks. `VaultExporter.swift:273–337` already has `decodeCourse(fromYAML:)`,
`decodeDeadlines(fromJSON:)` and `decodeTopics(fromJSON:)`, all round-trip unit-tested in
`VaultExporterTests`. **Nothing outside the test target calls any of them.** The parsing
half is done; the orchestration is missing — walk the vault's course folders, decode, diff
against SwiftData by the `id: UUID` every model already carries and documents as "for
export and re-import matching", upsert.

**Open question — the actual design decision.** Conflict policy when disk and store
disagree: last-write-wins by file mtime, newest-record-wins, or a review UI. Worth
deciding deliberately.

**Sequencing.** This must land *before* CloudKit. Enable `cloudKitDatabase` first and a
second Mac has three writers — local app, vault files, cloud — with no reconciliation
story for any pair. `README.md` currently lists CloudKit as gap #1 and import-back as #2;
that order should flip.

### G6. No concept of a term — the schedule is eternal — `TODO`

`SessionBlock` is weekday + start/end minutes + location + instructor + type. No date range
anywhere, and `Course` has no start/end date either. So:

- Last semester's courses meet forever. No archive, no "past courses"; analytics silently
  mixes terms.
- No breaks or holidays — the app will announce a class on a public holiday.
- Cannot model a half-semester course, a lab meeting on alternate weeks, a one-off room
  change, or a cancelled lecture.
- `ClassNotificationPlanner` will fire notifications straight through winter break.

**Minimum.** `Course.termStart` / `termEnd` plus a vault-level excluded-dates list.
**Fuller.** Per-session date overrides.

Also unblocks the Tier 2 "periodic `.ics` re-sync" item, which needs a date model to
reconcile against.

### G7. `Deadline` has no weight or score — `TODO`

Spec Tier 3 lists "what score do I need on the final", but there is no data model under
it. `Deadline` is `{title, dueDate, isComplete, completedDate}` — no points possible, no
points earned, no category weight. Adding optional `pointsEarned` / `pointsPossible` /
`weightCategory` is small and CloudKit-safe, and makes analytics answer the question
students actually care about.

### G8. Analytics: one course at a time, no time axis — `TODO`

`AnalyticsView` picks a single `selectedCourseCode` and renders counts. No cross-course
comparison, nothing over time. `reviews.jsonl` is already an append-only timestamped event
log — a time series sitting unused.

---

## Phase 4 — Surface & reach

### G9. Command palette (⌘K) — `TODO`

The app has five `keyboardShortcut` call sites total, four of them "Return = default
button". For a dashboard built around fast glances, this is the highest ratio of daily
friction removed to code written. Jump to course, add deadline, add topic, switch section,
open settings.

### G10. Backlink-aware review questions (AI spec §3.7) — `TODO`

Generate 1–2 questions from a topic's note plus its wikilinked neighbours, shown before
self-rating. Turns self-graded recall into actual retrieval practice. SM-2 scheduling
untouched. Retrieval and `WikilinkResolver` both already exist.

### G11. App Intents / Shortcuts — `TODO`

No `AppIntent` anywhere in the codebase. "What's due today" and "add a deadline" as
intents also deliver the Tier 2 global quick-add hotkey and Siri, and it is the standard
macOS way to expose an app like this — more leverage than the `courant` CLI the spec
lists.

---

## Cross-cutting rules for this work

- **Schema changes to CloudKit-eligible models** (G6, G7) must be optional-or-defaulted so
  no migration is needed, and must land *with* their `VaultExporter` writer/decoder
  changes and a `docs/on-disk-format.md` edit. That doc calls the formats frozen —
  changing one is a deliberate documented edit, never an incidental side effect. A
  model-only change that silently breaks round-trip is a regression, not a partial.
- **Every pure-logic change gets a test** in `CadenceTests/`, per `CLAUDE.md`.
- **What cannot be verified here:** a real model round-trip against a live provider. Tool
  dispatch, resume threading, error observations and `/` parsing are all testable with the
  fake client `CoachToolLoopTests` already uses; "a real provider accepts this message
  sequence" is not. Keep that distinction when reporting progress.
