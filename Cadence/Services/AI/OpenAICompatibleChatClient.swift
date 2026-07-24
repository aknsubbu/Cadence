//
//  OpenAICompatibleChatClient.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.5, §8.1). The real
//  `ChatCompletionClient` conformer: talks to whichever provider is configured —
//  oMLX (local, no key, like Obsidian: Cadence never launches or supervises it) or a
//  BYOK cloud provider (Groq, OpenAI, or a custom endpoint) — over the shared OpenAI-
//  compatible `/v1/chat/completions` HTTP API all of them speak. One client handles
//  every `AIProvider` case; only the endpoint and the presence of an API key differ.
//  Everything upstream of this file only ever codes against `ChatCompletionClient`, so
//  RAG-grounded chat and (later) the Tier 3 tool loop are unaffected by transport
//  details or provider choice living here.
//
//  Request-body construction is kept in one small, isolated function
//  (`makeRequestBody`) rather than inlined into the URLSession call, because the
//  Tier 3 tool loop will need to add a `tools`/`tool_choice` field to this same shape
//  without touching the networking plumbing.
//

import Foundation

struct OpenAICompatibleChatClient: ChatCompletionClient {
    private let endpoint: URL
    private let model: String
    private let apiKey: String?
    private let session: URLSession

    enum ClientError: LocalizedError {
        case invalidResponse
        /// HTTP 429. `retryAfterSeconds` comes from the `Retry-After` response header
        /// when the provider sends one (Groq always does; not every OpenAI-compatible
        /// provider is guaranteed to) — `nil` when absent/unparseable, in which case
        /// callers should show a generic "try again shortly" rather than a countdown.
        case rateLimited(retryAfterSeconds: Double?)
        case httpError(status: Int, body: String)
        case malformedPayload(String)
        case noChoices

        var errorDescription: String? {
            switch self {
            case .invalidResponse:
                "The provider returned a response Cadence couldn't understand."
            case let .rateLimited(retryAfterSeconds):
                Self.rateLimitedDescription(retryAfterSeconds: retryAfterSeconds)
            case let .httpError(status, body):
                "The provider returned an error (HTTP \(status)): \(body)"
            case let .malformedPayload(reason):
                "The provider's response wasn't in the expected format: \(reason)"
            case .noChoices:
                "The provider's response didn't include any completion choices."
            }
        }

        private static func rateLimitedDescription(retryAfterSeconds: Double?) -> String {
            guard let retryAfterSeconds else {
                return "Rate limit reached. Try again shortly."
            }
            let seconds = Int(retryAfterSeconds.rounded(.up))
            return "Rate limit reached. Try again in \(seconds) second\(seconds == 1 ? "" : "s")."
        }
    }

    /// - Parameters:
    ///   - apiKey: sent as `Authorization: Bearer <key>` when non-nil/non-empty. `nil`
    ///     for oMLX (unauthenticated local server); required in practice for cloud
    ///     providers, though this type itself doesn't enforce that — a 401 from the
    ///     provider surfaces as `ClientError.httpError`, same as any other HTTP error.
    init(endpoint: URL, model: String, apiKey: String? = nil, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.session = session
    }

    init(endpoint: String, model: String, apiKey: String? = nil, session: URLSession = .shared) throws {
        guard let url = URL(string: endpoint) else {
            throw ClientError.malformedPayload("\"\(endpoint)\" isn't a valid URL.")
        }
        self.init(endpoint: url, model: model, apiKey: apiKey, session: session)
    }

    func complete(messages: [ChatMessage], temperature: Double?) async throws -> String {
        let body = Self.makeRequestBody(model: model, messages: messages, temperature: temperature)
        let payload = try JSONSerialization.data(withJSONObject: body)

        var request = URLRequest(url: endpoint.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = payload

        let (data, response) = try await session.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }
        if http.statusCode == 429 {
            throw ClientError.rateLimited(retryAfterSeconds: Self.retryAfterSeconds(from: http))
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw ClientError.httpError(status: http.statusCode, body: bodyText)
        }

        return try Self.extractContent(from: data)
    }

    /// Parses the `Retry-After` header (case-insensitive lookup, per HTTP semantics —
    /// `HTTPURLResponse.value(forHTTPHeaderField:)` already handles that). Per Groq's
    /// docs this is always a plain integer/fractional second count for rate limits
    /// (never the HTTP-date form some other `Retry-After` uses), but parsing defensively
    /// costs nothing: an unparseable value just means no countdown, not a crash.
    private static func retryAfterSeconds(from response: HTTPURLResponse) -> Double? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        return Double(value.trimmingCharacters(in: .whitespaces))
    }

    /// The OpenAI chat-completions request shape. Kept isolated so the Tier 3 tool loop
    /// can extend it with `tools`/`tool_choice` without touching `complete`'s networking.
    private static func makeRequestBody(
        model: String,
        messages: [ChatMessage],
        temperature: Double?
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.content] },
        ]
        if let temperature {
            body["temperature"] = temperature
        }
        return body
    }

    private static func extractContent(from data: Data) throws -> String {
        let decoded: CompletionResponse
        do {
            decoded = try JSONDecoder().decode(CompletionResponse.self, from: data)
        } catch {
            throw ClientError.malformedPayload(error.localizedDescription)
        }
        guard let content = decoded.choices.first?.message.content else {
            throw ClientError.noChoices
        }
        return content
    }

    /// Minimal decode target — only the fields Cadence actually reads out of an
    /// OpenAI-compatible chat-completions response.
    private struct CompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String
            }

            let message: Message
        }

        let choices: [Choice]
    }
}
