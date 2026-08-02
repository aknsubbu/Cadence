//
//  CoachToolLoop.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4, §5, §7 layer 8.4). The
//  ReAct-style tool-calling loop behind the Cadence Coach: call the model with the tool
//  specs, run the tool calls it asks for, feed results back, and repeat until it returns
//  a plain text answer. This is the Phase A FOUNDATION — the wire protocol and dispatch
//  loop. It ships with an EMPTY tool registry; Phase B1 populates `[CoachTool]` with the
//  real §4 tools (search_notes, propose_add_deadline, …). With an empty registry the loop
//  makes exactly one model call and returns its text, so Tier 2's read-only chat behaves
//  identically to before any tools existed.
//
//  CONCURRENCY (mirrors NotesIndexModel): tools touch SwiftData (`ModelContext`, which is
//  NOT Sendable) and the vault, so `CoachTool.run` and the loop's `run` are `@MainActor`.
//  `CoachTool` is still `Sendable` (the tool objects are immutable/value-like), and the
//  chat client's `complete` is `nonisolated async`, so the network hop still suspends off
//  the main actor — only the SwiftData/vault work is pinned to main. Phase B1/B2 tools
//  MUST match this: implement `run` as `@MainActor`, hold no mutable shared state.
//
//  WRITE SAFETY (spec §5): read tools auto-run and their observations loop back to the
//  model. Write tools return a `PendingWrite` DRAFT — nothing touches disk/SwiftData. The
//  loop STOPS as soon as a batch produces any drafts and hands them back as
//  `.pendingWrites`, so the UI can run the propose → review → commit gate before the
//  conversation continues.
//
//  RESUMING AFTER THE GATE. `run` returns a `TurnResult`, which carries the working
//  message array alongside the outcome. Once the user has approved or rejected the drafts,
//  `resume` feeds those decisions back in and drives the same cycle onward, so the model
//  learns what actually happened and can chain further steps ("add these three deadlines,
//  then commit"). Before this existed the conversation simply dead-ended at the review
//  card: `Outcome.pendingWrites` carried only the drafts, the in-progress messages were
//  discarded, and the model was never told the outcome of its own proposal.
//

import Foundation
import SwiftData

/// The capabilities one tool exposes to the Cadence Coach. Every tool is a specific typed
/// Swift function (spec §4) — no shell exec, no arbitrary file path, no general
/// file-system access. `Sendable` so the registry can be built and passed around freely;
/// `run` is `@MainActor` because it reaches into SwiftData/the vault.
protocol CoachTool: Sendable {
    /// Matches `ToolCall.name` / `ToolSpec.name` — how the loop routes a model call to
    /// this tool.
    var name: String { get }
    /// What the model is told this tool does and takes (fed into the request's `tools`).
    var spec: ToolSpec { get }
    /// Read tools (`false`) auto-run and loop their result back. Write tools (`true`)
    /// produce a `PendingWrite` draft and pause for user confirmation (spec §5).
    var requiresConfirmation: Bool { get }

    /// Runs the tool against the model-supplied arguments. `argumentsJSON` is the raw JSON
    /// string from the model (the tool decodes it into its own typed args). Throwing is
    /// fine — the loop catches per-call and feeds the error back to the model as an
    /// observation so it can recover, rather than aborting the whole turn.
    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult
}

/// What a tool needs to do its work, handed in per-call rather than captured, so tools
/// stay stateless/`Sendable`. Deliberately NON-Sendable: it holds a `ModelContext`, and
/// it's only ever constructed and used on the main actor (the loop is `@MainActor`).
///
/// PHASE A held the minimum — the SwiftData context. PHASE B1 (docs/ai-features-spec.md
/// §4) extends this with everything the real §4 tools need. Every field ADDED here is
/// `nil`/defaulted so `CoachToolContext(modelContext:)` — the call Phase A's own
/// `CoachToolLoopTests` already uses — keeps compiling unchanged; tools that need a
/// missing dependency throw a clear `CoachToolError.dependencyUnavailable`/
/// `.vaultNotConfigured` rather than crashing (see Tools/CoachToolSupport.swift).
///
/// - `searchRetrieve` is injected as a CLOSURE, not a concrete `NotesIndexModel`, for
///   `search_notes` — mirrors why `ChatSessionModel.send(retrieve:)` takes a closure
///   instead of `NotesIndexModel` directly (see that file's header): it lets
///   `search_notes` be unit-tested against a canned/fake retrieval function with no live
///   vault or GRDB index. Production wires it to `notesIndex.hybridSearch(query:filters:)`
///   (see `CoachToolContext.live`).
/// - `notesIndex` is ALSO kept (not just the closure) because `propose_write_note`'s
///   apply step needs `NotesIndexModel.reconcileCourse(courseFolder:)` to reindex a
///   just-written note synchronously, not just search it.
struct CoachToolContext {
    let modelContext: ModelContext
    var vaultManager: VaultManager?
    var searchRetrieve: ((String, HybridSearchService.SearchFilters) async throws -> [HybridSearchService.ResultGroup])?
    var notesIndex: NotesIndexModel?
    var calendarSyncManager: CalendarSyncManager?
    var changePublisher: VaultChangePublisher?
    var gitService: GitService

