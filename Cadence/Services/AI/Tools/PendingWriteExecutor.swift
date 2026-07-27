//
//  PendingWriteExecutor.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §5). The apply-step half of the
//  "propose → review → commit" gate: given a user-APPROVED `PendingWrite` draft, decodes
//  its `payloadJSON` by `kind` and performs the real mutation — the same domain calls a
//  human would trigger through the app's own UI (`Deadline`/`Topic`/`Course` insert +
//  `modelContext.save()`, `VaultChangePublisher.record`, `GitService`, EventKit via
//  `CalendarSyncManager`, …). Never bypasses the existing File/Version layers.
//
//  OWNERSHIP BOUNDARY: this executor does NOT insert, delete, or persist the
//  `PendingWrite` object itself — B2's confirm-card UI owns that lifecycle (building the
//  draft into the store, removing it once handled). `apply` only ever touches the
//  DOMAIN models (Deadline, Topic, Course, ResourceItem, files, git, EventKit) plus sets
//  `write.status = .approved` as an in-memory signal for the caller to read back. This is
//  why every test here can hand `apply` a bare, never-inserted `PendingWrite` — see
//  `PendingWriteExecutorTests`.
//
//  ERROR HANDLING: every failure surfaces as `PendingWriteExecutor.ExecutionError` — a
//  malformed/re-validated-and-now-invalid payload, a missing referenced record, or an
//  underlying git/file/EventKit failure — never silently swallowed. `write.status` is
//  only flipped to `.approved` on success.
//

import Foundation
import SwiftData

