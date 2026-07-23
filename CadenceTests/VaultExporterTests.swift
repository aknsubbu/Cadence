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

    // MARK: - deadlines.json completedDate (Sprint 8)

    @Test func deadlinesJSONOmitsCompletedDateKeyWhenNil() throws {
        let deadline = try DeadlineExportSnapshot(
            id: UUID(uuidString: "9F2A0000-0000-4000-8000-000000000003") ?? UUID(),
            courseCode: "FundAlgo",
            title: "Problem Set 4",
            dueDate: fixedDate("2026-03-21T23:59:00Z"),
            isComplete: false,
            completedDate: nil
        )
        let data = try exporter.deadlinesJSON(for: [deadline])
        let text = String(decoding: data, as: UTF8.self)
        // Raw-string check: the key must not appear at all, not just be null.
        #expect(!text.contains("completedDate"))
    }

    @Test func deadlinesJSONIncludesCompletedDateKeyWhenSet() throws {
        let deadline = try DeadlineExportSnapshot(
            id: UUID(uuidString: "9F2A0000-0000-4000-8000-000000000004") ?? UUID(),
            courseCode: "FundAlgo",
            title: "Problem Set 5",
            dueDate: fixedDate("2026-03-28T23:59:00Z"),
            isComplete: true,
            completedDate: fixedDate("2026-03-27T10:15:00Z")
        )
        let data = try exporter.deadlinesJSON(for: [deadline])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"completedDate\" : \"2026-03-27T10:15:00Z\""))
    }

    @Test func deadlinesJSONWithCompletedDateRoundTrips() throws {
        let deadline = try DeadlineExportSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: "Final Exam",
            dueDate: fixedDate("2026-05-01T09:00:00Z"),
            isComplete: true,
            completedDate: fixedDate("2026-04-30T20:00:00Z")
        )
        let data = try exporter.deadlinesJSON(for: [deadline])
        let decoded = try exporter.decodeDeadlines(fromJSON: data)
        #expect(decoded == [deadline])
        #expect(decoded.first?.completedDate == deadline.completedDate)
    }

    @Test func deadlinesJSONWithoutCompletedDateRoundTripsToNil() throws {
        let deadline = try DeadlineExportSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: "PS1",
            dueDate: fixedDate("2026-02-01T23:59:00Z"),
            isComplete: false,
            completedDate: nil
        )
        let data = try exporter.deadlinesJSON(for: [deadline])
        let decoded = try exporter.decodeDeadlines(fromJSON: data)
        #expect(decoded.first?.completedDate == nil)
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

    @Test func exportCreatesNotesAndResourcesSubfoldersForEveryCourse() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        // Zero-session course: the subfolders must appear regardless of
        // whether the course has any schedule at all.
        var scheduleFreeCourse = sampleCourse()
        scheduleFreeCourse.code = "SelfStudy"
        scheduleFreeCourse.sessions = []

        try exporter.export(VaultSnapshot(courses: [sampleCourse(), scheduleFreeCourse], deadlines: []), to: vault)

        for code in ["FundAlgo", "SelfStudy"] {
            var isDirectory: ObjCBool = false
            let notesPath = vault.appendingPathComponent("\(code)/Notes").path
            let resourcesPath = vault.appendingPathComponent("\(code)/Resources").path

            #expect(FileManager.default.fileExists(atPath: notesPath, isDirectory: &isDirectory))
            #expect(isDirectory.boolValue)
            #expect(FileManager.default.fileExists(atPath: resourcesPath, isDirectory: &isDirectory))
            #expect(isDirectory.boolValue)
        }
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

    // MARK: - topics.json

    private func sampleTopic(
        id: UUID = UUID(uuidString: "5A1B0000-0000-4000-8000-000000000001") ?? UUID(),
        courseCode: String = "FundAlgo",
        title: String = "Amortized analysis",
        notePath: String = "FundAlgo/Notes/Amortized.md"
    ) throws -> TopicExportSnapshot {
        try TopicExportSnapshot(
            id: id,
            courseCode: courseCode,
            title: title,
            notePath: notePath,
            dateAdded: fixedDate("2026-07-22T14:00:00Z"),
            nextReviewDate: fixedDate("2026-07-29T00:00:00Z"),
            interval: 6,
            easeFactor: 2.36,
            reviewCount: 2
        )
    }

    @Test func topicsJSONUsesISO8601AndKeepsNotePathAndCourseCode() throws {
        let data = try exporter.topicsJSON(for: [sampleTopic()])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("2026-07-29T00:00:00Z"))
        #expect(text.contains("\"courseCode\" : \"FundAlgo\""))
        // notePath is preserved (JSON `/` escaping is platform-dependent, so verify
        // via decode below rather than pinning the escaped form).
        #expect(text.contains("Amortized.md"))
        let decoded = try exporter.decodeTopics(fromJSON: data)
        #expect(decoded.first?.notePath == "FundAlgo/Notes/Amortized.md")
        // Sorted keys: courseCode precedes notePath precedes title alphabetically.
        let courseIdx = try #require(text.range(of: "\"courseCode\""))
        let notePathIdx = try #require(text.range(of: "\"notePath\""))
        #expect(courseIdx.lowerBound < notePathIdx.lowerBound)
    }

    @Test func topicsJSONEmitsRoundedEaseFactorNotBinaryNoise() throws {
        let data = try exporter.topicsJSON(for: [sampleTopic()])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"easeFactor\" : 2.36"))
        #expect(!text.contains("2.360000"))
    }

    @Test func topicsJSONRoundTrips() throws {
        let topic = try sampleTopic()
        let data = try exporter.topicsJSON(for: [topic])
        let decoded = try exporter.decodeTopics(fromJSON: data)
        #expect(decoded == [topic])
    }

    @Test func topicsJSONIsOrderStableRegardlessOfInputOrder() throws {
        let a = try sampleTopic(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000A") ?? UUID(), title: "A", notePath: "FundAlgo/Notes/A.md")
        let b = try sampleTopic(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000B") ?? UUID(), title: "B", notePath: "FundAlgo/Notes/B.md")
        let forward = try exporter.topicsJSON(for: [a, b])
        let reversed = try exporter.topicsJSON(for: [b, a])
        #expect(forward == reversed)
    }

    @Test func exportWritesTopicsIntoCourseFolder() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try exporter.export(
            VaultSnapshot(courses: [sampleCourse()], deadlines: [], topics: [sampleTopic()]),
            to: vault
        )

        let topicsPath = vault.appendingPathComponent("FundAlgo/topics.json")
        #expect(FileManager.default.fileExists(atPath: topicsPath.path))
        let decoded = try exporter.decodeTopics(fromJSON: Data(contentsOf: topicsPath))
        #expect(decoded.allSatisfy { $0.courseCode == "FundAlgo" })
    }

    @Test func topicsExportIsByteStableAcrossRepeatedRuns() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let snapshot = try VaultSnapshot(courses: [sampleCourse()], deadlines: [], topics: [sampleTopic()])
        try exporter.export(snapshot, to: vault)
        let first = try Data(contentsOf: vault.appendingPathComponent("FundAlgo/topics.json"))
        try exporter.export(snapshot, to: vault)
        let second = try Data(contentsOf: vault.appendingPathComponent("FundAlgo/topics.json"))
        #expect(first == second)
    }
}