    init(
        modelContext: ModelContext,
        vaultManager: VaultManager? = nil,
        searchRetrieve: ((String, HybridSearchService.SearchFilters) async throws -> [HybridSearchService.ResultGroup])? = nil,
        notesIndex: NotesIndexModel? = nil,
        calendarSyncManager: CalendarSyncManager? = nil,
        changePublisher: VaultChangePublisher? = nil,
        gitService: GitService = GitService()
    ) {
        self.modelContext = modelContext
        self.vaultManager = vaultManager
        self.searchRetrieve = searchRetrieve
        self.notesIndex = notesIndex
        self.calendarSyncManager = calendarSyncManager
        self.changePublisher = changePublisher
        self.gitService = gitService
    }

    /// Convenience for the real app: wires `searchRetrieve` to `notesIndex.hybridSearch`
    /// automatically so the integrator doesn't have to write that closure out at every
    /// call site. This is the one constructor `SidebarChatView`'s integration pass should
    /// use — see Tools/CoachToolRegistry.swift's header for the exact call shape.
    @MainActor
    static func live(
        modelContext: ModelContext,
        vaultManager: VaultManager,
        notesIndex: NotesIndexModel,
        calendarSyncManager: CalendarSyncManager,
        changePublisher: VaultChangePublisher,
        gitService: GitService = GitService()
    ) -> CoachToolContext {
        CoachToolContext(
            modelContext: modelContext,
            vaultManager: vaultManager,
            searchRetrieve: { query, filters in try await notesIndex.hybridSearch(query: query, filters: filters) },
            notesIndex: notesIndex,
            calendarSyncManager: calendarSyncManager,
            changePublisher: changePublisher,
            gitService: gitService
        )
    }
}

/// What a tool hands back. NOT `Sendable`: `.pendingWrite` wraps a `@Model` object, and
/// the whole loop runs on the main actor, so it never crosses an isolation boundary.
enum CoachToolResult {
    /// A read tool's output, fed back to the model as a `.tool`-role message.
    case observation(String)
    /// A write tool's drafted change — built, but NOT applied to disk/SwiftData yet
    /// (spec §5). Surfaced to the UI for the review gate.
    case pendingWrite(PendingWrite)
}

/// Drives the model ↔ tools cycle. Value type holding the client + registry; `run` does
/// the work on the main actor.
struct CoachToolLoop {
    /// How the loop resolved.
    enum Outcome {
        /// The model produced a final text answer.
        case message(String)
        /// The model proposed one or more writes; the loop paused for the review gate
        /// (spec §5) instead of applying them or continuing. Pass the enclosing
        /// `TurnResult.messages` back to `resume` once the user has decided.
        case pendingWrites([PendingWrite])
    }

    /// One turn's full result: how it resolved, what it did on the way, and enough state to
    /// pick the conversation back up.
    struct TurnResult {
        let outcome: Outcome
        /// Human-readable descriptions of every tool call that ran this turn, in order —
        /// the chat panel's activity chips. Empty when the model answered without tools.
        let activity: [String]
        /// The working message array at the point the loop stopped: the caller's original
        /// messages plus each assistant `tool_calls` turn and its tool observations.
        /// `resume` needs this; a caller that only wants the answer can ignore it.
        ///
        /// This is deliberately the FULL array rather than just the new tail — the read
        /// observations from a batch that also produced drafts are in here, and dropping
        /// them would make the model re-run those reads after the gate.
        let messages: [ChatMessage]
    }

