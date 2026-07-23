//
//  InferredTagEnricher.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.1). The BACKGROUND-ONLY LLM fallback
//  for chunks that have no frontmatter tags: it asks the chat model for 2–3 topic tags
//  and stores them with `tagSource = .inferred`, so the UI can distinguish them from
//  user-set tags and let the user correct them.
//
//  NEVER ON THE HOT PATH: this is fired-and-forgotten AFTER a reconcile completes (see
//  NotesIndexModel), never inside a note-save. It is deliberately best-effort — if the
//  chat client is unreachable (oMLX not running, etc.) it degrades SILENTLY: it catches
//  every error, skips that chunk, and returns. It never throws and never blocks indexing.
//
//  `nonisolated`: pure orchestration over the (Sendable) index + chat client, safe off
//  the main actor.
//

import Foundation

nonisolated enum InferredTagEnricher {
    /// Upper bound on chunks enriched per pass, so a large untagged backlog can't turn
    /// into an unbounded burst of model calls. Remaining chunks are picked up on the
    /// next reconcile-triggered pass.
    static let maxChunksPerPass = 40

    /// Walks the untagged chunks and attaches model-proposed tags. Best-effort and
    /// silent on any failure (see the file header) — returns normally regardless.
    static func enrichUntaggedChunks(index: NoteSearchIndex, chatClient: any ChatCompletionClient) async {
        let untagged: [NoteSearchIndex.ChunkRow]
        do {
            untagged = try index.chunksMissingTags(limit: maxChunksPerPass)
        } catch {
            return
        }
        guard !untagged.isEmpty else { return }

        for chunk in untagged {
            do {
                let response = try await chatClient.complete(
                    messages: messages(for: chunk),
                    temperature: 0.2
                )
                let tags = parseTags(from: response)
                guard !tags.isEmpty else { continue }
                try index.updateInferredTags(id: chunk.id, tags: tags)
            } catch {
                // A single failed chunk (model error, DB write race) never aborts the
                // pass — skip it and move on.
                continue
            }
        }
    }

    /// Builds the prompt: a tight system instruction plus the chunk text (and its
    /// heading, if any, as extra context). Kept short and deterministic-leaning.
    static func messages(for chunk: NoteSearchIndex.ChunkRow) -> [ChatMessage] {
        var context = ""
        if let heading = chunk.heading, !heading.isEmpty {
            context += "Section: \(heading)\n\n"
        }
        context += chunk.text

        let system = """
        You label study notes with topic tags. Given a passage, reply with 2 to 3 short \
        topic tags that describe what it is about. Rules: lowercase; one to three words \
        each; no explanations; output ONLY the tags as a single comma-separated line.
        """
        return [
            ChatMessage(role: .system, content: system),
            ChatMessage(role: .user, content: context),
        ]
    }

    /// Parses a model reply into at most three cleaned tags. Tolerant of comma- OR
    /// newline-separated output, surrounding quotes/bullets, and leading `#`.
    static func parseTags(from response: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",\n")
        let trimChars = CharacterSet(charactersIn: " \t\"'`-•*#").union(.whitespaces)
        var seen = Set<String>()
        var result: [String] = []
        for raw in response.components(separatedBy: separators) {
            let cleaned = raw.trimmingCharacters(in: trimChars).lowercased()
            guard !cleaned.isEmpty, cleaned.count <= 40, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
            if result.count == 3 {
                break
            }
        }
        return result
    }
}
