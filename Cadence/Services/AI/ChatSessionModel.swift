//
//  ChatSessionModel.swift
//  Cadence
//
//  AI features (docs/ai-features-spec.md §1, §3.5, §3.6, §5). Session state for the
//  RAG-grounded sidebar chat. Retrieval and generation are kept as two distinct steps
//  (`retrieve` then the tool loop) rather than fused into one call, because the Cadence
//  Coach's ReAct cycle sits between exactly these two seams.
//
//  NOT READ-ONLY ANY MORE. This header used to describe a Tier 2 model with "no
//  tool-calling loop, no vault writes"; that stopped being true when the Coach registry
//  was wired in. The accurate contract: `send` runs the full tool loop, and write tools
//  produce drafts that land in `pendingWrites` for the propose → review → commit gate
//  (spec §5). `resolve` is the other half — it applies or discards one draft and, once
//  the batch is decided, RESUMES the model so it learns the outcome. Without that resume
//  the conversation dead-ended at the review card.
//
//  PERSISTENCE (docs/roadmap.md G3): a session has a stable `conversationID` and a
//  `title`, and `snapshot()`/`load(_:)` convert to and from the markdown-file form in
//  `ChatArchive`. This type still performs NO file I/O itself — the view drives saving —
//  so every path here stays unit-testable without a vault on disk.
//
//  RETRIEVAL AS AN INJECTED CLOSURE, NOT A CONCRETE `NotesIndexModel`: `NotesIndexModel`
//  is a `@MainActor` app-level singleton that owns a live FSEvents watcher and a GRDB
//  index opened against the current vault — exercising it in a unit test would mean
//  standing up a real vault and index. Taking retrieval as `(String) async throws ->
//  [HybridSearchService.ResultGroup]` instead lets tests supply canned/failing fakes
//  directly, with no vault or index involved. Production (`SidebarChatView`) still goes
//  through the real thing — its call site is the one line `{ try await
//  notesIndex.hybridSearch(query: $0, filters: .init()) }`.
//
//  ERROR HANDLING: retrieval failure (e.g. no vault configured, or oMLX unreachable
//  during query embedding — see `NotesIndexModel.hybridSearch`) degrades to an EMPTY
//  context; the turn still proceeds to generation rather than failing outright (spec:
//  "on failure, still proceed to step 3 with empty context"). Generation failure (the
//  chat completion call itself) is what produces a user-facing error turn — the two
//  failure modes are handled separately on purpose, not folded into one catch-all.
//
//  SYSTEM PROMPT: assembled by `ChatSystemPromptBuilder` (general-knowledge-first,
//  vault context is grounding rather than a hard gate — see that file's header for
//  why) from three inputs: its own fixed sections, `vaultContext` (courses/deadlines/
//  review queue, precomputed by the caller via `VaultContextBuilder` since it's cheap
//  synchronous SwiftData-derived data — no need to route it through the async
//  `retrieve` closure alongside note search), and the retrieved note chunks below.
//

import Foundation
import Observation

@MainActor
@Observable
final class ChatSessionModel {
    struct ChatTurn: Sendable, Identifiable {
        let id: UUID
        let role: ChatMessage.Role
        let content: String
        /// Empty for user turns; populated for assistant turns that used RAG context
        /// (including turns where retrieval genuinely found nothing).
        let citations: [HybridSearchService.ResultGroup]
        /// Short, human-readable descriptions of tool calls that ran before this
        /// assistant turn's answer (e.g. "Search notes · backprop"), surfaced by
        /// `SidebarChatView` as a subdued activity row (spec §3.6/§4). Populated from
        /// `CoachToolLoop.TurnResult.activity`.
        let activity: [String]
        /// App-authored narration rather than model output — currently only the "proposed
        /// N changes" line that stands in for an assistant turn when the model stops to
        /// propose writes instead of answering.
        ///
        /// Excluded from the history resent to the model on later turns (see `send`): the
        /// model must not be shown app narration attributed to itself as something it
        /// said, or it will reason from words it never chose.
        let isSynthetic: Bool