    /// What the user decided about one drafted write, fed back to the model by `resume`.
    struct WriteDecision: Sendable, Equatable {
        /// The draft's one-line summary, matching `PendingWrite.summary`.
        let summary: String
        let approved: Bool
        /// Set when an APPROVED write then failed to apply. The distinction matters to the
        /// model: "rejected" means don't do it, "failed" means it was wanted but didn't
        /// happen, and only the second is worth offering to retry.
        let failure: String?

        init(summary: String, approved: Bool, failure: String? = nil) {
            self.summary = summary
            self.approved = approved
            self.failure = failure
        }
    }

    let client: any ChatCompletionClient
    let tools: [CoachTool]
    /// Hard stop so a misbehaving model can't loop forever calling read tools. On hitting
    /// it, the loop asks the model one final time with no tools and returns that text.
    var maxIterations: Int = 8

    init(client: any ChatCompletionClient, tools: [CoachTool] = [], maxIterations: Int = 8) {
        self.client = client
        self.tools = tools
        self.maxIterations = maxIterations
    }

    /// Runs the loop starting from `messages` (system prompt + conversation history,
    /// already assembled by the caller). Returns either the model's final text or a batch
    /// of pending writes awaiting confirmation.
    ///
    /// - Parameter context: required once tools can actually run; may be `nil` only when
    ///   the registry is empty (the read-only path). If a tool call comes back but no
    ///   context was supplied, that call is reported to the model as an error observation
    ///   rather than crashing.
    /// - Parameter onTextDelta: fired for each chunk of assistant TEXT as it streams in
    ///   (never for tool-call argument fragments — see `ChatCompletionClient.streamComplete`).
    ///   `nil` for callers that only want the final `TurnResult` (most tests); production
    ///   passes `ChatSessionModel`'s turn-updating closure.
    @MainActor
    func run(
        messages: [ChatMessage],
        context: CoachToolContext? = nil,
        temperature: Double? = nil,
        onTextDelta: (@MainActor (String) -> Void)? = nil
    ) async throws -> TurnResult {
        try await drive(working: messages, activity: [], context: context, temperature: temperature, onTextDelta: onTextDelta)
    }

    /// Picks a paused turn back up after the review gate (spec §5).
    ///
    /// Feeds the user's decisions in as a plain `.user` message rather than as more tool
    /// results: the assistant's original `tool_calls` were already answered when the drafts
    /// were created (each got a "Drafted: … awaiting confirmation" observation), so
    /// answering them a second time would be a malformed exchange. What the model needs now
    /// is simply the news of what the human decided.
    ///
    /// - Parameters:
    ///   - messages: `TurnResult.messages` from the paused turn.
    ///   - decisions: one per draft that was surfaced. An empty array still resumes — the
    ///     model is told nothing was decided, which beats hanging.
    ///   - activity: the paused turn's activity, so the resumed result reports the whole
    ///     turn's tool use rather than only what happened after the gate.
    @MainActor
    func resume(
        messages: [ChatMessage],
        decisions: [WriteDecision],
        activity: [String] = [],
        context: CoachToolContext? = nil,
        temperature: Double? = nil,
        onTextDelta: (@MainActor (String) -> Void)? = nil
    ) async throws -> TurnResult {
        var working = messages
        working.append(ChatMessage(role: .user, content: Self.decisionReport(decisions)))
        return try await drive(working: working, activity: activity, context: context, temperature: temperature, onTextDelta: onTextDelta)
    }

