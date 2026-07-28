# Cadence — Post-v1 Roadmap

Working goal list for the current push. Ordered by the sequence agreed with the user, not
by size. Each goal states what exists today (verified against the code, not the specs),
what "done" means, and the open design question if there is one.

Status legend: `TODO` · `IN PROGRESS` · `DONE` · `DEFERRED`

**Explicitly deferred for now:** AI spec §3.4 (note → review-topic suggestions). Not a
scope judgement — the user wants the agentic/chat foundation solid first.

---

## Phase 1 — Make the agentic layer actually work

### G1. Tool-loop resume seam + visible tool activity — `DONE`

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

### G2. Drafts don't survive the panel — `DEFERRED, deliberately`

`PendingWrite` is a `@Model` in the local-only store group, but no code path ever inserts
one: drafts live in memory (now on `ChatSessionModel` after G1) and are discarded when the
conversation is reset.

**Decided: leave it that way.** A draft is a proposal computed against a specific vault
state — a specific course list, a specific note's contents, a specific git status.
Reviving one after a relaunch and applying it blind would apply yesterday's reasoning to
today's vault, which is exactly the class of silent damage the review gate exists to
prevent. Losing an un-reviewed proposal costs one re-ask; applying a stale one costs a
wrong write. `discardPendingWrites()` makes the discard explicit rather than incidental.

---

## Phase 2 — Chat as a real workspace

### G3. Persisted chat sessions — `DONE`

**Today.** `ChatSessionModel` is explicitly session-only: "no persistence … there is no
save path here at all". History dies on relaunch, and the panel holds exactly one
conversation. The "new conversation" button is destructive — it clears rather than
starting a second thread.

**Done means.** Claude-style: a list of named conversations, switchable, persisted across
relaunch, each with its own transcript. Rename and delete.

**Decided — storage.** Markdown files in the vault, in their own `Cadence/Chats/`
subdirectory so transcripts sit apart from course notes rather than mixed among them, and
tracked by the vault's git repo like any other vault content.

**Decided — no SwiftData model.** The directory *is* the list. Reading it on demand means
there is no index to invalidate and no second copy to drift, which is the same reason the
philosophy prefers files in the first place. It also sidesteps the CloudKit question
entirely.

**Scope line — what is persisted.** Role, content, synthetic flag, timestamps. Activity
chips and citation chips are NOT persisted: they adorn a live turn, and reconstructing
them would mean either a lossy re-render or an unreadable encoded blob in a file whose
whole point is being readable. A reopened conversation shows the words.

**Revised — chats are NOT versioned.** A `.gitignore` is written into
`Cadence/Chats/` on first save. Transcripts are working scratch rather than course
material, and auto-push is wired up, so tracking them would send every conversation to a
remote as a side effect of asking a question.

It is a nested `.gitignore` inside the folder Cadence owns, not a line appended to the
vault's root file: the root belongs to the user, and appending risks duplicating entries
or reordering rules they wrote. Written if-absent only, so deleting it is a durable way to
opt back in. `!.gitignore` keeps the ignore file itself tracked so the rule survives a
clone.

**Already-committed transcripts stay tracked.** `.gitignore` does not untrack existing
files; that needs `git rm --cached -r Cadence/Chats` in the vault, which is the user's
call, not something the app should do to their history.

### G4. `/` commands for explicit context — `DONE`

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

### G5. The vault cannot rebuild the app — `DONE`

**The invariant is currently false.** `CLAUDE.md` calls "always rebuildable from the files
on disk" non-negotiable. Clone the vault on a second Mac, open Cadence: empty app.

Closer than it looks. `VaultExporter.swift:273–337` already has `decodeCourse(fromYAML:)`,
`decodeDeadlines(fromJSON:)` and `decodeTopics(fromJSON:)`, all round-trip unit-tested in
`VaultExporterTests`. **Nothing outside the test target calls any of them.** The parsing
half is done; the orchestration is missing — walk the vault's course folders, decode, diff
against SwiftData by the `id: UUID` every model already carries and documents as "for
export and re-import matching", upsert.

**Decided — conflict policy: disk wins.** On any disagreement the file overwrites the
store. It is literally what the stated philosophy says, and it needs no new schema field
and no clock comparison across machines. The accepted cost: an in-app edit made while a
stale file sits on disk is reverted on the next import, so import must run at
well-defined moments (launch, explicit "rebuild from vault") rather than continuously
racing the user's own edits.

