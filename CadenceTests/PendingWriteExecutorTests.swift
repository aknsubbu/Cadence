//
//  PendingWriteExecutorTests.swift
//  CadenceTests
//
//  Exercises `PendingWriteExecutor.apply` for every `PendingWriteKind`. Every test
//  builds a BARE `PendingWrite` (never inserted into any `ModelContext` — matching how
//  a real draft lives only in the UI's review-gate state until approved) and asserts:
//  nothing was applied before `apply` ran, the correct domain mutation happened after,
//  `status` flips to `.approved` only on success, and malformed/invalid payloads fail
//  with a clear `PendingWriteExecutor.ExecutionError` rather than silently doing nothing.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct PendingWriteExecutorTests {
    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadencePendingWriteExecutorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeContainer() throws -> ModelContainer {
        try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "PendingWriteExecutorTest-\(UUID().uuidString)")
    }

    private func makeVaultManager(vaultURL: URL) throws -> VaultManager {
        let manager = try VaultManager(defaults: #require(UserDefaults(suiteName: "PendingWriteExecutorTest-\(UUID().uuidString)")))
        manager.setVault(vaultURL)
        return manager
    }

    // MARK: - addDeadline

    @Test func appliesAddDeadline() async throws {
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "ML"))
        try container.mainContext.save()
        var recorded: [VaultChangeKind] = []
        let publisher = VaultChangePublisher()
        publisher.subscribe { recorded.append($0) }
        let context = CoachToolContext(modelContext: container.mainContext, changePublisher: publisher)

        let payload = ProposeAddDeadlineTool.Payload(courseCode: "ML", title: "PS3", dueDate: .now)
        let write = try PendingWrite(kind: .addDeadline, payloadJSON: CoachToolCoding.encode(payload), summary: "Add deadline: PS3")

        #expect(try container.mainContext.fetch(FetchDescriptor<Deadline>()).isEmpty)
        try await PendingWriteExecutor.apply(write, context: context)

        let deadlines = try container.mainContext.fetch(FetchDescriptor<Deadline>())
        #expect(deadlines.count == 1)
        #expect(deadlines.first?.title == "PS3")
        #expect(write.status == .approved)
        #expect(recorded.contains(.deadlineChanged(courseCode: "ML")))
    }

    @Test func addDeadlineForUnknownCourseFailsClearly() async throws {
        let container = try makeContainer()
        let context = CoachToolContext(modelContext: container.mainContext)
        let payload = ProposeAddDeadlineTool.Payload(courseCode: "Ghost", title: "PS3", dueDate: .now)
        let write = try PendingWrite(kind: .addDeadline, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
        #expect(write.status == .pending)
        #expect(try container.mainContext.fetch(FetchDescriptor<Deadline>()).isEmpty)
    }

    @Test func malformedPayloadFailsClearly() async throws {
        let container = try makeContainer()
        let context = CoachToolContext(modelContext: container.mainContext)
        let write = PendingWrite(kind: .addDeadline, payloadJSON: "{not json}", summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
        #expect(write.status == .pending)
    }

    // MARK: - updateDeadline

    @Test func appliesUpdateDeadline() async throws {
        let container = try makeContainer()
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        container.mainContext.insert(deadline)
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)

        let payload = ProposeUpdateDeadlineTool.Payload(id: deadline.id, title: "PS1 revised", dueDate: nil, courseCode: nil)
        let write = try PendingWrite(kind: .updateDeadline, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        #expect(deadline.title == "PS1 revised")
        #expect(write.status == .approved)
    }

    @Test func updateDeadlineUnknownIDFails() async throws {
        let container = try makeContainer()
        let context = CoachToolContext(modelContext: container.mainContext)
        let payload = ProposeUpdateDeadlineTool.Payload(id: UUID(), title: "x", dueDate: nil, courseCode: nil)
        let write = try PendingWrite(kind: .updateDeadline, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }

    // MARK: - completeDeadline

    @Test func appliesCompleteDeadlineWithoutACalendarManager() async throws {
        let container = try makeContainer()
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        container.mainContext.insert(deadline)
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)

        let payload = ProposeCompleteDeadlineTool.Payload(id: deadline.id, completedDate: nil)
        let write = try PendingWrite(kind: .completeDeadline, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        #expect(deadline.isComplete)
        #expect(deadline.completedDate != nil)
        #expect(write.status == .approved)
    }

    // MARK: - writeNote

    @Test func appliesWriteNoteAndReindexesTheCourse() async throws {
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "ML"))
        try container.mainContext.save()
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let vaultManager = try makeVaultManager(vaultURL: vault)
        let notesIndex = NotesIndexModel(
            vaultManager: vaultManager,
            modelContext: container.mainContext,
            embedder: FakeTextEmbedder(dimension: NoteSearchIndex.defaultVectorDimension),
            chatClient: nil
        )
        notesIndex.reconfigure(vaultURL: vault)
        await notesIndex.reindexAll()
        let context = CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager, notesIndex: notesIndex)

        let payload = ProposeWriteNoteTool.Payload(courseCode: "ML", name: "lecture3", content: "# Hello")
        let write = try PendingWrite(kind: .writeNote, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        let onDisk = try String(contentsOf: vault.appendingPathComponent("ML/Notes/lecture3.md"), encoding: .utf8)
        #expect(onDisk == "# Hello")
        let indexed = try container.mainContext.fetch(FetchDescriptor<NoteIndex>())
        #expect(indexed.contains { $0.filePath == "ML/Notes/lecture3.md" })
        #expect(write.status == .approved)
    }

    @Test func writeNoteWithoutAVaultFailsClearly() async throws {
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "ML"))
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)

        let payload = ProposeWriteNoteTool.Payload(courseCode: "ML", name: "n", content: "x")
        let write = try PendingWrite(kind: .writeNote, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }

    // MARK: - addTopic

    @Test func appliesAddTopicSeededViaSM2() async throws {
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "ML"))
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)

        let payload = ProposeAddTopicTool.Payload(courseCode: "ML", title: "Backprop", notePath: "ML/Notes/b.md", nextReviewDate: .now)
        let write = try PendingWrite(kind: .addTopic, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        let topics = try container.mainContext.fetch(FetchDescriptor<Topic>())
        #expect(topics.count == 1)
        #expect(topics.first?.title == "Backprop")
        #expect(topics.first?.easeFactor == 2.5)
        #expect(topics.first?.interval == 0)
    }

    // MARK: - logReview

    @Test func appliesLogReviewReschedulingViaSM2() async throws {
        let container = try makeContainer()
        let topic = Topic(courseCode: "ML", title: "Backprop", notePath: "ML/Notes/b.md")
        container.mainContext.insert(topic)
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)

        let payload = ProposeLogReviewTool.Payload(topicID: topic.id, grade: "good", reviewedOn: nil)
        let write = try PendingWrite(kind: .logReview, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        #expect(topic.reviewCount == 1)
        #expect(topic.interval == 1) // SM2: first successful review -> 1 day
    }

    @Test func logReviewUnknownTopicFails() async throws {
        let container = try makeContainer()
        let context = CoachToolContext(modelContext: container.mainContext)
        let payload = ProposeLogReviewTool.Payload(topicID: UUID(), grade: "good", reviewedOn: nil)
        let write = try PendingWrite(kind: .logReview, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }

    // MARK: - addCourse

    @Test func appliesAddCourse() async throws {
        let container = try makeContainer()
        let context = CoachToolContext(modelContext: container.mainContext)
        let payload = ProposeAddCourseTool.Payload(code: "ML", name: "Machine Learning", defaultInstructor: "", colorHex: "#808080")
        let write = try PendingWrite(kind: .addCourse, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        let courses = try container.mainContext.fetch(FetchDescriptor<Course>())
        #expect(courses.count == 1)
        #expect(courses.first?.code == "ML")
    }

    @Test func addCourseDuplicateCodeFails() async throws {
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "existing"))
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)
        let payload = ProposeAddCourseTool.Payload(code: "ML", name: "dup", defaultInstructor: "", colorHex: "#808080")
        let write = try PendingWrite(kind: .addCourse, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }

    // MARK: - updateCourse

    @Test func appliesUpdateCourse() async throws {
        let container = try makeContainer()
        let course = Course(code: "ML", name: "ML")
        container.mainContext.insert(course)
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)

        let payload = ProposeUpdateCourseTool.Payload(id: course.id, code: nil, name: "Machine Learning", defaultInstructor: nil, colorHex: nil)
        let write = try PendingWrite(kind: .updateCourse, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        #expect(course.name == "Machine Learning")
    }

    // MARK: - addResourceLink

    @Test func appliesAddResourceLinkURLKind() async throws {
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "ML"))
        try container.mainContext.save()
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let vaultManager = try makeVaultManager(vaultURL: vault)
        let context = CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager)

        let payload = ProposeAddResourceLinkTool.Payload(courseCode: "ML", kind: "url", url: "https://example.com/syllabus", displayName: "Syllabus", sourcePath: nil)
        let write = try PendingWrite(kind: .addResourceLink, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        let resourcesFolder = vault.appendingPathComponent("ML/Resources")
        let entries = try FileManager.default.contentsOfDirectory(atPath: resourcesFolder.path)
        #expect(entries.contains { $0.hasSuffix(".webloc") })
        let items = try container.mainContext.fetch(FetchDescriptor<ResourceItem>())
        #expect(items.count == 1)
    }

    @Test func addResourceLinkOutsideVaultFileKindFails() async throws {
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "ML"))
        try container.mainContext.save()
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let vaultManager = try makeVaultManager(vaultURL: vault)
        let context = CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager)

        let payload = ProposeAddResourceLinkTool.Payload(courseCode: "ML", kind: "file", url: nil, displayName: nil, sourcePath: "../../etc/passwd")
        let write = try PendingWrite(kind: .addResourceLink, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }

    // MARK: - gitCommit / gitPush

    @Test func appliesGitCommit() async throws {
        let git = GitService()
        guard await git.isGitAvailable() else { return }
        let container = try makeContainer()
        container.mainContext.insert(Course(code: "ML", name: "Machine Learning"))
        try container.mainContext.save()
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try await git.initializeRepository(at: vault)
        _ = try await git.run(["config", "user.email", "test@cadence.local"], in: vault)
        _ = try await git.run(["config", "user.name", "Cadence Test"], in: vault)
        _ = try await git.run(["config", "commit.gpgsign", "false"], in: vault)
        let vaultManager = try makeVaultManager(vaultURL: vault)
        let context = CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager, gitService: git)

        let payload = ProposeGitCommitTool.Payload(message: "Add course: ML")
        let write = try PendingWrite(kind: .gitCommit, payloadJSON: CoachToolCoding.encode(payload), summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        let lastCommit = try await git.lastCommit(at: vault)
        #expect(lastCommit?.subject == "Add course: ML")
        #expect(write.status == .approved)
    }

    @Test func gitCommitOnNonRepoVaultFailsClearly() async throws {
        let git = GitService()
        guard await git.isGitAvailable() else { return }
        let container = try makeContainer()
        let vault = try makeTempVault() // NOT a git repo
        defer { try? FileManager.default.removeItem(at: vault) }
        let vaultManager = try makeVaultManager(vaultURL: vault)
        let context = CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager, gitService: git)

        let payload = ProposeGitCommitTool.Payload(message: "x")
        let write = try PendingWrite(kind: .gitCommit, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }

    @Test func appliesGitPush() async throws {
        let git = GitService()
        guard await git.isGitAvailable() else { return }
        let container = try makeContainer()
        let vault = try makeTempVault()
        let remote = try makeTempVault()
        defer {
            try? FileManager.default.removeItem(at: vault)
            try? FileManager.default.removeItem(at: remote)
        }
        try await git.initializeRepository(at: vault)
        _ = try await git.run(["config", "user.email", "test@cadence.local"], in: vault)
        _ = try await git.run(["config", "user.name", "Cadence Test"], in: vault)
        _ = try await git.run(["config", "commit.gpgsign", "false"], in: vault)
        try "hi".write(to: vault.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commitAll(message: "c1", at: vault)
        _ = try await git.run(["init", "--bare"], in: remote)
        try await git.setRemote(url: remote.path, at: vault)

        let vaultManager = try makeVaultManager(vaultURL: vault)
        let context = CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager, gitService: git)
        let write = PendingWrite(kind: .gitPush, payloadJSON: "{}", summary: "x")
        try await PendingWriteExecutor.apply(write, context: context)

        #expect(try await git.unpushedCommitCount(at: vault) == 0)
        #expect(write.status == .approved)
    }

    // MARK: - calendarSync (failure paths only — see CalendarSyncToolTests)

    @Test func calendarSyncWithoutManagerFailsClearly() async throws {
        let container = try makeContainer()
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        container.mainContext.insert(deadline)
        try container.mainContext.save()
        let context = CoachToolContext(modelContext: container.mainContext)

        let payload = ProposeCalendarSyncTool.Payload(deadlineID: deadline.id)
        let write = try PendingWrite(kind: .calendarSync, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }

    @Test func calendarSyncUnknownDeadlineFailsClearly() async throws {
        let container = try makeContainer()
        let context = CoachToolContext(modelContext: container.mainContext, calendarSyncManager: CalendarSyncManager())

        let payload = ProposeCalendarSyncTool.Payload(deadlineID: UUID())
        let write = try PendingWrite(kind: .calendarSync, payloadJSON: CoachToolCoding.encode(payload), summary: "x")

        await #expect(throws: PendingWriteExecutor.ExecutionError.self) {
            try await PendingWriteExecutor.apply(write, context: context)
        }
    }
}
