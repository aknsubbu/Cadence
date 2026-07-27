//
//  ReviewTools.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `get_review_queue` (read-only)
//  plus the two review write tools: `propose_add_topic` and `propose_log_review`. Both
//  writes lean on the same pure SM-2 math the Review tab UI uses
//  (`SM2Scheduler`/`SM2State`), so a Coach-driven grade behaves identically to a
//  manual one.
//

import Foundation
import SwiftData

// MARK: - get_review_queue

// `nonisolated`: see SearchNotesTool.swift's note — keeps each nested `Args`/`Payload`
// struct in this file from inheriting inferred MainActor isolation from the `CoachTool`
// conformance (which would crash at runtime when encoded/decoded off the main actor).
nonisolated struct GetReviewQueueTool: CoachTool {
    let name = "get_review_queue"

    struct Args: Codable {
        var courseCode: String?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Lists topics due for spaced-repetition review (optionally filtered to one course), most-overdue first, flagging dangling topics whose note has left the index.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "courseCode": { "type": "string", "description": "Restrict to this course code. Omit for all courses." }
              }
            }
            """#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult {
        let args = (try? JSONDecoder().decode(Args.self, from: Data(argumentsJSON.utf8))) ?? Args(courseCode: nil)
        let allTopics = try context.modelContext.fetch(FetchDescriptor<Topic>())
        let filtered = args.courseCode.map { code in allTopics.filter { $0.courseCode == code } } ?? allTopics
        let snapshots = filtered.map(ReviewTopicSnapshot.init)
        let due = ReviewQueueLogic.dueTopics(snapshots, now: .now)
        guard !due.isEmpty else {
            return .observation("Nothing due for review right now.")
        }

        let knownNotePaths = try Set(context.modelContext.fetch(FetchDescriptor<NoteIndex>()).map(\.filePath))
        let lines = due.map { topic -> String in
            let dangling = ReviewQueueLogic.isDangling(topic, knownNotePaths: knownNotePaths) ? " [dangling: note not found]" : ""
            let dueDate = topic.nextReviewDate.formatted(date: .abbreviated, time: .omitted)
            return "• [\(topic.courseCode)] \(topic.title) — due \(dueDate)\(dangling)"
        }
        return .observation(lines.joined(separator: "\n"))
    }
}

// MARK: - propose_add_topic

nonisolated struct ProposeAddTopicTool: CoachTool {
    let name = "propose_add_topic"

    struct Args: Codable {
        var courseCode: String
        var title: String
        var notePath: String
        var nextReviewDate: String?
    }

    struct Payload: Codable {
        var courseCode: String
        var title: String
        var notePath: String
        var nextReviewDate: Date
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts a new spaced-repetition review topic pointing at an existing note. Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "courseCode": { "type": "string", "description": "An EXISTING course's code — see list_courses." },
                "title": { "type": "string", "description": "The topic's title." },
                "notePath": { "type": "string", "description": "Vault-relative path of the note this topic reviews, e.g. \"FundAlgo/Notes/lecture3.md\"." },
                "nextReviewDate": { "type": "string", "description": "ISO-8601 date for the first review. Omit to make it due today." }
              },
              "required": ["courseCode", "title", "notePath"]
            }
            """#
        )
    }

    var requiresConfirmation: Bool {
        true
    }

    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult {
        guard let data = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(Args.self, from: data)
        else {
            throw CoachToolError.invalidArguments("propose_add_topic needs \"courseCode\", \"title\", and \"notePath\".")
        }
        let title = args.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let notePath = args.notePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !notePath.isEmpty else {
            throw CoachToolError.invalidArguments("Topic title and notePath can't be empty.")
        }
        let course = try CoachToolValidation.existingCourse(code: args.courseCode, modelContext: context.modelContext)

        var nextReviewDate = Calendar.current.startOfDay(for: .now)
        if let raw = args.nextReviewDate {
            guard let parsed = CoachToolDateParsing.parse(raw) else {
                throw CoachToolError.invalidArguments("Couldn't parse next review date \"\(raw)\" — use ISO-8601.")
            }
            nextReviewDate = parsed
        }

        let payload = Payload(courseCode: course.code, title: title, notePath: notePath, nextReviewDate: nextReviewDate)
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(kind: .addTopic, payloadJSON: payloadJSON, summary: "Add review topic: \(title) — \(course.code)"))
    }
}

// MARK: - propose_log_review

nonisolated struct ProposeLogReviewTool: CoachTool {
    let name = "propose_log_review"

    struct Args: Codable {
        var topicID: String
        var grade: String
        var reviewedOn: String?
    }

    struct Payload: Codable {
        var topicID: UUID
        var grade: String
        var reviewedOn: Date?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts logging a spaced-repetition grade for a topic, rescheduling it via SM-2. Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "topicID": { "type": "string", "description": "The topic's id (from get_review_queue)." },
                "grade": { "type": "string", "enum": ["again", "hard", "good", "easy"], "description": "The self-rated recall grade." },
                "reviewedOn": { "type": "string", "description": "ISO-8601 date the review happened. Omit to use now." }
              },
              "required": ["topicID", "grade"]
            }
            """#
        )
    }

    var requiresConfirmation: Bool {
        true
    }

    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult {
        guard let data = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(Args.self, from: data),
              let topicID = UUID(uuidString: args.topicID)
        else {
            throw CoachToolError.invalidArguments("propose_log_review needs a valid \"topicID\".")
        }
        guard let grade = SM2Grade(rawValue: args.grade.lowercased()) else {
            throw CoachToolError.invalidArguments("\"grade\" must be one of again/hard/good/easy.")
        }
        let topics = try context.modelContext.fetch(FetchDescriptor<Topic>())
        guard let topic = topics.first(where: { $0.id == topicID }) else {
            throw CoachToolError.notFound("A review topic with id \(args.topicID)")
        }

        var reviewedOn: Date?
        if let raw = args.reviewedOn {
            guard let parsed = CoachToolDateParsing.parse(raw) else {
                throw CoachToolError.invalidArguments("Couldn't parse reviewedOn \"\(raw)\" — use ISO-8601.")
            }
            reviewedOn = parsed
        }

        let payload = Payload(topicID: topicID, grade: grade.rawValue, reviewedOn: reviewedOn)
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(kind: .logReview, payloadJSON: payloadJSON, summary: "Log review: \(topic.title) — \(grade.rawValue)"))
    }
}
