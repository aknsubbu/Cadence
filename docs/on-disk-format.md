# Cadence — On-Disk File Formats

Status: **schema defined (Sprint 0); writer implemented (Sprint 5); reader implemented
(see `Cadence/Services/VaultImporter.swift`).** `Course` → `course.yaml`,
`Deadline` → `deadlines.json` and `Topic` → `topics.json` are written on every
debounced commit pass (`Cadence/Services/VaultExporter.swift`) and read back by
`VaultImporter` — automatically when the store is empty at launch (the fresh-clone
case), and on demand via Settings → General → "Rebuild From Vault".

This document defines how Cadence's *user-authored* models serialize to plain files
in the vault, so that "plain files are the source of truth" (CLAUDE.md) holds. The
formats are fixed; the writer and reader both honor them exactly.

## Why this exists

In Sprint 0 the three user-authored models — `Course`, `Deadline`, `Topic` — lived
**only** in the SwiftData store, a tracked violation of the "files are the source of
truth" philosophy. Freezing the formats early let export-on-write, and later
import-on-read, land without a redesign.

**The writer landed in Sprint 5** (Version Control Layer): the app materializes
user-authored state to disk in the same debounced pass that commits it. **The reader
followed** (`VaultImporter`), which is what actually makes the philosophy true — until
it existed, cloning the vault onto a second Mac opened an empty app despite every
record sitting on disk.

### Vault-level files

Two formats sit outside the per-course folders, under `<vault>/Cadence/`:

- **`calendar.yaml`** — days on which no class meets (holidays, reading weeks). A public
  holiday cancels every course at once, so duplicating it into each course folder would
  mean editing five files to record one day off, with five chances to disagree. Dates are
  plain `yyyy-MM-dd` parsed in the LOCAL time zone: these are day-only values compared
  against the user's own calendar, and parsing as UTC would place `2026-11-26` on the 25th
  for anyone west of Greenwich, suppressing the wrong day's classes. A malformed entry is
  skipped rather than failing the file.

      exclusions:
        - date: "2026-11-26"
          reason: Thanksgiving

- **`Chats/*.md`** — persisted chat conversations, one markdown file each. Not covered in
  detail here; see `Cadence/Services/AI/ChatArchive.swift`.

### Reader semantics

- **Disk wins.** Where a file and the store disagree about the same record, the file
  overwrites the store. The cost is that an in-app edit made while a stale file sits on
  disk is reverted, which is why import runs at well-defined moments — empty store at
  launch, or an explicit rebuild — and never continuously.
- **Records are matched by `id`,** falling back to `code` for a `Course` whose store row
  predates the file (e.g. one created in-app before the first export).
- **Deletion is asymmetric.** Within a course folder that *has* a
  `deadlines.json`/`topics.json`, that file is the complete list for that course, so a
  record it omits is deleted. But a `Course` whose folder is **absent** is never deleted:
  a missing folder is far more often a half-finished clone or an unmounted drive than an
  intentional delete, and the blast radius is every record that course owns.
- **Machine-local fields survive.** `Deadline.eventIdentifier` is deliberately absent
  from `deadlines.json`, so the reader assigns only the fields the format carries. A
  wholesale replace would silently unlink every deadline from its calendar event.
- **`SessionBlock.id` is not carried** in `course.yaml` (it is a SwiftUI list-identity
  detail, not user data), so meetings are compared by content on import. Comparing them
  by value would mark every course dirty on every pass and commit an untouched vault.
- **A malformed file is skipped and reported,** never swallowed and never fatal to the
  rest of the import — the user edited it by hand and needs to know it did not take.
- **A malformed `termStart`/`termEnd` reads as "no term set"** rather than throwing. One
  mistyped date should cost the term bounds, not make the whole course unreadable and drop
  it out of the app.

### Fields added after the formats were frozen

Both are **omit-when-nil**, so a vault written before they existed round-trips
byte-identically and needs no migration:

