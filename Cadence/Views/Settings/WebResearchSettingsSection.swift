//
//  WebResearchSettingsSection.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4 web-research tools). Settings
//  UI for the opt-in "leaves the machine" research tools (`web_search`/`fetch_url` via
//  Tavily) — mirrors `AIModelSettingsSection`'s established pattern (own store instance,
//  `@State private var draft` fields seeded via `.onAppear`, most fields written back via
//  `.onChange`).
//
//  ONE DELIBERATE DEVIATION from that pattern: the API key field is NOT written back on
//  every keystroke. Like `AIModelSettingsSection`'s own key field, it's only persisted
//  (to Keychain) on "Save" / when a value is entered, so a key isn't written to Keychain
//  character-by-character while still being typed.
//
//  INTEGRATION NOTE: not wired into `SettingsView.swift`'s `Form` by this file — see that
//  file's one-line `WebResearchSettingsSection()` insertion.
//

import SwiftUI

struct WebResearchSettingsSection: View {
    private let store = WebResearchSettingsStore()

    @State private var isEnabled = false
    @State private var apiKeyDraft: String = ""
    @State private var apiKeySaved = false

    var body: some View {
        Section {
            Toggle("Allow Web Research", isOn: $isEnabled)
                .onChange(of: isEnabled) { _, newValue in
                    store.isEnabled = newValue
                }

            if isEnabled {
                apiKeyRow
            }
        } header: {
            Text("Web Research")
        } footer: {
            Text(footerText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            isEnabled = store.isEnabled
            apiKeySaved = store.apiKey?.isEmpty == false
        }
    }

    private var apiKeyRow: some View {
        LabeledContent("Tavily API Key") {
            HStack(spacing: 8) {
                SecureField("Tavily API Key", text: $apiKeyDraft, prompt: Text(apiKeySaved ? "Key saved (hidden)" : "Paste your Tavily API key"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200)
                Button("Save") {
                    store.apiKey = apiKeyDraft
                    apiKeySaved = !apiKeyDraft.isEmpty
                    apiKeyDraft = ""
                }
                .disabled(apiKeyDraft.isEmpty)
            }
        }
    }

    private var footerText: String {
        "When enabled, the Cadence Coach may search the web and fetch page content via Tavily using the key below (stored in the macOS Keychain, never in app preferences). This is the only way the Coach's tools reach beyond your vault — off by default."
    }
}

#Preview {
    Form {
        WebResearchSettingsSection()
    }
    .formStyle(.grouped)
}
