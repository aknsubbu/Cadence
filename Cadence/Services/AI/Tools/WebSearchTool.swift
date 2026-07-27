//
//  WebSearchTool.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4 web-research tools). One of
//  the two opt-in "leaves the machine" Coach tools — everything else in the §4 tool
//  menu stays vault-local. `requiresConfirmation = false` (read-only, nothing written to
//  the vault), but gated hard behind `WebResearchSettingsStore.isEnabled`: the model must
//  never be told this tool exists at all when the toggle is off, not just fail at
//  call-time — see `WebResearchTools.availableTools`, the factory that excludes this tool
//  from the registry entirely while disabled. The `isEnabled` check inside `run` below is
//  defense-in-depth for the case a stale registry built while enabled is still in memory
//  when the user flips the toggle off mid-conversation.
//

import Foundation

struct WebSearchTool: CoachTool {
    let name = "web_search"

    private let store: WebResearchSettingsStore
    private let session: URLSession

    init(store: WebResearchSettingsStore, session: URLSession = .shared) {
        self.store = store
        self.session = session
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Search the public web for information that isn't in the vault's notes. Only use this when the user's question needs current or external information.",
            parametersJSONSchema: #"{"type":"object","properties":{"query":{"type":"string","description":"The search query."}},"required":["query"]}"#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON: String, context _: CoachToolContext) async throws -> CoachToolResult {
        guard store.isEnabled else {
            return .observation("Web search is disabled. The user hasn't turned on Web Research in Settings, so this tool can't be used.")
        }
        guard let apiKey = store.apiKey, !apiKey.isEmpty else {
            return .observation("Web search is enabled but no Tavily API key is configured in Settings, so this tool can't be used yet.")
        }

        struct Args: Decodable {
            let query: String
        }
        let args = try JSONDecoder().decode(Args.self, from: Data(argumentsJSON.utf8))

        let client = TavilySearchClient(apiKey: apiKey, session: session)
        let results = try await client.search(query: args.query)

        guard !results.isEmpty else {
            return .observation("No web results were found for \"\(args.query)\".")
        }
        let lines = results.map { "- \($0.title) (\($0.url)): \($0.content)" }
        return .observation(lines.joined(separator: "\n"))
    }
}