| File | Field | Meaning |
|---|---|---|
| `course.yaml` | `termStart`, `termEnd` | First and last day the course meets, `yyyy-MM-dd`, both inclusive. Absent means unbounded — the pre-terms behaviour, where a course meets every week forever. |
| `deadlines.json` | `pointsEarned`, `pointsPossible` | Marks earned and available. `pointsPossible` without `pointsEarned` is the normal state of an assignment that has a total but hasn't been marked; it is deliberately **not** the same as a score of zero, and analytics excludes it rather than averaging it in. |

There are no course-level category weights (`homework: 30%`), so Cadence can report a
percentage across graded work but cannot project a final grade. That is a data-model gap,
not a rendering one.

The file-derived models (`NoteIndex`, `ResourceItem`) are **not** covered here —
they are caches rebuilt *from* files, never serialized *to* their own files.

---

## Location

All paths are relative to the vault root (a user-chosen folder; never hardcoded).
Each course owns a folder named exactly by its `code`:

```
<vault>/
  <course.code>/
    course.yaml         ← course metadata + session blocks
    deadlines.json      ← this course's deadlines (per-course, see below)
    Notes/
    Resources/
```

`course.code` MUST equal the course folder name — it is the only value a
file-derived row can recover the course from. Renaming the folder in Finder orphans
derived rows until re-index/re-link (accepted limitation).

---

## `course.yaml` (one per course)

Requires a YAML library to read/write. **Yams** is the approved dependency for this.

```yaml
id: 6C1E4F0A-... # UUID, stable identity for re-import matching
code: FundAlgo # equals the folder name
name: Fundamental Algorithms
defaultInstructor: Ada Lovelace # may be empty
colorHex: "#4E9AE7"
sessions:
  - weekday: monday # lowercase full English day name (see Weekday.serializedName)
    start: "09:30" # 24-hour "HH:mm", local wall-clock
    end: "10:45"
    location: WWH 101 # room; per-block, not per-course
    instructor: Ada Lovelace # OPTIONAL; omit to inherit defaultInstructor
    type: lecture # lecture | recitation | lab | other
  - weekday: thursday
    start: "14:00"
    end: "15:15"
    location: WWH 512
    type: recitation
```

Field mapping to the model:

| YAML key            | Model property                   | Notes                                             |
| ------------------- | -------------------------------- | ------------------------------------------------- |
| `id`                | `Course.id`                      | UUID string                                       |
| `code`              | `Course.code`                    | == folder name                                    |
| `name`              | `Course.name`                    |                                                   |
| `defaultInstructor` | `Course.defaultInstructor`       | empty string allowed                              |
| `colorHex`          | `Course.colorHex`                | `#RRGGBB`                                         |
| `sessions[]`        | `Course.sessions: [SessionBlock]`| ordered array                                     |
| `sessions[].weekday`| `SessionBlock.weekday`           | `Weekday.serializedName` (e.g. `monday`)          |
| `sessions[].start`  | `SessionBlock.startMinutes`      | `"HH:mm"` ⇄ minutes-from-midnight (`570` == 09:30)|
| `sessions[].end`    | `SessionBlock.endMinutes`        | `"HH:mm"` ⇄ minutes-from-midnight                 |
| `sessions[].location`| `SessionBlock.location`         |                                                   |
| `sessions[].instructor`| `SessionBlock.instructorOverride`| omitted ⇄ `nil`                                |
| `sessions[].type`   | `SessionBlock.sessionType`       | `SessionType` raw value                           |

`SessionBlock.id` is intentionally **not** serialized: it is an in-store identity
for SwiftUI lists; on import a fresh UUID is assigned per block.

---

## `deadlines.json` (one per course folder)

JSON (no extra dependency). **Decided (Sprint 0, user call): per-course** — one
`deadlines.json` inside each course folder, matching the `Notes/`/`Resources/`
pattern. Rationale: a course folder stays a self-contained, hand-off-able unit;
git diffs stay scoped to one course per edit; and the unified cross-course views
(Today, Deadline Tracker) already aggregate across files via the index layer, so
walking one more file type per course adds no new machinery. Do not re-litigate
this when the Sprint 5 writer lands. The record shape is:

```json
[
  {
    "id": "9F2A...",
    "courseCode": "FundAlgo",
    "title": "Problem Set 3",
    "dueDate": "2026-03-14T23:59:00Z",
    "isComplete": false
  }
]
```

`dueDate` is ISO-8601 with an explicit offset (UTC `Z` shown).

`courseCode` is kept in each record even though it duplicates the containing
folder name: the file stays self-describing if copied out of the vault (grep-able,
survives the app disappearing). On read it MUST match the containing folder;
mismatches are an index error to surface, with the folder name winning.

**`completedDate` (Sprint 8, optional).** When a deadline is completed, its record
also carries the moment completion happened:

```json
{
  "id": "9F2A...",
  "courseCode": "FundAlgo",
  "title": "Problem Set 3",
  "dueDate": "2026-03-14T23:59:00Z",
  "isComplete": true,
  "completedDate": "2026-03-13T18:04:00Z"
}
```

Same ISO-8601-with-explicit-offset convention as `dueDate`. The key is **omitted
entirely** when there is no completion date — an incomplete deadline, or a
deadline completed before this field existed (see `Deadline.completedDate` and
`Cadence/Services/CourseAnalytics.swift`, which treats an omitted `completedDate`
on a completed deadline as "on-time unknown" rather than fabricating a value).

---

## `reviews.jsonl` (one per course folder, append-only)

Introduced in Sprint 8 (spec §3.9 analytics — "reviews completed"). Plain JSON
Lines (one JSON object per line, no enclosing array) so appending a graded review
never requires rewriting the whole file. Written by
`Cadence/Services/ReviewEventLog.swift` at grade time (`Cadence/Views/Review/ReviewView.swift`),
alongside the existing `topics.json` sidecar written by `VaultExporter`'s commit
pass. `reviews.jsonl` is NOT written by `VaultExporter`/the commit pass itself — it
isn't a reconstructable snapshot of current SwiftData state the way `topics.json`
is; it's an append-only lifetime log. The existing debounced auto-commit still
picks it up (`git add -A` sweeps any changed file in the vault), so no new
`VaultChangeKind` was added for it.

One line:

```json
{"courseCode":"FundAlgo","grade":"good","reviewedOn":"2026-07-22T14:03:00Z","topicID":"5A1B..."}
```

| JSON key     | Meaning                                                        |
| ------------ | ---------------------------------------------------------------|
| `courseCode` | == the containing folder name (same convention as `deadlines.json`/`topics.json`) |
| `grade`      | Lowercase `SM2Grade` case name: `again` \| `hard` \| `good` \| `easy` |
| `reviewedOn` | ISO-8601 with explicit offset, the moment the grade was recorded |
| `topicID`    | UUID string of the graded `Topic`                              |

Format rules:
- **Sorted keys** per line (`.sortedKeys`, no `.prettyPrinted` — pretty-printing
  would break one-object-per-line).
- **Append-only.** Existing lines are never rewritten or reordered; a new grade is
  one new line at the end of the file.
- **Malformed-line tolerant.** The reader (`ReviewEventLog.read`) skips any line
  that fails to parse (bad JSON, unknown grade, non-UUID `topicID`) rather than
  failing the whole read — one corrupted line must not hide every other review.
- **Non-blocking writer.** A failed append (no vault configured, disk error) is
  swallowed at the write site; grading a topic must always fully succeed in the
  app regardless of whether this log write lands.
- **Counting starts at Sprint 8.** Grades recorded before this sprint shipped are
  not in the log and are not counted by `CourseAnalytics` — this is a deliberate,
  honest gap, not a bug to "fix" by backfilling fabricated history.

---

## `topics.json` (one per course folder)