        init(
            id: UUID = UUID(),
            role: ChatMessage.Role,
            content: String,
            citations: [HybridSearchService.ResultGroup] = [],
            activity: [String] = [],
            isSynthetic: Bool = false
        ) {
            self.id = id
            self.role = role
            self.content = content
            self.citations = citations
            self.activity = activity
            self.isSynthetic = isSynthetic
        }
    }

    private(set) var turns: [ChatTurn] = []
    private(set) var isResponding = false

    /// Stable identity for the conversation this session represents, matching the `id` in
    /// its markdown file's frontmatter.
    private(set) var conversationID = UUID()
    /// Display name. Derived from the first user message rather than prompted for — the
    /// user came to ask a question, not to file it — but renameable afterwards.
    private(set) var title = ""
    private(set) var createdAt = Date.now

    /// Drafts awaiting the propose → review → commit gate (spec §5).
    ///
    /// OWNED HERE, NOT BY THE VIEW. Resuming the paused turn needs the loop's working
    /// message array, which lives in `pausedMessages` below — so the drafts and the
    /// transcript that produced them have to sit behind the same lock. When the view owned
    /// the array the two could drift (dismissing the panel dropped the cards but left the
    /// session believing it was mid-gate).
    private(set) var pendingWrites: [PendingWrite] = []

    /// The paused turn's loop state, retained only while `pendingWrites` is non-empty.
    private var pausedMessages: [ChatMessage] = []
    private var pausedActivity: [String] = []
    private var pausedCitations: [HybridSearchService.ResultGroup] = []
    /// Decisions accumulated as the user works through a multi-draft batch. The loop is
    /// resumed once, after the LAST draft is resolved, so a batch produces one continuation
    /// rather than one per card.
    private var decisions: [CoachToolLoop.WriteDecision] = []

    /// The turn being built up by the current turn's streamed text deltas, if any. Set
    /// before the loop starts and cleared on every exit path (`apply`, the `send`/
    /// `resumeAfterGate` catch blocks) — never left dangling, since a stale id would make
    /// the NEXT turn's first delta silently overwrite this one's row instead of starting
    /// its own.
    private var streamingTurnID: UUID?

    /// Clears the transcript, starting a fresh conversation.
    ///
    /// The session is already ephemeral (it resets on relaunch, per spec), but the
    /// chat panel's "new conversation" control needs to drop history mid-session
    /// too — both so a new question isn't answered in the shadow of an unrelated
    /// thread, and because the whole transcript is resent as context on every turn.
    ///
    /// Refuses while a response is in flight: the running `send` appends to `turns`
    /// when it completes, so clearing underneath it would leave a stray reply with
    /// no question attached.
    /// Abandons the current transcript and starts a fresh conversation with a NEW identity.
    ///
    /// The new id matters: without it the next save would overwrite the file of the
    /// conversation just left behind, so "new conversation" would silently destroy the old
    /// one instead of starting alongside it.
    func reset() {
        guard !isResponding else { return }
        turns.removeAll()
        discardPendingWrites()
        conversationID = UUID()
        title = ""
        createdAt = .now
    }

    /// Replaces this session's contents with a conversation loaded from the vault.
    /// Refuses mid-response for the same reason `reset` does — a running `send` appends
    /// when it completes and would graft its reply onto the wrong conversation.
    func load(_ conversation: ChatArchive.Conversation) {
        guard !isResponding else { return }
        discardPendingWrites()
        conversationID = conversation.id
        title = conversation.title
        createdAt = conversation.created
        turns = conversation.turns.map {
            ChatTurn(role: $0.role, content: $0.content, isSynthetic: $0.isSynthetic)
        }
    }

    /// This session as the persistable form. `nil` when there is nothing worth saving, so
    /// an opened-and-abandoned panel doesn't litter the vault with empty files.
    func snapshot() -> ChatArchive.Conversation? {
        guard !turns.isEmpty else { return nil }
        return ChatArchive.Conversation(
            id: conversationID,
            title: title.isEmpty ? ChatArchive.derivedTitle(fromFirstMessage: firstUserMessage) : title,
            created: createdAt,
            updated: .now,
            turns: turns.map { ChatArchive.Turn(role: $0.role, content: $0.content, isSynthetic: $0.isSynthetic) }
        )
    }

