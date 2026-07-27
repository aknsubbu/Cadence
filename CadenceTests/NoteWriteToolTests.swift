//
//  NoteWriteToolTests.swift
//  CadenceTests
//
//  `propose_write_note` builds its diff preview at DRAFT time by reading whatever's
//  currently on disk — these tests assert that read happens without ever writing.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct NoteWriteToolTests {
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

    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceNoteWriteToolTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeContext(courses: [Course] = [], vaultURL: URL?) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "NoteWriteToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for course in courses {
            container.mainContext.insert(course)
        }
        try container.mainContext.save()

        var vaultManager: VaultManager?
        if let vaultURL {
            let manager = try VaultManager(defaults: #require(UserDefaults(suiteName: "NoteWriteToolTest-\(UUID().uuidString)")))
            manager.setVault(vaultURL)
            vaultManager = manager
        }
        return CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager)
    }

    @Test func newNoteDraftHasEmptyOldTextInTheDiff() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext(courses: [Course(code: "ML", name: "ML")], vaultURL: vault)

        let result = try await ProposeWriteNoteTool().run(
            argumentsJSON: ##"{"courseCode":"ML","name":"lecture3","content":"# New note"}"##,
            context: context
        )
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .writeNote)
        #expect(draft.summary.contains("Create note"))
        #expect(draft.diffPreview?.contains("# New note") == true)
        // Nothing written to disk yet.
        #expect(!FileManager.default.fileExists(atPath: vault.appendingPathComponent("ML/Notes/lecture3.md").path))
    }

    @Test func overwriteDraftCapturesTheExistingContentInTheDiff() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        _ = try NoteWriterService.write(content: "old content", vaultURL: vault, courseCode: "ML", name: "lecture3")
        let context = try makeContext(courses: [Course(code: "ML", name: "ML")], vaultURL: vault)

        let result = try await ProposeWriteNoteTool().run(
            argumentsJSON: #"{"courseCode":"ML","name":"lecture3","content":"new content"}"#,
            context: context
        )
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.summary.contains("Overwrite note"))
        #expect(draft.diffPreview?.contains("old content") == true)
        #expect(draft.diffPreview?.contains("new content") == true)
        // Still untouched on disk.
        let onDisk = try String(contentsOf: vault.appendingPathComponent("ML/Notes/lecture3.md"), encoding: .utf8)
        #expect(onDisk == "old content")
    }

    @Test func invalidNameThrows() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext(courses: [Course(code: "ML", name: "ML")], vaultURL: vault)

        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeWriteNoteTool().run(
                argumentsJSON: #"{"courseCode":"ML","name":"../escape","content":"x"}"#,
                context: context
            )
        }
    }

    @Test func unknownCourseThrows() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext(vaultURL: vault)

        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeWriteNoteTool().run(
                argumentsJSON: #"{"courseCode":"Ghost","name":"n","content":"x"}"#,
                context: context
            )
        }
    }

    @Test func noVaultConfiguredThrows() async throws {
        let context = try makeContext(courses: [Course(code: "ML", name: "ML")], vaultURL: nil)
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeWriteNoteTool().run(
                argumentsJSON: #"{"courseCode":"ML","name":"n","content":"x"}"#,
                context: context
            )
        }
    }
}
