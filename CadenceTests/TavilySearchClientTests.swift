//
//  TavilySearchClientTests.swift
//  CadenceTests
//
//  Exercises TavilySearchClient's request/response handling without any real network
//  call, via `HTTPStub` — a per-call stub safe to run concurrently with other suites
//  (see that file's header for why it isn't the single-shared-static-state pattern
//  `OpenAICompatibleChatClientTests` uses).
//

@testable import Cadence
import Foundation
import Testing

struct TavilySearchClientTests {
    // MARK: - search

    @Test func searchPostsExpectedRequestShape() async throws {
        let (session, lastRequest) = HTTPStub.makeSession(response: .init(data: Data(#"{"results":[]}"#.utf8)))

        let client = TavilySearchClient(apiKey: "tvly-test", session: session)
        _ = try await client.search(query: "backprop", maxResults: 3)

        let request = try #require(lastRequest())
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.tavily.com/search")

        let bodyData = try #require(request.httpBodyData())
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["api_key"] as? String == "tvly-test")
        #expect(json["query"] as? String == "backprop")
        #expect(json["max_results"] as? Int == 3)
    }

    @Test func searchParsesResultsFromResponse() async throws {
        let responseData = Data(#"""
        {"results":[
            {"title":"Backprop explained","url":"https://example.com/a","content":"Gradient stuff."},
            {"title":"Another","url":"https://example.com/b","content":"More text."}
        ]}
        """#.utf8)
        let (session, _) = HTTPStub.makeSession(response: .init(data: responseData))

        let client = TavilySearchClient(apiKey: "tvly-test", session: session)
        let results = try await client.search(query: "backprop")

        #expect(results.count == 2)
        #expect(results[0].title == "Backprop explained")
        #expect(results[0].url == "https://example.com/a")
        #expect(results[0].content == "Gradient stuff.")
    }

    @Test func searchThrowsOnNonSuccessStatus() async throws {
        let (session, _) = HTTPStub.makeSession(response: .init(
            statusCode: 401,
            data: Data(#"{"error":"unauthorized"}"#.utf8)
        ))

        let client = TavilySearchClient(apiKey: "bad-key", session: session)

        await #expect(throws: (any Error).self) {
            _ = try await client.search(query: "backprop")
        }
    }

    // MARK: - extract

    @Test func extractPostsExpectedRequestShape() async throws {
        let (session, lastRequest) = HTTPStub.makeSession(response: .init(
            data: Data(#"{"results":[{"url":"https://example.com/a","raw_content":"hi"}]}"#.utf8)
        ))

        let client = TavilySearchClient(apiKey: "tvly-test", session: session)
        _ = try await client.extract(url: "https://example.com/a")

        let request = try #require(lastRequest())
        #expect(request.url?.absoluteString == "https://api.tavily.com/extract")

        let bodyData = try #require(request.httpBodyData())
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["api_key"] as? String == "tvly-test")
        #expect(json["urls"] as? [String] == ["https://example.com/a"])
    }

    @Test func extractReturnsRawContentFromResponse() async throws {
        let (session, _) = HTTPStub.makeSession(response: .init(
            data: Data(#"{"results":[{"url":"https://example.com/a","raw_content":"The full page text."}]}"#.utf8)
        ))

        let client = TavilySearchClient(apiKey: "tvly-test", session: session)
        let content = try await client.extract(url: "https://example.com/a")
        #expect(content == "The full page text.")
    }

    @Test func extractThrowsWhenURLFailed() async throws {
        let (session, _) = HTTPStub.makeSession(response: .init(
            data: Data(#"""
            {"results":[],"failed_results":[{"url":"https://example.com/a","error":"timeout"}]}
            """#.utf8)
        ))

        let client = TavilySearchClient(apiKey: "tvly-test", session: session)

        await #expect(throws: (any Error).self) {
            _ = try await client.extract(url: "https://example.com/a")
        }
    }
}
