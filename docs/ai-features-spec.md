# Cadence Tracker — AI Features Spec

**Companion to:** `cadence-tracker-spec.md`
**Philosophy:** The AI layer is a smart reader/writer on top of the same vault philosophy as the rest of the app — no separate data silo, no hidden state. Every AI write goes through the same files/SwiftData/git that a human edit would. Nothing the AI does should be irreversible or invisible.

---

## 1. Model Architecture (hybrid, fully local)

| Workload | Engine | Why |
|---|---|---|
| Chat / coach / tool-calling loop | **oMLX** (external inference server, OpenAI-compatible API) | Multi-turn conversations benefit from oMLX's continuous batching + tiered (RAM/SSD) KV caching — repeated/growing context isn't recomputed from scratch each turn |
| Embeddings (RAG indexing + query) | **`mlx-swift-lm`**, in-process | One-shot, stateless calls fired constantly (every note save) — no benefit from server-side caching, and skipping the HTTP hop keeps indexing cheap |

- No subprocess management, no custom shell-exec tools, no arbitrary file/command access for the model — every capability the AI has is a specific typed Swift function (§4), nothing more.
- oMLX is treated like Obsidian: an **external app the user runs themselves**, not something Courant Tracker launches or supervises. Settings needs only an endpoint URL + model name field, with a live "is it running" check.
- BYOM (bring your own model), not BYOK — no API keys anywhere, no cloud calls, ever.

---

## 2. Tech Stack Additions

| Layer | Choice |
|---|---|
| Chat inference | oMLX, via `URLSession` calls to its local OpenAI-compatible endpoint |
| Embedding inference | `mlx-swift-lm` (in-process) |
| Vector storage | `VecturaKit`, or a vector column in the existing GRDB/SQLite store (`sqlite-vec`) |
| Chunking | Reuses `swift-markdown` parsing already built in Sprint 4 |
| Hybrid retrieval | GRDB FTS5 (existing) + vector cosine similarity, merged/re-ranked |

---

## 3. Feature List by Tier

### Tier 2 (fast-follow, depends on core sprints existing)

**3.1 Chunk Tagging + Embedding Pipeline** *(foundation — build first, everything below depends on it)*
- Triggered by the existing FSEvents watcher on note save
- Deterministic tags applied at index time, no LLM needed for the common case:
  - `courseCode` ← folder path (e.g. `~/Courses/ML/...` → `ML`)
  - `fileType` ← file location/extension (`Notes/` → note, `Resources/` → resource, sub-typed by extension)
  - `tags` ← YAML frontmatter, already parsed in Sprint 4
  - `heading` ← nearest markdown heading, for chunk context
- LLM enrichment only as a background fallback: chunks with no frontmatter tags get 2–3 model-proposed topic tags, stored separately with `source: inferred` so the UI can distinguish them from user-set tags and let the user correct them

**3.2 Search Tab**
- Dedicated tab, separate from the existing note search
- Filters: course (multi-select), file type, tags, date range, "notes only" vs. "everything"
- Pipeline: apply filters as a SQL `WHERE` clause first (narrows candidates) → FTS5 keyword match + vector similarity over the filtered set → merge/re-rank → group results by source file with matching chunk + heading shown
- Each result includes the existing `obsidian://` deep-link button

**3.3 Deadline Extraction from Syllabi**
- Drop a syllabus PDF onto the Resource Shelf
- Model parses it and proposes a batch of `Deadline` drafts (title, due date, course)
- Nothing is committed until the user reviews and confirms each one (see §5)

**3.4 Note → Review-Topic Suggestions**
- After a note save, model suggests 3–5 candidate `Topic` entries (title + one-line description)
- One-click "Add as Topic" — feeds directly into the existing SM-2 review queue, no new scheduling logic needed

**3.5 Sidebar Chat (Q&A only, no tool loop)**
- Right-side panel, Copilot-style — toggles open alongside whatever else is on screen, doesn't take over the window
- Straight back-and-forth chat against oMLX, grounded with RAG context pulled from §3.1's chunk store (same hybrid retrieval as the Search Tab, just fed into the prompt instead of shown as results)
- **Read-only by design for Tier 2:** no tool-calling loop, no `propose_*` writes — the model answers using retrieved context, nothing else. This is deliberately scoped down from the full Cadence Coach (§3.6) so it can ship early without the write-safety machinery in §5 needing to exist yet
- Good for: "what did my notes say about backprop," "summarize this week's ML material," "what's still due this week" — anything answerable from context, nothing that changes vault state
- Conversation history is session-only in Tier 2 (not persisted across app restarts) — persistence can be added later without changing the read-only scope

### Tier 3 (deeper agentic features)

**3.6 Cadence Coach (upgrades §3.5 into a full agentic tool loop)**
- Same sidebar surface as §3.5, now wired into the tool menu in §4 with real read/write access to the vault
- Example queries that need this over the Tier 2 version: "pull deadlines out of this PDF and add them," "log these three topics for review," "commit this week's notes"
- This is where the write-safety pattern in §5 actually gets exercised — Tier 2's chat never triggers it since it has no write tools at all