    /// The shared model ↔ tools cycle behind both `run` and `resume`.
    @MainActor
    private func drive(
        working initial: [ChatMessage],
        activity initialActivity: [String],
        context: CoachToolContext?,
        temperature: Double?,
        onTextDelta: (@MainActor (String) -> Void)?
    ) async throws -> TurnResult {
        var working = initial
        var activity = initialActivity
        let specs = tools.map(\.spec)
        let onTextDelta = onTextDelta ?? { _ in }

        for _ in 0 ..< max(1, maxIterations) {
            let outcome = try await client.streamComplete(messages: working, tools: specs, temperature: temperature, onTextDelta: onTextDelta)

            switch outcome {
            case let .text(text):
                return TurnResult(outcome: .message(text), activity: activity, messages: working)

            case let .toolCalls(calls):
                // Record the assistant's tool-call turn so the follow-up tool results have
                // something to answer (keeps the exchange coherent for the provider).
                working.append(ChatMessage(role: .assistant, content: "", toolCalls: calls))

                var pending: [PendingWrite] = []
                for call in calls {
                    let (message, draft, failed) = await handle(call: call, context: context)
                    working.append(message)
                    activity.append(
                        CoachToolActivity.describe(
                            toolName: call.name,
                            argumentsJSON: call.argumentsJSON,
                            failed: failed
                        )
                    )
                    if let draft {
                        pending.append(draft)
                    }
                }

                // Any drafts → pause for the review gate before looping back to the model.
                if !pending.isEmpty {
                    return TurnResult(outcome: .pendingWrites(pending), activity: activity, messages: working)
                }
                // Otherwise (all reads) continue: the model sees the observations next turn.
            }
        }

        // Iteration budget exhausted: force a final answer with no tools on offer.
        let final = try await client.streamComplete(messages: working, tools: [], temperature: temperature, onTextDelta: onTextDelta)
        switch final {
        case let .text(text):
            return TurnResult(outcome: .message(text), activity: activity, messages: working)
        case .toolCalls:
            // Still trying to call tools with none offered — give the user something
            // rather than throwing away the whole turn.
            return TurnResult(
                outcome: .message("I wasn't able to finish that — I kept trying to take actions without reaching an answer."),
                activity: activity,
                messages: working
            )
        }
    }

    /// The review-gate outcome, as prose for the model.
    ///
    /// Spells out the three states separately (applied / declined / failed) and closes with
    /// an explicit instruction not to re-propose what already landed — without it a model
    /// that sees "the user approved X" plausibly reads its own job as still undone and
    /// drafts X again, which would put a duplicate straight back in front of the user.
    static func decisionReport(_ decisions: [WriteDecision]) -> String {
        guard !decisions.isEmpty else {
            return "The proposed changes were dismissed without a decision. Do not re-propose them; ask what the user would like to do instead."
        }

        var lines = ["Review gate results for the changes you proposed:"]
        for decision in decisions {
            if let failure = decision.failure {
                lines.append("- FAILED TO APPLY: \(decision.summary) — \(failure). The user wanted this; it did not happen.")
            } else if decision.approved {
                lines.append("- APPLIED: \(decision.summary)")
            } else {
                lines.append("- DECLINED by the user: \(decision.summary)")
            }
        }
        lines.append(
            "Continue. Do not re-propose anything marked APPLIED — it is already done. "
                + "Do not re-propose anything DECLINED unless the user asks again. "
                + "You may retry a FAILED item if the reason looks recoverable. "
                + "If there is nothing left to do, briefly confirm what changed."
        )
        return lines.joined(separator: "\n")
    }

    /// Runs one tool call, returning the `.tool`-role message to feed back, an optional
    /// draft, and whether the call failed (which only affects the activity chip — the
    /// model learns about the failure from the observation text). Every branch produces a
    /// tool message so each `ToolCall.id` gets a matching response (some providers reject
    /// a follow-up otherwise).
    @MainActor
    private func handle(
        call: ToolCall,
        context: CoachToolContext?
    ) async -> (message: ChatMessage, draft: PendingWrite?, failed: Bool) {
        guard let tool = tools.first(where: { $0.name == call.name }) else {
            return (toolMessage("Unknown tool \"\(call.name)\".", for: call), nil, true)
        }
        guard let context else {
            return (toolMessage("Tool \"\(call.name)\" is unavailable right now.", for: call), nil, true)
        }

        do {
            let result = try await tool.run(argumentsJSON: call.argumentsJSON, context: context)
            switch result {
            case let .observation(text):
                return (toolMessage(text, for: call), nil, false)
            case let .pendingWrite(draft):
                // The draft is surfaced separately; the model still gets an acknowledgement
                // keyed to this call id in case the loop ever replays the exchange.
                return (toolMessage("Drafted: \(draft.summary). Awaiting the user's confirmation.", for: call), draft, false)
            }
        } catch {
            return (toolMessage("Tool \"\(call.name)\" failed: \(error.localizedDescription)", for: call), nil, true)
        }
    }

    private func toolMessage(_ text: String, for call: ToolCall) -> ChatMessage {
        ChatMessage(role: .tool, content: text, toolCallID: call.id)
    }
}
