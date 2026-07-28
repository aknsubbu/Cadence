//
//  CommandPaletteSearch.swift
//  Cadence
//
//  Matching and ranking for the ⌘K command palette (docs/roadmap.md G9).
//
//  Pure and `nonisolated` so the interesting part — what "backpr" should match, and in
//  what order — is unit-testable without standing up a window. The view above it does
//  nothing but render this and run the chosen command's closure.
//
//  SUBSEQUENCE MATCHING, NOT SUBSTRING. A palette is worth having only if partial, sloppy
//  input works: "adl" should find "Add Deadline", "fnd" should find "FundAlgo". Requiring a
//  contiguous substring would mean typing the beginning of a word exactly, which is barely
//  faster than clicking.
//
//  Ranking is deliberately simple and explainable rather than clever: a prefix match beats
//  a word-boundary match beats a scattered one, ties break on brevity, and equal scores
//  keep their declared order so the list doesn't reshuffle unpredictably as you type.
//

import Foundation

nonisolated struct PaletteCommand: Identifiable, Sendable {
    enum Kind: Sendable {
        case navigate
        case action
        case course
    }

    let id: String
    let title: String
    /// Shown dimmed after the title — the course name behind a code, or what an action does.
    let subtitle: String
    let systemImage: String
    let kind: Kind
    /// Extra words that should match this command without being displayed, e.g. "jump" and
    /// "go" for a navigation entry the user might not think to call by its section name.
    let keywords: [String]

    init(
        id: String,
        title: String,
        subtitle: String = "",
        systemImage: String,
        kind: Kind,
        keywords: [String] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.kind = kind
        self.keywords = keywords
    }
}

nonisolated enum CommandPaletteSearch {
    /// Filters and ranks `commands` for `query`.
    ///
    /// An empty query returns everything in declared order — the palette opens as a menu of
    /// what's available, which is how someone discovers the commands in the first place.
    static func rank(_ commands: [PaletteCommand], query: String) -> [PaletteCommand] {
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return commands }

        return commands
            .enumerated()
            .compactMap { index, command -> (command: PaletteCommand, score: Int, index: Int)? in
                guard let score = score(command, query: trimmed) else { return nil }
                return (command, score, index)
            }
            // Higher score first; ties keep declared order so the list doesn't reshuffle
            // arbitrarily between keystrokes.
            .sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }
            .map(\.command)
    }

    /// Best score across the command's title, subtitle and hidden keywords, or `nil` if
    /// none of them match at all.
    ///
    /// The title is weighted above the others: matching "Deadlines" in a title is a
    /// stronger signal than matching it in a subtitle that merely mentions deadlines.
    static func score(_ command: PaletteCommand, query: String) -> Int? {
        var best: Int?
        if let titleScore = matchScore(query: query, in: command.title.lowercased()) {
            best = titleScore + 100
        }
        for candidate in [command.subtitle] + command.keywords {
            guard !candidate.isEmpty,
                  let candidateScore = matchScore(query: query, in: candidate.lowercased())
            else { continue }
            best = max(best ?? Int.min, candidateScore)
        }
        return best
    }

    /// Scores one candidate string, or `nil` when `query` isn't a subsequence of it.
    ///
    /// Tiers, highest first:
    /// - the candidate starts with the query           (exact prefix — what you meant)
    /// - the query matches on word boundaries          ("adl" → "**A**dd **D**ead**l**ine")
    /// - the query is a plain substring somewhere
    /// - the query is a scattered subsequence
    ///
    /// Within a tier, shorter candidates win: given "re", "Review" should outrank
    /// "Rebuild From Vault".
    static func matchScore(query: String, in candidate: String) -> Int? {
        guard !query.isEmpty else { return 0 }
        guard isSubsequence(query, of: candidate) else { return nil }

        let brevity = max(0, 40 - candidate.count)
        if candidate.hasPrefix(query) {
            return 600 + brevity
        }
        if matchesWordInitials(query, of: candidate) {
            return 400 + brevity
        }
        if candidate.contains(query) {
            return 200 + brevity
        }
        return brevity
    }

    /// Whether every character of `query` appears in `candidate`, in order.
    static func isSubsequence(_ query: String, of candidate: String) -> Bool {
        var remaining = Substring(query)
        for character in candidate {
            guard let next = remaining.first else { break }
            if character == next {
                remaining = remaining.dropFirst()
            }
        }
        return remaining.isEmpty
    }

    /// Whether `query` is a prefix of the candidate's word initials — "ad" against
    /// "**a**dd **d**eadline", "adl" against "**a** **d**ull **l**ine".
    ///
    /// DELIBERATELY STRICT. An earlier version also let a match continue *inside* a word
    /// after hitting its initial, so that "adl" would read as "**a**dd **d**ead**l**ine".
    /// That needs backtracking to be correct — matching greedily consumes the `d` that
    /// should have started "deadline" — and, more to the point, it is the wrong answer:
    /// given both candidates, "a dull line" is the better initials match for "adl" and
    /// should win. "Add Deadline" still matches, one tier down, as a subsequence.
    ///
    /// Simple and explainable beats clever here: the user is watching this list reorder
    /// under their fingers, and a rule they can't predict reads as the palette guessing.
    static func matchesWordInitials(_ query: String, of candidate: String) -> Bool {
        guard !query.isEmpty else { return false }
        let initials = candidate
            .split { !$0.isLetter && !$0.isNumber }
            .compactMap(\.first)
        guard initials.count >= query.count else { return false }
        return initials.prefix(query.count).elementsEqual(query)
    }
}