**3.7 Backlink-Aware Review Questions**
- When a `Topic` comes up for review, model generates 1–2 quiz questions from the note + its linked wikilinks, shown before the user self-rates (Again/Hard/Good/Easy) — SM-2 scheduling itself is untouched

**3.8 Weekly Planning Digest / Retro**
- Model reads the week's deadlines, review queue, and git note-diff activity
- Drafts a short natural-language brief, saved as a normal markdown note in the vault — not a new UI surface

---

## 4. Tool Menu (Tier 3 — Cadence Coach tool loop only)

The Tier 2 sidebar chat (§3.5) does not use any of this — it's pure RAG-grounded Q&A with no tool-calling at all. This menu only comes into play once §3.5 is upgraded into the Cadence Coach in §3.6.

Every tool is a specific Swift function calling into existing app logic — no shell exec, no arbitrary file path, no general file-system access.

| Tool | Backing call | Risk tier |
|---|---|---|
| `search_notes(query, filters)` | GRDB FTS5 + vector search | read-only, auto-run |
| `read_note(path)` | file read, vault-root-scoped | read-only, auto-run |
| `list_deadlines(course?)` | SwiftData query | read-only, auto-run |
| `propose_add_deadline(...)` | builds a `Deadline` draft | **write — requires confirm** |
| `propose_write_note(path, content)` | builds a diff preview | **write — requires confirm** |
| `propose_add_topic(...)` | builds a `Topic` draft | **write — requires confirm** |
| `propose_git_commit(message)` | stages pending writes | **write — requires confirm** |

---

## 5. Write Safety Pattern (Tier 3 — propose → review → commit)

1. Model calls a `propose_*` tool → builds a diff/draft object. **Nothing touches disk or SwiftData yet.**
2. UI shows the diff inline in the chat, like a small PR review (old vs. new, or new-record preview).
3. User approves → *then* the file write / SwiftData insert fires, followed by the existing debounced git commit (spec §3.12).

This matters more for this app than most, since auto-push is already wired up — a human stays in the loop before anything the AI writes can reach git, let alone a remote.

---

## 6. Data Model Additions (SwiftData / GRDB)

```swift
VectorChunk: id, text, embedding[Float], sourcePath, courseCode, fileType,
             tags[], tagSource (userSet | inferred), heading, chunkIndex, lastModified

PendingWrite: id, kind (deadline | note | topic | commit), payload, createdAt, status (pending | approved | rejected)
```

- `VectorChunk` is a cache/index, same as `NoteIndex` — fully rebuildable by re-embedding the vault.
- `PendingWrite` holds anything awaiting user confirmation from §5; cleared once approved/rejected.

---

## 7. Architecture Layers (extends spec §5)

**8. AI Layer**
- **8.1 Model Provider** — chat via oMLX HTTP client; embeddings via in-process `mlx-swift-lm`
- **8.2 Indexing** — hooks into the existing Watch Layer (FSEvents); chunks + tags + embeds on note save
- **8.3 Retrieval** — hybrid FTS5 + vector search, filter-then-search
- **8.4 Tool Loop** — ReAct-style loop dispatching to the tool menu (§4), no shell/general file access
- **8.5 Write Gate** — propose → review → commit, sits in front of the existing File/Version layers, never bypasses them

---

## 8. Build Order

Ordered so each depends only on what's already built.

1. **Chunk tagging + embedding pipeline** (§3.1) — depends on Sprint 4 (note indexing)
2. **Search tab** (§3.2) — depends on #1
3. **Deadline extraction** (§3.3) — depends on Resource Shelf (Sprint 3)
4. **Note → topic suggestions** (§3.4) — depends on #1, Sprint 6 (review queue)
5. **Sidebar chat, Q&A only** (§3.5) — depends on #1 (needs the chunk store for RAG context); this closes out Tier 2
6. **Cadence Coach + tool loop** (§3.6) — upgrades #5, depends on §4/§5 (tool menu + write-safety gate)
7. **Backlink-aware review questions** (§3.7) — depends on #1, Sprint 6
8. **Weekly digest/retro** (§3.8) — depends on #1 and all core data existing

---

## 9. Open Decisions

- [ ] Which chat model size to default to (Qwen3-4B-class vs. larger, trade-off against RAM on lower-spec Macs)
- [ ] Which embedding model to standardize on for chunk tagging/search
- [ ] Whether inferred tags should ever auto-promote to "confirmed" after N uses, or always require a manual touch
- [ ] Minimum supported RAM for AI features to be enabled at all (likely gate behind a Settings toggle + capability check)
- [ ] Whether the Tier 2 sidebar chat's conversation history should persist across app restarts, or stay session-only as currently scoped