nonisolated enum PendingWriteExecutor {
    enum ExecutionError: LocalizedError, Equatable {
        case vaultNotConfigured
        case dependencyUnavailable(String)
        case notFound(String)
        case validationFailed(String)
        case underlying(String)

        var errorDescription: String? {
            switch self {
            case .vaultNotConfigured:
                "No vault is configured."
            case let .dependencyUnavailable(name):
                "\(name) isn't available right now."
            case let .notFound(what):
                "\(what) wasn't found."
            case let .validationFailed(reason):
                reason
            case let .underlying(reason):
                reason
            }
        }
    }

    /// Applies one approved draft. On success, sets `write.status = .approved` (the only
    /// mutation this makes to the `PendingWrite` object itself — see file header) and
    /// returns normally. On failure, throws `ExecutionError` and leaves `write.status`
    /// untouched (still `.pending`), so a retry can be attempted safely.
    @MainActor
    static func apply(_ write: PendingWrite, context: CoachToolContext) async throws {
        do {
            switch write.kind {
            case .addDeadline: try applyAddDeadline(write, context: context)
            case .updateDeadline: try applyUpdateDeadline(write, context: context)
            case .completeDeadline: try await applyCompleteDeadline(write, context: context)
            case .writeNote: try await applyWriteNote(write, context: context)
            case .addTopic: try applyAddTopic(write, context: context)
            case .logReview: try applyLogReview(write, context: context)
            case .addCourse: try applyAddCourse(write, context: context)
            case .updateCourse: try applyUpdateCourse(write, context: context)
            case .addResourceLink: try applyAddResourceLink(write, context: context)
            case .gitCommit: try await applyGitCommit(write, context: context)
            case .calendarSync: try await applyCalendarSync(write, context: context)
            case .gitPush: try await applyGitPush(write, context: context)
            }
        } catch let error as ExecutionError {
            throw error
        } catch let error as CoachToolError {
            throw ExecutionError.validationFailed(error.errorDescription ?? "Invalid pending write.")
        } catch let error as GitError {
            throw ExecutionError.underlying(error.userMessage)
        } catch {
            throw ExecutionError.underlying(error.localizedDescription)
        }
        write.status = .approved
    }

    // MARK: - Deadlines

    @MainActor
    private static func applyAddDeadline(_ write: PendingWrite, context: CoachToolContext) throws {
        let payload = try CoachToolCoding.decode(ProposeAddDeadlineTool.Payload.self, from: write.payloadJSON)
        _ = try CoachToolValidation.existingCourse(code: payload.courseCode, modelContext: context.modelContext)

        let deadline = Deadline(courseCode: payload.courseCode, title: payload.title, dueDate: payload.dueDate)
        context.modelContext.insert(deadline)
        try context.modelContext.save()
        context.changePublisher?.record(.deadlineChanged(courseCode: payload.courseCode))
    }

    @MainActor
    private static func applyUpdateDeadline(_ write: PendingWrite, context: CoachToolContext) throws {
        let payload = try CoachToolCoding.decode(ProposeUpdateDeadlineTool.Payload.self, from: write.payloadJSON)
        let all = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        guard let deadline = all.first(where: { $0.id == payload.id }) else {
            throw ExecutionError.notFound("Deadline \(payload.id)")
        }
        if let courseCode = payload.courseCode {
            _ = try CoachToolValidation.existingCourse(code: courseCode, modelContext: context.modelContext)
            deadline.courseCode = courseCode
        }
        if let title = payload.title {
            deadline.title = title
        }
        if let dueDate = payload.dueDate {
            deadline.dueDate = dueDate
        }
        try context.modelContext.save()
        context.changePublisher?.record(.deadlineChanged(courseCode: deadline.courseCode))
    }

    @MainActor
    private static func applyCompleteDeadline(_ write: PendingWrite, context: CoachToolContext) async throws {
        let payload = try CoachToolCoding.decode(ProposeCompleteDeadlineTool.Payload.self, from: write.payloadJSON)
        let all = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        guard let deadline = all.first(where: { $0.id == payload.id }) else {
            throw ExecutionError.notFound("Deadline \(payload.id)")
        }
        deadline.isComplete = true
        deadline.completedDate = payload.completedDate ?? .now
        try context.modelContext.save()
        context.changePublisher?.record(.deadlineChanged(courseCode: deadline.courseCode))

        // Best-effort calendar sync, mirroring DeadlinesView.syncAfterSave — never blocks
        // or fails the completion itself; a missing manager just skips it.
        guard let calendarSyncManager = context.calendarSyncManager else { return }
        let snapshot = DeadlineSnapshot(deadline)
        let outcome = await DeadlineCalendarSync.apply(action: .save, to: snapshot, using: calendarSyncManager)
        switch outcome {
        case let .created(identifier):
            deadline.eventIdentifier = identifier
            try? context.modelContext.save()
        case .updated, .skipped, .deleted:
            break
        case let .failed(reason):
            calendarSyncManager.recordSyncFailure(reason)
        }
    }

    // MARK: - Notes

    @MainActor
    private static func applyWriteNote(_ write: PendingWrite, context: CoachToolContext) async throws {
        let payload = try CoachToolCoding.decode(ProposeWriteNoteTool.Payload.self, from: write.payloadJSON)
        _ = try CoachToolValidation.existingCourse(code: payload.courseCode, modelContext: context.modelContext)
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw ExecutionError.vaultNotConfigured
        }

        do {
            try NoteWriterService.write(content: payload.content, vaultURL: vaultURL, courseCode: payload.courseCode, name: payload.name)
        } catch {
            throw ExecutionError.underlying(error.localizedDescription)
        }
        context.changePublisher?.record(.fileDropped(courseCode: payload.courseCode))

        // Reindex synchronously rather than waiting on the FSEvents debounce, so the
        // just-written note is searchable/backlink-able immediately (see file header).
        if let notesIndex = context.notesIndex {
            await notesIndex.reconcileCourse(courseFolder: payload.courseCode)
        }
    }

    // MARK: - Review topics

    @MainActor
    private static func applyAddTopic(_ write: PendingWrite, context: CoachToolContext) throws {
        let payload = try CoachToolCoding.decode(ProposeAddTopicTool.Payload.self, from: write.payloadJSON)
        _ = try CoachToolValidation.existingCourse(code: payload.courseCode, modelContext: context.modelContext)

        let seed = SM2State.seed(nextReviewDate: payload.nextReviewDate)
        let topic = Topic(
            courseCode: payload.courseCode,
            title: payload.title,
            notePath: payload.notePath,
            nextReviewDate: seed.nextReviewDate,
            interval: seed.interval,
            easeFactor: seed.easeFactor,
            reviewCount: seed.reviewCount
        )
        context.modelContext.insert(topic)
        try context.modelContext.save()
        context.changePublisher?.record(.topicChanged(courseCode: payload.courseCode))
    }

    @MainActor
    private static func applyLogReview(_ write: PendingWrite, context: CoachToolContext) throws {
        let payload = try CoachToolCoding.decode(ProposeLogReviewTool.Payload.self, from: write.payloadJSON)
        guard let grade = SM2Grade(rawValue: payload.grade) else {
            throw ExecutionError.validationFailed("Unknown review grade \"\(payload.grade)\".")
        }
        let topics = try context.modelContext.fetch(FetchDescriptor<Topic>())
        guard let topic = topics.first(where: { $0.id == payload.topicID }) else {
            throw ExecutionError.notFound("Review topic \(payload.topicID)")
        }

        let reviewedOn = payload.reviewedOn ?? .now
        let priorState = SM2State(
            interval: topic.interval,
            easeFactor: topic.easeFactor,
            reviewCount: topic.reviewCount,
            nextReviewDate: topic.nextReviewDate
        )
        let newState = SM2Scheduler.schedule(grade: grade, state: priorState, reviewedOn: reviewedOn)
        topic.interval = newState.interval
        topic.easeFactor = newState.easeFactor
        topic.reviewCount = newState.reviewCount
        topic.nextReviewDate = newState.nextReviewDate
        try context.modelContext.save()

        ReviewEventLog.append(
            ReviewEventSnapshot(courseCode: topic.courseCode, grade: grade, reviewedOn: reviewedOn, topicID: topic.id),
            vaultURL: context.vaultManager?.currentVaultURL
        )
        context.changePublisher?.record(.topicChanged(courseCode: topic.courseCode))
    }

    // MARK: - Courses

    @MainActor
    private static func applyAddCourse(_ write: PendingWrite, context: CoachToolContext) throws {
        let payload = try CoachToolCoding.decode(ProposeAddCourseTool.Payload.self, from: write.payloadJSON)
        let existingCourses = try context.modelContext.fetch(FetchDescriptor<Course>())
        if let error = CourseCodeValidator.validate(code: payload.code, excludingCourseID: nil, existingCourses: existingCourses) {
            throw ExecutionError.validationFailed(error.errorDescription ?? "Invalid course code.")
        }

        let course = Course(
            code: payload.code,
            name: payload.name,
            defaultInstructor: payload.defaultInstructor,
            colorHex: payload.colorHex
        )
        context.modelContext.insert(course)
        try context.modelContext.save()
        context.changePublisher?.record(.courseAdded(code: payload.code))
    }

    @MainActor
    private static func applyUpdateCourse(_ write: PendingWrite, context: CoachToolContext) throws {
        let payload = try CoachToolCoding.decode(ProposeUpdateCourseTool.Payload.self, from: write.payloadJSON)
        let existingCourses = try context.modelContext.fetch(FetchDescriptor<Course>())
        guard let course = existingCourses.first(where: { $0.id == payload.id }) else {
            throw ExecutionError.notFound("Course \(payload.id)")
        }

        if let code = payload.code {
            if let error = CourseCodeValidator.validate(code: code, excludingCourseID: payload.id, existingCourses: existingCourses) {
                throw ExecutionError.validationFailed(error.errorDescription ?? "Invalid course code.")
            }
            course.code = code
        }
        if let name = payload.name {
            course.name = name
        }
        if let instructor = payload.defaultInstructor {
            course.defaultInstructor = instructor
        }
        if let colorHex = payload.colorHex {
            course.colorHex = colorHex
        }
        try context.modelContext.save()
        context.changePublisher?.record(.courseEdited(code: course.code))
    }

    // MARK: - Resources

    @MainActor
    private static func applyAddResourceLink(_ write: PendingWrite, context: CoachToolContext) throws {
        let payload = try CoachToolCoding.decode(ProposeAddResourceLinkTool.Payload.self, from: write.payloadJSON)
        _ = try CoachToolValidation.existingCourse(code: payload.courseCode, modelContext: context.modelContext)
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw ExecutionError.vaultNotConfigured
        }

        do {
            switch payload.kind {
            case "url":
                guard let urlString = payload.url, let url = URL(string: urlString) else {
                    throw ExecutionError.validationFailed("The drafted resource link is missing a valid url.")
                }
                try ResourceShelfService.writeLinkIntoShelf(
                    url: url,
                    displayName: payload.displayName ?? "",
                    vaultURL: vaultURL,
                    courseCode: payload.courseCode
                )
            case "file":
                guard let sourcePath = payload.sourcePath else {
                    throw ExecutionError.validationFailed("The drafted resource is missing a sourcePath.")
                }
                let sourceURL = vaultURL.appendingPathComponent(sourcePath)
                guard ResourceShelfService.vaultRelativePath(for: sourceURL, vaultURL: vaultURL) != nil else {
                    throw ExecutionError.validationFailed("\"\(sourcePath)\" is outside the vault.")
                }
                try ResourceShelfService.copyIntoShelf(sourceURL: sourceURL, vaultURL: vaultURL, courseCode: payload.courseCode)
            default:
                throw ExecutionError.validationFailed("Unknown resource kind \"\(payload.kind)\".")
            }
        } catch let error as ExecutionError {
            throw error
        } catch {
            throw ExecutionError.underlying(error.localizedDescription)
        }

        ResourceShelfService.reconcile(courseCode: payload.courseCode, vaultURL: vaultURL, modelContext: context.modelContext)
        context.changePublisher?.record(.fileDropped(courseCode: payload.courseCode))
    }

    // MARK: - Git

    @MainActor
    private static func applyGitCommit(_ write: PendingWrite, context: CoachToolContext) async throws {
        let payload = try CoachToolCoding.decode(ProposeGitCommitTool.Payload.self, from: write.payloadJSON)
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw ExecutionError.vaultNotConfigured
        }

        let committer = GitVaultCommitter(git: context.gitService)
        let snapshot = VaultSnapshotBuilder.snapshot(from: context.modelContext)
        let result = await committer.commit(snapshot: snapshot, message: payload.message, vaultURL: vaultURL)
        switch result {
        case .committed, .nothingToCommit:
            break
        case .skippedNoVault:
            throw ExecutionError.vaultNotConfigured
        case let .failed(message):
            throw ExecutionError.underlying(message)
        }
    }

    @MainActor
    private static func applyGitPush(_: PendingWrite, context: CoachToolContext) async throws {
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw ExecutionError.vaultNotConfigured
        }
        try await context.gitService.push(at: vaultURL)
    }

    // MARK: - Calendar

    @MainActor
    private static func applyCalendarSync(_ write: PendingWrite, context: CoachToolContext) async throws {
        let payload = try CoachToolCoding.decode(ProposeCalendarSyncTool.Payload.self, from: write.payloadJSON)
        guard let calendarSyncManager = context.calendarSyncManager else {
            throw ExecutionError.dependencyUnavailable("Calendar sync")
        }
        let deadlines = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        guard let deadline = deadlines.first(where: { $0.id == payload.deadlineID }) else {
            throw ExecutionError.notFound("Deadline \(payload.deadlineID)")
        }

        let snapshot = DeadlineSnapshot(deadline)
        let outcome = await DeadlineCalendarSync.apply(action: .save, to: snapshot, using: calendarSyncManager)
        switch outcome {
        case let .created(identifier):
            deadline.eventIdentifier = identifier
            try context.modelContext.save()
        case .updated, .skipped:
            break
        case .deleted:
            break // Never returned for a `.save` action; exhaustiveness only.
        case let .failed(reason):
            calendarSyncManager.recordSyncFailure(reason)
            throw ExecutionError.underlying(reason)
        }
    }
}
