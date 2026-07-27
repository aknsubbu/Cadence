//
//  HTTPStub.swift
//  CadenceTests
//
//  A per-call `URLProtocol` stub for tests exercising HTTP clients (`TavilySearchClient`,
//  the web-research `CoachTool`s) without any real network call.
//
//  DELIBERATELY NOT a single shared static-mutable "last request / current response"
//  (the pattern `OpenAICompatibleChatClientTests`' own private `StubURLProtocol` uses,
//  safe there only because it's the sole consumer of its state and marks its suite
//  `.serialized`): Swift Testing parallelizes across DIFFERENT suites by default —
//  `.serialized` only serializes tests *within* one suite — so a second/third suite
//  sharing one global "current stub" would race with it whenever the scheduler happened
//  to run both suites' network-stubbing tests concurrently (observed empirically while
//  building this). Every stub here is instead keyed by a random per-call token carried
//  as a request header via `URLSessionConfiguration.httpAdditionalHeaders`, so
//  concurrently-running tests — in this suite, another suite, doesn't matter — never
//  share mutable state and can't race.
//

import Foundation

final class HTTPStub: URLProtocol, @unchecked Sendable {
    struct Response {
        var statusCode: Int = 200
        var headers: [String: String] = [:]
        var data: Data = .init()
        var error: Error?

        init(statusCode: Int = 200, headers: [String: String] = [:], data: Data = Data(), error: Error? = nil) {
            self.statusCode = statusCode
            self.headers = headers
            self.data = data
            self.error = error
        }
    }

    private static let tokenHeader = "X-Cadence-Test-Stub-Token"
    private static let lock = NSLock()
    private static var responses: [String: Response] = [:]
    private static var responseQueues: [String: [Response]] = [:]
    private static var lastRequests: [String: URLRequest] = [:]
    private static var requestCounts: [String: Int] = [:]

    /// Builds an isolated `URLSession` that returns `response` for every request sent
    /// through it, plus an accessor for the last request it intercepted. Scoped entirely
    /// to the returned session via a unique token — no state shared with any other call
    /// to this function, in this test or any other.
    static func makeSession(response: Response) -> (session: URLSession, lastRequest: () -> URLRequest?) {
        let token = UUID().uuidString
        lock.lock()
        responses[token] = response
        lock.unlock()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HTTPStub.self]
        configuration.httpAdditionalHeaders = [tokenHeader: token]
        let session = URLSession(configuration: configuration)

        return (session, {
            lock.lock()
            defer { lock.unlock() }
            return lastRequests[token]
        })
    }

    /// Like `makeSession(response:)`, but returns `responses` in call order (sticking on
    /// the last one once exhausted) — for tests exercising a client that makes several
    /// sequential requests over ONE shared session expecting different outcomes each
    /// time (e.g. `RotatingAPIKeyChatClient` trying key 1, getting rate-limited, then
    /// trying key 2). Also exposes a request counter, since these tests care how many
    /// attempts were made, not just the last one.
    static func makeSession(
        responses queue: [Response]
    ) -> (session: URLSession, requestCount: () -> Int, lastRequest: () -> URLRequest?) {
        let token = UUID().uuidString
        lock.lock()
        responseQueues[token] = queue
        requestCounts[token] = 0
        lock.unlock()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HTTPStub.self]
        configuration.httpAdditionalHeaders = [tokenHeader: token]
        let session = URLSession(configuration: configuration)

        return (
            session,
            {
                lock.lock()
                defer { lock.unlock() }
                return requestCounts[token] ?? 0
            },
            {
                lock.lock()
                defer { lock.unlock() }
                return lastRequests[token]
            }
        )
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: tokenHeader) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.tokenHeader) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        Self.lock.lock()
        let response = Self.nextResponse(forToken: token)
        Self.lastRequests[token] = request
        Self.lock.unlock()

        guard let response else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        if let error = response.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }

        var headers = response.headers
        headers["Content-Type"] = headers["Content-Type"] ?? "application/json"
        guard let http = HTTPURLResponse(
            url: request.url ?? URL(string: "https://stub.invalid")!,
            statusCode: response.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// Caller must hold `lock`. Advances and returns from `responseQueues[token]` if
    /// this token was created via `makeSession(responses:)` (sticking on the last entry
    /// once exhausted, incrementing `requestCounts` each call); falls back to the
    /// single-response map from `makeSession(response:)` otherwise.
    private static func nextResponse(forToken token: String) -> Response? {
        requestCounts[token, default: 0] += 1
        if var queue = responseQueues[token], !queue.isEmpty {
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            responseQueues[token] = queue
            return next
        }
        return responses[token]
    }
}
