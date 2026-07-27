//
//  AIAvailabilityManager.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §8.1): "a live 'is it running'
//  check" for oMLX, since it's an external app (like Obsidian) Cadence never launches
//  or supervises. Mirrors CalendarSyncManager's shape — a single canonical MainActor
//  `@Observable` polled by its Settings section, with the actual
//  decision/status-mapping kept dumb here since there's no meaningful logic to
//  unit-test separately (unlike DeadlineCalendarSync's permission rules).
//
//  This is a soft status check, not a hard dependency: `refresh` never throws — chat
//  features degrade gracefully (a clear "unavailable" message) rather than crashing
//  when oMLX isn't running.
//

import Foundation
import Observation

@MainActor
@Observable
final class AIAvailabilityManager {
    enum AvailabilityState: Equatable {
        case unknown
        case checking
        case available
        case unavailable(reason: String)
    }

    private(set) var state: AvailabilityState = .unknown

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 4
            configuration.timeoutIntervalForResource = 4
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Checks whether the currently-configured chat provider is reachable right now.
    /// For BYOK cloud providers this also validates the API key (a bad/missing key
    /// surfaces as an HTTP 401/403, reported the same as any other non-2xx status).
    /// Always completes into `.available` or `.unavailable(reason:)` — never throws,
    /// since callers just read `state` afterward rather than handling an error.
    func refresh(store: AIModelSettingsStore) async {
        state = .checking

        let config = store.currentChatConfig()
        guard let base = URL(string: config.endpoint) else {
            state = .unavailable(reason: "Invalid endpoint URL")
            return
        }
        if store.provider.requiresAPIKey, config.apiKeys.isEmpty {
            state = .unavailable(reason: "No API key set")
            return
        }

        // Health check only needs to confirm the provider is reachable and SOME key
        // works — it probes with the first configured key, not full rotation; a bad
        // first key surfaces as an HTTP 401/403 here same as before, which is accurate
        // (the rotating client itself is what falls back to other keys during real use).
        let modelsURL = base.appendingPathComponent("v1/models")
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        if let apiKey = config.apiKeys.first, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                state = .unavailable(reason: "No response")
                return
            }
            if (200 ..< 300).contains(http.statusCode) {
                state = .available
            } else {
                state = .unavailable(reason: "HTTP \(http.statusCode)")
            }
        } catch {
            state = .unavailable(reason: "Connection failed")
        }
    }
}
