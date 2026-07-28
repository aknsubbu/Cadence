//
//  ChatArchiveTests.swift
//  CadenceTests
//
//  Persisted chat conversations (docs/roadmap.md G3). These files are plain markdown in
//  the user's vault, which means the user — or Obsidian, or Finder — can edit them by
//  hand. So the interesting cases here are not the happy round-trip but the mangled ones:
//  missing frontmatter, an unparseable date, a turn whose body contains something that
//  looks like the turn delimiter, a file with no frontmatter at all. Every one of those
//  must degrade to a readable conversation rather than losing the file from the list.
//

@testable import Cadence
import Foundation
import Testing

struct ChatArchiveTests {
    private func conversation(
        title: String = "What is backprop",
        turns: [ChatArchive.Turn] = [
            .init(role: .user, content: "what is backprop?"),
            .init(role: .assistant, content: "Backprop is the chain rule, applied backwards."),
        ]
    ) -> ChatArchive.Conversation {
        ChatArchive.Conversation(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555") ?? UUID(),
            title: title,
            created: Date(timeIntervalSince1970: 1_700_000_000),
            updated: Date(timeIntervalSince1970: 1_700_000_500),
            turns: turns
        )
    }

    // MARK: - Round trip

    @Test func roundTripsEveryPersistedField() throws {
        let original = conversation(turns: [
            .init(role: .user, content: "add a deadline"),
            .init(role: .assistant, content: "I've prepared a change for your review.", isSynthetic: true),
            .init(role: .assistant, content: "Added it."),
        ])

        let decoded = try ChatArchive.decode(ChatArchive.encode(original))

        #expect(decoded.id == original.id)
        #expect(decoded.title == original.title)
        #expect(decoded.created == original.created)
        #expect(decoded.updated == original.updated)
        #expect(decoded.turns == original.turns)
    }

    @Test func encodingIsStableSoAnUnchangedConversationMakesNoGitDiff() throws {
        let original = conversation()
        #expect(try ChatArchive.encode(original) == (ChatArchive.encode(original)))
    }

    @Test func markdownHeadingsInAnAnswerDoNotSplitTheTurn() throws {
        // A markdown heading is exactly what an assistant answer is likely to contain,
        // which is why turns are delimited by an HTML comment instead.
        let answer = "## Overview\n\nSome text.\n\n## Details\n\nMore text."
        let original = conversation(turns: [
            .init(role: .user, content: "explain"),
            .init(role: .assistant, content: answer),
        ])

        let decoded = try ChatArchive.decode(ChatArchive.encode(original))

        #expect(decoded.turns.count == 2)
        #expect(decoded.turns[1].content == answer)
    }

    @Test func contentContainingTheDelimiterItselfSurvives() throws {
        // A conversation *about* this file format must not corrupt its own file.
        let answer = "The delimiter looks like <!--cadence:turn role=\"user\"--> in the file."
        let original = conversation(turns: [
            .init(role: .user, content: "how are turns separated?"),
            .init(role: .assistant, content: answer),
        ])

        let decoded = try ChatArchive.decode(ChatArchive.encode(original))

        #expect(decoded.turns.count == 2)
        #expect(decoded.turns[1].content == answer)
    }

    @Test func blankLinesInsideATurnArePreserved() throws {
        let answer = "First paragraph.\n\nSecond paragraph.\n\n- a\n- b"
        let original = conversation(turns: [.init(role: .assistant, content: answer)])

        let decoded = try ChatArchive.decode(ChatArchive.encode(original))

        #expect(decoded.turns.first?.content == answer)
    }

    // MARK: - Hand-mangled files

    @Test func missingFrontmatterFallsBackInsteadOfThrowing() throws {
        let text = "<!--cadence:turn role=\"user\"-->\n\nhello\n"
        let decoded = try ChatArchive.decode(text, fallbackTitle: "some-file")

        #expect(decoded.title == "some-file")
        #expect(decoded.turns.count == 1)
        #expect(decoded.turns[0].content == "hello")
    }

    @Test func unparseableIDAndDatesFallBackWithoutLosingTheTurns() throws {
        let text = """
        ---
        id: not-a-uuid
        title: Kept
        created: yesterday afternoon
        updated: also not a date
        ---

        <!--cadence:turn role="assistant"-->

        still here
        """
        let decoded = try ChatArchive.decode(text)

        #expect(decoded.title == "Kept")
        #expect(decoded.turns.count == 1)
        #expect(decoded.turns[0].content == "still here")
    }

    @Test func anEmptyTitleFallsBackRatherThanRenderingBlank() throws {
        let text = "---\nid: not-a-uuid\ntitle: \"\"\n---\n"
        #expect(try ChatArchive.decode(text, fallbackTitle: "Untitled").title == "Untitled")
    }

    @Test func anUnknownRoleIsSkippedAndItsNeighboursStillLoad() throws {
        let text = """
        ---
        title: Mixed
        ---

        <!--cadence:turn role="user"-->

        first

        <!--cadence:turn role="wizard"-->

        who knows

        <!--cadence:turn role="assistant"-->

        last
        """
        let decoded = try ChatArchive.decode(text)

        #expect(decoded.turns.map(\.role) == [.user, .assistant])
        #expect(decoded.turns.map(\.content) == ["first", "last"])
    }

    @Test func aFileWithNoTurnsDecodesToAnEmptyConversation() throws {
        let decoded = try ChatArchive.decode("---\ntitle: Empty\n---\n")
        #expect(decoded.turns.isEmpty)
        #expect(decoded.title == "Empty")
    }

    // MARK: - Titles and filenames

