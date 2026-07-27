//
//  WebResearchTools.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4 web-research tools). The
//  registry-facing seam for `WebSearchTool`/`FetchURLTool`: whoever assembles the final
//  Cadence Coach tool registry (integration, once Phase B1's registry factory exists)
//  concatenates `availableTools(store:)` onto its own list. Returns an EMPTY array when
//  `WebResearchSettingsStore.isEnabled` is `false` — this is what keeps the model from
//  ever being told these tools exist at all while the user hasn't opted in, rather than
//  just failing the tool at call-time (each tool also re-checks `isEnabled` internally as
//  defense-in-depth — see their headers).
//

import Foundation

enum WebResearchTools {
    static func availableTools(store: WebResearchSettingsStore, session: URLSession = .shared) -> [CoachTool] {
        guard store.isEnabled else { return [] }
        return [
            WebSearchTool(store: store, session: session),
            FetchURLTool(store: store, session: session),
        ]
    }
}
