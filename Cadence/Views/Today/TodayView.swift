//
//  TodayView.swift
//  Cadence
//
//  The app's default landing screen (spec §3.2): today's classes plus the live
//  next-class countdown, and two stub sections ("Deadlines Due" / "Reviews
//  Due") that stay empty-state placeholders until Sprints 2 and 6 build real
//  Deadline/Topic data — this view intentionally does not read those models.
//

import SwiftData
import SwiftUI

struct TodayView: View {
    @Query(sort: \Course.name) private var courses: [Course]

    private var todaySessions: [UpcomingSession] {
        NextClassCalculator.sessions(among: UpcomingSession.all(from: courses), onSameDayAs: .now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NextClassIndicatorView(courses: courses, style: .card)

                HStack(alignment: .top, spacing: 20) {
                    todayClassesCard
                        .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(spacing: 16) {
                        placeholderCard(
                            icon: "checklist",
                            title: "Deadlines Due",
                            message: "Deadline tracking is coming in a future update."
                        )
                        placeholderCard(
                            icon: "brain.head.profile",
                            title: "Reviews Due",
                            message: "The spaced-repetition review queue is coming in a future update."
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(24)
        }
        .navigationTitle("Today")
    }

    private var todayClassesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Today's Classes")
                .font(.system(.subheadline, design: .default, weight: .bold))
                .foregroundStyle(CadenceColor.textSecondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

            Rectangle().fill(CadenceColor.border).frame(height: 1)

            if todaySessions.isEmpty {
                Text("No classes today.")
                    .font(.subheadline)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .padding(18)
            } else {
                ForEach(todaySessions) { session in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Color(hex: session.colorHex))
                            .frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.courseName)
                                .font(.system(.subheadline, design: .default, weight: .semibold))
                            Text("\(session.instructor) \u{00B7} \(session.location)")
                                .font(.caption)
                                .foregroundStyle(CadenceColor.textSecondary)
                        }
                        Spacer()
                        Text("\(minutesToTimeString(session.startMinutes))\u{2013}\(minutesToTimeString(session.endMinutes))")
                            .font(.caption)
                            .foregroundStyle(CadenceColor.textSecondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)

                    if session.id != todaySessions.last?.id {
                        Rectangle().fill(CadenceColor.border).frame(height: 1)
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.border)
        )
    }

    private func placeholderCard(icon: String, title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(CadenceColor.textTertiary)
                Text(title)
                    .font(.system(.subheadline, design: .default, weight: .bold))
                    .foregroundStyle(CadenceColor.textSecondary)
            }
            Text(message)
                .font(.caption)
                .foregroundStyle(CadenceColor.textTertiary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.border)
        )
    }
}

#Preview {
    TodayView()
        .modelContainer(for: Course.self, inMemory: true)
}
