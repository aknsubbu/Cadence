//
//  RootView.swift
//  Cadence
//
//  The app shell: a sidebar of AppSection cases driving a detail column. Every
//  section is an empty-state stub in Sprint 0 except Settings (functional v0).
//

import SwiftData
import SwiftUI

struct RootView: View {
    @State private var selection: AppSection? = .today

    var body: some View {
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
                    ToolbarItem(placement: .primaryAction) {
                        VersionControlIndicator()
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
                modelContext: container.mainContext
            )
            RootView()
                .environment(vault)
                .environment(calendarSync)
                .environment(publisher)
                .environment(versionControl)
                .environment(notesIndex)
        } else {
            Text("Preview container unavailable")
        }
    }
}
