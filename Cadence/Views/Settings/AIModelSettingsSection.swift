//
//  AIModelSettingsSection.swift
//  Cadence
//
//  AI features, Tier 2/3 (docs/ai-features-spec.md §1, §8.1; multi-key BYOK rate-limit
//  failover). Settings UI for the chat connection: a provider picker (oMLX / Groq /
//  OpenAI / Custom — see `AIProvider`), endpoint URL, chat/embedding model names, an
//  ORDERED LIST of BYOK API keys (shown only for providers that need one), and a live
//  "is it running" status row — mirrors ObsidianSettingsSection's exact pattern (own
//  store instance, `@State private var draft` fields seeded via `.onAppear`, written
//  back via `.onChange(of:)`).
//
//  API KEYS ARE A LIST, NOT A SINGLE FIELD: `AIModelSettingsStore.apiKeys` holds keys in
//  PRIORITY order — `RotatingAPIKeyChatClient` tries them front-to-back, failing over to
//  the next one only when the current one comes back rate-limited. This is a deliberate,
//  documented departure from the single-key field's old "never read back into the UI"
//  convention: managing a list means knowing what's IN it to reorder/delete the right
//  entry, so `apiKeysDraft` IS seeded from the store on `.onAppear`. The full key is
//  still never rendered in an editable/copyable field though — each row shows only a
//  masked `••••<last 4 chars>` hint, just enough to tell rows apart. There's no
//  drag-to-reorder precedent anywhere in this app (Settings is `Form`/`Section`, not
//  `List`), so reordering uses plain up/down buttons, matching `CourseEditorView`'s
//  add/remove-row convention (trailing trash button + a bottom "Add" control) rather
//  than introducing a new list-editing pattern for one field.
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
    @State private var apiKeysDraft: [String] = []
    @State private var newKeyDraft: String = ""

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
                apiKeysSection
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
            apiKeysDraft = store.apiKeys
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
            newKeyDraft = ""
            // Switching providers means switching which key LIST is in view entirely —
            // reload from the new provider's own keys rather than carrying the old
            // provider's rows over.
            apiKeysDraft = store.apiKeys
        }
    }

    /// The ordered key list: one masked row per key (up/down reorder + delete), plus an
    /// add-a-key field at the bottom. Every mutation commits to `store.apiKeys`
    /// immediately — list edits are already one explicit user action each (tap, not a
    /// keystroke), so unlike free-text fields there's no separate Save step to wait for.
    private var apiKeysSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("API Keys")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ForEach(apiKeysDraft.indices, id: \.self) { index in
                apiKeyRow(at: index)
            }

            HStack(spacing: 8) {
                SecureField("API Key", text: $newKeyDraft, prompt: Text("Paste a new API key"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200)
                Button {
                    addKey()
                } label: {
                    Label("Add", systemImage: "plus.circle")
                }
                .disabled(newKeyDraft.isEmpty)
            }
        }
    }

    private func apiKeyRow(at index: Int) -> some View {
        HStack(spacing: 8) {
            Text("Key \(index + 1) — \(maskedHint(for: apiKeysDraft[index]))")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button {
                moveKey(at: index, offsetBy: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.plain)
            .disabled(index == 0)
            Button {
                moveKey(at: index, offsetBy: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.plain)
            .disabled(index == apiKeysDraft.count - 1)
            Button(role: .destructive) {
                removeKey(at: index)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
        }
    }

    /// Never the full key — just enough to tell rows apart when reordering/deleting.
    private func maskedHint(for key: String) -> String {
        let suffix = key.suffix(4)
        return key.count > 4 ? "••••\(suffix)" : String(repeating: "•", count: key.count)
    }

    private func addKey() {
        apiKeysDraft.append(newKeyDraft)
        newKeyDraft = ""
        store.apiKeys = apiKeysDraft
    }

    private func removeKey(at index: Int) {
        apiKeysDraft.remove(at: index)
        store.apiKeys = apiKeysDraft
    }

    private func moveKey(at index: Int, offsetBy offset: Int) {
        let target = index + offset
        guard apiKeysDraft.indices.contains(target) else { return }
        apiKeysDraft.swapAt(index, target)
        store.apiKeys = apiKeysDraft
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
                .foregroundStyle(CadenceColor.warning)
                .labelStyle(.titleAndIcon)
        }
    }

    private var footerText: String {
        switch provider {
        case .oMLX:
            "Cadence talks to oMLX, a local inference server you run yourself (like Obsidian) — it never launches or supervises it. No API key needed."
        case .groq, .openAI, .custom:
            "Bring your own key: chat requests go to \(provider.displayName)'s API using the keys below, stored in the macOS Keychain, never in app preferences. Add more than one to fail over automatically when the current one gets rate-limited — they're tried in the order listed. Embeddings stay local regardless of this choice."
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
