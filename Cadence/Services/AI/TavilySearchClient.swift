//
//  TavilySearchClient.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4 web-research tools). The one
//  place Cadence Coach reaches beyond the vault: a thin `URLSession`-based client over
//  Tavily's search (`/search`) and extract (`/extract`) HTTP APIs, backing the opt-in
//  `web_search`/`fetch_url` tools (see `WebSearchTool`/`FetchURLTool`). Gated entirely by
//  `WebResearchSettingsStore.isEnabled` at the tool layer — this client itself has no
//  opinion on whether it should be called, it just makes the HTTP call it's asked to.
//
//  WIRE SHAPE ASSUMPTION: built against Tavily's commonly-documented REST shape (JSON
//  body with `api_key`/`query` for `/search`, `api_key`/`urls` for `/extract`; results
//  under a top-level `results` array) rather than a live API check — no network access
//  was available while writing this. If Tavily's actual current API differs (e.g. bearer
//  auth instead of a body field), only `makeSearchRequestBody`/`makeExtractRequestBody`
//  and the two `Decodable` response shapes below need to change; the request/response
//  handling pattern mirrors `OpenAICompatibleChatClient` (typed `ClientError`, no
//  force-unwraps, injectable `session:`) so it stays a drop-in swap.
//
//  `nonisolated` methods: the network hop suspends off the main actor, matching every
//  other chat/HTTP client in this file group — nothing here touches SwiftData or the
//  vault.
//

import Foundation

struct TavilySearchClient: Sendable {
    /// One hit from `/search`.
    struct SearchResult: Sendable, Equatable {
        let title: String
        let url: String
        let content: String
    }

    enum ClientError: LocalizedError {
        case invalidResponse
        case httpError(status: Int, body: String)
        case malformedPayload(String)
        case invalidBaseURL(String)

        var errorDescription: String? {
            switch self {
            case .invalidResponse:
                "Tavily returned a response Cadence couldn't understand."
            case let .httpError(status, body):
                "Tavily returned an error (HTTP \(status)): \(body)"
            case let .malformedPayload(reason):
                "Tavily's response wasn't in the expected format: \(reason)"
            case let .invalidBaseURL(value):
                "\"\(value)\" isn't a valid Tavily API URL."
            }
        }
    }

    private let apiKey: String
    private let baseURL: String
    private let session: URLSession

    /// - Parameters:
    ///   - apiKey: the user's Tavily key from `WebResearchSettingsStore`. Not validated
    ///     here — an empty/invalid key surfaces as a `ClientError.httpError` (401) from
    ///     Tavily itself, same as any other HTTP error.
    ///   - baseURL: no path suffix — `search`/`extract` append their own endpoint.
    init(apiKey: String, baseURL: String = "https://api.tavily.com", session: URLSession = .shared) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.session = session
    }

    /// Runs a Tavily web search, returning the top results as plain title/url/content
    /// triples for the model to read (spec §4 `web_search`).
    func search(query: String, maxResults: Int = 5) async throws -> [SearchResult] {
        let body: [String: Any] = [
            "api_key": apiKey,
            "query": query,
            "max_results": maxResults,
        ]
        let decoded: SearchResponse = try await post(path: "search", body: body)
        return decoded.results.map { SearchResult(title: $0.title, url: $0.url, content: $0.content) }
    }

    /// Fetches and extracts the readable content of one URL (spec §4 `fetch_url`).
    /// Throws `ClientError.malformedPayload` if Tavily reports the URL as failed rather
    /// than returning content for it.
    func extract(url: String) async throws -> String {
        let body: [String: Any] = [
            "api_key": apiKey,
            "urls": [url],
        ]
        let decoded: ExtractResponse = try await post(path: "extract", body: body)
        guard let result = decoded.results.first else {
            let reason = decoded.failedResults?.first?.error ?? "no content was returned for this URL."
            throw ClientError.malformedPayload(reason)
        }
        return result.rawContent
    }

    // MARK: - Transport

    private func post<Response: Decodable>(path: String, body: [String: Any]) async throws -> Response {
        guard let url = URL(string: baseURL)?.appendingPathComponent(path) else {
            throw ClientError.invalidBaseURL(baseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw ClientError.httpError(status: http.statusCode, body: bodyText)
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw ClientError.malformedPayload(error.localizedDescription)
        }
    }

    // MARK: - Wire shapes

    private struct SearchResponse: Decodable {
        struct Result: Decodable {
            let title: String
            let url: String
            let content: String
        }

        let results: [Result]
    }

    private struct ExtractResponse: Decodable {
        struct Result: Decodable {
            let url: String
            let rawContent: String

            enum CodingKeys: String, CodingKey {
                case url
                case rawContent = "raw_content"
            }
        }

        struct FailedResult: Decodable {
            let url: String
            let error: String
        }

        let results: [Result]
        let failedResults: [FailedResult]?

        enum CodingKeys: String, CodingKey {
            case results
            case failedResults = "failed_results"
        }
    }
}
