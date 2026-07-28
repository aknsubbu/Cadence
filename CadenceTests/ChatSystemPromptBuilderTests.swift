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
import Foundation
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

    @Test func coachSectionsDropTheReadOnlyClaimTheToolMenuContradicts() {
        let prompt = ChatSystemPromptBuilder.build(
            sections: ChatSystemPromptBuilder.coachSections,
            vaultContext: "",
            noteContext: ""
        )
        // Telling a model it has READ-ONLY access while handing it 12 propose_* tools
        // makes it decline its own tool menu. That claim must be gone, not supplemented.
        #expect(!prompt.contains("READ-ONLY"))
        #expect(!prompt.contains("cannot create, edit, delete, or schedule anything"))
        #expect(prompt.contains("## Taking action"))
    }

    @Test func writeGateForbidsClaimingAProposalIsAlreadyDone() {
        let prompt = ChatSystemPromptBuilder.build(
            sections: ChatSystemPromptBuilder.coachSections,
            vaultContext: "",
            noteContext: ""
        )
        // The dangerous failure isn't refusing to act, it's narrating a draft as complete.
        #expect(prompt.contains("do NOT take effect"))
        #expect(prompt.contains("waiting for their approval"))
    }

    @Test func pinnedContextIsOmittedEntirelyWhenEmpty() {
        let prompt = ChatSystemPromptBuilder.build(vaultContext: "v", noteContext: "n")
        #expect(!prompt.contains("Material the user attached"))

        let blank = ChatSystemPromptBuilder.build(vaultContext: "v", noteContext: "n", pinnedContext: "   \n ")
        #expect(!blank.contains("Material the user attached"))
    }

    @Test func pinnedContextComesAfterRetrievedNotesSoItReadsLast() {
        let prompt = ChatSystemPromptBuilder.build(
            vaultContext: "v",
            noteContext: "retrieved stuff",
            pinnedContext: "### Note: a.md\nattached body"
        )
        let notesAt = prompt.range(of: "## Notes relevant to this question")
        let pinnedAt = prompt.range(of: "## Material the user attached")
        #expect(notesAt != nil)
        #expect(pinnedAt != nil)
        if let notesAt, let pinnedAt {
            #expect(notesAt.lowerBound < pinnedAt.lowerBound)
        }
        #expect(prompt.contains("attached body"))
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
