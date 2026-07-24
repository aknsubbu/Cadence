//
//  RootView.swift
//  Cadence
//
//  The app shell: a sidebar of AppSection cases driving a detail column. Every
//  section is an empty-state stub in Sprint 0 except Settings (functional v0).
//
//  AI features (§3.5): the sidebar chat is a toggleable right-hand column at THIS
//  level, not a per-tab view, so it stays open across any section. Deliberately an
//  `HSplitView` (mirroring NotesView's own list/detail split), NOT SwiftUI's
//  `.inspector` — `.inspector` grows the WINDOW by the panel's width when there
//  isn't slack to give up, which reads as "the window just got bigger" rather than
//  spec §3.5's "toggles open alongside whatever else is on screen, doesn't take
//  over the window." `HSplitView` reflows within whatever window size is already
//  on screen (shrinking the main content column to make room) and gives the user
//  a draggable divider; the window itself only changes size if the user resizes it.
//

import SwiftData
import SwiftUI

struct RootView: View {
    @State private var selection: AppSection? = .today
    @State private var isChatVisible = false

    var body: some View {
        HSplitView {
            NavigationSplitView {
                List(AppSection.allCases, selection: $selection) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .tag(section)
                }
                .navigationTitle("Cadence")
                .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            } detail: {
                detail(for: selection ?? .today)
                    .toolbar {
                        ToolbarItem {
                            Button {
                                isChatVisible.toggle()
                            } label: {
                                Label("AI Chat", systemImage: "bubble.left.and.text.bubble.right")
                            }
                            .help("Toggle the AI chat panel")
                        }
                    }
            }
            .frame(minWidth: 480)
            .layoutPriority(1)

            if isChatVisible {
                SidebarChatView()
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 480)
                    .overlay(alignment: .leading) {
                        CadenceColor.borderStrong
                            .frame(width: 1)
                    }
            }
        }
    }

    @ViewBuilder
    private func detail(for section: AppSection) -> some View {
        switch section {
        case .today: TodayView()
        case .schedule: ScheduleView()
        case .deadlines: DeadlinesView()
        case .resources: ResourcesView()
        case .notes: NotesView()
        case .search: SearchView()
        case .review: ReviewView()
        case .analytics: AnalyticsView()
        case .settings: SettingsView()
        }
    }
}

#Preview {
    RootPreview()
}

/// Preview wrapper: builds the full app environment off an in-memory container.
/// Isolated in its own view so the container failure path stays out of `RootView`.
private struct RootPreview: View {
    @State private var vault = VaultManager()
    @State private var calendarSync = CalendarSyncManager()
    @State private var publisher = VaultChangePublisher()
    @State private var container = try? PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "Preview")

    var body: some View {
        if let container {
            let versionControl = VersionControlModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                publisher: publisher
            )
            let notesIndex = NotesIndexModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                embedder: FakeTextEmbedder(dimension: NoteSearchIndex.defaultVectorDimension),
                chatClient: nil
            )
            RootView()
                .environment(vault)
                .environment(calendarSync)
                .environment(publisher)
                .environment(versionControl)
                .environment(notesIndex)
                .environment(AIAvailabilityManager())
                .modelContainer(container)
        } else {
            Text("Preview container unavailable")
        }
    }
}
