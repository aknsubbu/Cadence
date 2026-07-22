//
//  WikilinkResolverTests.swift
//  CadenceTests
//
//  Backlink graph resolution (spec §3.5): basename matching, ambiguous targets,
//  dangling links, path-form targets, and the "linked from" computation (incl. the
//  no-self-backlink rule).
//

@testable import Cadence
import Foundation
import Testing

struct WikilinkResolverTests {
    // MARK: - resolve

    @Test func resolvesByBasenameCaseInsensitively() {
        let paths = ["FundAlgo/Notes/Dynamic Programming.md", "ML/Notes/Other.md"]
        #expect(WikilinkResolver.resolve(target: "dynamic programming", candidatePaths: paths)
            == ["FundAlgo/Notes/Dynamic Programming.md"])
    }

    @Test func targetWithExplicitMdExtensionStillResolves() {
        let paths = ["FundAlgo/Notes/A.md"]
        #expect(WikilinkResolver.resolve(target: "A.md", candidatePaths: paths) == ["FundAlgo/Notes/A.md"])
    }

    @Test func danglingTargetResolvesToNothing() {
        let paths = ["FundAlgo/Notes/A.md"]
        #expect(WikilinkResolver.resolve(target: "DoesNotExist", candidatePaths: paths).isEmpty)
    }

    @Test func ambiguousBasenameReturnsAllMatches() {
        let paths = ["FundAlgo/Notes/Intro.md", "ML/Notes/Intro.md"]
        let resolved = WikilinkResolver.resolve(target: "Intro", candidatePaths: paths)
        #expect(Set(resolved) == Set(paths))
    }

    @Test func pathFormTargetPrefersPathSuffixMatch() {
        // Two notes share the basename; a path-qualified link disambiguates.
        let paths = ["FundAlgo/Notes/Intro.md", "ML/Notes/Intro.md"]
        let resolved = WikilinkResolver.resolve(target: "ML/Notes/Intro", candidatePaths: paths)
        #expect(resolved == ["ML/Notes/Intro.md"])
    }

    @Test func emptyTargetResolvesToNothing() {
        #expect(WikilinkResolver.resolve(target: "   ", candidatePaths: ["A/Notes/A.md"]).isEmpty)
    }

    // MARK: - backlinks

    @Test func backlinksListsNotesLinkingHere() {
        let notes = [
            WikilinkResolver.NoteRef(filePath: "C/Notes/Target.md", wikilinks: []),
            WikilinkResolver.NoteRef(filePath: "C/Notes/Source.md", wikilinks: ["Target"]),
            WikilinkResolver.NoteRef(filePath: "C/Notes/Unrelated.md", wikilinks: ["Elsewhere"]),
        ]
        let back = WikilinkResolver.backlinks(forNotePath: "C/Notes/Target.md", notes: notes)
        #expect(back == ["C/Notes/Source.md"])
    }

    @Test func aliasLinkStillProducesBacklink() {
        // The parser already normalized `[[Target|alias]]` to `Target` before storage.
        let notes = [
            WikilinkResolver.NoteRef(filePath: "C/Notes/Target.md", wikilinks: []),
            WikilinkResolver.NoteRef(filePath: "C/Notes/Source.md", wikilinks: ["Target"]),
        ]
        #expect(WikilinkResolver.backlinks(forNotePath: "C/Notes/Target.md", notes: notes) == ["C/Notes/Source.md"])
    }

    @Test func noteDoesNotBacklinkItself() {
        let notes = [
            WikilinkResolver.NoteRef(filePath: "C/Notes/Self.md", wikilinks: ["Self"]),
        ]
        #expect(WikilinkResolver.backlinks(forNotePath: "C/Notes/Self.md", notes: notes).isEmpty)
    }

    @Test func ambiguousTargetBacklinksBothTargets() {
        let notes = [
            WikilinkResolver.NoteRef(filePath: "A/Notes/Intro.md", wikilinks: []),
            WikilinkResolver.NoteRef(filePath: "B/Notes/Intro.md", wikilinks: []),
            WikilinkResolver.NoteRef(filePath: "C/Notes/Source.md", wikilinks: ["Intro"]),
        ]
        // Source links to both same-named notes, so each has Source as a backlink.
        #expect(WikilinkResolver.backlinks(forNotePath: "A/Notes/Intro.md", notes: notes) == ["C/Notes/Source.md"])
        #expect(WikilinkResolver.backlinks(forNotePath: "B/Notes/Intro.md", notes: notes) == ["C/Notes/Source.md"])
    }
}
