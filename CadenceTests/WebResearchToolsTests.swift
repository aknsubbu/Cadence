//
//  WebResearchToolsTests.swift
//  CadenceTests
//
//  Exercises WebSearchTool/FetchURLTool's opt-in gating (disabled, enabled-but-no-key,
//  enabled-and-configured) and WebResearchTools.availableTools' registry-level
//  exclusion, using `HTTPStub` (see that file's header) for the "enabled" path instead
//  of any real Tavily call.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct WebResearchToolsTests {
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

    private func makeStore() -> (store: WebResearchSettingsStore, cleanup: () -> Void) {
        let suiteName = "WebResearchToolsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let apiKeyStore = AIAPIKeyStore(service: "com.aknsubbu.Cadence.tests.\(UUID().uuidString)")
        let store = WebResearchSettingsStore(defaults: defaults, apiKeyStore: apiKeyStore)
        return (store, {
            defaults.removePersistentDomain(forName: suiteName)
            apiKeyStore.setAPIKey(nil, for: WebResearchSettingsStore.tavilyAccount)
        })
    }

    private func makeContext() throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "WebResearchToolsTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        return CoachToolContext(modelContext: container.mainContext)
    }

    // MARK: - WebSearchTool

    @Test func webSearchReturnsDisabledObservationWhenToggleIsOff() async throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let tool = WebSearchTool(store: store)

        let result = try await tool.run(argumentsJSON: #"{"query":"backprop"}"#, context: makeContext())
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.localizedCaseInsensitiveContains("disabled"))
    }

    @Test func webSearchReturnsMissingKeyObservationWhenEnabledWithoutKey() async throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.isEnabled = true
        let tool = WebSearchTool(store: store)

        let result = try await tool.run(argumentsJSON: #"{"query":"backprop"}"#, context: makeContext())
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.localizedCaseInsensitiveContains("key"))
    }

    @Test func webSearchReturnsResultsWhenEnabledAndConfigured() async throws {
        let responseData = Data(#"""
        {"results":[{"title":"Backprop","url":"https://example.com/a","content":"gradients"}]}
        """#.utf8)
        let (session, _) = HTTPStub.makeSession(response: .init(data: responseData))

        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.isEnabled = true
        store.apiKey = "tvly-test"
        let tool = WebSearchTool(store: store, session: session)

        let result = try await tool.run(argumentsJSON: #"{"query":"backprop"}"#, context: makeContext())
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("Backprop"))
        #expect(text.contains("https://example.com/a"))
    }

    // MARK: - FetchURLTool

    @Test func fetchURLReturnsDisabledObservationWhenToggleIsOff() async throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let tool = FetchURLTool(store: store)

        let result = try await tool.run(argumentsJSON: #"{"url":"https://example.com"}"#, context: makeContext())
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.localizedCaseInsensitiveContains("disabled"))
    }

    @Test func fetchURLReturnsMissingKeyObservationWhenEnabledWithoutKey() async throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.isEnabled = true
        let tool = FetchURLTool(store: store)

        let result = try await tool.run(argumentsJSON: #"{"url":"https://example.com"}"#, context: makeContext())
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.localizedCaseInsensitiveContains("key"))
    }

    @Test func fetchURLReturnsContentWhenEnabledAndConfigured() async throws {
        let (session, _) = HTTPStub.makeSession(response: .init(
            data: Data(#"{"results":[{"url":"https://example.com","raw_content":"The page text."}]}"#.utf8)
        ))

        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.isEnabled = true
        store.apiKey = "tvly-test"
        let tool = FetchURLTool(store: store, session: session)

        let result = try await tool.run(argumentsJSON: #"{"url":"https://example.com"}"#, context: makeContext())
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text == "The page text.")
    }

    // MARK: - Registry factory

    @Test func availableToolsIsEmptyWhenDisabled() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        #expect(WebResearchTools.availableTools(store: store).isEmpty)
    }

    @Test func availableToolsIncludesBothToolsWhenEnabled() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.isEnabled = true

        let tools = WebResearchTools.availableTools(store: store)
        #expect(tools.map(\.name).sorted() == ["fetch_url", "web_search"])
    }
}
