//
//  ChatSlashCommandTests.swift
//  CadenceTests
//
//  `/` directives in the chat composer (docs/roadmap.md G4). The parser sits between a
//  free-text box and the model's prompt, so the cases that matter most are the ones where
//  a user is writing prose that merely LOOKS like a command — those must pass through
//  untouched rather than losing a word to a half-recognized directive.
//

@testable import Cadence
import Testing

struct ChatSlashCommandTests {
    // MARK: - Recognized directives

    @Test func parsesASingleDirectiveAndStripsItFromTheMessage() {
        let parsed = ChatSlashCommand.parse("/course ML what's still due?")
        #expect(parsed.directives == [.init(kind: .course, argument: "ML")])
        #expect(parsed.message == "what's still due?")
    }

    @Test func parsesSeveralDirectivesInOrder() {
        let parsed = ChatSlashCommand.parse("/note ML/Notes/a.md /course ML compare these")
        #expect(parsed.directives == [
            .init(kind: .note, argument: "ML/Notes/a.md"),
            .init(kind: .course, argument: "ML"),
        ])
        #expect(parsed.message == "compare these")
    }

    @Test func quotedArgumentsCarrySpaces() {
        let parsed = ChatSlashCommand.parse(#"/note "ML/Notes/back prop.md" summarize"#)
        #expect(parsed.directives == [.init(kind: .note, argument: "ML/Notes/back prop.md")])
        #expect(parsed.message == "summarize")
    }

    @Test func directiveKindIsCaseInsensitive() {
        #expect(ChatSlashCommand.parse("/COURSE ML x").directives == [.init(kind: .course, argument: "ML")])
    }

    @Test func leadingWhitespaceIsToleratedBeforeADirective() {
        #expect(ChatSlashCommand.parse("   /course ML x").directives.count == 1)
    }

    @Test func aDirectiveWithNoFollowingQuestionLeavesAnEmptyMessage() {
        let parsed = ChatSlashCommand.parse("/course ML")
        #expect(parsed.directives == [.init(kind: .course, argument: "ML")])
        #expect(parsed.message.isEmpty)
    }

    @Test func aDirectiveOnItsOwnLineIsStillRecognized() {
        let parsed = ChatSlashCommand.parse("/course ML\nwhat's due this week?")
        #expect(parsed.directives == [.init(kind: .course, argument: "ML")])
        #expect(parsed.message == "what's due this week?")
    }

    // MARK: - Prose that only looks like a command

    @Test func aSlashMidSentenceIsNotADirective() {
        // The failure this prevents: silently eating "or" out of the user's question.
        let input = "should I use /course or per-topic notes?"
        let parsed = ChatSlashCommand.parse(input)
        #expect(parsed.directives.isEmpty)
        #expect(parsed.message == input)
    }

    @Test func anUnknownCommandIsLeftAlone() {
        let input = "/summarize everything"
        let parsed = ChatSlashCommand.parse(input)
        #expect(parsed.directives.isEmpty)
        #expect(parsed.message == input)
    }

    @Test func aKnownCommandWithNoArgumentIsLeftAlone() {
        let input = "/course"
        let parsed = ChatSlashCommand.parse(input)
        #expect(parsed.directives.isEmpty)
        #expect(parsed.message == input)
    }

    @Test func anUnterminatedQuoteIsTreatedAsHalfTypedNotAsACommand() {
        let input = #"/note "ML/Notes/unfinished"#
        let parsed = ChatSlashCommand.parse(input)
        #expect(parsed.directives.isEmpty)
        #expect(parsed.message == input)
    }

    @Test func plainTextWithNoSlashRoundTrips() {
        #expect(ChatSlashCommand.parse("what is backprop?").message == "what is backprop?")
        #expect(ChatSlashCommand.parse("what is backprop?").directives.isEmpty)
    }

    @Test func aTrailingDirectiveAfterAValidOneStopsCleanly() {
        // The second token isn't a known kind, so parsing stops and it stays in the message.
        let parsed = ChatSlashCommand.parse("/course ML /bogus thing")
        #expect(parsed.directives == [.init(kind: .course, argument: "ML")])
        #expect(parsed.message == "/bogus thing")
    }

    // MARK: - Composer completion

    @Test func completionPrefixTracksThePartialCommand() {
        #expect(ChatSlashCommand.completionPrefix(in: "/") == "")
        #expect(ChatSlashCommand.completionPrefix(in: "/no") == "no")
        #expect(ChatSlashCommand.completionPrefix(in: "/course") == "course")
    }

    @Test func completionStopsOnceTheArgumentIsBeingTyped() {
        // A space after the kind means the user has moved on; the menu must get out of
        // the way rather than sitting over the composer for the rest of the message.
        #expect(ChatSlashCommand.completionPrefix(in: "/course ") == nil)
        #expect(ChatSlashCommand.completionPrefix(in: "/course ML") == nil)
        #expect(ChatSlashCommand.completionPrefix(in: "what is backprop?") == nil)
        #expect(ChatSlashCommand.completionPrefix(in: "") == nil)
    }

    @Test func completionsFilterByPrefix() {
        #expect(ChatSlashCommand.completions(matching: "") == ChatSlashCommand.Kind.allCases)
        #expect(ChatSlashCommand.completions(matching: "c") == [.course])
        #expect(ChatSlashCommand.completions(matching: "zzz").isEmpty)
    }
}
