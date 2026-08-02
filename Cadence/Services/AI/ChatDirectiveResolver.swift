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

    /// Ceiling across ALL directives in one turn, not just one. `/note`/`/resource` are
    /// each independently capped at `bodyLimit`, but the composer's attach picker allows
    /// selecting several files in one click — three attached PDFs would otherwise stack to
    /// ~36k characters of pinned context on top of `vaultContext`, retrieved RAG chunks,
    /// and the full conversation history, all in the FIRST prompt. Fine against a
    /// generous cloud context window; a hard failure against a local oMLX server, which
    /// isn't guaranteed to have room for that. Three attachments' worth is a reasonable
    /// multi-file turn; more than that gets a visible "omitted" note rather than a request
    /// that silently fails or gets rejected by the provider.
    private static let totalBodyLimit = bodyLimit * 3

    /// Resolves every directive into one block, in the order the user wrote them, until the
    /// aggregate budget (`totalBodyLimit`) runs out. Returns an empty string when there are
    /// no directives.
    static func resolve(
        _ directives: [ChatSlashCommand.Directive],
        modelContext: ModelContext,
        vaultURL: URL?
    ) async -> String {
        guard !directives.isEmpty else { return "" }

        var blocks: [String] = []
        var runningTotal = 0
        var omittedCount = 0
        for directive in directives {
            guard runningTotal < totalBodyLimit else {
                omittedCount += 1
                continue
            }
            let block: String
            switch directive.kind {
            case .note:
                block = await noteBlock(path: directive.argument, vaultURL: vaultURL)
            case .resource:
                block = await resourceBlock(path: directive.argument, vaultURL: vaultURL)
            case .course:
                block = courseBlock(code: directive.argument, modelContext: modelContext)
            }
            blocks.append(block)
            runningTotal += block.count
        }
        if omittedCount > 0 {
            let plural = omittedCount == 1 ? "" : "s"
            blocks.append("### \(omittedCount) more attachment\(plural) omitted — this turn's attachment budget was already spent.")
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

    /// Resources are arbitrary files. `FileContentExtractor` (shared with the syllabus
    /// deadline-extraction tool) reads `.md`/`.txt` directly and `.pdf` via PDFKit; any
    /// other type — or a path that fails to resolve at all — comes back as a clear error
    /// rather than mojibake, so the model knows the file exists and what it is without
    /// being fed garbage. `FileContentExtractor` already truncates with its own visible
    /// marker at its own cap, so no separate `truncate()` call is needed here (unlike
    /// `noteBlock`, which still uses this file's own `bodyLimit`/`truncate`).
    private static func resourceBlock(path: String, vaultURL: URL?) async -> String {
        let header = "### Resource: \(path)"
        do {
            let text = try await FileContentExtractor.extract(vaultRelativePath: path, vaultURL: vaultURL)
            return "\(header)\n\(text)"
        } catch {
            return "\(header)\n\(error.localizedDescription)"
        }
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
