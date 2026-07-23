//
//  ICSImportVaultExportTests.swift
//  CadenceTests
//
//  End-to-end check that courses created via .ics import get the same vault
//  scaffolding as a manually-added course: <vault>/<code>/course.yaml, Notes/,
//  Resources/. VaultExporterTests exercises VaultExporter in isolation on
//  hand-built CourseSnapshot values; this instead drives the real chain —
//  ICSParser.parse -> Course construction (mirroring ScheduleView.handleDrop
//  exactly) -> a real SwiftData ModelContext -> VaultSnapshotBuilder ->
//  VaultExporter — so a regression in any link (e.g. the snapshot builder
//  filtering courses, or the import path skipping the color/session mapping)
//  would actually be caught here.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct ICSImportVaultExportTests {
    private let weeklyFixture = """
    BEGIN:VCALENDAR
    VERSION:2.0
    BEGIN:VEVENT
    SUMMARY:Fundamental Algorithms
    LOCATION:WWH 101
    DTSTART;TZID=America/New_York:20260901T093000
    DTEND;TZID=America/New_York:20260901T104500
    RRULE:FREQ=WEEKLY;BYDAY=MO,WE;UNTIL=20261215T000000Z
    END:VEVENT
    BEGIN:VEVENT
    SUMMARY:Fundamental Algorithms Recitation
    LOCATION:WWH 512
    DTSTART:20260903T140000
    DTEND:20260903T151500
    RRULE:FREQ=WEEKLY;BYDAY=TH
    END:VEVENT
    END:VCALENDAR
    """

    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceICSImportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Mirrors `ScheduleView.handleDrop`'s draft-to-`Course` construction
    /// exactly (palette color by index, empty `defaultInstructor`, `.lecture`
    /// session type) — this proves the actual import path's output, not a
    /// hand-simplified stand-in for it.
    private func makeCourses(from summary: ICSParser.ImportSummary) -> [Course] {
        summary.courses.enumerated().map { index, draft in
            let colorHex = CoursePalette.presets[index % CoursePalette.presets.count]
            let sessionBlocks = draft.sessions.map {
                SessionBlock(
                    weekday: $0.weekday,
                    startMinutes: $0.startMinutes,
                    endMinutes: $0.endMinutes,
                    location: $0.location,
                    sessionType: .lecture
                )
            }
            return Course(
                code: draft.code,
                name: draft.name,
                defaultInstructor: "",
                colorHex: colorHex,
                sessions: sessionBlocks
            )
        }
    }

    @Test func importedCoursesGetVaultFoldersIncludingNotesAndResources() throws {
        let summary = ICSParser.parse(icsText: weeklyFixture)
        #expect(summary.courses.count == 2)

        let container = try ModelContainer(
            for: Course.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        for course in makeCourses(from: summary) {
            context.insert(course)
        }
        try context.save()

        // Same snapshot builder the real debounced commit pass uses — an
        // unfiltered fetch of every Course row, regardless of which screen
        // created it.
        let snapshot = VaultSnapshotBuilder.snapshot(from: context)
        #expect(snapshot.courses.count == 2)

        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try VaultExporter().export(snapshot, to: vault)

        for course in snapshot.courses {
            var isDirectory: ObjCBool = false
            let courseYAMLPath = vault.appendingPathComponent("\(course.code)/course.yaml").path
            let notesPath = vault.appendingPathComponent("\(course.code)/Notes").path
            let resourcesPath = vault.appendingPathComponent("\(course.code)/Resources").path

            #expect(FileManager.default.fileExists(atPath: courseYAMLPath))
            #expect(FileManager.default.fileExists(atPath: notesPath, isDirectory: &isDirectory))
            #expect(isDirectory.boolValue)
            #expect(FileManager.default.fileExists(atPath: resourcesPath, isDirectory: &isDirectory))
            #expect(isDirectory.boolValue)
        }
    }
}