Chosen in Sprint 6. **Decided: per-course sidecar JSON** — one `topics.json` inside
each course folder, exactly mirroring `deadlines.json`. The frontmatter option floated
earlier is **rejected on a hard rule:** the app must never write into a note's markdown.
Obsidian owns those files; app-written frontmatter would clobber user edits and trigger a
watcher → commit feedback loop. JSON adds no dependency (Foundation).

A `Topic` points at a note (`notePath`, vault-relative) and carries SM-2 state. The
record shape is:

```json
[
  {
    "courseCode": "FundAlgo",
    "dateAdded": "2026-07-22T14:00:00Z",
    "easeFactor": 2.5,
    "id": "9F2A...",
    "interval": 6,
    "nextReviewDate": "2026-07-29T00:00:00Z",
    "notePath": "FundAlgo/Notes/Amortized.md",
    "reviewCount": 2,
    "title": "Amortized analysis"
  }
]
```

Field mapping to the model:

| JSON key         | Model property        | Notes                                             |
| ---------------- | --------------------- | ------------------------------------------------- |
| `id`             | `Topic.id`            | UUID string; stable identity for re-import         |
| `courseCode`     | `Topic.courseCode`    | == containing folder name (see below)              |
| `title`          | `Topic.title`         |                                                    |
| `notePath`       | `Topic.notePath`      | vault-relative POSIX path to the backing note      |
| `dateAdded`      | `Topic.dateAdded`     | ISO-8601 with explicit offset                      |
| `nextReviewDate` | `Topic.nextReviewDate`| ISO-8601; the scheduler stores a start-of-day time |
| `interval`       | `Topic.interval`      | SM-2 interval in days                              |
| `easeFactor`     | `Topic.easeFactor`    | SM-2 ease; rounded to 2 dp by the scheduler        |
| `reviewCount`    | `Topic.reviewCount`   | SM-2 **repetition counter** — see below            |

**`reviewCount` is the SM-2 repetition counter, not a lifetime total.** It counts
*consecutive successful* reviews (Hard/Good/Easy) and RESETS to 0 on a lapse
("Again"). SM-2's interval progression depends on this (0 → 1 day, 1 → 6 days, ≥2 →
`round(prior interval × ease)`). Sprint 8 analytics ("reviews completed") must NOT read
this field as a review total.

**Byte-stability** (same rules as `deadlines.json`): `[.prettyPrinted, .sortedKeys]`,
the array stable-sorted by `id`, ISO-8601 dates with explicit offset, and a
skip-write-if-identical guard. `easeFactor` is the only float on disk; the scheduler
rounds it to 2 decimals on every update so the same state always serializes to the same
bytes (no commit loop, exact-matchable in tests).

**`courseCode` is kept in each record** even though it duplicates the folder name — the
file stays self-describing if copied out of the vault. On read it MUST match the
containing folder; the folder name wins on mismatch (same rule as `deadlines.json`).

**Empty `courseCode` never reaches disk.** A topic's on-disk home is derived from its
`courseCode`; the exporter groups by it and skips empty codes (as with deadlines). To
avoid silently dropping a topic's SM-2 state, the "Add as review topic" action is
*blocked* for a note that isn't inside a course folder (empty `courseCode`), so every
persisted topic has a home. This is the one behavioral difference from deadlines and is
deliberate.

**Stale-file limitation** (same as `course.yaml`/`deadlines.json`): deleting a course
removes its `Topic` rows from the store but never deletes the folder, so that course's
`topics.json` is left stale until a future re-index. Accepted.

**Reader implemented.** `VaultImporter` loads `topics.json` back into the store using
`decodeTopics(fromJSON:)`, under the semantics described at the top of this document.

One gap remains, and it is a genuine limitation rather than an oversight: **a topic is
not re-linked when its note is renamed or moved.** `notePath` is the only link, and a
rename has no on-disk identity to follow, so the topic keeps pointing at a path that no
longer exists. Fixing it needs a stable note identity (a frontmatter id, or content
hashing), which is a larger change to the note format than this reader.
