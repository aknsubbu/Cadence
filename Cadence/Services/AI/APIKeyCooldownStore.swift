//
//  APIKeyCooldownStore.swift
//  Cadence
//
//  AI features, Tier 3 (multi-key BYOK rate-limit failover). Remembers which API key
//  in a provider's list is currently rate-limited and until when — the piece that makes
//  failover actually stick across messages and app relaunches, not just within one
//  `RotatingAPIKeyChatClient.complete` call. A chat client is constructed fresh on every
//  send (see SidebarChatView/CadenceApp) and once at launch, so any cooldown state kept
//  only in the client instance would be reborn empty every time — the next message
//  would re-probe an already-exhausted key and eat another wasted 429 before failing
//  over again. This store is what lets that be remembered instead.
//
//  UserDefaults-backed, mirroring AIModelSettingsStore's pattern — this is app-local
//  bookkeeping, not a credential (the key itself is never stored here, only a SHA-256
//  hash of it, so no key material sits in UserDefaults).
//
//  Keyed by (provider, hash of the key) — NOT by list index/position. A key's cooldown
//  must survive the user reordering or deleting OTHER keys in Settings; keying by index
//  would silently reattach a cooldown to the wrong key the moment the list changes.
//

import CryptoKit
import Foundation

final nonisolated class APIKeyCooldownStore: @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `nil` if this key has no recorded cooldown, or its cooldown has already expired
    /// (expired entries are read as `nil` rather than requiring a separate cleanup pass).
    func cooldownUntil(provider: String, key: String) -> Date? {
        guard let interval = defaults.object(forKey: storageKey(provider: provider, key: key)) as? Double else {
            return nil
        }
        let until = Date(timeIntervalSince1970: interval)
        return until > .now ? until : nil
    }

    /// Records that `key` shouldn't be tried again until `until`. Overwrites any prior
    /// cooldown for the same key (a fresh 429 always wins, whichever direction it moves
    /// the deadline).
    func setCooldown(until: Date, provider: String, key: String) {
        defaults.set(until.timeIntervalSince1970, forKey: storageKey(provider: provider, key: key))
    }

    /// Stable, non-reversible identifier for `key` — SHA-256 hex, same construction
    /// `NoteSearchIndex.namespaceHash` already uses elsewhere in this codebase.
    private func storageKey(provider: String, key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "com.aknsubbu.Cadence.ai.keyCooldown.\(provider).\(hex)"
    }
}
