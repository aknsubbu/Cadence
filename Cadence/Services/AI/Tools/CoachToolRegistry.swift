//
//  CoachToolRegistry.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4, §7 layer 8.4). Assembles the full
//  Cadence Coach tool menu. Every `CoachTool` conformer is a stateless value type (per
//  `CoachToolLoop`'s documented pattern — "hold no mutable shared state", tools take
//  everything they need via the per-call `CoachToolContext`, never captured at
//  construction), so this registry needs no runtime dependencies of its own: the real
//  app wiring (vault, model context, notes index, calendar sync manager, …) lives
//  entirely in the `CoachToolContext` passed to `CoachToolLoop.run(context:)`, not here.
//
//  INTEGRATION (for `SidebarChatView`'s call into `ChatSessionModel.send`):
//
//      ChatSessionModel().send(
//          text,
//          chatClient: chatClient,
//          vaultContext: vaultContext,
//          tools: CoachToolRegistry.buildDefault(),
//          toolContext: CoachToolContext.live(
//              modelContext: modelContext,          // @Environment(\.modelContext)
//              vaultManager: vaultManager,           // @Environment(VaultManager.self)
//              notesIndex: notesIndex,               // @Environment(NotesIndexModel.self)
//              calendarSyncManager: calendarSyncManager, // @Environment(CalendarSyncManager.self)
//              changePublisher: changePublisher      // @Environment(VaultChangePublisher.self)
//          ),
//          onPendingWrites: { drafts in /* show the review gate */ }
//      ) { query in try await notesIndex.hybridSearch(query: query, filters: .init()) }
//
//  `CoachToolContext.live` (see CoachToolLoop.swift) is the one-call constructor: it
//  wires `searchRetrieve` to `notesIndex.hybridSearch` automatically. All of
//  `VaultManager`/`NotesIndexModel`/`CalendarSyncManager`/`VaultChangePublisher` are
//  already available in `SidebarChatView` via `@Environment` (confirmed against that
//  file); only `modelContext` needs adding via `@Environment(\.modelContext)` if it
//  isn't already read there.
//

/// `nonisolated`: every `CoachTool` conformer here is explicitly `nonisolated` at the
/// type level (see e.g. SearchNotesTool.swift's isolation note) — only their `run`
/// method is `@MainActor`, per the protocol requirement — so plain construction needs no
/// actor context, matching `CoachToolLoop`'s "stateless value type" contract.
nonisolated enum CoachToolRegistry {
    /// The full §4 tool menu, read + write. `propose_tag_update` is intentionally absent
    /// — cut from this build (see the sprint brief): the only existing tag mutator only
    /// touches the GRDB chunk cache, never the source file, which would violate the
    /// "nothing invisible" plain-files principle.
    static func buildDefault() -> [CoachTool] {
        [
            // Read-only, auto-run.
            SearchNotesTool(),
            ReadNoteTool(),
            GetNoteMetadataTool(),
            ListDeadlinesTool(),
            ListCoursesTool(),
            GetReviewQueueTool(),
            GetScheduleTool(),
            ListResourcesTool(),
            GetBacklinksTool(),
            GetGitStatusTool(),

            // Writes — require confirmation (spec §5).
            ProposeAddDeadlineTool(),
            ProposeUpdateDeadlineTool(),
            ProposeCompleteDeadlineTool(),
            ProposeWriteNoteTool(),
            ProposeAddTopicTool(),
            ProposeLogReviewTool(),
            ProposeAddCourseTool(),
            ProposeUpdateCourseTool(),
            ProposeAddResourceLinkTool(),
            ProposeGitCommitTool(),
            ProposeCalendarSyncTool(),
            ProposeGitPushTool(),
        ]
    }
}
