//
//  SearchNotesToolTests.swift
//  CadenceTests
//
//  `search_notes` is retrieval-closure-injected (see `CoachToolContext.searchRetrieve`'s
//  header), so these tests never touch a real vault or GRDB index — a canned closure
//  stands in, mirroring how `ChatSessionModelTests` tests retrieval.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct SearchNotesToolTests {
    // Holds every `ModelContainer` created by `makeContext()` for the lifetime of this
    // test instance. `ModelContext` does not keep its owning `ModelContainer` alive on
    // its own -- if the container is released while a context built from it is still in
    // use, SwiftData crashes deep inside its own internals. A reference-type box lets
    // `makeContext` stay a non-mutating helper while still retaining every container it
    // hands out.
    private final class ContainerBox: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let containerBox = ContainerBox()

    private func makeContext(
        searchRetrieve: ((String, HybridSearchService.SearchFilters) async throws -> [HybridSearchService.ResultGroup])? = nil
    ) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SearchNotesToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        return CoachToolContext(modelContext: container.mainContext, searchRetrieve: searchRetrieve)
    }

    private func call(name: String = "search_notes", args: String) -> ToolCall {
        ToolCall(id: "1", name: name, argumentsJSON: args)
    }

    @Test func returnsFormattedObservationFromSeededResults() async throws {
        let groups = [
            HybridSearchService.ResultGroup(
                id: "ML/Notes/backprop.md",
                title: "backprop",
                matches: [(text: "gradients flow backward", heading: "Intro", score: 1.0)]
            ),
        ]
        let context = try makeContext(searchRetrieve: { query, _ in
            #expect(query == "backprop")
            return groups
        })

        let tool = SearchNotesTool()
        let result = try await tool.run(argumentsJSON: #"{"query":"backprop"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("backprop"))
        #expect(text.contains("gradients flow backward"))
    }

    @Test func emptyResultsProduceANoMatchObservation() async throws {
        let context = try makeContext(searchRetrieve: { _, _ in [] })
        let tool = SearchNotesTool()
        let result = try await tool.run(argumentsJSON: #"{"query":"anything"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text == "No matching notes found.")
    }

    @Test func missingQueryThrowsInvalidArguments() async throws {
        let context = try makeContext(searchRetrieve: { _, _ in [] })
        let tool = SearchNotesTool()
        await #expect(throws: CoachToolError.self) {
            _ = try await tool.run(argumentsJSON: #"{}"#, context: context)
        }
    }

    @Test func noSearchRetrieveThrowsDependencyUnavailable() async throws {
        let context = try makeContext(searchRetrieve: nil)
        let tool = SearchNotesTool()
        await #expect(throws: CoachToolError.self) {
            _ = try await tool.run(argumentsJSON: #"{"query":"x"}"#, context: context)
        }
    }

    @Test func isReadOnlyAndAutoRuns() {
        #expect(SearchNotesTool().requiresConfirmation == false)
        #expect(SearchNotesTool().name == "search_notes")
    }
}
