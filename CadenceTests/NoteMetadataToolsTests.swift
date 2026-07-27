//
//  NoteMetadataToolsTests.swift
//  CadenceTests
//
//  `get_note_metadata` and `get_backlinks` operate purely on seeded `NoteIndex` rows —
//  no disk, no vault.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct NoteMetadataToolsTests {
    // Holds every `ModelContainer` created by `makeContext()` for the lifetime of this
    // test instance. `ModelContext` does not keep its owning `ModelContainer` alive on
    // its own -- if the container is released while a context built from it is still in
    // use, SwiftData crashes deep inside its own internals. A reference-type box lets
    // `makeContext` stay a non-mutating helper while still retaining every container it
    // hands out.
    private final class ContainerBox: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let containerBox = ContainerBox()

    private func makeContext(notes: [NoteIndex] = []) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "NoteMetadataToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for note in notes {
            container.mainContext.insert(note)
        }
        try container.mainContext.save()
        return CoachToolContext(modelContext: container.mainContext)
    }

    // MARK: - get_note_metadata

    @Test func returnsMetadataForAnIndexedNote() async throws {
        let note = NoteIndex(
            filePath: "ML/Notes/backprop.md",
            title: "Backprop",
            courseCode: "ML",
            tags: ["exam"],
            wikilinks: ["Gradients"],
            headers: ["Intro", "Details"]
        )
        let context = try makeContext(notes: [note])

        let result = try await GetNoteMetadataTool().run(argumentsJSON: #"{"path":"ML/Notes/backprop.md"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("Backprop"))
        #expect(text.contains("ML"))
        #expect(text.contains("exam"))
        #expect(text.contains("Gradients"))
    }

    @Test func missingNoteReturnsANotFoundObservationRatherThanThrowing() async throws {
        let context = try makeContext()
        let result = try await GetNoteMetadataTool().run(argumentsJSON: #"{"path":"nope.md"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("No indexed note"))
    }

    @Test func metadataToolMissingPathThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await GetNoteMetadataTool().run(argumentsJSON: "{}", context: context)
        }
    }

    // MARK: - get_backlinks

    @Test func findsNotesThatLinkToTheTarget() async throws {
        let target = NoteIndex(filePath: "ML/Notes/target.md", title: "Target", courseCode: "ML")
        let linker = NoteIndex(filePath: "ML/Notes/linker.md", title: "Linker", courseCode: "ML", wikilinks: ["target"])
        let unrelated = NoteIndex(filePath: "ML/Notes/other.md", title: "Other", courseCode: "ML")
        let context = try makeContext(notes: [target, linker, unrelated])

        let result = try await GetBacklinksTool().run(argumentsJSON: #"{"path":"ML/Notes/target.md"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("linker.md"))
        #expect(!text.contains("other.md"))
    }

    @Test func noBacklinksReportsNone() async throws {
        let target = NoteIndex(filePath: "ML/Notes/lonely.md", title: "Lonely", courseCode: "ML")
        let context = try makeContext(notes: [target])

        let result = try await GetBacklinksTool().run(argumentsJSON: #"{"path":"ML/Notes/lonely.md"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("No notes link"))
    }

    @Test func backlinksForAnUnindexedPathReportsNotFound() async throws {
        let context = try makeContext()
        let result = try await GetBacklinksTool().run(argumentsJSON: #"{"path":"ghost.md"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("No indexed note"))
    }
}
