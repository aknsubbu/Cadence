//
//  ChatSystemPromptBuilderTests.swift
//  CadenceTests
//
//  Exercises ChatSystemPromptBuilder's assembly: the fixed sections all appear, the
//  vault/note context blocks are embedded verbatim, and — the key behavior change from
//  the original Tier 2 prompt — the wording permits general-knowledge answers rather
//  than gating everything on retrieved context.
//

@testable import Cadence
import Testing

struct ChatSystemPromptBuilderTests {
    @Test func includesAllDefaultSectionTitles() {
        let prompt = ChatSystemPromptBuilder.build(vaultContext: "vault", noteContext: "notes")
        #expect(prompt.contains("## Who you are"))
        #expect(prompt.contains("## Using the context below"))
        #expect(prompt.contains("## What you can't do yet"))
    }

    @Test func embedsVaultAndNoteContextVerbatim() {
        let prompt = ChatSystemPromptBuilder.build(
            vaultContext: "Courses:\n- CS101: Intro to CS",
            noteContext: "From Backprop: gradients flow backward."
        )
        #expect(prompt.contains("## The user's courses, deadlines, and review queue\nCourses:\n- CS101: Intro to CS"))
        #expect(prompt.contains("## Notes relevant to this question\nFrom Backprop: gradients flow backward."))
    }

    @Test func permitsGeneralKnowledgeRatherThanGatingOnContext() {
        let prompt = ChatSystemPromptBuilder.build(vaultContext: "", noteContext: "")
        // The defining behavior change: general questions should be answerable even
        // with no matching vault context, not refused.
        #expect(prompt.contains("just answer normally from what you know"))
        #expect(prompt.contains("Never refuse a question"))
        // The old restrictive wording must be gone, not just supplemented.
        #expect(!prompt.contains("using ONLY the context"))
    }

    @Test func readOnlyGuardrailIsPresentByDefault() {
        let prompt = ChatSystemPromptBuilder.build(vaultContext: "", noteContext: "")
        #expect(prompt.contains("READ-ONLY"))
        #expect(prompt.contains("cannot create, edit, delete, or schedule anything"))
    }

    @Test func customSectionsCanExtendWithoutLosingAssembly() {
        let extra = ChatSystemPromptBuilder.Section(title: "Available tools", body: "None yet.")
        let prompt = ChatSystemPromptBuilder.build(
            sections: [
                ChatSystemPromptBuilder.identity,
                ChatSystemPromptBuilder.groundingPolicy,
                ChatSystemPromptBuilder.readOnlyGuardrail,
                extra,
            ],
            vaultContext: "v",
            noteContext: "n"
        )
        #expect(prompt.contains("## Available tools\nNone yet."))
        // Still ends with the two live-context blocks, appended after every section.
        #expect(prompt.hasSuffix("## Notes relevant to this question\nn"))
    }
}
