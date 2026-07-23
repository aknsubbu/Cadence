//
//  OMLXChatClient.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.5, §8.1). The real
//  `ChatCompletionClient` conformer: talks to oMLX, a locally-running external app
//  (like Obsidian — Cadence never launches or supervises it) over its OpenAI-compatible
//  HTTP API. Everything upstream of this file only ever codes against
//  `ChatCompletionClient`, so RAG-grounded chat and (later) the Tier 3 tool loop are
//  unaffected by transport details living here.
//
//  Request-body construction is kept in one small, isolated function
//  (`makeRequestBody`) rather than inlined into the URLSession call, because the
//  Tier 3 tool loop will need to add a `tools`/`tool_choice` field to this same shape
//  without touching the networking plumbing.
//

import Foundation

struct OMLXChatClient: ChatCompletionClient {
    private let endpoint: URL
    private let model: String
    private let session: URLSession

    enum OMLXChatClientError: LocalizedError {
        case invalidResponse
        case httpError(status: Int, body: String)
        case malformedPayload(String)
        case noChoices

        var errorDescription: String? {
            switch self {
            case .invalidResponse:
                "oMLX returned a response Cadence couldn't understand."
            case let .httpError(status, body):
                "oMLX returned an error (HTTP \(status)): \(body)"
            case let .malformedPayload(reason):
                "oMLX's response wasn't in the expected format: \(reason)"
            case .noChoices:
                "oMLX's response didn't include any completion choices."
            }
        }
    }

    init(endpoint: URL, model: String, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.model = model
        self.session = session
    }

    init(endpoint: String, model: String, session: URLSession = .shared) throws {
        guard let url = URL(string: endpoint) else {
            throw OMLXChatClientError.malformedPayload("\"\(endpoint)\" isn't a valid URL.")
        }
        self.init(endpoint: url, model: model, session: session)
    }

    func complete(messages: [ChatMessage], temperature: Double?) async throws -> String {
        let body = Self.makeRequestBody(model: model, messages: messages, temperature: temperature)
        let payload = try JSONSerialization.data(withJSONObject: body)

        var request = URLRequest(url: endpoint.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = payload

        let (data, response) = try await session.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw OMLXChatClientError.invalidResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw OMLXChatClientError.httpError(status: http.statusCode, body: bodyText)
        }

        return try Self.extractContent(from: data)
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
            throw OMLXChatClientError.malformedPayload(error.localizedDescription)
        }
        guard let content = decoded.choices.first?.message.content else {
            throw OMLXChatClientError.noChoices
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
