//
//  CommandPaletteSearchTests.swift
//  CadenceTests
//
//  Matching and ranking for the ⌘K palette (docs/roadmap.md G9).
//
//  A palette lives or dies on whether sloppy partial input finds the right thing FIRST.
//  So these tests are mostly about ORDER, not membership: "re" matching both "Review" and
//  "Rebuild From Vault" is not interesting; "Review" coming first is the whole feature.
//

@testable import Cadence
import Testing

struct CommandPaletteSearchTests {
    private func command(_ title: String, subtitle: String = "", keywords: [String] = []) -> PaletteCommand {
        PaletteCommand(
            id: title,
            title: title,
            subtitle: subtitle,
            systemImage: "circle",
            kind: .action,
            keywords: keywords
        )
    }

    private func titles(_ commands: [PaletteCommand], _ query: String) -> [String] {
        CommandPaletteSearch.rank(commands, query: query).map(\.title)
    }

    // MARK: - Empty query

    @Test func anEmptyQueryListsEverythingInDeclaredOrder() {
        // The palette opens as a menu of what's available — that's how the commands get
        // discovered in the first place.
        let commands = [command("Today"), command("Schedule"), command("Review")]
        #expect(titles(commands, "") == ["Today", "Schedule", "Review"])
        #expect(titles(commands, "   ") == ["Today", "Schedule", "Review"])
    }

    // MARK: - Matching

    @Test func partialPrefixMatches() {
        #expect(titles([command("Deadlines"), command("Review")], "dead") == ["Deadlines"])
    }

    @Test func scatteredLettersMatchInOrder() {
        // Subsequence, not substring — the point of the feature.
        #expect(CommandPaletteSearch.isSubsequence("adl", of: "add deadline"))
        #expect(CommandPaletteSearch.isSubsequence("fnd", of: "fundalgo"))
        // Order still matters.
        #expect(!CommandPaletteSearch.isSubsequence("lda", of: "add deadline"))
    }

    @Test func lettersNotPresentDoNotMatch() {
        #expect(titles([command("Review")], "zzz").isEmpty)
    }

    @Test func matchingIsCaseInsensitiveBothWays() {
        #expect(titles([command("FundAlgo")], "fund") == ["FundAlgo"])
        #expect(titles([command("fundalgo")], "FUND") == ["fundalgo"])
    }

    @Test func subtitleAndKeywordsMatchToo() {
        let commands = [command("Library", subtitle: "Notes and search", keywords: ["find"])]
        #expect(titles(commands, "notes") == ["Library"])
        #expect(titles(commands, "find") == ["Library"])
    }

    // MARK: - Ranking

    @Test func aPrefixMatchOutranksAScatteredOne() {
        let commands = [command("Rebuild From Vault"), command("Review")]
        // "rev" is a prefix of Review but only scattered through Rebuild-from-Vault.
        #expect(titles(commands, "rev").first == "Review")
    }

    @Test func wordInitialsOutrankAScatteredMatch() {
        // "adl" is exactly the initials of "A Dull Line"; in "Add Deadline" it is only a
        // scattered subsequence. The initials match is the better answer and must win —
        // an earlier version got this backwards by letting a match run on inside a word.
        let commands = [command("Add Deadline"), command("A Dull Line")]
        #expect(titles(commands, "adl").first == "A Dull Line")
        // The other candidate still matches, one tier down.
        #expect(titles(commands, "adl").contains("Add Deadline"))
    }

    @Test func aTitleMatchOutranksASubtitleMatch() {
        let commands = [
            command("Analytics", subtitle: "Review completion rates"),
            command("Review"),
        ]
        // Both mention "review"; the one actually called Review must win.
        #expect(titles(commands, "review").first == "Review")
    }

    @Test func amongEqualTiersTheShorterCandidateWins() {
        let commands = [command("Resources Folder Settings"), command("Resources")]
        #expect(titles(commands, "res").first == "Resources")
    }

    @Test func equalScoresKeepDeclaredOrderSoTheListDoesNotReshuffle() {
        // Nothing is more disorienting in a palette than results swapping places between
        // keystrokes for no visible reason.
        let commands = [command("Review"), command("Resume"), command("Rewind")]
        let first = titles(commands, "re")
        #expect(first == ["Review", "Resume", "Rewind"])
        #expect(titles(commands, "re") == first)
    }

    // MARK: - Word initials

    @Test func wordInitialsMatchAPrefixOfTheInitials() {
        #expect(CommandPaletteSearch.matchesWordInitials("ad", of: "add deadline"))
        #expect(CommandPaletteSearch.matchesWordInitials("a", of: "add deadline"))
        #expect(CommandPaletteSearch.matchesWordInitials("adl", of: "a dull line"))
    }

    @Test func wordInitialsDoNotRunOnIntoAWord() {
        // Continuing inside a word after its initial is deliberately NOT an initials
        // match — it needs backtracking to compute correctly and ranks the wrong
        // candidate first. Such queries still match as subsequences.
        #expect(!CommandPaletteSearch.matchesWordInitials("adead", of: "add deadline"))
        #expect(!CommandPaletteSearch.matchesWordInitials("adl", of: "add deadline"))
        #expect(CommandPaletteSearch.matchScore(query: "adl", in: "add deadline") != nil)
    }

    @Test func aQueryLongerThanTheInitialsIsNotAnInitialsMatch() {
        #expect(!CommandPaletteSearch.matchesWordInitials("adlx", of: "a dull line"))
    }

    @Test func wordInitialsRejectOutOfOrderLetters() {
        #expect(!CommandPaletteSearch.matchesWordInitials("da", of: "add deadline"))
    }

    @Test func anEmptyQueryIsNotAnInitialsMatch() {
        #expect(!CommandPaletteSearch.matchesWordInitials("", of: "add deadline"))
    }

    @Test func wordInitialsHandleAnEmptyCandidate() {
        #expect(!CommandPaletteSearch.matchesWordInitials("a", of: ""))
        #expect(!CommandPaletteSearch.matchesWordInitials("a", of: "   "))
    }

    // MARK: - Score edges

    @Test func anEmptyQueryScoresNeutrallyRatherThanFailing() {
        #expect(CommandPaletteSearch.matchScore(query: "", in: "anything") == 0)
    }

    @Test func aNonMatchScoresNil() {
        #expect(CommandPaletteSearch.matchScore(query: "zzz", in: "review") == nil)
    }

    @Test func aCommandWithNoSubtitleOrKeywordsStillScoresOnTitle() {
        #expect(CommandPaletteSearch.score(command("Today"), query: "tod") != nil)
        #expect(CommandPaletteSearch.score(command("Today"), query: "xyz") == nil)
    }
}
