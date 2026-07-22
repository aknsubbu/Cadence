//
//  VaultExporterTests.swift
//  CadenceTests
//
//  Fidelity of the Sprint 5 file-export writer against docs/on-disk-format.md.
//  Crucially includes RAW-STRING assertions on the emitted YAML — a round-trip
//  through a String property would mask a missing quote (`#` read as a comment,
//  `09:30` read as a sexagesimal int), so quoting is checked on the text itself.
//  Also pins determinism (byte-stable re-export) and the courseCode==folder rule.
//

@testable import Cadence
import Foundation
import Testing

struct VaultExporterTests {
    private let exporter = VaultExporter()

    private func sampleCourse() -> CourseSnapshot {
        CourseSnapshot(
            id: UUID(uuidString: "6C1E4F0A-0000-4000-8000-000000000001") ?? UUID(),
            code: "FundAlgo",
            name: "Fundamental Algorithms",
            defaultInstructor: "Ada Lovelace",
            colorHex: "#4E9AE7",
            sessions: [
                SessionSnapshot(
                    weekday: .monday,
                    startMinutes: 9 * 60 + 30,
                    endMinutes: 10 * 60 + 45,
                    location: "WWH 101",
                    instructorOverride: nil,
                    sessionType: .lecture
                ),
                SessionSnapshot(
                    weekday: .thursday,
                    startMinutes: 14 * 60,
                    endMinutes: 15 * 60 + 15,
                    location: "WWH 512",
                    instructorOverride: "Grace Hopper",
                    sessionType: .recitation
                ),
            ]
        )
    }

    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceExportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - course.yaml raw-string fidelity

    @Test func colorHexIsQuotedSoHashIsNotAComment() throws {
        let yaml = try exporter.courseYAML(for: sampleCourse())
        #expect(yaml.contains("\"#4E9AE7\""))
    }

    @Test func timesAreQuotedSoTheyAreNotSexagesimalInts() throws {
        let yaml = try exporter.courseYAML(for: sampleCourse())
        #expect(yaml.contains("\"09:30\""))
        #expect(yaml.contains("\"10:45\""))
        #expect(yaml.contains("\"14:00\""))
    }

    @Test func weekdayUsesLowercaseSerializedName() throws {
        let yaml = try exporter.courseYAML(for: sampleCourse())
        #expect(yaml.contains("weekday: monday"))
        #expect(yaml.contains("weekday: thursday"))
    }

    @Test func instructorOmittedWhenNilPresentWhenSet() throws {
        let yaml = try exporter.courseYAML(for: sampleCourse())
        // The recitation carries an override; the lecture does not. Exactly one
        // `instructor:` session key should appear.
        let occurrences = yaml.components(separatedBy: "instructor: ").count - 1
        #expect(occurrences == 1)
        #expect(yaml.contains("instructor: Grace Hopper"))
    }

    @Test func emptyDefaultInstructorIsPresentAsEmptyString() throws {
        var course = sampleCourse()
        course.defaultInstructor = ""
        let yaml = try exporter.courseYAML(for: course)
        #expect(yaml.contains("defaultInstructor: \"\""))
    }

    // MARK: - course.yaml round-trip

    @Test func courseYAMLRoundTripsAllFields() throws {
        let course = sampleCourse()
        let yaml = try exporter.courseYAML(for: course)
        let decoded = try exporter.decodeCourse(fromYAML: yaml)
        #expect(decoded == course)
    }

    // MARK: - deadlines.json fidelity

    private func fixedDate(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    @Test func deadlinesJSONUsesISO8601WithExplicitOffset() throws {
        let deadline = try DeadlineExportSnapshot(
            id: UUID(uuidString: "9F2A0000-0000-4000-8000-000000000002") ?? UUID(),
            courseCode: "FundAlgo",
            title: "Problem Set 3",
            dueDate: fixedDate("2026-03-14T23:59:00Z"),
            isComplete: false
        )
        let data = try exporter.deadlinesJSON(for: [deadline])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("2026-03-14T23:59:00Z"))
        #expect(text.contains("\"courseCode\" : \"FundAlgo\""))
    }

