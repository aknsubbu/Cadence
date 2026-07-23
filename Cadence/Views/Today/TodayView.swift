//
//  TodayView.swift
//  Cadence
//
//  The app's default landing screen (spec §3.2): today's classes, deadlines due
//  today plus overdue-incomplete ones (Sprint 2, real Deadline data), and the
//  reviews due today (Sprint 6, real Topic data via ReviewQueueLogic). The reviews
//  card is informational and does not navigate — RootView selection is local @State,
//  matching the deadlines card's precedent.
//

import SwiftData
import SwiftUI

struct TodayView: View {
    @Query(sort: \Course.name) private var courses: [Course]
    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    private var todaySessions: [UpcomingSession] {
        NextClassCalculator.sessions(among: UpcomingSession.all(from: courses), onSameDayAs: .now)
    }

    private var deadlinesDueToday: [DeadlineSnapshot] {
        DeadlineListLogic.dueTodayOrOverdue(deadlines.map(DeadlineSnapshot.init), now: .now)
    }

    /// Fallback shown under the "Deadlines Due" card only when nothing's due
    /// today — the 5 closest upcoming deadlines, so the card isn't just an
    /// empty "nothing due" message.
    private var upcomingDeadlines: [DeadlineSnapshot] {
        guard deadlinesDueToday.isEmpty else { return [] }
        return DeadlineListLogic.upcoming(deadlines.map(DeadlineSnapshot.init), after: .now, limit: 5)
    }

    private var reviewsDueToday: [ReviewTopicSnapshot] {
        ReviewQueueLogic.dueTopics(topics.map(ReviewTopicSnapshot.init), now: .now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NextClassIndicatorView(courses: courses, style: .card)

                HStack(alignment: .top, spacing: 20) {
                    todayClassesCard
                        .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(spacing: 16) {
                        deadlinesDueCard
                        reviewsDueCard
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(24)
        }
        .navigationTitle("Today")
    }

    private var deadlinesDueCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "checklist")
                    .foregroundStyle(CadenceColor.textTertiary)
                Text("Deadlines Due")
                    .font(.system(.subheadline, design: .default, weight: .bold))
                    .foregroundStyle(CadenceColor.textSecondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Rectangle().fill(CadenceColor.border).frame(height: 1)

            if deadlinesDueToday.isEmpty {
                Text("Nothing due today. \u{1F389}")
                    .font(.subheadline)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .padding(18)

                if !upcomingDeadlines.isEmpty {
                    Rectangle().fill(CadenceColor.border).frame(height: 1)

                    Text("Coming Up")
                        .font(.system(.caption, design: .default, weight: .bold))
                        .foregroundStyle(CadenceColor.textSecondary)
                        .padding(.horizontal, 18)
                        .padding(.top, 12)
                        .padding(.bottom, 6)

                    ForEach(upcomingDeadlines) { deadline in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(deadline.title)
                                    .font(.system(.subheadline, design: .default, weight: .semibold))
                                    .foregroundStyle(CadenceColor.textPrimary)
                                Text(courseName(for: deadline.courseCode))
                                    .font(.caption)
                                    .foregroundStyle(CadenceColor.textSecondary)
                            }
                            Spacer()
                            Text(DeadlineListLogic.countdownText(for: deadline, now: .now))
                                .font(.system(.caption, weight: .semibold))
                                .foregroundStyle(CadenceColor.textSecondary)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)

                        if deadline.id != upcomingDeadlines.last?.id {
                            Rectangle().fill(CadenceColor.border).frame(height: 1)
                        }
                    }
                }
            } else {
                ForEach(deadlinesDueToday) { deadline in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(deadline.title)
                                .font(.system(.subheadline, design: .default, weight: .semibold))
                                .foregroundStyle(CadenceColor.textPrimary)
                            Text(courseName(for: deadline.courseCode))
                                .font(.caption)
                                .foregroundStyle(CadenceColor.textSecondary)
                        }
                        Spacer()
                        Text(DeadlineListLogic.countdownText(for: deadline, now: .now))
                            .font(.system(.caption, weight: .semibold))
                            .foregroundStyle(DeadlineListLogic.isOverdue(deadline, now: .now) ? .red : CadenceColor.accent)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)

                    if deadline.id != deadlinesDueToday.last?.id {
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

    private var reviewsDueCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "brain.head.profile")
                    .foregroundStyle(CadenceColor.textTertiary)
                Text("Reviews Due")
                    .font(.system(.subheadline, design: .default, weight: .bold))
                    .foregroundStyle(CadenceColor.textSecondary)
                Spacer()
                if !reviewsDueToday.isEmpty {
                    Text("\(reviewsDueToday.count)")
                        .font(.system(.caption, weight: .semibold))
                        .foregroundStyle(CadenceColor.accent)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Rectangle().fill(CadenceColor.border).frame(height: 1)

            if reviewsDueToday.isEmpty {
                Text("Nothing to review today.")
                    .font(.subheadline)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .padding(18)
            } else {
                ForEach(reviewsDueToday) { topic in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(topic.title.isEmpty ? topic.notePath : topic.title)
                                .font(.system(.subheadline, design: .default, weight: .semibold))
                                .foregroundStyle(CadenceColor.textPrimary)
                            Text(courseName(for: topic.courseCode))
                                .font(.caption)
                                .foregroundStyle(CadenceColor.textSecondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)

                    if topic.id != reviewsDueToday.last?.id {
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

    private func courseName(for code: String) -> String {
        courses.first(where: { $0.code == code })?.name ?? code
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
}

#Preview {
    TodayView()
        .modelContainer(for: [Course.self, Deadline.self, Topic.self], inMemory: true)
}
