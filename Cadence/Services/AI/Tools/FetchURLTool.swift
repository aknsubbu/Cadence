//
//  FetchURLTool.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4 web-research tools). The
//  second opt-in "leaves the machine" Coach tool, alongside `WebSearchTool` — see that
//  file's header for the gating rationale (`requiresConfirmation = false`, but hard-gated
//  behind `WebResearchSettingsStore.isEnabled` both at the registry level via
//  `WebResearchTools.availableTools` and defensively here in `run`).
//

import Foundation

struct FetchURLTool: CoachTool {
    let name = "fetch_url"

    private let store: WebResearchSettingsStore
    private let session: URLSession

    init(store: WebResearchSettingsStore, session: URLSession = .shared) {
        self.store = store
        self.session = session
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Fetch and extract the readable text content of a single web page URL, e.g. one surfaced by web_search.",
            parametersJSONSchema: #"{"type":"object","properties":{"url":{"type":"string","description":"The page URL to fetch."}},"required":["url"]}"#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON: String, context _: CoachToolContext) async throws -> CoachToolResult {
        guard store.isEnabled else {
            return .observation("Fetching web pages is disabled. The user hasn't turned on Web Research in Settings, so this tool can't be used.")
        }
        guard let apiKey = store.apiKey, !apiKey.isEmpty else {
            return .observation("Fetching web pages is enabled but no Tavily API key is configured in Settings, so this tool can't be used yet.")
        }

        struct Args: Decodable {
            let url: String
        }
        let args = try JSONDecoder().decode(Args.self, from: Data(argumentsJSON.utf8))

        let client = TavilySearchClient(apiKey: apiKey, session: session)
        let content = try await client.extract(url: args.url)
        return .observation(content)
    }
}