    @Test func titleComesFromTheFirstMessageFlattenedAndTruncated() {
        #expect(ChatArchive.derivedTitle(fromFirstMessage: "what is backprop?") == "what is backprop?")
        #expect(ChatArchive.derivedTitle(fromFirstMessage: "line one\nline two") == "line one line two")
        #expect(ChatArchive.derivedTitle(fromFirstMessage: "   ") == "New conversation")

        let long = String(repeating: "x", count: 120)
        let title = ChatArchive.derivedTitle(fromFirstMessage: long)
        #expect(title.count == 61) // 60 + ellipsis
    }

    @Test func slugCollapsesPunctuationRunsRatherThanTrailingSeparators() {
        #expect(ChatArchive.slugify("What is back-prop?!") == "what-is-back-prop")
        #expect(ChatArchive.slugify("   ") == "")
    }

    @Test func fileNameCarriesAnIDSuffixSoSameTitledConversationsDoNotCollide() {
        let first = ChatArchive.Conversation(title: "Same question")
        let second = ChatArchive.Conversation(title: "Same question")
        #expect(ChatArchive.fileName(for: first) != ChatArchive.fileName(for: second))
        #expect(ChatArchive.fileName(for: first).hasPrefix("same-question-"))
    }

    @Test func anUntitleableConversationStillGetsAUsableFileName() {
        let name = ChatArchive.fileName(for: ChatArchive.Conversation(title: "???"))
        #expect(name.hasPrefix("conversation-"))
        #expect(name.hasSuffix(".md"))
    }

    // MARK: - Disk

    private func makeVault() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ChatArchiveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func savesUnderItsOwnSubfolderAndListsBack() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let path = try ChatArchive.save(conversation(), vaultURL: vault)
        #expect(path.hasPrefix("Cadence/Chats/"))

        let listed = ChatArchive.list(vaultURL: vault)
        #expect(listed.count == 1)
        #expect(listed[0].title == "What is backprop")
    }

    @Test func listingAnAbsentFolderIsEmptyNotAnError() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        #expect(ChatArchive.list(vaultURL: vault).isEmpty)
    }

    @Test func listIsNewestFirst() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let older = ChatArchive.Conversation(
            title: "Older", updated: Date(timeIntervalSince1970: 1000), turns: [.init(role: .user, content: "a")]
        )
        let newer = ChatArchive.Conversation(
            title: "Newer", updated: Date(timeIntervalSince1970: 2000), turns: [.init(role: .user, content: "b")]
        )
        try ChatArchive.save(older, vaultURL: vault)
        try ChatArchive.save(newer, vaultURL: vault)

        #expect(ChatArchive.list(vaultURL: vault).map(\.title) == ["Newer", "Older"])
    }

    @Test func renamingReplacesTheOldFileInsteadOfLeavingADuplicate() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        var conversation = conversation(title: "Original name")
        try ChatArchive.save(conversation, vaultURL: vault)
        conversation.title = "Renamed"
        try ChatArchive.save(conversation, vaultURL: vault)

        let listed = ChatArchive.list(vaultURL: vault)
        #expect(listed.count == 1)
        #expect(listed[0].title == "Renamed")
    }

    @Test func deleteRemovesTheFile() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let conversation = conversation()
        try ChatArchive.save(conversation, vaultURL: vault)
        ChatArchive.delete(conversation, vaultURL: vault)

        #expect(ChatArchive.list(vaultURL: vault).isEmpty)
    }

    @Test func oneUnparseableFileDoesNotHideTheRest() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try ChatArchive.save(conversation(), vaultURL: vault)
        // A file that isn't a conversation at all, dropped in by hand.
        let folder = ChatArchive.folderURL(vaultURL: vault)
        try "not a conversation".write(
            to: folder.appendingPathComponent("stray.md"),
            atomically: true,
            encoding: .utf8
        )

        // The stray decodes to zero turns and is left out of the list entirely — otherwise
        // it shows up in the history popover as a clickable empty row named "stray".
        let titles = ChatArchive.list(vaultURL: vault).map(\.title)
        #expect(titles == ["What is backprop"])
    }

    @Test func aConversationWithNoTurnsIsNeverListed() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try ChatArchive.save(ChatArchive.Conversation(title: "Empty", turns: []), vaultURL: vault)

        #expect(ChatArchive.list(vaultURL: vault).isEmpty)
    }

    // MARK: - Git ignore

    @Test func savingWritesAGitignoreSoTranscriptsStayOutOfHistory() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try ChatArchive.save(conversation(), vaultURL: vault)

        let url = ChatArchive.folderURL(vaultURL: vault).appendingPathComponent(".gitignore")
        let contents = try String(contentsOf: url, encoding: .utf8)
        #expect(contents.contains("*"))
        // The ignore file itself stays tracked, or the rule wouldn't survive a clone.
        #expect(contents.contains("!.gitignore"))
    }

    @Test func anEditedGitignoreIsNotOverwrittenOnTheNextSave() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try ChatArchive.save(conversation(), vaultURL: vault)
        let url = ChatArchive.folderURL(vaultURL: vault).appendingPathComponent(".gitignore")
        // The file invites the user to delete it if they DO want conversations versioned;
        // rewriting it every save would silently undo that choice.
        try "# user opted back in\n".write(to: url, atomically: true, encoding: .utf8)

        try ChatArchive.save(conversation(title: "Second"), vaultURL: vault)

        #expect(try String(contentsOf: url, encoding: .utf8) == "# user opted back in\n")
    }

    @Test func theGitignoreIsNotListedAsAConversation() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try ChatArchive.save(conversation(), vaultURL: vault)

        #expect(ChatArchive.list(vaultURL: vault).count == 1)
    }
}
