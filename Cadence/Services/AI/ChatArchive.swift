//
//  ChatArchive.swift
//  Cadence
//
//  Persisted chat conversations (docs/roadmap.md G3). One conversation is one markdown
//  file under `<vault>/Cadence/Chats/`, readable and editable in Obsidian like anything
//  else in the vault.
//
//  NOT VERSIONED, though. A `.gitignore` is written into the folder (see
//  `gitignoreContents`): transcripts are working scratch rather than course material, and
//  auto-push is wired up, so tracking them would send every conversation to a remote as a
//  side effect of asking a question. Deleting that file opts back in.
//
//  THE DIRECTORY IS THE LIST. There is deliberately no SwiftData model mirroring these
//  files. An index would be a second copy to keep in sync and to invalidate, which is the
//  exact problem "plain files are the source of truth" exists to avoid — and conversations
//  are few and small enough that listing a directory is not a performance concern. It also
//  sidesteps the CloudKit-group question entirely.
//
//  WHAT IS PERSISTED: role, content, the synthetic-narration flag, and timestamps.
//  Activity chips and citation chips are NOT. They adorn a live turn, and round-tripping
//  them would mean either lossy re-rendering or an encoded blob inside a file whose whole
//  purpose is being human-readable. A reopened conversation shows the words.
//
//  TURN DELIMITER. Turns are separated by an HTML comment rather than a markdown heading
//  (`## User`) because an assistant answer can legitimately contain a heading, which would
//  split one turn into two on the next read. The comment is invisible in rendered
//  markdown, and content containing the delimiter literally is escaped on write and
//  unescaped on read, so a conversation *about* this file format still round-trips.
//

import Foundation
import Yams

