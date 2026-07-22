//
//  ReviewEventLogTests.swift
//  CadenceTests
//
//  Sprint 8 (spec §3.9). Pins `reviews.jsonl`'s append-only, one-object-per-line
//  format: file/parent-dir creation on first append, JSONL round-trip, sorted-key
//  byte stability of a single line, malformed-line tolerance on read, a missing
//  file reading back empty, and the lowercase grade-name serialization.
//

@testable import Cadence
import Foundation
import Testing

struct ReviewEventLogTests {
    private func fixedDate(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceReviewEventLogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sampleEvent(
        courseCode: String = "FundAlgo",
        grade: SM2Grade = .good,
        reviewedOn: Date,
        topicID: UUID = UUID(uuidString: "5A1B0000-0000-4000-8000-000000000001") ?? UUID()
    ) -> ReviewEventSnapshot {
        ReviewEventSnapshot(courseCode: courseCode, grade: grade, reviewedOn: reviewedOn, topicID: topicID)
    }

    // MARK: - Append: file + parent-dir creation

    @Test func appendCreatesCourseFolderAndFileOnFirstWrite() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let event = try sampleEvent(reviewedOn: fixedDate("2026-07-22T14:03:00Z"))
        ReviewEventLog.append(event, vaultURL: vault)

        let path = ReviewEventLog.fileURL(vaultURL: vault, courseCode: "FundAlgo")
        #expect(FileManager.default.fileExists(atPath: path.path))
    }

    @Test func secondAppendAddsALineRatherThanOverwriting() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let first = try sampleEvent(grade: .good, reviewedOn: fixedDate("2026-07-22T14:03:00Z"))
        let second = try sampleEvent(grade: .again, reviewedOn: fixedDate("2026-07-23T09:00:00Z"))
        ReviewEventLog.append(first, vaultURL: vault)
        ReviewEventLog.append(second, vaultURL: vault)

        let events = ReviewEventLog.read(vaultURL: vault, courseCode: "FundAlgo")
        #expect(events.count == 2)
        #expect(events.map(\.grade) == [.good, .again])
    }

    // MARK: - JSONL round-trip

    @Test func appendedEventRoundTripsThroughRead() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let event = try sampleEvent(
            courseCode: "FundAlgo",
            grade: .hard,
            reviewedOn: fixedDate("2026-07-22T14:03:00Z"),
            topicID: UUID(uuidString: "9F2A0000-0000-4000-8000-000000000002") ?? UUID()
        )
        ReviewEventLog.append(event, vaultURL: vault)

        let events = ReviewEventLog.read(vaultURL: vault, courseCode: "FundAlgo")
        #expect(events == [event])
    }

    // MARK: - Sorted-key byte stability of a line

    @Test func encodedLineHasSortedKeysAndLowercaseGradeName() throws {
        let event = try sampleEvent(
            courseCode: "FundAlgo",
            grade: .easy,
            reviewedOn: fixedDate("2026-07-22T14:03:00Z"),
            topicID: UUID(uuidString: "5A1B0000-0000-4000-8000-000000000001") ?? UUID()
        )
        let line = try ReviewEventLog.encodedLine(for: event)

        #expect(line == #"{"courseCode":"FundAlgo","grade":"easy","reviewedOn":"2026-07-22T14:03:00Z","topicID":"5A1B0000-0000-4000-8000-000000000001"}"#)

        // No embedded newline: one JSON object per line is the whole format's point.
        #expect(!line.contains("\n"))
    }

    @Test(arguments: [
        (SM2Grade.again, "again"),
        (SM2Grade.hard, "hard"),
        (SM2Grade.good, "good"),
        (SM2Grade.easy, "easy"),
    ])
    func gradeSerializesAsLowercaseCaseName(grade: SM2Grade, expected: String) throws {
        let event = try sampleEvent(grade: grade, reviewedOn: fixedDate("2026-07-22T14:03:00Z"))
        let line = try ReviewEventLog.encodedLine(for: event)
        #expect(line.contains("\"grade\":\"\(expected)\""))
    }

    // MARK: - Malformed-line tolerance

    @Test func readSkipsMalformedLinesRatherThanFailingWholesale() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let folder = vault.appendingPathComponent("FundAlgo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let validLine = try ReviewEventLog.encodedLine(for: sampleEvent(reviewedOn: fixedDate("2026-07-22T14:03:00Z")))
        let content = [
            validLine,
            "{not valid json at all",
            #"{"courseCode":"FundAlgo","grade":"bogus-grade","reviewedOn":"2026-07-22T14:03:00Z","topicID":"5A1B0000-0000-4000-8000-000000000001"}"#,
            #"{"courseCode":"FundAlgo","grade":"good","reviewedOn":"2026-07-22T14:03:00Z","topicID":"not-a-uuid"}"#,
        ].joined(separator: "\n")
        try Data(content.utf8).write(to: folder.appendingPathComponent("reviews.jsonl"))

        let events = ReviewEventLog.read(vaultURL: vault, courseCode: "FundAlgo")
        #expect(events.count == 1)
    }

    // MARK: - Missing file

    @Test func readOfMissingFileReturnsEmpty() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let events = ReviewEventLog.read(vaultURL: vault, courseCode: "NeverGraded")
        #expect(events.isEmpty)
    }

    @Test func readWithNoVaultReturnsEmpty() {
        let events = ReviewEventLog.read(vaultURL: nil, courseCode: "FundAlgo")
        #expect(events.isEmpty)
    }

    // MARK: - Non-blocking append

    @Test func appendWithNoVaultIsANoOpNotACrash() throws {
        let event = try sampleEvent(reviewedOn: fixedDate("2026-07-22T14:03:00Z"))
        ReviewEventLog.append(event, vaultURL: nil) // Must not throw/crash.
    }

    @Test func appendWithEmptyCourseCodeIsANoOp() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let event = try sampleEvent(courseCode: "", reviewedOn: fixedDate("2026-07-22T14:03:00Z"))
        ReviewEventLog.append(event, vaultURL: vault)

        // Nothing should have been written anywhere under the vault.
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: vault.path)) ?? []
        #expect(contents.isEmpty)
    }
}
