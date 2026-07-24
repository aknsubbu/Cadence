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
//  One item per provider (`account` = `AIProvider.rawValue`), so switching between
//  providers in Settings doesn't clobber a previously-entered key for another provider.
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

    /// Reads the stored key for `provider`, or `nil` if none is set.
    func apiKey(for provider: AIProvider) -> String? {
        var query = baseQuery(account: provider.rawValue)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Sets (or clears, when `key` is `nil`/empty) the stored key for `provider`.
    func setAPIKey(_ key: String?, for provider: AIProvider) {
        let account = provider.rawValue
        guard let key, !key.isEmpty else {
            SecItemDelete(baseQuery(account: account) as CFDictionary)
            return
        }

        let data = Data(key.utf8)
        if apiKey(for: provider) != nil {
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