nonisolated enum ChatArchive {
    /// Vault-relative folder holding every conversation. Its own subdirectory so
    /// transcripts sit apart from course notes rather than mixed among them.
    static let folderName = "Cadence/Chats"

    /// Line prefix marking the start of a turn. Matched at line start only.
    private static let delimiterPrefix = "<!--cadence:turn"
    /// What `delimiterPrefix` becomes inside turn content, so content can never be
    /// mistaken for structure. A zero-width space: invisible when read, distinct when
    /// parsed.
    private static let escapedPrefix = "<!--\u{200B}cadence:turn"

    // MARK: - Types

    /// One persisted conversation.
    struct Conversation: Equatable, Identifiable, Sendable {
        var id: UUID
        var title: String
        var created: Date
        var updated: Date
        var turns: [Turn]

        init(id: UUID = UUID(), title: String, created: Date = .now, updated: Date = .now, turns: [Turn] = []) {
            self.id = id
            self.title = title
            self.created = created
            self.updated = updated
            self.turns = turns
        }
    }

    struct Turn: Equatable, Sendable {
        var role: ChatMessage.Role
        var content: String
        /// App narration rather than model output — see `ChatSessionModel.ChatTurn`.
        var isSynthetic: Bool

        init(role: ChatMessage.Role, content: String, isSynthetic: Bool = false) {
            self.role = role
            self.content = content
            self.isSynthetic = isSynthetic
        }
    }

    enum ArchiveError: LocalizedError, Equatable {
        case vaultNotConfigured
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .vaultNotConfigured: "No vault is configured, so conversations can't be saved."
            case let .unreadable(name): "Couldn't read the conversation \"\(name)\"."
            }
        }
    }

    // MARK: - Encoding

    /// Renders a conversation as the markdown that gets written to disk.
    static func encode(_ conversation: Conversation) throws -> String {
        let formatter = ISO8601DateFormatter()
        let frontmatter: [String: Any] = [
            "id": conversation.id.uuidString,
            "title": conversation.title,
            "created": formatter.string(from: conversation.created),
            "updated": formatter.string(from: conversation.updated),
        ]
        // Sorted keys so an unchanged conversation re-serializes byte-identically and
        // doesn't produce a spurious git diff on every save pass.
        let yaml = try Yams.dump(object: frontmatter, sortKeys: true)

        var body = ""
        for turn in conversation.turns {
            body += "\n\(delimiter(for: turn))\n\n\(escape(turn.content))\n"
        }
        return "---\n\(yaml)---\n\(body)"
    }

    private static func delimiter(for turn: Turn) -> String {
        var attributes = #"role="\#(turn.role.rawValue)""#
        if turn.isSynthetic {
            attributes += #" synthetic="true""#
        }
        return "\(delimiterPrefix) \(attributes)-->"
    }

    // MARK: - Decoding

    /// Parses a conversation file. `fallbackID`/`fallbackTitle` cover a file whose
    /// frontmatter is missing or hand-edited into an unusable state — a user editing their
    /// own vault in Obsidian should degrade to a readable conversation, never to a hard
    /// error that hides the file from the list.
    static func decode(_ text: String, fallbackID: UUID = UUID(), fallbackTitle: String = "Conversation") throws -> Conversation {
        let (frontmatter, body) = splitFrontmatter(text)
        let parsed = (try? Yams.load(yaml: frontmatter)) as? [String: Any] ?? [:]
        let formatter = ISO8601DateFormatter()

        let id = (parsed["id"] as? String).flatMap(UUID.init(uuidString:)) ?? fallbackID
        let title = (parsed["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        let created = (parsed["created"] as? String).flatMap(formatter.date(from:)) ?? .now
        let updated = (parsed["updated"] as? String).flatMap(formatter.date(from:)) ?? created

        return Conversation(id: id, title: title, created: created, updated: updated, turns: decodeTurns(body))
    }

    private static func decodeTurns(_ body: String) -> [Turn] {
        var turns: [Turn] = []
        var currentRole: ChatMessage.Role?
        var currentSynthetic = false
        var buffer: [String] = []

        func flush() {
            guard let role = currentRole else { return }
            let content = unescape(buffer.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
            turns.append(Turn(role: role, content: content, isSynthetic: currentSynthetic))
            buffer = []
        }

        for line in body.components(separatedBy: .newlines) {
            guard line.hasPrefix(delimiterPrefix) else {
                if currentRole != nil {
                    buffer.append(line)
                }
                continue
            }
            flush()
            currentRole = role(inDelimiter: line)
            currentSynthetic = line.contains(#"synthetic="true""#)
        }
        flush()

        // A delimiter naming a role we don't know is skipped rather than guessed at; the
        // turns around it still load.
        return turns
    }

    private static func role(inDelimiter line: String) -> ChatMessage.Role? {
        guard let range = line.range(of: #"role=""#),
              let end = line[range.upperBound...].firstIndex(of: "\"")
        else { return nil }
        return ChatMessage.Role(rawValue: String(line[range.upperBound ..< end]))
    }

    /// Splits `---`-delimited YAML frontmatter off the top. Returns empty frontmatter for a
    /// file that has none.
    private static func splitFrontmatter(_ text: String) -> (frontmatter: String, body: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else { return ("", normalized) }
        let afterOpener = normalized.dropFirst(4)
        guard let closer = afterOpener.range(of: "\n---") else { return ("", normalized) }
        let frontmatter = String(afterOpener[..<closer.lowerBound])
        let body = String(afterOpener[closer.upperBound...])
        return (frontmatter, body)
    }

    private static func escape(_ content: String) -> String {
        content.replacingOccurrences(of: delimiterPrefix, with: escapedPrefix)
    }

    private static func unescape(_ content: String) -> String {
        content.replacingOccurrences(of: escapedPrefix, with: delimiterPrefix)
    }

    // MARK: - Titles and filenames

    /// A conversation's title, derived from its first user turn. Conversations are named
    /// automatically rather than prompting for a name up front — the user came to ask a
    /// question, not to file it.
    static func derivedTitle(fromFirstMessage message: String) -> String {
        let flattened = message
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !flattened.isEmpty else { return "New conversation" }
        guard flattened.count > 60 else { return flattened }
        return flattened.prefix(60).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    /// Filename for a conversation: a readable slug plus a short id suffix, so two
    /// conversations opening with the same question don't collide and a rename can't
    /// orphan the file.
    static func fileName(for conversation: Conversation) -> String {
        let slug = slugify(conversation.title)
        let suffix = conversation.id.uuidString.prefix(8).lowercased()
        return "\(slug.isEmpty ? "conversation" : slug)-\(suffix).md"
    }

    static func slugify(_ title: String) -> String {
        let allowed = title.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        // Collapse runs of separators so "what is back-prop?" doesn't become
        // "what-is-back-prop--".
        let collapsed = String(allowed)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return String(collapsed.prefix(48))
    }

    // MARK: - Disk

    static func folderURL(vaultURL: URL) -> URL {
        folderName.split(separator: "/").reduce(vaultURL) { $0.appendingPathComponent(String($1), isDirectory: true) }
    }

    /// Every conversation on disk, newest first. A file that fails to parse is SKIPPED
    /// rather than failing the whole listing — one hand-mangled file must not make the
    /// rest of the history unreachable.
    static func list(vaultURL: URL) -> [Conversation] {
        let folder = folderURL(vaultURL: vaultURL)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        return contents
            .filter { $0.pathExtension.lowercased() == "md" }
            .compactMap { url in
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                return try? decode(text, fallbackTitle: url.deletingPathExtension().lastPathComponent)
            }
            // A markdown file in this folder that isn't a conversation — something the user
            // dropped in, or a half-written file — decodes to zero turns. Listing it would
            // put a clickable empty row in the history popover named after the filename.
            .filter { !$0.turns.isEmpty }
            .sorted { $0.updated > $1.updated }
    }

    /// Contents of the `.gitignore` written alongside the conversations.
    ///
    /// Chat transcripts are kept OUT of the vault's git history: they are working scratch
    /// rather than course material, and auto-push is wired up, so tracking them would send
    /// every conversation to a remote as a side effect of asking a question.
    ///
    /// A nested `.gitignore` inside the folder Cadence owns, rather than a line appended to
    /// the vault's root `.gitignore`. The root file belongs to the user — appending to it
    /// risks duplicating entries on every launch, and reordering or clobbering rules they
    /// wrote themselves. This file is entirely ours, so writing it is idempotent and can
    /// never damage anything.
    ///
    /// `!.gitignore` keeps the ignore file itself tracked, so the rule travels with a clone
    /// rather than silently not applying on a second Mac.
    static let gitignoreContents = """
    # Cadence chat transcripts — working scratch, deliberately not versioned.
    # Delete this file if you'd rather keep conversations in your vault's history.
    *
    !.gitignore
    """

    /// Writes a conversation, creating the folder if needed. Returns its vault-relative
    /// path so the caller can report the change to the version-control layer.
    @discardableResult
    static func save(_ conversation: Conversation, vaultURL: URL) throws -> String {
        let folder = folderURL(vaultURL: vaultURL)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        writeGitignoreIfAbsent(in: folder)

        // A rename changes the slug, so any file already holding this id is removed first —
        // otherwise the old name lingers and the conversation appears twice in the list.
        removeFiles(forID: conversation.id, in: folder, keeping: fileName(for: conversation))

        let name = fileName(for: conversation)
        let url = folder.appendingPathComponent(name)
        try encode(conversation).write(to: url, atomically: true, encoding: .utf8)
        return "\(folderName)/\(name)"
    }

    static func delete(_ conversation: Conversation, vaultURL: URL) {
        removeFiles(forID: conversation.id, in: folderURL(vaultURL: vaultURL), keeping: nil)
    }

    /// Writes the ignore file only when it isn't already there.
    ///
    /// IF-ABSENT, not always: the comment in `gitignoreContents` invites the user to delete
    /// the file if they *do* want conversations versioned. Rewriting it on every save would
    /// undo that choice on the next message. Failure is ignored — an unwritable ignore file
    /// must not block saving the conversation itself.
    private static func writeGitignoreIfAbsent(in folder: URL) {
        let url = folder.appendingPathComponent(".gitignore")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? gitignoreContents.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Removes every file whose frontmatter carries `id`, except `keeping`. Matching on the
    /// id inside the file rather than on the name means a file the user renamed in Finder
    /// is still recognized as the same conversation.
    private static func removeFiles(forID id: UUID, in folder: URL, keeping: String?) {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        for url in contents where url.pathExtension.lowercased() == "md" {
            if let keeping, url.lastPathComponent == keeping {
                continue
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let existing = try? decode(text), existing.id == id
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