    func rename(to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        title = trimmed
    }

    private var firstUserMessage: String {
        turns.first { $0.role == .user }?.content ?? ""
    }

    /// Drops any un-reviewed drafts and the paused-turn state behind them. Nothing was
    /// applied — a draft never reaches disk or SwiftData before approval — so this really
    /// is just forgetting.
    func discardPendingWrites() {
        pendingWrites.removeAll()
        pausedMessages.removeAll()
        pausedActivity.removeAll()
        pausedCitations.removeAll()
        decisions.removeAll()
    }

    /// Runs one turn: appends the user's message, retrieves grounding context, calls the
    /// chat model with that context plus the running conversation history, and appends
    /// the response (or a clear error turn) as the assistant's message. Empty/whitespace
    /// input is silently ignored (no turn appended).
    ///
    /// - Parameters:
    ///   - vaultContext: the user's courses/deadlines/review-queue summary (see
    ///     `VaultContextBuilder`), already formatted by the caller. Defaults to empty for
    ///     call sites (tests) that don't care about it — production always passes the real
    ///     summary.
    ///   - tools: the Cadence Coach tool registry (spec §4). DEFAULTS TO EMPTY, which is
    ///     the Tier 2 read-only path: the loop then makes exactly one model call and
    ///     returns its text, byte-identical to the pre-tool chat. Phase B1 passes real
    ///     tools here to upgrade this into the Coach (§3.6).
    ///   - toolContext: what the tools run against (SwiftData context, later the vault).
    ///     Required once `tools` is non-empty; ignored when the registry is empty.
    ///   - onPendingWrites: invoked when the model proposes writes (spec §5) instead of
    ///     answering, so the UI can run the propose → review → commit gate. `nil` on the
    ///     read-only path, where it can never fire.
    ///   - pinnedContext: material the user attached with a `/` directive, already resolved
    ///     by the caller (`ChatDirectiveResolver` needs a vault and a `ModelContext`, which
    ///     is exactly the dependency this type stays free of so it can be tested without
    ///     either).
    func send(
        _ text: String,
        chatClient: any ChatCompletionClient,
        vaultContext: String = "",
        tools: [CoachTool] = [],
        toolContext: CoachToolContext? = nil,
        pinnedContext: String = "",
        onPendingWrites: (([PendingWrite]) -> Void)? = nil,
        retrieve: (String) async throws -> [HybridSearchService.ResultGroup]
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // The turn keeps the text the user actually typed, directives included, so the
        // visible and persisted transcript matches what was asked. Only retrieval and the
        // conversation title use the stripped form — searching the index for
        // "/course ML what's due" would match on the directive, not the question.
        let parsed = ChatSlashCommand.parse(trimmed)
        let query = parsed.message.isEmpty ? trimmed : parsed.message

        turns.append(ChatTurn(role: .user, content: trimmed))
        // Name the conversation from its opening question, so the history list is
        // navigable before the user has thought about naming anything.
        if title.isEmpty {
            title = ChatArchive.derivedTitle(fromFirstMessage: query)
        }

        isResponding = true
        defer { isResponding = false }

        // Retrieval failure degrades to empty context rather than aborting the turn.
        let citations = (try? await retrieve(query)) ?? []

        let contextMessage = ChatMessage(
            role: .system,
            content: ChatSystemPromptBuilder.build(
                // Describe what the model can actually do. Handing it write tools while
                // telling it that it can't take actions makes it decline its own tool menu.
                sections: tools.isEmpty
                    ? ChatSystemPromptBuilder.readOnlySections
                    : ChatSystemPromptBuilder.coachSections,
                vaultContext: vaultContext,
                noteContext: Self.formatContext(citations),
                pinnedContext: pinnedContext
            )
        )
        let history = turns
            .filter { !$0.isSynthetic }
            .map { ChatMessage(role: $0.role, content: $0.content) }
        let messages = [contextMessage] + history

        // The loop with an empty registry makes one model call and returns its text —
        // exactly today's read-only behavior. With real tools it drives the ReAct cycle.
        let loop = CoachToolLoop(client: chatClient, tools: tools)
        streamingTurnID = UUID()
        do {
            let result = try await loop.run(
                messages: messages,
                context: toolContext,
                temperature: nil,
                onTextDelta: { [weak self] delta in self?.appendStreamingDelta(delta) }
            )
            apply(result, citations: citations, onPendingWrites: onPendingWrites)
        } catch {
            discardStreamingTurn()
            turns.append(ChatTurn(role: .assistant, content: Self.errorMessage(for: error)))
        }
    }

