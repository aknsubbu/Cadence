//
//  CadenceApp.swift
//  Cadence
//
//  App entry point. Owns the SwiftData container (two configurations, see
//  PersistenceController) and the shared VaultManager/CalendarSyncManager,
//  injecting them plus the Sprint 5 version-control stack (VaultChangePublisher +
//  VersionControlModel) and the Sprint 7 NotificationManager into the
//  environment for every view/scene.
//
//  Two scenes share one `modelContainer`: the main `WindowGroup` (given an
//  explicit id so the menu bar's "Open Cadence" button can focus it via
//  `openWindow(id:)`) and Sprint 7's `MenuBarExtra`, which needs the same
//  container applied to it directly — a scene's `@Query` views only see a
//  container that scene itself was given, not one attached to a sibling scene.
//
//  `MenuBarExtra`'s `label:` closure (the status-bar icon) is hosted as the
//  NSStatusItem's button, outside the normal scene view hierarchy the
//  `.modelContainer` scene modifier injects into — its `@Query` fires before
//  that environment reaches it, logging "Set a .modelContext in view's
//  environment to use Query" at launch. Applying `.modelContainer` directly
//  to both the `label:` and `content:` views (not just the scene) works
//  around this; it's a cheap re-injection of the same container, not a new
//  store.
//

import HuggingFace
import MLXHuggingFace
import MLXLMCommon
import SwiftData
import SwiftUI
import Tokenizers
import UserNotifications

@main
struct CadenceApp: App {
    @State private var vaultManager: VaultManager
    @State private var calendarSyncManager = CalendarSyncManager()
    @State private var changePublisher: VaultChangePublisher
    @State private var versionControl: VersionControlModel
    @State private var notesIndex: NotesIndexModel
    @State private var notificationManager: NotificationManager
    @State private var aiAvailability = AIAvailabilityManager()
    @State private var academicCalendar = AcademicCalendarStore()
    @State private var coachRequests = CoachRequestBridge()
    private let modelContainer: SwiftData.ModelContainer

    init() {
        let container: SwiftData.ModelContainer
        do {
            container = try PersistenceController.makeContainer()
        } catch {
            // The local store is unrecoverable at launch. This is loud (a crash),
            // never a silent fallback to an in-memory store that would drop data.
            fatalError("Cadence could not open its data store: \(error)")
        }
        modelContainer = container

        let vault = VaultManager()
        let publisher = VaultChangePublisher()
        let versionControlModel = VersionControlModel(
            vaultManager: vault,
            modelContext: container.mainContext,
            publisher: publisher
        )
        // AI features (§3.1, §3.5): real chat client + in-process embedder. Chat is
        // BYOK — the configured provider (oMLX locally, or Groq/OpenAI/custom via one or
        // more API keys in Keychain) and its resolved endpoint/model/keys all come from
        // the same UserDefaults-backed settings a user configures in Settings > AI.
        // `RotatingAPIKeyChatClient` fails over across multiple configured keys on rate
        // limit (empty/one key behaves exactly like the plain client always did). A
        // bad/empty endpoint just means no chat client (`try?`) — the inferred-tag
        // fallback and sidebar chat degrade to unavailable rather than crashing
        // launch; embedding always stays local/MLX regardless of chat provider.
        let aiSettings = AIModelSettingsStore()
        let chatConfig = aiSettings.currentChatConfig()
        let chatClient = try? RotatingAPIKeyChatClient(
            endpoint: chatConfig.endpoint,
            model: chatConfig.model,
            provider: aiSettings.provider,
            apiKeys: chatConfig.apiKeys
        )
        let embedder = MLXTextEmbedder(
            modelId: aiSettings.embeddingModel,
            downloader: #hubDownloader(),
            tokenizerLoader: #huggingFaceTokenizerLoader()
        )
        let notesIndexModel = NotesIndexModel(
            vaultManager: vault,
            modelContext: container.mainContext,
            embedder: embedder,
            chatClient: chatClient
        )
        let notificationManagerModel = NotificationManager(modelContext: container.mainContext)
        notificationManagerModel.subscribeToVaultChanges(publisher)

        _vaultManager = State(initialValue: vault)
        _changePublisher = State(initialValue: publisher)
        _versionControl = State(initialValue: versionControlModel)
        _notesIndex = State(initialValue: notesIndexModel)
        _notificationManager = State(initialValue: notificationManagerModel)
    }

