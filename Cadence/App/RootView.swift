//
//  RootView.swift
//  Cadence
//
//  The app shell: a sidebar of AppSection cases driving a detail column. Every
//  section is an empty-state stub in Sprint 0 except Settings (functional v0).
//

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
        case .settings: SettingsView()
        }
    }
}

#Preview {
    RootView()
        .environment(VaultManager())
        .environment(CalendarSyncManager())
}
