//
//  AIModelSettingsSection.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §8.1). Settings UI for the chat
//  connection: a provider picker (oMLX / Groq / OpenAI / Custom — see `AIProvider`),
//  endpoint URL, chat/embedding model names, a BYOK API key field (shown only for
//  providers that need one), and a live "is it running" status row — mirrors
//  ObsidianSettingsSection's exact pattern (own store instance, `@State private var
//  draft` fields seeded via `.onAppear`, written back via `.onChange(of:)`).
//
//  The API key draft is intentionally NOT written back on every keystroke like the
//  other fields — it's only persisted (to Keychain, via `AIModelSettingsStore.apiKey`)
//  when the field loses focus or the user hits "Save Key", so a key isn't written to
//  Keychain character-by-character while still being typed.
//
//  INTEGRATION NOTE: this view reads `AIAvailabilityManager` via
//  `@Environment(AIAvailabilityManager.self)`. It is NOT wired into
//  `CadenceApp.swift`'s environment injection or into `SettingsView.swift` by this
//  file — that one-line insertion (`.environment(AIAvailabilityManager())` on the app
//  shell, and `AIModelSettingsSection()` in the Settings form) is a separate
//  integration step and must not be skipped.
//

import SwiftUI

struct AIModelSettingsSection: View {
    @Environment(AIAvailabilityManager.self) private var availability

    private let store = AIModelSettingsStore()
    @State private var provider: AIProvider = .oMLX
    @State private var chatEndpointDraft: String = ""
    @State private var chatModelDraft: String = ""
    @State private var embeddingModelDraft: String = ""
    @State private var apiKeyDraft: String = ""
    @State private var apiKeySaved = false

    var body: some View {
        Section {
            providerPicker

            LabeledContent("Chat Endpoint") {
                TextField("Chat Endpoint", text: $chatEndpointDraft, prompt: Text("http://127.0.0.1:9876"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .disableAutocorrection(true)
                    .disabled(provider != .custom)
                    .onChange(of: chatEndpointDraft) { _, newValue in
                        store.chatEndpoint = newValue
                    }
            }

            if provider.requiresAPIKey {
                apiKeyRow
            }

            LabeledContent("Chat Model") {
                TextField("Chat Model", text: $chatModelDraft, prompt: Text("Model name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .disableAutocorrection(true)
                    .onChange(of: chatModelDraft) { _, newValue in
                        store.chatModel = newValue
                    }
            }

            LabeledContent("Embedding Model") {
                TextField("Embedding Model", text: $embeddingModelDraft, prompt: Text("Model name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .disableAutocorrection(true)
                    .onChange(of: embeddingModelDraft) { _, newValue in
                        store.embeddingModel = newValue
                    }
            }

            statusRow
        } header: {
            Text("AI")
        } footer: {
            Text(footerText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            provider = store.provider
            chatEndpointDraft = store.chatEndpoint
            chatModelDraft = store.chatModel
            embeddingModelDraft = store.embeddingModel
            apiKeySaved = store.apiKey?.isEmpty == false
        }
    }

    private var providerPicker: some View {
        Picker("Provider", selection: $provider) {
            ForEach(AIProvider.allCases) { option in
                Text(option.displayName).tag(option)
            }
        }
        .onChange(of: provider) { _, newValue in
            store.provider = newValue
            // Prefill the endpoint from the preset when one exists; leave it alone for
            // `.custom` so any endpoint the user already typed survives switching to it.
            if let preset = newValue.defaultEndpoint {
                chatEndpointDraft = preset
                store.chatEndpoint = preset
            }
            apiKeyDraft = ""
            apiKeySaved = store.apiKey?.isEmpty == false
        }
    }

    private var apiKeyRow: some View {
        LabeledContent("API Key") {
            HStack(spacing: 8) {
                SecureField("API Key", text: $apiKeyDraft, prompt: Text(apiKeySaved ? "Key saved (hidden)" : "Paste your API key"))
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

    private var statusRow: some View {
        LabeledContent("Status") {
            HStack(spacing: 8) {
                statusLabel
                Button("Check Now") {
                    Task { await availability.refresh(store: store) }
                }
            }
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch availability.state {
        case .unknown:
            Text("Not checked")
                .foregroundStyle(.secondary)

        case .checking:
            ProgressView()
                .controlSize(.small)

        case .available:
            Label("Running", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)

        case let .unavailable(reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .labelStyle(.titleAndIcon)
        }
    }

    private var footerText: String {
        switch provider {
        case .oMLX:
            "Cadence talks to oMLX, a local inference server you run yourself (like Obsidian) — it never launches or supervises it. No API key needed."
        case .groq, .openAI, .custom:
            "Bring your own key: chat requests go to \(provider.displayName)'s API using the key below, which is stored in the macOS Keychain, never in app preferences. Embeddings stay local regardless of this choice."
        }
    }
}

#Preview {
    Form {
        AIModelSettingsSection()
    }
    .formStyle(.grouped)
    .environment(AIAvailabilityManager())
}
