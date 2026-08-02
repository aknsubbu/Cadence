//
//  RotatingAPIKeyChatClient.swift
//  Cadence
//
//  AI features, Tier 3 (multi-key BYOK rate-limit failover). Wraps a provider's ordered
//  list of API keys (AIModelSettingsStore.apiKeys) and fails over to the next one when
//  the current key comes back rate-limited — so one key hitting its daily/hourly quota
//  doesn't take chat down entirely as long as another configured key still has room.
//
//  A PLAIN STRUCT, NOT AN ACTOR: `OpenAICompatibleChatClient` (which this wraps) is
//  already a zero-mutable-state struct, and there's nothing here for actor isolation to
//  protect either — all cross-call mutable state (which key is currently cooling down,
//  and until when) lives in `APIKeyCooldownStore` (UserDefaults-backed), not in this
//  type's own memory. That's deliberate: both call sites that construct a chat client
//  (SidebarChatView per-send, CadenceApp at launch) build a fresh instance every time,
//  so in-memory state here would be discarded before it could ever matter — persistence
//  has to live outside the instance or "remembers a key is spent" wouldn't be true
//  across messages, let alone across a relaunch.
//
//  ROTATION IS SCOPED TO RATE LIMITS ONLY: `OpenAICompatibleChatClient.ClientError
//  .rateLimited` is the one error that advances to the next key. Every other error
//  (malformed request, invalid response, a genuinely revoked/bad key surfacing as
//  `.httpError`) propagates immediately from the first key tried — those aren't fixed
//  by trying a different key, and silently masking them behind a rotation attempt would
//  make real configuration problems harder to notice, not easier.
//
//  ERROR CONTRACT PRESERVED: when every key is currently cooling down, this rethrows the
//  SAME `OpenAICompatibleChatClient.ClientError.rateLimited` case (with the soonest
//  expiry across all keys) rather than a new wrapper-level error type — this is what
//  keeps `ChatSessionModel.errorMessage(for:)`'s `as? OpenAICompatibleChatClient
//  .ClientError` cast working unchanged; nothing downstream needs to know rotation
//  exists at all.
//

import Foundation

struct RotatingAPIKeyChatClient: ChatCompletionClient {
    private let endpoint: URL
    private let model: String
    private let provider: AIProvider
    private let apiKeys: [String]
    private let session: URLSession
    private let cooldownStore: APIKeyCooldownStore

    /// Cooldown length applied when a provider returns 429 with NO `Retry-After` header.
    /// Kept short and conservative rather than guessing "a day": Groq (this app's
    /// primary cloud provider) always sends `Retry-After`, so a real daily-quota
    /// exhaustion is expected to report its own long, accurate reset time via that
    /// header and use it directly — this default only covers a provider that rate-limits
    /// without saying for how long, where assuming the worst would over-penalize what
    /// might just be a transient limit. Adjust here if that assumption doesn't hold for
    /// a provider in practice.
    static let defaultCooldownWhenNoRetryAfterHeader: TimeInterval = 60

    init(
        endpoint: URL,
        model: String,
        provider: AIProvider,
        apiKeys: [String],
        session: URLSession = .shared,
        cooldownStore: APIKeyCooldownStore = APIKeyCooldownStore()
    ) {
        self.endpoint = endpoint
        self.model = model
        self.provider = provider
        self.apiKeys = apiKeys
        self.session = session
        self.cooldownStore = cooldownStore
    }

    init(
        endpoint: String,
        model: String,
        provider: AIProvider,
        apiKeys: [String],
        session: URLSession = .shared,
        cooldownStore: APIKeyCooldownStore = APIKeyCooldownStore()
    ) throws {
        guard let url = URL(string: endpoint) else {
            throw OpenAICompatibleChatClient.ClientError.malformedPayload("\"\(endpoint)\" isn't a valid URL.")
        }
        self.init(
            endpoint: url,
            model: model,
            provider: provider,
            apiKeys: apiKeys,
            session: session,
            cooldownStore: cooldownStore
        )
    }

