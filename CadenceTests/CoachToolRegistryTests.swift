//
//  CoachToolRegistryTests.swift
//  CadenceTests
//

@testable import Cadence
import Testing

@MainActor
struct CoachToolRegistryTests {
    @Test func buildDefaultIncludesEveryToolWithUniqueNames() {
        let tools = CoachToolRegistry.buildDefault()
        let names = tools.map(\.name)
        #expect(Set(names).count == names.count)

        let expectedReadOnly: Set = [
            "search_notes", "read_note", "get_note_metadata", "list_deadlines",
            "list_courses", "get_review_queue", "get_schedule", "list_resources",
            "get_backlinks", "get_git_status",
        ]
        let expectedWrites: Set = [
            "propose_add_deadline", "propose_update_deadline", "propose_complete_deadline",
            "propose_write_note", "propose_add_topic", "propose_log_review",
            "propose_add_course", "propose_update_course", "propose_add_resource_link",
            "propose_git_commit", "propose_calendar_sync", "propose_git_push",
        ]
        #expect(Set(names) == expectedReadOnly.union(expectedWrites))

        // propose_tag_update is explicitly cut from this build (see the sprint brief).
        #expect(!names.contains("propose_tag_update"))
    }

    @Test func readOnlyToolsNeverRequireConfirmationAndWritesAlwaysDo() {
        let readOnlyNames: Set = [
            "search_notes", "read_note", "get_note_metadata", "list_deadlines",
            "list_courses", "get_review_queue", "get_schedule", "list_resources",
            "get_backlinks", "get_git_status",
        ]
        for tool in CoachToolRegistry.buildDefault() {
            if readOnlyNames.contains(tool.name) {
                #expect(tool.requiresConfirmation == false, "\(tool.name) should auto-run")
            } else {
                #expect(tool.requiresConfirmation, "\(tool.name) should require confirmation")
            }
        }
    }
}
