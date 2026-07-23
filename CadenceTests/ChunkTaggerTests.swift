//
//  ChunkTaggerTests.swift
//  CadenceTests
//
//  Deterministic tag/fileType derivation from path shape + frontmatter tags
//  (docs/ai-features-spec.md §3.1). Pure — injected path/tag strings, no DB.
//

@testable import Cadence
import Foundation
import Testing

struct ChunkTaggerTests {
    @Test func notesPathIsTypedAsNote() {
        let result = ChunkTagger.deterministicTags(
            courseCode: "CS",
            filePath: "CS/Notes/week1/backprop.md",
            frontmatterTags: []
        )
        #expect(result.fileType == "note")
    }

    @Test func resourcesPathIsTypedByExtension() {
        let result = ChunkTagger.deterministicTags(
            courseCode: "CS",
            filePath: "CS/Resources/syllabus.pdf",
            frontmatterTags: []
        )
        #expect(result.fileType == "resource:pdf")
    }

    @Test func resourceWithoutExtensionIsPlainResource() {
        #expect(ChunkTagger.fileType(forVaultRelativePath: "CS/Resources/README") == "resource")
    }

    @Test func frontmatterTagsPassThroughVerbatim() {
        let result = ChunkTagger.deterministicTags(
            courseCode: "ML",
            filePath: "ML/Notes/a.md",
            frontmatterTags: ["gradients", "ml"]
        )
        #expect(result.tags == ["gradients", "ml"])
    }

    @Test func unknownShapeFallsBackToExtensionOrOther() {
        #expect(ChunkTagger.fileType(forVaultRelativePath: "CS/Other/thing.txt") == "txt")
        #expect(ChunkTagger.fileType(forVaultRelativePath: "loose.md") == "md")
        #expect(ChunkTagger.fileType(forVaultRelativePath: "noextension") == "other")
    }
}
