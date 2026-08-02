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

    func complete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?
    ) async throws -> ChatCompletionOutcome {
        let body = Self.makeRequestBody(model: model, messages: messages, tools: tools, temperature: temperature)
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

        return try Self.extractOutcome(from: data)
    }

    /// Streaming variant: `stream: true`, then read the response as Server-Sent Events
    /// (`data: {...}` lines, terminated by `data: [DONE]`) instead of one JSON blob.
    ///
    /// TOOL-CALL REASSEMBLY: OpenAI-compatible streaming sends `tool_calls` fragmented —
    /// each delta names an `index` (which call in the batch) and carries only a sliver of
    /// `function.arguments`; `id`/`function.name` typically arrive once, on the first delta
    /// for that index. They're accumulated into `toolCallAccumulator` keyed by index and
    /// only assembled into `ToolCall`s once the stream ends.
    ///
    /// CONTENT VS. TOOL CALLS: a delta carries `content` (text, which streams to
    /// `onTextDelta`) or `tool_calls` (silent — no user-visible form until reassembled),
    /// essentially never both for a well-behaved provider mid tool-choice=auto turn. No
    /// attempt is made to guess which one "wins" if a provider ever sent both on the same
    /// turn — content still streams to the UI, tool calls still get built; simpler than
    /// trying to predict which is authoritative, and not a shape any provider in practice
    /// produces here.
    ///
    /// 429 IS CHECKED BEFORE ANY BYTE OF THE BODY IS READ (same as `complete`): the HTTP
    /// status line arrives before the SSE body does, so `RotatingAPIKeyChatClient`'s
    /// rotate-on-429 catch always fires pre-stream — there is no "mid-stream 429" this
    /// method can produce, which is what lets that wrapper reuse its non-streaming failover
    /// logic unchanged (see that file's `streamComplete`).
    func streamComplete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?,
        onTextDelta: @escaping @MainActor (String) -> Void
    ) async throws -> ChatCompletionOutcome {
        var body = Self.makeRequestBody(model: model, messages: messages, tools: tools, temperature: temperature)
        body["stream"] = true
        let payload = try JSONSerialization.data(withJSONObject: body)

        var request = URLRequest(url: endpoint.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = payload

        let (bytes, response) = try await session.bytes(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }
        if http.statusCode == 429 {
            throw ClientError.rateLimited(retryAfterSeconds: Self.retryAfterSeconds(from: http))
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += errorBody.isEmpty ? line : "\n\(line)"
            }
            throw ClientError.httpError(status: http.statusCode, body: errorBody)
        }

        var contentText = ""
        var sawToolCalls = false
        var toolCallAccumulator: [Int: PartialToolCall] = [:]

        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payloadText = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payloadText == "[DONE]" {
                break
            }
            guard let chunkData = payloadText.data(using: .utf8),
                  let chunk = try? JSONDecoder().decode(StreamChunk.self, from: chunkData),
                  let delta = chunk.choices.first?.delta
            else { continue }

            if let content = delta.content, !content.isEmpty {
                contentText += content
                await onTextDelta(content)
            }
            if let calls = delta.tool_calls {
                sawToolCalls = true
                for call in calls {
                    var entry = toolCallAccumulator[call.index] ?? PartialToolCall()
                    if let id = call.id {
                        entry.id = id
                    }
                    if let name = call.function?.name {
                        entry.name = name
                    }
                    if let argumentsPiece = call.function?.arguments {
                        entry.arguments += argumentsPiece
                    }
                    toolCallAccumulator[call.index] = entry
                }
            }
        }

        if sawToolCalls {
            let calls = toolCallAccumulator.sorted { $0.key < $1.key }.compactMap { _, entry in
                entry.id.flatMap { id in entry.name.map { name in ToolCall(id: id, name: name, argumentsJSON: entry.arguments) } }
            }
            return .toolCalls(calls)
        }
        guard !contentText.isEmpty else {
            throw ClientError.noChoices
        }
        return .text(contentText)
    }

    private struct PartialToolCall {
        var id: String?
        var name: String?
        var arguments: String = ""
    }

    /// Decode target for one `data:` line's JSON payload — the streaming-response shape,
    /// distinct from `CompletionResponse`'s non-streaming `message` shape. Every field is
    /// optional: a given delta typically carries only `content` OR `tool_calls`, and even
    /// within `tool_calls`, `id`/`function.name` arrive once while `function.arguments`
    /// arrives fragmented across many deltas.
    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                struct ToolCallDelta: Decodable {
                    struct FunctionDelta: Decodable {
                        let name: String?
                        let arguments: String?
                    }

                    let index: Int
                    let id: String?
                    let function: FunctionDelta?
                }

                let content: String?
                let tool_calls: [ToolCallDelta]?
            }

            let delta: Delta
        }

        let choices: [Choice]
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

    /// The OpenAI chat-completions request shape. `tools`/`tool_choice` are added only
    /// when `tools` is non-empty, so plain Q&A requests are byte-identical to the
    /// pre-tool client (existing no-tool behavior is unchanged). Kept isolated from
    /// `complete`'s networking so it can grow without touching the transport.
    private static func makeRequestBody(
        model: String,
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": messages.map(encodeMessage),
        ]
        if let temperature {
            body["temperature"] = temperature
        }
        if !tools.isEmpty {
            body["tools"] = tools.map(encodeTool)
            // Permissive: let the model decide whether to call a tool or answer directly.
            body["tool_choice"] = "auto"
        }
        return body
    }

    /// Serializes one message into the OpenAI wire shape. Plain user/system/assistant
    /// messages stay a simple `{role, content}` object (so a request with no tool traffic
    /// round-trips to exactly the old payload); assistant messages that requested tools
    /// carry a `tool_calls` array, and `.tool` results carry `tool_call_id` — both needed
    /// so a multi-turn tool exchange the loop replays stays coherent for the provider.
    private static func encodeMessage(_ message: ChatMessage) -> [String: Any] {
        var dict: [String: Any] = ["role": message.role.rawValue]
        if message.role == .assistant, !message.toolCalls.isEmpty {
            // OpenAI allows null/empty content alongside tool_calls.
            dict["content"] = message.content
            dict["tool_calls"] = message.toolCalls.map { call in
                [
                    "id": call.id,
                    "type": "function",
                    "function": ["name": call.name, "arguments": call.argumentsJSON],
                ]
            }
        } else {
            dict["content"] = message.content
        }
        if let toolCallID = message.toolCallID {
            dict["tool_call_id"] = toolCallID
        }
        return dict
    }

    private static func encodeTool(_ tool: ToolSpec) -> [String: Any] {
        // `parametersJSONSchema` is a raw JSON object string; decode it back into the
        // request dict. If it's malformed/empty, fall back to an empty object schema so a
        // bad schema string can't take the whole request down.
        let parameters = (try? JSONSerialization.jsonObject(with: Data(tool.parametersJSONSchema.utf8)))
            as? [String: Any] ?? ["type": "object", "properties": [String: Any]()]
        return [
            "type": "function",
            "function": [
                "name": tool.name,
                "description": tool.description,
                "parameters": parameters,
            ],
        ]
    }

    private static func extractOutcome(from data: Data) throws -> ChatCompletionOutcome {
        let decoded: CompletionResponse
        do {
            decoded = try JSONDecoder().decode(CompletionResponse.self, from: data)
        } catch {
            throw ClientError.malformedPayload(error.localizedDescription)
        }
        guard let message = decoded.choices.first?.message else {
            throw ClientError.noChoices
        }
        // Prefer tool calls when the model returned any; otherwise fall back to text.
        if let toolCalls = message.tool_calls, !toolCalls.isEmpty {
            return .toolCalls(toolCalls.map {
                ToolCall(id: $0.id, name: $0.function.name, argumentsJSON: $0.function.arguments)
            })
        }
        guard let content = message.content else {
            throw ClientError.noChoices
        }
        return .text(content)
    }

    /// Minimal decode target — only the fields Cadence actually reads out of an
    /// OpenAI-compatible chat-completions response. `content` is optional because a
    /// tool-calling turn may omit it; `tool_calls` is optional because a plain answer
    /// omits it.
    private struct CompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                struct ToolCall: Decodable {
                    struct Function: Decodable {
                        let name: String
                        let arguments: String
                    }

                    let id: String
                    let function: Function
                }

                let content: String?
                let tool_calls: [ToolCall]?
            }

            let message: Message
        }

        let choices: [Choice]
    }
}
