//
//  TodayView.swift
//  Cadence
//
//  The app's default landing screen (spec §3.2): today's classes, deadlines due
//  today plus overdue-incomplete ones, and the reviews due today.
//
//  THREE CHANGES from the original:
//
//  1. ADAPTIVE LAYOUT. The two columns were a plain `HStack`, so at a narrow
//     window both cards crushed toward unreadable. `ViewThatFits` drops to a
//     single column when there isn't room for two.
//
//  2. THE CARDS ACT. Deadlines can be completed in place, and the class/review
//     cards navigate to their sections. Previously every card on the landing
//     screen was inert — the reviews card was explicitly documented as
//     "informational and does not navigate" because section selection was
//     `RootView`-private state. It's a binding now, so this screen can drive it.
//
//  3. A DATE HEADER. "Today" as a window title says which screen you're on, not
//     which day it is.
//

import SwiftData
import SwiftUI

struct TodayView: View {
    /// The shell's section selection, so cards can navigate.
    @Binding var selection: AppSection?

    @Environment(\.modelContext) private var modelContext
    @Environment(CalendarSyncManager.self) private var calendarSync
    @Environment(VaultChangePublisher.self) private var changePublisher
    @Environment(AcademicCalendarStore.self) private var academicCalendar

    @Query(sort: \Course.name) private var courses: [Course]
    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    private var todaySessions: [UpcomingSession] {
        NextClassCalculator.sessions(
            among: UpcomingSession.all(from: courses),
            onSameDayAs: .now,
            academicCalendar: academicCalendar.calendar
        )
    }

    private var deadlinesDueToday: [DeadlineSnapshot] {
        DeadlineListLogic.dueTodayOrOverdue(deadlines.map(DeadlineSnapshot.init), now: .now)
    }

    /// Shown under the "Deadlines Due" card only when nothing's due today — the 5
    /// closest upcoming deadlines, so the card isn't just an empty message.
    private var upcomingDeadlines: [DeadlineSnapshot] {
        guard deadlinesDueToday.isEmpty else { return [] }
        return DeadlineListLogic.upcoming(deadlines.map(DeadlineSnapshot.init), after: .now, limit: 5)
    }

