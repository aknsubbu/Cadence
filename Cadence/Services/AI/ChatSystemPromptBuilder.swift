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
//  READ-ONLY GUARDRAIL STAYS NON-OPTIONAL: Tier 2 has no tool-calling loop and no write
//  path, so the model must never claim to have taken an action. Once Tier 3 adds a real
//  Tools section, real actions DO exist and this section's wording needs revisiting
//  (not deleting) to describe what it now CAN do via `propose_*` calls.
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

    /// The default section set for Tier 2. Composes with the two pieces of live
    /// context (vault snapshot + retrieved notes) into one system message.
    /// Additional sections — a future Tier 3 "Available tools" block, for instance —
    /// slot in by passing a longer `sections` array; the assembly logic below never
    /// needs to change to accommodate them.
    static func build(
        sections: [Section] = [identity, groundingPolicy, readOnlyGuardrail],
        vaultContext: String,
        noteContext: String
    ) -> String {
        var parts = sections.map { "## \($0.title)\n\($0.body)" }
        parts.append("## The user's courses, deadlines, and review queue\n\(vaultContext)")
        parts.append("## Notes relevant to this question\n\(noteContext)")
        return parts.joined(separator: "\n\n")
    }
}