    /// Appends one streamed chunk of assistant text to the in-progress turn, creating the
    /// turn on its first delta rather than pre-appending an empty bubble before the model
    /// has said anything (a turn that stays empty because this turn resolved straight to
    /// `.pendingWrites` — no visible text at all — would otherwise leave a stray blank row).
    private func appendStreamingDelta(_ delta: String) {
        guard let id = streamingTurnID else { return }
        if let index = turns.firstIndex(where: { $0.id == id }) {
            let existing = turns[index]
            turns[index] = ChatTurn(id: id, role: .assistant, content: existing.content + delta)
        } else {
            turns.append(ChatTurn(id: id, role: .assistant, content: delta))
        }
    }

    /// Removes the in-progress streaming turn (if any content ever streamed for it) and
    /// clears the id. Used before a path that supplies its own final turn — either an error
    /// message or the `.pendingWrites` narration — so that final turn doesn't end up
    /// stacked underneath a stray partial-text row.
    private func discardStreamingTurn() {
        if let id = streamingTurnID, let index = turns.firstIndex(where: { $0.id == id }) {
            turns.remove(at: index)
        }
        streamingTurnID = nil
    }

    /// Records one turn's result: either the model's answer, or a paused review gate.
    private func apply(
        _ result: CoachToolLoop.TurnResult,
        citations: [HybridSearchService.ResultGroup],
        onPendingWrites: (([PendingWrite]) -> Void)?
    ) {
        switch result.outcome {
        case let .message(reply):
            // Finalize IN PLACE at the streaming turn's id when one exists, rather than
            // appending a second turn — the streamed deltas already built this row up
            // token by token; `reply` is the same text, just also carrying citations/
            // activity, which only arrive once the turn is complete. Falls back to a plain
            // append for a conformer that never streamed (no deltas ever fired, so no row
            // exists yet) — the default `ChatCompletionClient.streamComplete` still fires
            // once with the whole text, so this fallback path is defensive, not the norm.
            let finalTurn = ChatTurn(
                id: streamingTurnID ?? UUID(),
                role: .assistant,
                content: reply,
                citations: citations,
                activity: result.activity
            )
            if let id = streamingTurnID, let index = turns.firstIndex(where: { $0.id == id }) {
                turns[index] = finalTurn
            } else {
                turns.append(finalTurn)
            }
            streamingTurnID = nil
            discardPendingWrites()

        case let .pendingWrites(writes):
            // The model produced tool calls, not prose. Any stray streamed content from an
            // intermediate tool-calling iteration (nonstandard, but not impossible) gets
            // dropped along with the streaming turn — the narration below is the row that
            // marks this turn, not leftover partial text. Without a turn here the
            // transcript would jump straight from the user's question to bare review
            // cards, with nothing marking that the assistant acted at all. The line is app
            // narration, hence `isSynthetic`.
            discardStreamingTurn()
            turns.append(
                ChatTurn(
                    role: .assistant,
                    content: Self.proposalNarration(count: writes.count),
                    citations: citations,
                    activity: result.activity,
                    isSynthetic: true
                )
            )
            pendingWrites = writes
            pausedMessages = result.messages
            pausedActivity = result.activity
            pausedCitations = citations
            decisions = []
            onPendingWrites?(writes)
        }
    }

    private static func proposalNarration(count: Int) -> String {
        count == 1
            ? "I've prepared a change for your review."
            : "I've prepared \(count) changes for your review."
    }

