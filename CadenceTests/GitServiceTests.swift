//
//  GitServiceTests.swift
//  CadenceTests
//
//  INTEGRATION tests against the real system git binary, in throwaway temp
//  directories. Push is exercised against a LOCAL bare repo used as the remote — no
//  network. Every call passes an explicit vault directory; nothing runs against the
//  dev worktree. If git isn't installed the suite no-ops rather than failing.
//

@testable import Cadence
import Foundation
import Testing

struct GitServiceTests {
    private let git = GitService()

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceGitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Initializes a repo with a local identity so commits succeed in a clean env.
    private func makeRepo() async throws -> URL {
        let dir = try makeTempDir()
        try await git.initializeRepository(at: dir)
        _ = try await git.run(["config", "user.email", "test@cadence.local"], in: dir)
        _ = try await git.run(["config", "user.name", "Cadence Test"], in: dir)
        _ = try await git.run(["config", "commit.gpgsign", "false"], in: dir)
        return dir
    }

    private func writeFile(_ name: String, _ contents: String, in dir: URL) throws {
        try contents.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    @Test func gitIsAvailableOnThisMachine() async {
        // Also the guard for the rest of the suite: if this is false, git is missing.
        #expect(await git.isGitAvailable())
    }

    @Test func initMakesADirectoryARepository() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(try await git.isRepository(at: dir) == false)
        try await git.initializeRepository(at: dir)
        #expect(try await git.isRepository(at: dir) == true)
    }

    @Test func stageAndCommitThenNothingToCommit() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        try writeFile("a.txt", "hello", in: dir)
        let first = try await git.commitAll(message: "Add a.txt", at: dir)
        #expect(first == .committed)

        // No new changes: a second commit pass must report nothing-to-commit, not error.
        let second = try await git.commitAll(message: "No-op", at: dir)
        #expect(second == .nothingToCommit)

        let last = try await git.lastCommit(at: dir)
        #expect(last?.subject == "Add a.txt")
    }

    @Test func setRemoteAddsThenRepointsAndReadsBack() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(try await git.hasRemote(at: dir) == false)
        try await git.setRemote(url: "git@example.com:one/two.git", at: dir)
        #expect(try await git.hasRemote(at: dir) == true)
        #expect(try await git.remoteURL(at: dir) == "git@example.com:one/two.git")

        // Applying again repoints via set-url rather than failing on a duplicate add.
        try await git.setRemote(url: "https://example.com/one/two.git", at: dir)
        #expect(try await git.remoteURL(at: dir) == "https://example.com/one/two.git")
    }

    @Test func unpushedCountReflectsCommitsWithoutUpstream() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        try writeFile("a.txt", "1", in: dir)
        _ = try await git.commitAll(message: "c1", at: dir)
        try writeFile("b.txt", "2", in: dir)
        _ = try await git.commitAll(message: "c2", at: dir)

        // No upstream yet → every commit counts as unpushed.
        #expect(try await git.unpushedCommitCount(at: dir) == 2)
    }

    @Test func pushToLocalBareRemoteClearsUnpushedCount() async throws {
        guard await git.isGitAvailable() else { return }
        let work = try await makeRepo()
        let remote = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: work)
            try? FileManager.default.removeItem(at: remote)
        }
        _ = try await git.run(["init", "--bare"], in: remote)

        try writeFile("a.txt", "1", in: work)
        _ = try await git.commitAll(message: "c1", at: work)
        try await git.setRemote(url: remote.path, at: work)

        #expect(try await git.hasUpstream(at: work) == false)
        try await git.push(at: work) // first push sets upstream (-u), never forced
        #expect(try await git.hasUpstream(at: work) == true)
        #expect(try await git.unpushedCommitCount(at: work) == 0)
    }

    @Test func pushWithoutRemoteThrowsNoRemoteConfigured() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        try writeFile("a.txt", "1", in: dir)
        _ = try await git.commitAll(message: "c1", at: dir)

        await #expect(throws: GitError.noRemoteConfigured) {
            try await git.push(at: dir)
        }
    }

    // MARK: - GitVaultCommitter (export ↔ git seam)

    @Test func committerExportsThenCommitsInOnePass() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let committer = GitVaultCommitter()
        let course = CourseSnapshot(
            id: UUID(),
            code: "FundAlgo",
            name: "Fundamental Algorithms",
            defaultInstructor: "",
            colorHex: "#4E9AE7",
            sessions: []
        )
        let snapshot = VaultSnapshot(courses: [course], deadlines: [])

        let result = await committer.commit(snapshot: snapshot, message: "Add course: FundAlgo", vaultURL: dir)
        #expect(result == .committed(message: "Add course: FundAlgo"))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("FundAlgo/course.yaml").path))

        // The pass committed everything, so the tree is now clean.
        #expect(try await git.commitAll(message: "noop", at: dir) == .nothingToCommit)
    }

    @Test func committerReportsFailureWhenVaultIsNotARepo() async throws {
        guard await git.isGitAvailable() else { return }
        let dir = try makeTempDir() // NOT a git repo
        defer { try? FileManager.default.removeItem(at: dir) }

        let committer = GitVaultCommitter()
        let course = CourseSnapshot(id: UUID(), code: "ML", name: "ML", defaultInstructor: "", colorHex: "#4E9AE7", sessions: [])
        let result = await committer.commit(snapshot: VaultSnapshot(courses: [course], deadlines: []), message: "x", vaultURL: dir)

        // Files are still written (source of truth), but the commit is reported failed.
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ML/course.yaml").path))
        guard case .failed = result else {
            Issue.record("Expected .failed for a non-repo vault, got \(result)")
            return
        }
    }
}
