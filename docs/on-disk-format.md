# Cadence — On-Disk File Formats

Status: **schema defined (Sprint 0); writer implemented (Sprint 5); reader/import
still deferred.** `Course` → `course.yaml` and `Deadline` → `deadlines.json` are now
written on every debounced commit pass (see `Cadence/Services/VaultExporter.swift`).
The reverse direction — importing/reconciling these files back into the SwiftData
store, including the on-read `courseCode`-matches-folder validation described below —
is still future work. `Topic` serialization remains unspecified (Sprint 6).

This document defines how Cadence's *user-authored* models serialize to plain files
in the vault, so that "plain files are the source of truth" (CLAUDE.md) holds. The
formats are fixed; the writer honors them exactly, and the reader will too.

## Why this exists / the deferred gap

In Sprint 0 the three user-authored models — `Course`, `Deadline`, `Topic` — live
**only** in the SwiftData store. That is a temporary, tracked violation of the
"files are the source of truth" philosophy. Defining the formats now (and freezing
the field names/types) lets a later sprint add export-on-write without a redesign.

**The writer landed in Sprint 5 (Version Control Layer)**, as targeted — the app
materializes user-authored state to disk in the same debounced pass that commits it
(`Cadence/Services/VaultExporter.swift`). The **reader/import** direction (loading
these files back into the store, with the folder-match validation below) is still
future work and can land whenever re-import/rebuild is needed.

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

---

## `Topic` serialization

Deferred and format **not yet chosen.** `Topic` points at a note file
(`notePath`, vault-relative) and carries SM-2 state. Options to decide when Sprint 6
lands: embed review state in the note's YAML frontmatter (keeps it next to the
content it reviews) vs. a sidecar JSON. Left open here on purpose.