    private var reviewsDueToday: [ReviewTopicSnapshot] {
        ReviewQueueLogic.dueTopics(topics.map(ReviewTopicSnapshot.init), now: .now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CadenceSpacing.xl) {
                ScreenHeader(
                    title: greeting,
                    subtitle: Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day())
                )

                NextClassIndicatorView(courses: courses, style: .card)

                // Two columns when there's room, one when there isn't. The fixed
                // HStack this replaces squashed both cards at narrow widths.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: CadenceSpacing.xl) {
                        todayClassesCard.frame(maxWidth: .infinity, alignment: .leading)
                        VStack(spacing: CadenceSpacing.lg) {
                            deadlinesDueCard
                            reviewsDueCard
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minWidth: 720)

                    VStack(spacing: CadenceSpacing.lg) {
                        todayClassesCard
                        deadlinesDueCard
                        reviewsDueCard
                    }
                }
            }
            .padding(CadenceSpacing.xl)
        }
        .background(CadenceColor.ground)
        .navigationTitle("Today")
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        switch hour {
        case 0 ..< 12: return "Good morning"
        case 12 ..< 17: return "Good afternoon"
        default: return "Good evening"
        }
    }

    // MARK: - Classes

    private var todayClassesCard: some View {
        CadenceCard(padded: false) {
            CardHeader(title: "Today's Classes", icon: "calendar") {
                if !todaySessions.isEmpty {
                    CountBadge(count: todaySessions.count)
                }
            }

            if todaySessions.isEmpty {
                cardPlaceholder("No classes today.")
            } else {
                ForEach(todaySessions) { session in
                    Button {
                        selection = .schedule
                    } label: {
                        HStack(spacing: CadenceSpacing.md) {
                            Circle()
                                .fill(Color(hex: session.colorHex))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.courseName)
                                    .font(CadenceFont.rowTitle)
                                    .foregroundStyle(CadenceColor.textPrimary)
                                Text(sessionSubtitle(session))
                                    .font(CadenceFont.caption)
                                    .foregroundStyle(CadenceColor.textSecondary)
                            }
                            Spacer(minLength: CadenceSpacing.sm)
                            Text("\(minutesToTimeString(session.startMinutes))\u{2013}\(minutesToTimeString(session.endMinutes))")
                                .font(CadenceFont.caption)
                                .foregroundStyle(CadenceColor.textSecondary)
                        }
                        .padding(.horizontal, CadenceSpacing.lg)
                        .padding(.vertical, CadenceSpacing.md)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .cadenceHover(cornerRadius: 0)
                    .help("Show this class on the schedule")

                    if session.id != todaySessions.last?.id {
                        CadenceDivider()
                    }
                }
            }
        }
    }

    private func sessionSubtitle(_ session: UpcomingSession) -> String {
        [session.instructor, session.location]
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
    }

    // MARK: - Deadlines

    private var deadlinesDueCard: some View {
        CadenceCard(padded: false) {
            CardHeader(title: "Deadlines Due", icon: "checklist") {
                if !deadlinesDueToday.isEmpty {
                    CountBadge(count: deadlinesDueToday.count, status: hasOverdue ? .danger : .warning)
                }
            }

            if deadlinesDueToday.isEmpty {
                cardPlaceholder("Nothing due today.")

                if !upcomingDeadlines.isEmpty {
                    CadenceDivider()
                    SectionLabel("Coming Up")
                        .padding(.horizontal, CadenceSpacing.lg)
                        .padding(.top, CadenceSpacing.md)
                        .padding(.bottom, CadenceSpacing.xs)

                    ForEach(upcomingDeadlines) { deadline in
                        deadlineRow(deadline, isUrgent: false)
                        if deadline.id != upcomingDeadlines.last?.id {
                            CadenceDivider()
                        }
                    }
                }
            } else {
                ForEach(deadlinesDueToday) { deadline in
                    deadlineRow(deadline, isUrgent: true)
                    if deadline.id != deadlinesDueToday.last?.id {
                        CadenceDivider()
                    }
                }
            }
        }
    }

    private var hasOverdue: Bool {
        deadlinesDueToday.contains { DeadlineListLogic.isOverdue($0, now: .now) }
    }

    /// One deadline row with a working completion toggle. The landing screen used
    /// to render these as flat text, so the most common action on the most
    /// prominent screen required navigating away first.
    private func deadlineRow(_ deadline: DeadlineSnapshot, isUrgent: Bool) -> some View {
        let overdue = DeadlineListLogic.isOverdue(deadline, now: .now)
        return HStack(spacing: CadenceSpacing.md) {
            Button {
                toggleComplete(deadline)
            } label: {
                Image(systemName: "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(CadenceColor.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Mark complete")
            .accessibilityLabel("Mark \(deadline.title) complete")

            VStack(alignment: .leading, spacing: 2) {
                Text(deadline.title)
                    .font(CadenceFont.rowTitle)
                    .foregroundStyle(CadenceColor.textPrimary)
                Text(courseName(for: deadline.courseCode))
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
            }

            Spacer(minLength: CadenceSpacing.sm)

            Text(DeadlineListLogic.countdownText(for: deadline, now: .now))
                .font(CadenceFont.metric)
                .foregroundStyle(
                    overdue ? CadenceColor.danger
                        : (isUrgent ? CadenceColor.warning : CadenceColor.textSecondary)
                )
        }
        .padding(.horizontal, CadenceSpacing.lg)
        .padding(.vertical, CadenceSpacing.md)
        .contentShape(Rectangle())
        .onTapGesture { selection = .deadlines }
        .cadenceHover(cornerRadius: 0)
    }

    /// Completes a deadline in place and runs the same Calendar sync path
    /// `DeadlinesView` uses, so a tick here is identical to a tick there.
    private func toggleComplete(_ snapshot: DeadlineSnapshot) {
        guard let deadline = deadlines.first(where: { $0.id == snapshot.id }) else { return }
        deadline.isComplete = true
        deadline.completedDate = .now
        do {
            try modelContext.save()
        } catch {
            return
        }
        changePublisher.record(.deadlineChanged(courseCode: deadline.courseCode))

        let saved = DeadlineSnapshot(deadline)
        Task { @MainActor in
            let outcome = await DeadlineCalendarSync.apply(action: .save, to: saved, using: calendarSync)
            if case let .failed(reason) = outcome {
                calendarSync.recordSyncFailure(reason)
            }
        }
    }

    // MARK: - Reviews

    private var reviewsDueCard: some View {
        CadenceCard(padded: false) {
            CardHeader(title: "Reviews Due", icon: "brain.head.profile") {
                if !reviewsDueToday.isEmpty {
                    CountBadge(count: reviewsDueToday.count, status: .info)
                }
            }

            if reviewsDueToday.isEmpty {
                cardPlaceholder("Nothing to review today.")
            } else {
                ForEach(reviewsDueToday.prefix(5), id: \.id) { topic in
                    Button {
                        selection = .review
                    } label: {
                        HStack(spacing: CadenceSpacing.md) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(topic.title.isEmpty ? topic.notePath : topic.title)
                                    .font(CadenceFont.rowTitle)
                                    .foregroundStyle(CadenceColor.textPrimary)
                                Text(courseName(for: topic.courseCode))
                                    .font(CadenceFont.caption)
                                    .foregroundStyle(CadenceColor.textSecondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(CadenceColor.textQuaternary)
                        }
                        .padding(.horizontal, CadenceSpacing.lg)
                        .padding(.vertical, CadenceSpacing.md)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .cadenceHover(cornerRadius: 0)
                    .help("Start reviewing")

                    if topic.id != reviewsDueToday.prefix(5).last?.id {
                        CadenceDivider()
                    }
                }

                if reviewsDueToday.count > 5 {
                    CadenceDivider()
                    Button {
                        selection = .review
                    } label: {
                        Text("^[\(reviewsDueToday.count - 5) more topic](inflect: true) due")
                            .font(CadenceFont.caption)
                            .foregroundStyle(CadenceColor.info)
                            .padding(.horizontal, CadenceSpacing.lg)
                            .padding(.vertical, CadenceSpacing.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Helpers

    private func cardPlaceholder(_ text: String) -> some View {
        Text(text)
            .font(CadenceFont.body)
            .foregroundStyle(CadenceColor.textTertiary)
            .padding(CadenceSpacing.lg)
    }

    private func courseName(for code: String) -> String {
        courses.first(where: { $0.code == code })?.name ?? code
    }
}

#Preview {
    TodayView(selection: .constant(.today))
        .modelContainer(for: [Course.self, Deadline.self, Topic.self], inMemory: true)
        .environment(CalendarSyncManager())
        .environment(VaultChangePublisher())
        .frame(width: 900, height: 700)
}
