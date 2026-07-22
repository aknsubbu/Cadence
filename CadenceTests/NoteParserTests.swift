//
//  NoteParserTests.swift
//  CadenceTests
//
//  Exercises NoteParser as a pure function (spec §3.5): frontmatter variants
//  (valid / malformed / missing / scalar-vs-array tags), the wikilink forms
//  (plain / alias / heading / combined), heading extraction, and title fallback.
//  A malformed note must degrade gracefully, never throw.
//

@testable import Cadence
import Foundation
import Testing

struct NoteParserTests {
    // MARK: - Title

    @Test func titleUsesFirstH1() {
        let parsed = NoteParser.parse(markdown: "# Amortized Analysis\n\nBody text.", fileName: "note.md")
        #expect(parsed.title == "Amortized Analysis")
    }

    @Test func titleFallsBackToFilenameStemWhenNoH1() {
        let parsed = NoteParser.parse(markdown: "Just body, no heading.", fileName: "Greedy Algorithms.md")
        #expect(parsed.title == "Greedy Algorithms")
    }

    @Test func titleUsesFirstH1EvenWhenLaterHeadingsExist() {
        let parsed = NoteParser.parse(markdown: "## Subsection\n# Real Title\n# Second H1", fileName: "n.md")
        #expect(parsed.title == "Real Title")
    }

    // MARK: - Headers

    @Test func headersCollectedInOrderAllLevels() {
        let markdown = "# Top\n## Middle\n### Deep\ntext\n## Another"
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        #expect(parsed.headers == ["Top", "Middle", "Deep", "Another"])
    }

    // MARK: - Wikilinks

    @Test func plainWikilink() {
        let parsed = NoteParser.parse(markdown: "See [[Dynamic Programming]].", fileName: "n.md")
        #expect(parsed.wikilinks == ["Dynamic Programming"])
    }

    @Test func aliasWikilinkKeepsTargetNotAlias() {
        let parsed = NoteParser.parse(markdown: "See [[Dynamic Programming|DP]].", fileName: "n.md")
        #expect(parsed.wikilinks == ["Dynamic Programming"])
    }

    @Test func headingWikilinkStripsAnchor() {
        let parsed = NoteParser.parse(markdown: "See [[Graphs#Traversal]].", fileName: "n.md")
        #expect(parsed.wikilinks == ["Graphs"])
    }

    @Test func headingAndAliasWikilinkStripsBoth() {
        let parsed = NoteParser.parse(markdown: "See [[Graphs#Traversal|BFS]].", fileName: "n.md")
        #expect(parsed.wikilinks == ["Graphs"])
    }

    @Test func multipleWikilinksDedupedInFirstSeenOrder() {
        let parsed = NoteParser.parse(markdown: "[[A]] then [[B]] then [[A]] again", fileName: "n.md")
        #expect(parsed.wikilinks == ["A", "B"])
    }

    @Test func wikilinkInFrontmatterDoesNotLeakIntoGraph() {
        let markdown = """
        ---
        course: FundAlgo
        related: "[[ShouldNotAppear]]"
        ---
        Body links to [[RealTarget]].
        """
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        #expect(parsed.wikilinks == ["RealTarget"])
    }

    // MARK: - Frontmatter

    @Test func frontmatterCourseExtracted() {
        let markdown = "---\ncourse: FundAlgo\n---\n# Title"
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        #expect(parsed.frontmatterCourse == "FundAlgo")
    }

    @Test func frontmatterTagsAsArray() {
        let markdown = "---\ntags: [algorithms, greedy]\n---\nbody"
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        #expect(parsed.tags == ["algorithms", "greedy"])
    }

    @Test func frontmatterTagsAsBlockSequence() {
        let markdown = "---\ntags:\n  - algorithms\n  - greedy\n---\nbody"
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        #expect(parsed.tags == ["algorithms", "greedy"])
    }

    @Test func frontmatterTagsAsScalarWithHashStripped() {
        let markdown = "---\ntags: \"#exam\"\n---\nbody"
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        #expect(parsed.tags == ["exam"])
    }

    @Test func frontmatterReviewParsedButOptional() {
        let markdown = "---\nreview: true\n---\nbody"
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        #expect(parsed.reviewValue == "true")
    }

    @Test func missingFrontmatterYieldsEmptyMetadata() {
        let parsed = NoteParser.parse(markdown: "# Title\nbody", fileName: "n.md")
        #expect(parsed.frontmatterCourse == nil)
        #expect(parsed.tags.isEmpty)
        #expect(parsed.reviewValue == nil)
    }

    @Test func malformedFrontmatterDoesNotThrowAndBodyStillParses() {
        // Broken YAML (unbalanced brackets, bad indentation) between valid fences.
        let markdown = """
        ---
        course: [unterminated
          tags: : :
        ---
        # Survives
        Body with [[Link]].
        """
        let parsed = NoteParser.parse(markdown: markdown, fileName: "n.md")
        // Frontmatter yields nothing usable, but the body is still fully parsed.
        #expect(parsed.title == "Survives")
        #expect(parsed.wikilinks == ["Link"])
        #expect(parsed.tags.isEmpty)
    }

    @Test func unterminatedFrontmatterFenceTreatedAsBody() {
        // A leading `---` with no closing fence is NOT frontmatter — the whole thing
        // is body, so nothing is silently swallowed.
        let markdown = "---\ncourse: FundAlgo\n# No closing fence\nbody [[Link]]"
        let parsed = NoteParser.parse(markdown: markdown, fileName: "fallback.md")
        #expect(parsed.frontmatterCourse == nil)
        #expect(parsed.wikilinks == ["Link"])
    }

    @Test func splitFrontmatterReturnsBodyWithoutFence() {
        let markdown = "---\ncourse: X\n---\nBODY"
        let split = NoteParser.splitFrontmatter(markdown)
        #expect(split.frontmatter?.contains("course: X") == true)
        #expect(split.body == "BODY")
    }
}
