//
//  ChatDirectiveResolver.swift
//  Cadence
//
//  Turns parsed `/` directives (see ChatSlashCommand) into the prose block pinned onto one
//  chat turn (docs/roadmap.md G4).
//
//  WHY THIS ISN'T A TOOL. The Coach already has `read_note` and `list_deadlines`, and the
//  model could in principle fetch all of this itself. The point of a directive is that the
//  user has ALREADY decided what's relevant — resolving it up front means the material is
//  in the first prompt, so the model doesn't spend a tool round-trip rediscovering it, and
//  can't decide to search for something else instead.
//
//  A FAILED DIRECTIVE IS REPORTED, NOT DROPPED. If a path doesn't resolve or a course code
//  is unknown, the block says so. The alternative — silently omitting it — produces an
//  answer that reads as if the model had considered the attachment when it never saw it.
//

import Foundation
import SwiftData

@MainActor
enum ChatDirectiveResolver {
    /// Longest attached body included per directive. A whole PDF-sized note pinned into
    /// every turn of a conversation would crowd out the retrieved context and the history
    /// alike; truncation is announced in the text so the model knows it isn't seeing all
    /// of it.
    private static let bodyLimit = 12000

    /// Resolves every directive into one block, in the order the user wrote them.
    /// Returns an empty string when there are no directives.
    static func resolve(
        _ directives: [ChatSlashCommand.Directive],
        modelContext: ModelContext,
        vaultURL: URL?
    ) async -> String {
        guard !directives.isEmpty else { return "" }

        var blocks: [String] = []
        for directive in directives {
            switch directive.kind {
            case .note:
                blocks.append(await noteBlock(path: directive.argument, vaultURL: vaultURL))
            case .resource:
                blocks.append(await resourceBlock(path: directive.argument, vaultURL: vaultURL))
            case .course:
                blocks.append(courseBlock(code: directive.argument, modelContext: modelContext))
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    // MARK: - Note

    private static func noteBlock(path: String, vaultURL: URL?) async -> String {
        do {
            let body = try await NoteContentLoader.load(relativePath: path, vaultURL: vaultURL)
            return "### Note: \(path)\n\(truncate(body))"
        } catch {
            return "### Note: \(path)\nCouldn't read this note: \(error.localizedDescription)"
        }
    }

    // MARK: - Resource

    /// Resources are arbitrary files, most of them binary (PDFs, slides, images). Text is
    /// included; anything else is described rather than dumped as mojibake, so the model
    /// knows the file exists and what it is without being fed garbage.
    private static func resourceBlock(path: String, vaultURL: URL?) async -> String {
        guard let vaultURL else {
            return "### Resource: \(path)\nNo vault is configured, so this file couldn't be read."
        }
        let url = vaultURL.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "### Resource: \(path)\nThis file isn't in the vault."
        }

        let header = "### Resource: \(path)"
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return """
            \(header)
            This is a \(url.pathExtension.uppercased()) file, which can't be read as text. \
            You can refer to it by name, but you haven't seen its contents.
            """
        }
        return "\(header)\n\(truncate(text))"
    }

    // MARK: - Course

    /// Everything the app knows about one course: meetings, deadlines, review topics,
    /// indexed notes and resources. This is the directive that saves the most round-trips —
    /// "what's left in ML" otherwise takes the model three or four separate tool calls.
    private static func courseBlock(code: String, modelContext: ModelContext) -> String {
        let courses = (try? modelContext.fetch(FetchDescriptor<Course>())) ?? []
        // Case-insensitive: course codes are folder names, and the user types them from
        // memory into a chat box, not into a validated field.
        guard let course = courses.first(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) else {
            let known = courses.map(\.code).sorted().joined(separator: ", ")
            return """
            ### Course: \(code)
            There's no course with that code. \
            \(known.isEmpty ? "No courses are set up yet." : "Known courses: \(known).")
            """
        }

        var lines = ["### Course: \(course.code) — \(course.name)"]
        if !course.defaultInstructor.isEmpty {
            lines.append("Instructor: \(course.defaultInstructor)")
        }

        lines.append(contentsOf: sessionLines(course))
        lines.append(contentsOf: deadlineLines(course.code, modelContext: modelContext))
        lines.append(contentsOf: topicLines(course.code, modelContext: modelContext))
        lines.append(contentsOf: noteLines(course.code, modelContext: modelContext))
        lines.append(contentsOf: resourceLines(course.code, modelContext: modelContext))
        return lines.joined(separator: "\n")
    }

    private static func sessionLines(_ course: Course) -> [String] {
        guard !course.sessions.isEmpty else { return ["", "Meetings: none recorded."] }
        let sorted = course.sessions.sorted {
            ($0.weekday.rawValue, $0.startMinutes) < ($1.weekday.rawValue, $1.startMinutes)
        }
        return ["", "Meetings:"] + sorted.map { session in
            let room = session.location.isEmpty ? "" : " in \(session.location)"
            return "- \(session.weekday.displayName) \(time(session.startMinutes))–\(time(session.endMinutes)), "
                + "\(session.sessionType.rawValue)\(room)"
        }
    }

    private static func deadlineLines(_ code: String, modelContext: ModelContext) -> [String] {
        let all = (try? modelContext.fetch(FetchDescriptor<Deadline>(sortBy: [SortDescriptor(\.dueDate)]))) ?? []
        let mine = all.filter { $0.courseCode == code }
        guard !mine.isEmpty else { return ["", "Deadlines: none recorded."] }
        return ["", "Deadlines:"] + mine.map { deadline in
            let status = deadline.isComplete ? "done" : "outstanding"
            return "- \(deadline.title) — due \(date(deadline.dueDate)) (\(status))"
        }
    }

    private static func topicLines(_ code: String, modelContext: ModelContext) -> [String] {
        let all = (try? modelContext.fetch(FetchDescriptor<Topic>(sortBy: [SortDescriptor(\.nextReviewDate)]))) ?? []
        let mine = all.filter { $0.courseCode == code }
        guard !mine.isEmpty else { return ["", "Review topics: none recorded."] }
        return ["", "Review topics:"] + mine.map { topic in
            "- \(topic.title.isEmpty ? topic.notePath : topic.title) — next review \(date(topic.nextReviewDate))"
        }
    }

    /// Note TITLES and paths only, not bodies. Pinning every note in a course would blow
    /// past any context window; the model can `read_note` the one it wants.
    private static func noteLines(_ code: String, modelContext: ModelContext) -> [String] {
        let all = (try? modelContext.fetch(FetchDescriptor<NoteIndex>(sortBy: [SortDescriptor(\.title)]))) ?? []
        let mine = all.filter { $0.courseCode == code }
        guard !mine.isEmpty else { return ["", "Notes: none indexed."] }
        return ["", "Notes (use read_note for any of these):"] + mine.map { "- \($0.title) — \($0.filePath)" }
    }

    private static func resourceLines(_ code: String, modelContext: ModelContext) -> [String] {
        let all = (try? modelContext.fetch(FetchDescriptor<ResourceItem>(sortBy: [SortDescriptor(\.fileName)]))) ?? []
        let mine = all.filter { $0.courseCode == code }
        guard !mine.isEmpty else { return ["", "Resources: none."] }
        return ["", "Resources:"] + mine.map { "- \($0.fileName) — \($0.filePath)" }
    }

    // MARK: - Formatting

    private static func truncate(_ body: String) -> String {
        guard body.count > bodyLimit else { return body }
        return body.prefix(bodyLimit) + "\n\n[Truncated — this file is longer than what's shown.]"
    }

    private static func time(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    private static func date(_ value: Date) -> String {
        value.formatted(.dateTime.year().month(.abbreviated).day())
    }
}
