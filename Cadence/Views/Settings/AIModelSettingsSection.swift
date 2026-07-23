//
//  AIModelSettingsSection.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §8.1). Settings UI for the oMLX
//  connection: endpoint URL + chat/embedding model names, plus a live "is it running"
//  status row — mirrors ObsidianSettingsSection's exact pattern (own store instance,
//  `@State private var draft` fields seeded via `.onAppear`, written back via
//  `.onChange(of:)`).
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
    @State private var chatEndpointDraft: String = ""
    @State private var chatModelDraft: String = ""
    @State private var embeddingModelDraft: String = ""

    var body: some View {
        Section {
            LabeledContent("Chat Endpoint") {
                TextField("Chat Endpoint", text: $chatEndpointDraft, prompt: Text("http://127.0.0.1:9876"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .disableAutocorrection(true)
                    .onChange(of: chatEndpointDraft) { _, newValue in
                        store.chatEndpoint = newValue
                    }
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
            Text("AI (oMLX)")
        } footer: {
            Text("Cadence talks to oMLX, a local inference server you run yourself (like Obsidian) — it never launches or supervises it. Point this at oMLX's OpenAI-compatible endpoint and the model names it's serving.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            chatEndpointDraft = store.chatEndpoint
            chatModelDraft = store.chatModel
            embeddingModelDraft = store.embeddingModel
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
}

#Preview {
    Form {
        AIModelSettingsSection()
    }
    .formStyle(.grouped)
    .environment(AIAvailabilityManager())
}