    /// Resolves one drafted write through the review gate (spec §5), then — once the whole
    /// batch has been decided — resumes the model so it learns what actually happened.
    ///
    /// APPROVE APPLIES IMMEDIATELY. `PendingWriteExecutor.apply` performs the real
    /// mutation through the existing File/Version layers.
    ///
    /// A FAILED APPLY IS A DECISION, NOT A STUCK CARD. The card is removed and the failure
    /// is reported to the model rather than left on screen with a retry button. The model
    /// is the better retry path: it can see *why* the write failed (unknown course code,
    /// no vault, git rejected) and re-propose a corrected draft, where a blind UI retry
    /// would just fail the same way. The caller still gets the message back so the user
    /// sees the error too.
    ///
    /// - Returns: a user-facing error string when the apply failed, `nil` on success or on
    ///   rejection.
    @discardableResult
    func resolve(
        _ write: PendingWrite,
        approved: Bool,
        chatClient: any ChatCompletionClient,
        tools: [CoachTool] = [],
        toolContext: CoachToolContext? = nil
    ) async -> String? {
        guard pendingWrites.contains(where: { $0.id == write.id }) else { return nil }

        var failure: String?
        if approved {
            if let toolContext {
                do {
                    try await PendingWriteExecutor.apply(write, context: toolContext)
                } catch {
                    failure = error.localizedDescription
                }
            } else {
                failure = "No vault context is available to apply this change."
            }
        }

        pendingWrites.removeAll { $0.id == write.id }
        decisions.append(
            CoachToolLoop.WriteDecision(summary: write.summary, approved: approved, failure: failure)
        )

        if pendingWrites.isEmpty {
            await resumeAfterGate(chatClient: chatClient, tools: tools, toolContext: toolContext)
        }
        return failure.map { "Couldn't apply \"\(write.summary)\": \($0)" }
    }

    /// Drives the paused loop onward with the batch's decisions.
    private func resumeAfterGate(
        chatClient: any ChatCompletionClient,
        tools: [CoachTool],
        toolContext: CoachToolContext?
    ) async {
        let messages = pausedMessages
        let activity = pausedActivity
        let citations = pausedCitations
        let batch = decisions
        guard !messages.isEmpty else {
            discardPendingWrites()
            return
        }

        pausedMessages = []
        decisions = []
        isResponding = true
        defer { isResponding = false }

        let loop = CoachToolLoop(client: chatClient, tools: tools)
        streamingTurnID = UUID()
        do {
            let result = try await loop.resume(
                messages: messages,
                decisions: batch,
                activity: activity,
                context: toolContext,
                temperature: nil,
                onTextDelta: { [weak self] delta in self?.appendStreamingDelta(delta) }
            )
            apply(result, citations: citations, onPendingWrites: nil)
        } catch {
            discardStreamingTurn()
            turns.append(ChatTurn(role: .assistant, content: Self.errorMessage(for: error)))
            discardPendingWrites()
        }
    }

    /// Rate limits get their own clear, specific wording (with a retry countdown when
    /// the provider sent one) rather than being folded into the generic "couldn't
    /// reach the assistant" phrasing — the request DID reach the provider, it was just
    /// rejected, and the user needs to know when it's worth trying again.
    private static func errorMessage(for error: Error) -> String {
        if let clientError = error as? OpenAICompatibleChatClient.ClientError,
           case .rateLimited = clientError
        {
            return clientError.errorDescription ?? "Rate limit reached. Try again shortly."
        }
        return "Couldn't reach the assistant: \(error.localizedDescription)"
    }

    /// Formats retrieved chunks as plain "From {title} ({heading}): {text}" lines
    /// (heading omitted when absent), one per match, joined — plain prose context, no
    /// markdown/JSON structure for the model to parse.
    static func formatContext(_ groups: [HybridSearchService.ResultGroup]) -> String {
        guard !groups.isEmpty else {
            return "No matching notes were found in the vault for this question."
        }
        let lines = groups.flatMap { group in
            group.matches.map { match -> String in
                if let heading = match.heading, !heading.isEmpty {
                    "From \(group.title) (\(heading)): \(match.text)"
                } else {
                    "From \(group.title): \(match.text)"
                }
            }
        }
        return lines.joined(separator: "\n\n")
    }
}