**Sequencing.** This must land *before* CloudKit. Enable `cloudKitDatabase` first and a
second Mac has three writers — local app, vault files, cloud — with no reconciliation
story for any pair. `README.md` currently lists CloudKit as gap #1 and import-back as #2;
that order should flip.

### G6. No concept of a term — the schedule is eternal — `DONE`

`SessionBlock` is weekday + start/end minutes + location + instructor + type. No date range
anywhere, and `Course` has no start/end date either. So:

- Last semester's courses meet forever. No archive, no "past courses"; analytics silently
  mixes terms.
- No breaks or holidays — the app will announce a class on a public holiday.
- Cannot model a half-semester course, a lab meeting on alternate weeks, a one-off room
  change, or a cancelled lecture.
- `ClassNotificationPlanner` will fire notifications straight through winter break.

**Wired consumers:** `UpcomingSession.meets(on:)` is the single predicate; through it,
the Today card, the next-class countdown, the menu bar and `GetScheduleTool` all honour
term bounds and exclusions. `ClassNotificationPlanner` honours term bounds only.

**Known limitation — holiday notifications.** Class alerts are REPEATING weekly
`UNCalendarNotificationTrigger`s, and a weekly repeat cannot skip one occurrence. So a
finished course sends nothing (expressible: schedule it or don't), but a single excluded
day inside a live term still fires. Fixing it means abandoning repeating triggers for
individually-dated ones over a rolling window, re-scheduled as the window advances — a
real change to `NotificationManager`'s teardown-and-rebuild model, not a parameter.

**Decided — scope: `Course.termStart` / `termEnd` plus a vault-level excluded-dates list.**
Per-session date overrides (alternate-week labs, one-off room changes, cancelled lectures)
are explicitly out of this pass: they would reach into `SessionBlock`, the schedule grid,
notifications and the on-disk format all at once, and the term bounds alone already fix
the eternal-course, holiday-notification and mixed-term-analytics problems.

Also unblocks the Tier 2 "periodic `.ics` re-sync" item, which needs a date model to
reconcile against.

### G7. `Deadline` has no weight or score — `DONE (points only)`

Spec Tier 3 lists "what score do I need on the final", but there is no data model under
it. `Deadline` is `{title, dueDate, isComplete, completedDate}` — no points possible, no
points earned, no category weight.

**Shipped: points only.** `pointsEarned` / `pointsPossible`, both optional, round-tripping
through `deadlines.json` as omit-when-nil. Analytics gains a "Graded Work" tile showing
the percentage across work that has actually been marked.

**`weightCategory` deliberately dropped.** A bare category string on each deadline gives
no denominator — "homework is 30% of the grade" lives on the COURSE, not the assignment —
so shipping it would have looked like closing the grade gap without closing it. What
exists now answers "how am I doing on graded work" honestly. A real final-grade
projection needs course-level category weights and is a separate change.

**The rule that matters:** an assignment with a total but no mark yet is EXCLUDED, not
counted as zero. Counting it would collapse the average the moment a syllabus was entered
and let it climb through the term for reasons unrelated to performance.

### G8. Analytics: one course at a time, no time axis — `TODO`

`AnalyticsView` picks a single `selectedCourseCode` and renders counts. No cross-course
comparison, nothing over time. `reviews.jsonl` is already an append-only timestamped event
log — a time series sitting unused.

---

## Phase 4 — Surface & reach

### G9. Command palette (⌘K) — `DONE`

The app had five `keyboardShortcut` call sites total, four of them "Return = default
button". ⌘K now opens a palette over the shell: every section, every course, toggle the
chat panel, open settings.

Matching is subsequence-based with an explainable four-tier rank (prefix → word initials →
substring → scattered), ties broken on brevity, equal scores keeping declared order so the
list doesn't reshuffle between keystrokes. All of it is pure and unit-tested; the view is
render plus key handling.

**Not done:** a course command lands on Schedule but doesn't select that course in the
grid — `ScheduleView` would need to accept an incoming selection. Add-deadline and
add-topic aren't commands yet either, since both editors are presented as sheets owned by
their own sections rather than from the shell.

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
