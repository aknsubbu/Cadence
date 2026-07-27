//
//  OpenAICompatibleChatClientTests.swift
//  CadenceTests
//
//  Exercises OpenAICompatibleChatClient's request/response handling without any real
//  network call, via a stubbed `URLProtocol` registered on an isolated `URLSession` —
//  the first HTTP-stubbing precedent in this codebase, since HTTP is entirely new
//  (everything before this was file-system or shelled-out `git`).
//

@testable import Cadence
import Foundation
import Testing

/// Records the last request it intercepted and returns a pre-configured response
/// (or throws a pre-configured error) instead of touching the network.
private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var responseData: Data = .init()
    nonisolated(unsafe) static var statusCode: Int = 200
    nonisolated(unsafe) static var responseHeaders: [String: String] = [:]
    nonisolated(unsafe) static var failWithError: Error?

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lastRequest = request

        if let error = Self.failWithError {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }

        var headers = Self.responseHeaders
        headers["Content-Type"] = "application/json"
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://127.0.0.1:9876")!,
            statusCode: Self.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// Serialized: every test mutates StubURLProtocol's shared static response/request
// state, so parallel execution would race across tests.
@Suite(.serialized)
struct OpenAICompatibleChatClientTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func reset() {
        StubURLProtocol.lastRequest = nil
        StubURLProtocol.responseData = Data()
        StubURLProtocol.statusCode = 200
        StubURLProtocol.responseHeaders = [:]
        StubURLProtocol.failWithError = nil
    }

    // MARK: - Request shape

    @Test func postsToChatCompletionsEndpointWithExpectedBody() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        _ = try await client.complete(
            messages: [ChatMessage(role: .system, content: "sys"), ChatMessage(role: .user, content: "hello")],
            temperature: 0.5
        )

        let request = try #require(StubURLProtocol.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "http://127.0.0.1:9876/v1/chat/completions")

        let bodyData = try #require(request.httpBodyData())
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["model"] as? String == "test-model")
        #expect(json["temperature"] as? Double == 0.5)

        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] == "system")
        #expect(messages[0]["content"] == "sys")
        #expect(messages[1]["role"] == "user")
        #expect(messages[1]["content"] == "hello")
    }

    @Test func omitsTemperatureWhenNil() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)

        let request = try #require(StubURLProtocol.lastRequest)
        let bodyData = try #require(request.httpBodyData())
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["temperature"] == nil)
    }

    // MARK: - BYOK

    @Test func sendsBearerAuthorizationHeaderWhenAPIKeyProvided() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "https://api.groq.com/openai")),
            model: "llama-3.1-8b-instant",
            apiKey: "gsk_test_key",
            session: makeSession()
        )

        _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)

        let request = try #require(StubURLProtocol.lastRequest)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer gsk_test_key")
    }

    @Test func omitsAuthorizationHeaderWhenAPIKeyIsNil() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)

        let request = try #require(StubURLProtocol.lastRequest)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    // MARK: - Tool calling

    private func toolSpec() -> ToolSpec {
        ToolSpec(
            name: "search_notes",
            description: "Search the vault.",
            parametersJSONSchema: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#
        )
    }

    @Test func includesToolsAndToolChoiceWhenToolsProvided() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        _ = try await client.complete(
            messages: [ChatMessage(role: .user, content: "find backprop")],
            tools: [toolSpec()],
            temperature: nil
        )

        let request = try #require(StubURLProtocol.lastRequest)
        let bodyData = try #require(request.httpBodyData())
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])

        #expect(json["tool_choice"] as? String == "auto")
        let tools = try #require(json["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        #expect(tools[0]["type"] as? String == "function")
        let function = try #require(tools[0]["function"] as? [String: Any])
        #expect(function["name"] as? String == "search_notes")
        #expect(function["description"] as? String == "Search the vault.")
        // The raw schema string was decoded back into a nested object, not left as a string.
        let parameters = try #require(function["parameters"] as? [String: Any])
        #expect(parameters["type"] as? String == "object")
        #expect((parameters["properties"] as? [String: Any])?["query"] != nil)
    }

    @Test func omitsToolKeysWhenNoToolsProvided() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        _ = try await client.complete(
            messages: [ChatMessage(role: .user, content: "hi")],
            tools: [],
            temperature: nil
        )

        let request = try #require(StubURLProtocol.lastRequest)
        let bodyData = try #require(request.httpBodyData())
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["tools"] == nil)
        #expect(json["tool_choice"] == nil)
    }

    @Test func encodesAssistantToolCallsAndToolResultsInRequest() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"done"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        let messages = [
            ChatMessage(role: .user, content: "find backprop"),
            ChatMessage(
                role: .assistant,
                content: "",
                toolCalls: [ToolCall(id: "call_1", name: "search_notes", argumentsJSON: #"{"query":"backprop"}"#)]
            ),
            ChatMessage(role: .tool, content: "Found 2 notes.", toolCallID: "call_1"),
        ]

        _ = try await client.complete(messages: messages, tools: [toolSpec()], temperature: nil)

        let request = try #require(StubURLProtocol.lastRequest)
        let bodyData = try #require(request.httpBodyData())
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let wire = try #require(json["messages"] as? [[String: Any]])
        #expect(wire.count == 3)

        // Assistant tool-call turn carries a tool_calls array in OpenAI's shape.
        let assistantCalls = try #require(wire[1]["tool_calls"] as? [[String: Any]])
        #expect(assistantCalls[0]["id"] as? String == "call_1")
        #expect(assistantCalls[0]["type"] as? String == "function")
        let fn = try #require(assistantCalls[0]["function"] as? [String: Any])
        #expect(fn["name"] as? String == "search_notes")
        #expect(fn["arguments"] as? String == #"{"query":"backprop"}"#)

        // Tool result turn carries tool_call_id linking it back.
        #expect(wire[2]["role"] as? String == "tool")
        #expect(wire[2]["tool_call_id"] as? String == "call_1")
        #expect(wire[2]["content"] as? String == "Found 2 notes.")
    }

    @Test func decodesToolCallsFromResponse() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"""
        {"choices":[{"message":{"content":null,"tool_calls":[
            {"id":"call_abc","type":"function","function":{"name":"search_notes","arguments":"{\"query\":\"backprop\"}"}}
        ]}}]}
        """#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        let outcome = try await client.complete(
            messages: [ChatMessage(role: .user, content: "find backprop")],
            tools: [toolSpec()],
            temperature: nil
        )

        guard case let .toolCalls(calls) = outcome else {
            Issue.record("Expected .toolCalls, got \(outcome)")
            return
        }
        #expect(calls.count == 1)
        #expect(calls[0].id == "call_abc")
        #expect(calls[0].name == "search_notes")
        #expect(calls[0].argumentsJSON == #"{"query":"backprop"}"#)
    }

    @Test func returnsTextOutcomeWhenNoToolCallsPresent() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"plain answer"}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        let outcome = try await client.complete(
            messages: [ChatMessage(role: .user, content: "hi")],
            tools: [toolSpec()],
            temperature: nil
        )
        #expect(outcome == .text("plain answer"))
    }

    @Test func convenienceStringMethodThrowsWhenProviderReturnsUnexpectedToolCalls() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"""
        {"choices":[{"message":{"content":null,"tool_calls":[
            {"id":"call_x","type":"function","function":{"name":"t","arguments":"{}"}}
        ]}}]}
        """#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        // The 2-arg convenience never offers tools, so calls coming back are an error.
        await #expect(throws: ChatCompletionError.unexpectedToolCalls) {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
        }
    }

    // MARK: - Response decoding

    @Test func decodesContentFromChoices() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"The answer is 42."}}]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        let result = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
        #expect(result == "The answer is 42.")
    }

    // MARK: - Rate limiting

    @Test func rateLimitParsesRetryAfterHeaderInSeconds() async throws {
        reset()
        StubURLProtocol.statusCode = 429
        StubURLProtocol.responseHeaders = ["Retry-After": "2"]
        StubURLProtocol.responseData = Data(#"{"error":"rate limit exceeded"}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "https://api.groq.com/openai")),
            model: "test-model",
            apiKey: "key",
            session: makeSession()
        )

        do {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
            Issue.record("Expected rateLimited to be thrown")
        } catch let OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds) {
            #expect(retryAfterSeconds == 2)
        }
    }

    @Test func rateLimitWithoutRetryAfterHeaderStillThrowsRateLimited() async throws {
        reset()
        StubURLProtocol.statusCode = 429
        StubURLProtocol.responseData = Data(#"{"error":"rate limit exceeded"}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "https://api.groq.com/openai")),
            model: "test-model",
            apiKey: "key",
            session: makeSession()
        )

        do {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
            Issue.record("Expected rateLimited to be thrown")
        } catch let OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds) {
            #expect(retryAfterSeconds == nil)
        }
    }

    @Test func rateLimitedErrorDescriptionIncludesRoundedUpSecondCount() {
        let error = OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds: 7.2)
        #expect(error.errorDescription == "Rate limit reached. Try again in 8 seconds.")
    }

    @Test func rateLimitedErrorDescriptionSingularizesOneSecond() {
        let error = OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds: 1)
        #expect(error.errorDescription == "Rate limit reached. Try again in 1 second.")
    }

    @Test func rateLimitedErrorDescriptionWithoutRetryAfterIsGeneric() {
        let error = OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds: nil)
        #expect(error.errorDescription == "Rate limit reached. Try again shortly.")
    }

    // MARK: - Error paths

    @Test func throwsOnNonSuccessStatus() async throws {
        reset()
        StubURLProtocol.statusCode = 500
        StubURLProtocol.responseData = Data(#"{"error":"boom"}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        await #expect(throws: (any Error).self) {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
        }
    }

    @Test func throwsOnMalformedJSON() async throws {
        reset()
        StubURLProtocol.responseData = Data("not json at all".utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        await #expect(throws: (any Error).self) {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
        }
    }

    @Test func throwsWhenChoicesAreEmpty() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[]}"#.utf8)

        let client = try OpenAICompatibleChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        await #expect(throws: (any Error).self) {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
        }
    }
}

/// `URLRequest.httpBody` is nil once handed to `URLSession` (it moves into an
/// `httpBodyStream`); `URLProtocol`'s intercepted request still exposes the original
/// body since we never round-trip through the network, but pulling it back out
/// consistently across the sync/stream cases needs a small helper.
extension URLRequest {
    func httpBodyData() -> Data? {
        if let body = httpBody {
            return body
        }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data
    }
}
