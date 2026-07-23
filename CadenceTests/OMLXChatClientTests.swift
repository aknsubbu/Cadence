//
//  OMLXChatClientTests.swift
//  CadenceTests
//
//  Exercises OMLXChatClient's request/response handling without any real network
//  call, via a stubbed `URLProtocol` registered on an isolated `URLSession` — the
//  first HTTP-stubbing precedent in this codebase, since HTTP is entirely new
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

        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://127.0.0.1:9876")!,
            statusCode: Self.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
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
struct OMLXChatClientTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func reset() {
        StubURLProtocol.lastRequest = nil
        StubURLProtocol.responseData = Data()
        StubURLProtocol.statusCode = 200
        StubURLProtocol.failWithError = nil
    }

    // MARK: - Request shape

    @Test func postsToChatCompletionsEndpointWithExpectedBody() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)

        let client = try OMLXChatClient(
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

        let client = try OMLXChatClient(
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

    // MARK: - Response decoding

    @Test func decodesContentFromChoices() async throws {
        reset()
        StubURLProtocol.responseData = Data(#"{"choices":[{"message":{"content":"The answer is 42."}}]}"#.utf8)

        let client = try OMLXChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "test-model",
            session: makeSession()
        )

        let result = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], temperature: nil)
        #expect(result == "The answer is 42.")
    }

    // MARK: - Error paths

    @Test func throwsOnNonSuccessStatus() async throws {
        reset()
        StubURLProtocol.statusCode = 500
        StubURLProtocol.responseData = Data(#"{"error":"boom"}"#.utf8)

        let client = try OMLXChatClient(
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

        let client = try OMLXChatClient(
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

        let client = try OMLXChatClient(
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
