//
//  AIAPIKeyStore.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.5). BYOK cloud provider API
//  keys, stored in the macOS Keychain — NEVER UserDefaults, unlike the rest of the AI
//  settings (`AIModelSettingsStore`). A key is a credential, not app-local config; this
//  mirrors CLAUDE.md's existing stance that credentials are never stored by the app in
//  a plain preference file (see the git-push credential note in the spec) — Keychain is
//  the one place that principle bends, since BYOK has no alternative to storing SOME
//  secret somewhere, and Keychain is the system-provided, encrypted, per-user place to
//  do it (not a new third-party dependency).
//
//  One item per `account` string, so switching between accounts in Settings doesn't
//  clobber a previously-entered key for another account. Originally keyed strictly by
//  `AIProvider` (one account per chat provider); generalized to a plain `String` account
//  identifier (AI features, Tier 3, docs/ai-features-spec.md §3.6/§4 web-research tools)
//  so a non-chat credential — the Tavily key, under the `"tavily"` account — can share
//  this same Keychain-backed store instead of needing a second wrapper or polluting
//  `AIProvider` with a non-chat case. Existing chat callers pass `provider.rawValue`
//  explicitly, so on-disk Keychain accounts are byte-identical to before this change.
//
//  `nonisolated` + `@unchecked Sendable`: Keychain Services (`Security` framework) is
//  itself thread-safe; this type holds no mutable state of its own.
//

import Foundation
import Security

final nonisolated class AIAPIKeyStore: @unchecked Sendable {
    private let service: String

    init(service: String = "com.aknsubbu.Cadence.ai.apiKey") {
        self.service = service
    }

    /// Reads the stored key for `account`, or `nil` if none is set.
    func apiKey(for account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Sets (or clears, when `key` is `nil`/empty) the stored key for `account`.
    func setAPIKey(_ key: String?, for account: String) {
        guard let key, !key.isEmpty else {
            SecItemDelete(baseQuery(account: account) as CFDictionary)
            return
        }

        let data = Data(key.utf8)
        if apiKey(for: account) != nil {
            let update = [kSecValueData as String: data]
            SecItemUpdate(baseQuery(account: account) as CFDictionary, update as CFDictionary)
        } else {
            var insert = baseQuery(account: account)
            insert[kSecValueData as String] = data
            SecItemAdd(insert as CFDictionary, nil)
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
