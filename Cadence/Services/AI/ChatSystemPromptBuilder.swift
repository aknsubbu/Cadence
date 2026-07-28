//
//  ChatSystemPromptBuilder.swift
//  Cadence
//
//  AI features, Tier 2/3 (docs/ai-features-spec.md §1, §3.5, §3.6, §4). Builds the
//  sidebar chat's system prompt from an ordered list of named sections rather than one
//  hardcoded string, so Tier 3 (the Cadence Coach tool loop, §3.6/§4) can append a
//  "Tools" section describing propose_* calls later WITHOUT touching the sections
//  already here — that's the whole point of not inlining the prompt into
//  ChatSessionModel: growing it should mean appending to `sections`, not editing prose.
//
//  PHILOSOPHY CHANGE FROM THE ORIGINAL TIER 2 PROMPT: the first version told the model
//  to answer ONLY from retrieved context and refuse otherwise, which made it useless
//  for anything not already sitting in the user's notes — including plain general-
//  knowledge questions with nothing to do with their vault. The model's own knowledge
//  is a feature, not something to suppress; vault context should ground and
//  personalize answers about the user's specific courses/notes/deadlines, not gate
//  whether it's allowed to answer at all.
//
//  TWO SECTION SETS, PICKED BY WHETHER TOOLS ARE ACTUALLY OFFERED. This file used to
//  hardcode a read-only guardrail — "you cannot create, edit, delete or schedule
//  anything" — into the DEFAULT set, and its own header flagged that the wording would
//  need revisiting once the Coach tool loop existed. It didn't get revisited: the loop
//  shipped with 12 `propose_*` write tools while the system prompt was still telling the
//  model it couldn't take actions. A model told it cannot act, then handed tools for
//  acting, reasonably believes the prompt over the tool menu and declines the request.
//
//  So the guardrail is now chosen, not fixed. `readOnlySections` keeps the original
//  wording for the genuinely tool-less path (an empty registry, e.g. a provider without
//  tool-calling support). `coachSections` replaces it with `writeGate`, which describes
//  what is actually true: writes are DRAFTED and stop for the user's approval. That
//  distinction is the one the model most needs — the failure mode it protects against is
//  announcing "I've added that deadline" when all that happened was a card appearing on
//  screen awaiting a click.
//

import Foundation

nonisolated enum ChatSystemPromptBuilder {
    struct Section: Sendable, Equatable {
        let title: String
        let body: String
    }

    static let identity = Section(
        title: "Who you are",
        body: """
        You are Cadence's study assistant, built into a student's course-tracking app. \
        You're a capable, knowledgeable assistant first: answer questions using your own \
        knowledge just as you would in any conversation, even ones that have nothing to \
        do with the user's vault.
        """
    )

    static let groundingPolicy = Section(
        title: "Using the context below",
        body: """
        Below you'll find the user's course list, upcoming deadlines, review queue, and \
        any notes relevant to their question. Use it to ground, personalize, and fact-\
        check answers about THEIR specific courses, schedule, and notes — prefer it over \
        a generic answer when it's relevant, and say what you drew on (e.g. "your notes \
        on X say…"). If it's empty, irrelevant, or doesn't fully cover the question, \
        that's fine — just answer normally from what you know. Never refuse a question \
        or claim you can't help just because the context below doesn't mention it.
        """
    )

    static let readOnlyGuardrail = Section(
        title: "What you can't do yet",
        body: """
        You currently have READ-ONLY access: you can see the context below, but you \
        cannot create, edit, delete, or schedule anything in the user's vault, calendar, \
        or review queue. Never say or imply that you've saved, added, changed, or \
        removed anything — if asked to take an action, say plainly that you can't do \
        that yet rather than pretending to comply.
        """
    )

    /// Replaces `readOnlyGuardrail` whenever the Coach's tools are actually on offer.
    ///
    /// The emphasis is deliberate. The dangerous failure is not the model refusing to act
    /// — it's the model *narrating* an action as complete when a `propose_*` call has only
    /// produced a draft awaiting a click. The user would then believe a deadline exists
    /// that does not.
    static let writeGate = Section(
        title: "Taking action",
        body: """
        You have tools. Read tools (searching notes, listing deadlines, reading the \
        schedule) run immediately and their results come back to you. Write tools — every \
        `propose_*` call — do NOT take effect: they draft the change and stop, and the \
        user sees a review card they must approve before anything touches their vault, \
        calendar, or git repo.

        So never say you HAVE added, changed, saved, deleted, or scheduled something at \
        the moment you propose it. Say what you're proposing and that it's waiting for \
        their approval. You'll be told explicitly, in a later message, whether each \
        proposal was applied, declined, or failed — only then do you know the outcome, \
        and only then should you describe it as done. If a proposal was declined, don't \
        propose it again unless the user asks.
        """
    )

    /// The section set for the genuinely tool-less path.
    static let readOnlySections: [Section] = [identity, groundingPolicy, readOnlyGuardrail]

    /// The section set for the Cadence Coach — same identity and grounding, but the
    /// truthful description of what it can do.
    static let coachSections: [Section] = [identity, groundingPolicy, writeGate]

    /// Composes the fixed sections with the two pieces of live context into one system
    /// message. Additional sections slot in by passing a longer `sections` array; the
    /// assembly logic never needs to change to accommodate them.
    ///
    /// - Parameter pinnedContext: material the user attached explicitly with a `/`
    ///   directive (see `ChatSlashCommand`). Omitted from the prompt entirely when empty,
    ///   rather than rendered as an empty heading — and placed AFTER the retrieved notes
    ///   so that when the two disagree, the thing the user deliberately pointed at is the
    ///   last thing read.
    static func build(
        sections: [Section] = readOnlySections,
        vaultContext: String,
        noteContext: String,
        pinnedContext: String = ""
    ) -> String {
        var parts = sections.map { "## \($0.title)\n\($0.body)" }
        parts.append("## The user's courses, deadlines, and review queue\n\(vaultContext)")
        parts.append("## Notes relevant to this question\n\(noteContext)")
        if !pinnedContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(
                """
                ## Material the user attached to this message
                The user explicitly pointed at the following. Treat it as the primary \
                subject of their question, ahead of anything retrieved above.

                \(pinnedContext)
                """
            )
        }
        return parts.joined(separator: "\n\n")
    }
}