    @Test func deadlinesJSONRoundTrips() throws {
        let deadline = try DeadlineExportSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: "Final Exam",
            dueDate: fixedDate("2026-05-01T09:00:00Z"),
            isComplete: true
        )
        let data = try exporter.deadlinesJSON(for: [deadline])
        let decoded = try exporter.decodeDeadlines(fromJSON: data)
        #expect(decoded == [deadline])
    }

    @Test func deadlinesJSONIsOrderStableRegardlessOfInputOrder() throws {
        let a = DeadlineExportSnapshot(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000A") ?? UUID(), courseCode: "C", title: "A", dueDate: .now, isComplete: false)
        let b = DeadlineExportSnapshot(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000B") ?? UUID(), courseCode: "C", title: "B", dueDate: .now, isComplete: false)
        let forward = try exporter.deadlinesJSON(for: [a, b])
        let reversed = try exporter.deadlinesJSON(for: [b, a])
        #expect(forward == reversed)
    }

    // MARK: - Full export to disk

    @Test func exportWritesCourseYamlAndDeadlinesIntoCodeNamedFolder() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let course = sampleCourse()
        let deadline = try DeadlineExportSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: "PS1",
            dueDate: fixedDate("2026-02-01T23:59:00Z"),
            isComplete: false
        )
        try exporter.export(VaultSnapshot(courses: [course], deadlines: [deadline]), to: vault)

        let courseYAML = vault.appendingPathComponent("FundAlgo/course.yaml")
        let deadlinesJSON = vault.appendingPathComponent("FundAlgo/deadlines.json")
        #expect(FileManager.default.fileExists(atPath: courseYAML.path))
        #expect(FileManager.default.fileExists(atPath: deadlinesJSON.path))

        // courseCode-matches-folder: the folder is named exactly by the course code,
        // and every deadline record's courseCode equals that folder name.
        let decodedCourse = try exporter.decodeCourse(fromYAML: String(contentsOf: courseYAML, encoding: .utf8))
        #expect(decodedCourse.code == "FundAlgo")
        let decodedDeadlines = try exporter.decodeDeadlines(fromJSON: Data(contentsOf: deadlinesJSON))
        #expect(decodedDeadlines.allSatisfy { $0.courseCode == "FundAlgo" })
    }

    @Test func exportIsByteStableAcrossRepeatedRuns() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let course = sampleCourse()
        let deadline = try DeadlineExportSnapshot(id: UUID(), courseCode: "FundAlgo", title: "PS1", dueDate: fixedDate("2026-02-01T23:59:00Z"), isComplete: false)
        let snapshot = VaultSnapshot(courses: [course], deadlines: [deadline])

        try exporter.export(snapshot, to: vault)
        let yaml1 = try Data(contentsOf: vault.appendingPathComponent("FundAlgo/course.yaml"))
        let json1 = try Data(contentsOf: vault.appendingPathComponent("FundAlgo/deadlines.json"))

        try exporter.export(snapshot, to: vault)
        let yaml2 = try Data(contentsOf: vault.appendingPathComponent("FundAlgo/course.yaml"))
        let json2 = try Data(contentsOf: vault.appendingPathComponent("FundAlgo/deadlines.json"))

        #expect(yaml1 == yaml2)
        #expect(json1 == json2)
    }

    @Test func orphanDeadlineIsStillWrittenNotDropped() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        // A deadline whose course no longer exists must not be silently lost.
        let orphan = DeadlineExportSnapshot(id: UUID(), courseCode: "Ghost", title: "Left behind", dueDate: .now, isComplete: false)
        try exporter.export(VaultSnapshot(courses: [], deadlines: [orphan]), to: vault)

        let path = vault.appendingPathComponent("Ghost/deadlines.json")
        #expect(FileManager.default.fileExists(atPath: path.path))
    }
}
