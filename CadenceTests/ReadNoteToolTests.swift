//
//  ReadNoteToolTests.swift
//  CadenceTests
//
//  Exercises `read_note` against a real temp-directory vault (mirroring
//  `NoteIndexingServiceTests`'/`ResourceShelfServiceTests`' pattern) — the scope check
//  reuses `ResourceShelfService.vaultRelativePath`, so this locks that a `../../..`
//  escape attempt is actually rejected, not just documented as rejected.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct ReadNoteToolTests {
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
            .appendingPathComponent("CadenceReadNoteToolTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeContext(vaultURL: URL?) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "ReadNoteToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        let vaultManager = try VaultManager(defaults: #require(UserDefaults(suiteName: "ReadNoteToolTest-\(UUID().uuidString)")))
        if let vaultURL {
            vaultManager.setVault(vaultURL)
        }
        return CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager)
    }

    @Test func readsAnExistingNoteInTheVault() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let noteURL = vault.appendingPathComponent("ML/Notes/backprop.md")
        try FileManager.default.createDirectory(at: noteURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# Backprop\ngradients flow backward".write(to: noteURL, atomically: true, encoding: .utf8)

        let context = try makeContext(vaultURL: vault)
        let result = try await ReadNoteTool().run(argumentsJSON: #"{"path":"ML/Notes/backprop.md"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("gradients flow backward"))
    }

    @Test func pathEscapingTheVaultIsRejected() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext(vaultURL: vault)

        await #expect(throws: CoachToolError.self) {
            _ = try await ReadNoteTool().run(argumentsJSON: #"{"path":"../../../../etc/passwd"}"#, context: context)
        }
    }

    @Test func missingNoteThrowsNotFound() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext(vaultURL: vault)

        await #expect(throws: CoachToolError.self) {
            _ = try await ReadNoteTool().run(argumentsJSON: #"{"path":"ML/Notes/nope.md"}"#, context: context)
        }
    }

    @Test func noVaultConfiguredThrows() async throws {
        let context = try makeContext(vaultURL: nil)
        await #expect(throws: CoachToolError.self) {
            _ = try await ReadNoteTool().run(argumentsJSON: #"{"path":"ML/Notes/a.md"}"#, context: context)
        }
    }

    @Test func longNoteIsTruncated() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let noteURL = vault.appendingPathComponent("ML/Notes/long.md")
        try FileManager.default.createDirectory(at: noteURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let longContent = String(repeating: "x", count: ReadNoteTool.maxCharacters + 500)
        try longContent.write(to: noteURL, atomically: true, encoding: .utf8)

        let context = try makeContext(vaultURL: vault)
        let result = try await ReadNoteTool().run(argumentsJSON: #"{"path":"ML/Notes/long.md"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("truncated"))
        #expect(text.count < longContent.count)
    }
}
