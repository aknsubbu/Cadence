//
//  AnalyticsView.swift
//  Cadence
//
//  Sprint 8 (spec §3.9): per-course analytics — topics logged, reviews completed,
//  deadlines hit vs. late vs. missed vs. pending. "Simple bar-style breakdown, not
//  gamified": plain horizontal bars sized by count, no streaks/scores. Live `Course`/
//  `Deadline`/`Topic` rows come from @Query and are mapped to the same Sendable
//  snapshots used elsewhere (TodayView, ReviewView); `reviews.jsonl` is read through
//  `ReviewEventLog` off the query layer since it isn't SwiftData-backed. All math
//  itself is the pure `CourseAnalytics` aggregator.
//

import SwiftData
import SwiftUI

struct AnalyticsView: View {
    @Environment(VaultManager.self) private var vaultManager

    @Query(sort: \Course.name) private var courses: [Course]
    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    @State private var selectedCourseCode: String?
    @State private var reviewEvents: [ReviewEventSnapshot] = []

    private var selectedCourse: Course? {
        courses.first(where: { $0.code == selectedCourseCode }) ?? courses.first
    }

    private var result: CourseAnalyticsResult? {
        guard let selectedCourse else { return nil }
        let snapshot = VaultSnapshotBuilder.courseSnapshot(selectedCourse)
        return CourseAnalytics.analytics(
            course: snapshot,
            deadlines: deadlines.map(DeadlineSnapshot.init),
            topics: topics.map(ReviewTopicSnapshot.init),
            reviewEvents: reviewEvents,
            now: .now
        )
    }

    var body: some View {
        content
            .navigationTitle("Analytics")
            .task(id: selectedCourse?.code) {
                await loadReviewEvents()
            }
    }

    @ViewBuilder
    private var content: some View {
        if courses.isEmpty {
            EmptyStateView(
                icon: "chart.bar.xaxis",
                title: "No Courses Yet",
                message: "Add courses to see analytics."
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    coursePicker
                    if let result, hasAnyData(result) {
                        analyticsCard(result)
                    } else {
                        EmptyStateView(
                            icon: "chart.bar.xaxis",
                            title: "Nothing to Show Yet",
                            message: "This course doesn't have any deadlines, topics, or reviews yet."
                        )
                        .frame(maxWidth: .infinity, minHeight: 240)
                    }
                }
                .padding(24)
            }
        }
    }

    private func hasAnyData(_ result: CourseAnalyticsResult) -> Bool {
        result.topicsLogged > 0 || result.reviewsCompleted > 0 || result.totalDeadlines > 0
    }

    // MARK: - Course picker

    private var coursePicker: some View {
        Picker(
            "Course",
            selection: Binding(
                get: { selectedCourseCode ?? courses.first?.code ?? "" },
                set: { selectedCourseCode = $0 }
            )
        ) {
            ForEach(courses) { course in
                Text(course.name.isEmpty ? course.code : course.name).tag(course.code)
            }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 320, alignment: .leading)
        .labelsHidden()
    }

    // MARK: - Analytics card

    private func analyticsCard(_ result: CourseAnalyticsResult) -> some View {
        let maxValue = max(1, [
            result.topicsLogged,
            result.reviewsCompleted,
            result.deadlinesHit,
            result.deadlinesLate,
            result.deadlinesOnTimeUnknown,
            result.deadlinesMissed,
            result.deadlinesPending,
        ].max() ?? 1)

        return VStack(alignment: .leading, spacing: 0) {
            header

            Rectangle().fill(CadenceColor.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                sectionLabel("Activity")
                AnalyticsBarRow(label: "Topics Logged", value: result.topicsLogged, maxValue: maxValue, color: CadenceColor.accent)
                AnalyticsBarRow(label: "Reviews Completed", value: result.reviewsCompleted, maxValue: maxValue, color: CadenceColor.accent)

                sectionLabel("Deadlines")
                    .padding(.top, 6)
                AnalyticsBarRow(label: "Hit", value: result.deadlinesHit, maxValue: maxValue, color: CadenceColor.accent)
                AnalyticsBarRow(label: "Late", value: result.deadlinesLate, maxValue: maxValue, color: CadenceColor.accentHover)
                AnalyticsBarRow(label: "Missed", value: result.deadlinesMissed, maxValue: maxValue, color: CadenceColor.textTertiary)
                AnalyticsBarRow(label: "Pending", value: result.deadlinesPending, maxValue: maxValue, color: CadenceColor.textTertiary)
                if result.deadlinesOnTimeUnknown > 0 {
                    AnalyticsBarRow(label: "Completed (Unknown)", value: result.deadlinesOnTimeUnknown, maxValue: maxValue, color: CadenceColor.textTertiary)
                }
            }
            .padding(18)
        }
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.border)
        )
        .frame(maxWidth: 640, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .foregroundStyle(CadenceColor.textTertiary)
            Text("Course Breakdown")
                .font(.system(.subheadline, design: .default, weight: .bold))
                .foregroundStyle(CadenceColor.textSecondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(.caption2, weight: .bold))
            .foregroundStyle(CadenceColor.textTertiary)
    }

    // MARK: - Data loading

    /// `reviews.jsonl` isn't SwiftData-backed, so it's loaded off the query layer
    /// via a `.task`, not computed in `body` (which would mean synchronous disk I/O
    /// on every re-render).
    private func loadReviewEvents() async {
        guard let selectedCourse else {
            reviewEvents = []
            return
        }
        reviewEvents = ReviewEventLog.read(vaultURL: vaultManager.currentVaultURL, courseCode: selectedCourse.code)
    }
}

/// One metric: a label, a horizontal bar sized relative to `maxValue`, and the raw
/// count. Purely descriptive — no gamified scoring.
private struct AnalyticsBarRow: View {
    let label: String
    let value: Int
    let maxValue: Int
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(CadenceColor.textSecondary)
                .frame(width: 150, alignment: .leading)

            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                    .fill(CadenceColor.surfaceCardHover)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                            .fill(color)
                            .frame(width: barWidth(in: proxy.size.width))
                    }
            }
            .frame(height: 16)

            Text("\(value)")
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(CadenceColor.textPrimary)
                .frame(width: 28, alignment: .trailing)
        }
    }

    private func barWidth(in totalWidth: CGFloat) -> CGFloat {
        guard maxValue > 0, value > 0 else { return 0 }
        let fraction = CGFloat(value) / CGFloat(maxValue)
        return max(4, totalWidth * fraction)
    }
}

#Preview {
    AnalyticsView()
        .environment(VaultManager())
        .modelContainer(for: [Course.self, Deadline.self, Topic.self], inMemory: true)
}