    var body: some Scene {
        WindowGroup(id: AppSection.mainWindowID) {
            RootView()
                .environment(vaultManager)
                .environment(calendarSyncManager)
                .environment(changePublisher)
                .environment(versionControl)
                .environment(notesIndex)
                .environment(notificationManager)
                .environment(aiAvailability)
                .environment(academicCalendar)
                .environment(coachRequests)
                // Populate an empty store from the vault's own files before anything
                // else runs. This is the fresh-clone case: without it, cloning the vault
                // onto a second Mac opens an empty app despite every course, deadline and
                // topic sitting right there on disk. Deliberately only when the store is
                // empty — a full disk-wins import on every launch would revert whatever
                // was edited in-app since the last export pass.
                .task(id: vaultManager.currentVaultURL) { importVaultIfStoreIsEmpty() }
                // Keyed to the vault URL, not fired once: the folder can be chosen or
                // changed at any time from Settings. A launch-only reload would serve the
                // previous vault's no-class days until relaunch — and, on the fresh-clone
                // path, would have run against no vault at all and never read the file.
                .task(id: vaultManager.currentVaultURL) {
                    academicCalendar.reload(vaultURL: vaultManager.currentVaultURL)
                }
                .task { versionControl.activate() }
                .task { notesIndex.activate() }
                .task { await notificationManager.activate() }
                .task { await aiAvailability.refresh(store: AIModelSettingsStore()) }
                // Theme.swift is a dark-only palette (spec §3.10: "Dark mode as
                // default theme"); pinning the color scheme stops system chrome
                // (scrollbars, native controls) from clashing when the Mac is set
                // to light mode. No appearance picker — dark is the only theme.
                .preferredColorScheme(.dark)
        }
        .modelContainer(modelContainer)

        // Settings lives in the standard ⌘, scene rather than as a sidebar row.
        // Every environment object the settings sections read has to be injected
        // here too — a Settings scene does NOT inherit the WindowGroup's
        // environment, so omitting one crashes on open rather than degrading.
        Settings {
            SettingsView()
                .environment(vaultManager)
                .environment(calendarSyncManager)
                .environment(changePublisher)
                .environment(versionControl)
                .environment(notesIndex)
                .environment(notificationManager)
                .environment(aiAvailability)
                .environment(academicCalendar)
                .modelContainer(modelContainer)
                .preferredColorScheme(.dark)
        }

        MenuBarExtra {
            MenuBarContentView()
                .environment(academicCalendar)
                .modelContainer(modelContainer)
                .preferredColorScheme(.dark)
        } label: {
            MenuBarLabel()
                .modelContainer(modelContainer)
        }
        .menuBarExtraStyle(.window)
        .modelContainer(modelContainer)
    }

    /// Best-effort: a vault that isn't configured yet, or files that can't be parsed, must
    /// not stop the app from opening. The user can always run the import explicitly from
    /// Settings, where failures are actually reportable.
    @MainActor
    private func importVaultIfStoreIsEmpty() {
        guard let vaultURL = vaultManager.currentVaultURL else { return }
        try? VaultImporter.importIfStoreIsEmpty(vaultURL: vaultURL, modelContext: modelContainer.mainContext)
    }
}

/// The menu bar item's title view: an SF Symbol plus the due-today count (spec
/// §3.7). Kept minimal and `@Query`-driven, mirroring `MenuBarContentView`.
///
/// Deliberately NOT a `TimelineView`: the due-today count only needs to update
/// when the underlying data changes (already driven by `@Query`), not once a
/// second/minute. A `TimelineView(.periodic(from: .now, ...))` re-captures a
/// fresh `.now` every time `MenuBarExtraController` re-renders the status item
/// (which SwiftUI does eagerly for menu bar buttons), which recreates the
/// schedule and fires again immediately — a busy-render loop that pins the
/// main thread and starves app launch. The popover's live countdown lives in
/// `MenuBarContentView` instead, which doesn't have this constraint.
private struct MenuBarLabel: View {
    @Query(sort: \Course.name) private var courses: [Course]
    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    var body: some View {
        let summary = MenuBarSummaryBuilder.summary(
            courses: UpcomingSession.all(from: courses),
            deadlines: deadlines.map(DeadlineSnapshot.init),
            topics: topics.map(ReviewTopicSnapshot.init),
            now: .now
        )
        Label {
            Text(summary.dueTodayCount > 0 ? "\(summary.dueTodayCount)" : "")
        } icon: {
            Image(systemName: "graduationcap.fill")
        }
    }
}
