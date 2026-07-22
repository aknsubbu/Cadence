//
//  MenuBarContentView.swift
//  Cadence
//
//  Sprint 7 (spec §3.7): the `MenuBarExtra` popover — next class with a live
//  countdown plus the due-today count, so a quick glance never requires
//  opening the full app. Content depends only on `@Query` + the pure
//  `MenuBarSummaryBuilder`/`NextClassCalculator` (kept environment-minimal per
//  the approved plan) plus `openWindow` to focus the main window.
//
//  Never blank or crashing: an empty vault/no-courses state and a
//  no-scheduled-classes state both render explicit copy rather than an empty
//  popover.
//

import AppKit
import SwiftData
import SwiftUI

struct MenuBarContentView: View {
    @Query(sort: \Course.name) private var courses: [Course]
    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    @Environment(\.openWindow) private var openWindow

    private var sessions: [UpcomingSession] {
        UpcomingSession.all(from: courses)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let summary = MenuBarSummaryBuilder.summary(
                courses: sessions,
                deadlines: deadlines.map(DeadlineSnapshot.init),
                topics: topics.map(ReviewTopicSnapshot.init),
                now: context.date
            )

            VStack(alignment: .leading, spacing: 12) {
                header

                Divider()

                if courses.isEmpty || sessions.isEmpty {
                    emptyState
                } else {
                    nextClassRow(summary.nextClass)
                    dueTodayRow(summary.dueTodayCount)
                }

                Divider()

                openCadenceButton
            }
            .padding(16)
            .frame(width: 260)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "graduationcap.fill")
                .foregroundStyle(CadenceColor.accent)
            Text("Cadence")
                .font(.system(.headline, design: .default, weight: .bold))
                .foregroundStyle(CadenceColor.textPrimary)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No classes scheduled")
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(CadenceColor.textPrimary)
            Text("Open Cadence to set up your vault")
                .font(.caption)
                .foregroundStyle(CadenceColor.textSecondary)
        }
    }

    private func nextClassRow(_ outcome: NextClassCalculator.Outcome?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(outcome == nil ? "NEXT CLASS" : (outcome?.kind == .inProgress ? "IN PROGRESS" : "NEXT CLASS"))
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(CadenceColor.textTertiary)

            if let outcome {
                Text(outcome.session.courseName)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(CadenceColor.textPrimary)
                Text("\(NextClassCalculator.formatCountdown(seconds: outcome.secondsRemaining)) \u{00B7} \(outcome.session.location)")
                    .font(.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
            } else {
                Text("Nothing scheduled")
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(CadenceColor.textPrimary)
            }
        }
    }

    private func dueTodayRow(_ count: Int) -> some View {
        HStack {
            Text("Due today")
                .font(.subheadline)
                .foregroundStyle(CadenceColor.textSecondary)
            Spacer()
            Text("\(count)")
                .font(.system(.subheadline, weight: .bold))
                .foregroundStyle(count > 0 ? CadenceColor.accent : CadenceColor.textTertiary)
        }
    }

    private var openCadenceButton: some View {
        Button {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: AppSection.mainWindowID)
        } label: {
            Text("Open Cadence")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}

#Preview {
    MenuBarContentView()
        .modelContainer(for: [Course.self, Deadline.self, Topic.self], inMemory: true)
        .background(CadenceColor.surfaceCard)
}