    func complete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?
    ) async throws -> ChatCompletionOutcome {
        // No keys configured (oMLX, or a cloud provider with none entered yet) — behaves
        // exactly like the un-rotated client always did: one keyless attempt.
        guard !apiKeys.isEmpty else {
            let client = OpenAICompatibleChatClient(endpoint: endpoint, model: model, apiKey: nil, session: session)
            return try await client.complete(messages: messages, tools: tools, temperature: temperature)
        }

        let order = tryOrder()
        var soonestRetryAfter: Double?

        for key in order {
            let client = OpenAICompatibleChatClient(endpoint: endpoint, model: model, apiKey: key, session: session)
            do {
                return try await client.complete(messages: messages, tools: tools, temperature: temperature)
            } catch let OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds) {
                let cooldown = retryAfterSeconds ?? Self.defaultCooldownWhenNoRetryAfterHeader
                cooldownStore.setCooldown(until: Date().addingTimeInterval(cooldown), provider: provider.rawValue, key: key)
                soonestRetryAfter = [soonestRetryAfter, retryAfterSeconds].compactMap { $0 }.min()
                continue
            }
            // Any other error propagates immediately (see header) — not caught here.
        }

        // Every key is currently cooling down. Reuse the existing error case/contract.
        throw OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds: soonestRetryAfter)
    }

    /// Streaming counterpart to `complete`, with the SAME rotate-on-429 logic and no extra
    /// bookkeeping for "did a delta already reach the UI" — none is needed. A 429 is always
    /// detected against the HTTP response line, before `OpenAICompatibleChatClient
    /// .streamComplete` reads a single byte of the SSE body (see that method's header), so
    /// every `.rateLimited` this catches is inherently pre-stream and safe to rotate past.
    /// Any OTHER error — including one that surfaces mid-stream, after `onTextDelta` has
    /// already fired for this turn — is already excluded from this catch clause (rotation
    /// is scoped to rate limits only, per this file's header) and propagates immediately:
    /// exactly the "mid-stream failure is terminal for that turn" contract, for free.
    func streamComplete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?,
        onTextDelta: @escaping @MainActor (String) -> Void
    ) async throws -> ChatCompletionOutcome {
        guard !apiKeys.isEmpty else {
            let client = OpenAICompatibleChatClient(endpoint: endpoint, model: model, apiKey: nil, session: session)
            return try await client.streamComplete(messages: messages, tools: tools, temperature: temperature, onTextDelta: onTextDelta)
        }

        let order = tryOrder()
        var soonestRetryAfter: Double?

        for key in order {
            let client = OpenAICompatibleChatClient(endpoint: endpoint, model: model, apiKey: key, session: session)
            do {
                return try await client.streamComplete(messages: messages, tools: tools, temperature: temperature, onTextDelta: onTextDelta)
            } catch let OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds) {
                let cooldown = retryAfterSeconds ?? Self.defaultCooldownWhenNoRetryAfterHeader
                cooldownStore.setCooldown(until: Date().addingTimeInterval(cooldown), provider: provider.rawValue, key: key)
                soonestRetryAfter = [soonestRetryAfter, retryAfterSeconds].compactMap { $0 }.min()
                continue
            }
        }

        throw OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds: soonestRetryAfter)
    }

    /// Keys not currently cooling down, in configured priority order, followed by any
    /// still-cooling keys (also in order) so a call still gets attempted — with an
    /// up-to-date cooldown recorded — rather than failing outright if every key happens
    /// to be marked as cooling down but the provider would actually accept it now (a
    /// stale/overly-long local cooldown estimate shouldn't become a hard outage).
    private func tryOrder() -> [String] {
        let (available, cooling) = apiKeys.reduce(into: (available: [String](), cooling: [String]())) { result, key in
            if cooldownStore.cooldownUntil(provider: provider.rawValue, key: key) != nil {
                result.cooling.append(key)
            } else {
                result.available.append(key)
            }
        }
        return available + cooling
    }
}
