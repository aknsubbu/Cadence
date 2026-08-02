//
//  CoachRequestBridge.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.3, §3.6). Lets a view OUTSIDE the
//  chat panel — e.g. the Resource Shelf's "Extract Deadlines…" action on a syllabus PDF —
//  hand the Cadence Coach a task and have it run immediately, as if the user had typed and
//  submitted it themselves.
//
//  WHY A SEPARATE ENVIRONMENT OBJECT, NOT A DIRECT CALL: `SidebarChatView` owns its
//  `ChatSessionModel`/`inputText` as private `@State`, and `RootView` instantiates it
//  fresh each time the panel opens (see RootView.swift's header on why it's an
//  `HSplitView`, not an `.inspector`) — there's no reference either the Resource Shelf or
//  `RootView` itself can hold to reach into a not-yet-open panel. A tiny shared
//  `@Observable` mirrors the pattern every other cross-cutting concern in this app already
//  uses (`VaultChangePublisher`, `AIAvailabilityManager`, …): `RootView` opens the panel
//  when a request arrives, and `SidebarChatView` consumes it once mounted.
//
//  ONE PENDING REQUEST AT A TIME, BY DESIGN. This mirrors a directive typed by hand — the
//  Coach only ever works one turn at a time regardless of source, so there's nothing to
//  queue.
//

import Foundation

@Observable
final class CoachRequestBridge {
    /// Set by a requester, cleared by `SidebarChatView` once it acts on it. `nil` means
    /// nothing pending.
    var pendingPrompt: String?

    /// Asks the Coach to run `prompt` as though the user had typed and submitted it.
    func request(_ prompt: String) {
        pendingPrompt = prompt
    }
}
