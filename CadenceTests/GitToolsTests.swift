//
//  GitToolsTests.swift
//  CadenceTests
//
//  Integration tests against the real system git binary in throwaway temp
//  directories (mirroring `GitServiceTests`). No-ops if git isn't installed.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct GitToolsTests {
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

    private let git = GitService()

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceGitToolTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeRepo() async throws -> URL {
        let dir = try makeTempDir()
        try await git.initializeRepository(at: dir)
        _ = try await git.run(["config", "user.email", "test@cadence.local"], in: dir)
        _ = try await git.run(["config", "user.name", "Cadence Test"], in: dir)
        _ = try await git.run(["config", "commit.gpgsign", "false"], in: dir)
        return dir
    }

    private func makeContext(vaultURL: URL) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "GitToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        let vaultManager = try VaultManager(defaults: #require(UserDefaults(suiteName: "GitToolTest-\(UUID().uuidString)")))
        vaultManager.setVault(vaultURL)
        return CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager, gitService: git)
    }

    @Test func gitStatusReportsNotARepoForAPlainFolder() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try makeContext(vaultURL: dir)

        let result = try await GetGitStatusTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("isn't a git repository"))
    }

    @Test func gitStatusReportsCommitAndRemoteInfoForAReadyRepo() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "hello".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commitAll(message: "Add a.txt", at: dir)

        let context = try makeContext(vaultURL: dir)
        let result = try await GetGitStatusTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("ready"))
        #expect(text.contains("Add a.txt"))
        #expect(text.contains("Remote: none"))
    }

    @Test func proposeGitCommitDraftsWithoutTouchingGit() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try makeContext(vaultURL: dir)

        let result = try await ProposeGitCommitTool().run(argumentsJSON: #"{"message":"Update notes"}"#, context: context)
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .gitCommit)
        // Nothing committed yet — no commits at all in a freshly-initialized repo.
        #expect(try await git.lastCommit(at: dir) == nil)
    }

    @Test func proposeGitCommitWithEmptyMessageThrows() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try makeContext(vaultURL: dir)

        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeGitCommitTool().run(argumentsJSON: #"{"message":"   "}"#, context: context)
        }
    }

    @Test func proposeGitPushWithNoRemoteThrows() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try makeContext(vaultURL: dir)

        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeGitPushTool().run(argumentsJSON: "{}", context: context)
        }
    }

    @Test func proposeGitPushWithRemoteConfiguredDrafts() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        let remote = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: remote)
        }
        _ = try await git.run(["init", "--bare"], in: remote)
        try await git.setRemote(url: remote.path, at: dir)
        let context = try makeContext(vaultURL: dir)

        let result = try await ProposeGitPushTool().run(argumentsJSON: "{}", context: context)
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .gitPush)
    }
}
