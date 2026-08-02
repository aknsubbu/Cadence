//
//  ChatDirectiveResolverTests.swift
//  CadenceTests
//
//  Exercises the `/resource` directive specifically — it now routes through
//  `FileContentExtractor` instead of a hand-rolled `String(contentsOf:)` attempt, which is
//  what gives it PDF support. `/note` and `/course` are unchanged by that switch and
//  aren't re-covered here.
//

import AppKit
@testable import Cadence
import CoreGraphics
import CoreText
import Foundation
import SwiftData
import Testing

@MainActor
struct ChatDirectiveResolverTests {
    /// Same reasoning as ReadNoteToolTests: a ModelContext doesn't keep its owning
    /// ModelContainer alive on its own, so every container this test creates has to be
    /// retained for the test's lifetime.
    private final class ContainerBox: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let containerBox = ContainerBox()

    private func makeModelContext() throws -> ModelContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "ChatDirectiveResolverTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        return container.mainContext
    }

    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceChatDirectiveResolverTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func resourceDirective(_ path: String) -> ChatSlashCommand.Directive {
        ChatSlashCommand.Directive(kind: .resource, argument: path)
    }

    @Test func resourceDirectiveIncludesMarkdownTextVerbatim() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try Data("Problem set 3 covers gradient descent.".utf8)
            .write(to: vault.appendingPathComponent("notes.md"))

        let block = try await ChatDirectiveResolver.resolve(
            [resourceDirective("notes.md")],
            modelContext: makeModelContext(),
            vaultURL: vault
        )

        #expect(block.contains("### Resource: notes.md"))
        #expect(block.contains("Problem set 3 covers gradient descent."))
    }

    /// The behavior this whole change is FOR: a resource directive pointing at a PDF used
    /// to come back as "can't be read as text" (raw `String(contentsOf:)` on a PDF always
    /// fails UTF-8 decoding); routing through `FileContentExtractor` gives it real
    /// extracted text instead.
    @Test func resourceDirectiveExtractsRealTextFromAPDF() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try makePDF(text: "Midterm covers chapters 1 through 4.")
            .write(to: vault.appendingPathComponent("syllabus.pdf"))

        let block = try await ChatDirectiveResolver.resolve(
            [resourceDirective("syllabus.pdf")],
            modelContext: makeModelContext(),
            vaultURL: vault
        )

        #expect(block.contains("### Resource: syllabus.pdf"))
        #expect(block.contains("Midterm covers chapters 1 through 4."))
    }

    @Test func resourceDirectiveForAnUnsupportedFileTypeReportsClearlyRatherThanGarbage() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try Data("not actually a docx".utf8).write(to: vault.appendingPathComponent("slides.docx"))

        let block = try await ChatDirectiveResolver.resolve(
            [resourceDirective("slides.docx")],
            modelContext: makeModelContext(),
            vaultURL: vault
        )

        #expect(block.contains("### Resource: slides.docx"))
        #expect(block.contains("aren't supported yet"))
    }

    @Test func resourceDirectiveForAMissingFileReportsClearlyRatherThanCrashing() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let block = try await ChatDirectiveResolver.resolve(
            [resourceDirective("does-not-exist.md")],
            modelContext: makeModelContext(),
            vaultURL: vault
        )

        #expect(block.contains("### Resource: does-not-exist.md"))
        #expect(block.contains("Couldn't read this file"))
    }

    /// The composer's attach picker allows selecting several files in one click — without
    /// an aggregate cap, N attachments each near the per-file limit would stack to N×12k
    /// characters of pinned context in the first prompt. This confirms `resolve` stops
    /// adding blocks once the running total is spent, rather than processing every
    /// directive regardless of how large the combined result gets.
    @Test func aggregateAttachmentBudgetOmitsLaterDirectivesRatherThanBlowingPastIt() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let oversized = String(repeating: "a", count: 15000)
        var directives: [ChatSlashCommand.Directive] = []
        for index in 0 ..< 5 {
            let name = "file\(index).md"
            try Data(oversized.utf8).write(to: vault.appendingPathComponent(name))
            directives.append(resourceDirective(name))
        }

        let block = try await ChatDirectiveResolver.resolve(directives, modelContext: makeModelContext(), vaultURL: vault)

        let headerCount = block.components(separatedBy: "### Resource:").count - 1
        #expect(headerCount < 5, "expected some directives to be omitted, but all 5 headers are present")
        #expect(block.contains("omitted"))
    }

    /// Renders a single line of text into a real one-page PDF via a Core Graphics PDF
    /// context (mirrors `FileContentExtractorTests`'s fixture helper).
    private func makePDF(text: String) -> Data {
        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            return Data()
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        context.beginPDFPage(nil)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        context.textPosition = CGPoint(x: 50, y: 700)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        return pdfData as Data
    }
}
