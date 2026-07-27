//
//  AnalyticsView.swift
//  Cadence
//
//  Sprint 8 (spec §3.9): per-course analytics — topics logged, reviews completed,
//  deadlines hit vs. late vs. missed vs. pending. "Simple bar-style breakdown, not
//  gamified": plain counts, no streaks or scores. Live `Course`/`Deadline`/`Topic`
//  rows come from @Query and are mapped to the same Sendable snapshots used
//  elsewhere; `reviews.jsonl` is read through `ReviewEventLog` off the query layer
//  since it isn't SwiftData-backed. All math is the pure `CourseAnalytics`
//  aggregator.
//
//  TWO ENCODING FIXES over the original:
//
//  1. ONE AXIS PER MEASURE. Every metric — topics logged, reviews completed, and
//     each deadline outcome — was drawn as a bar against ONE shared maximum. That
//     silently invited comparing "14 reviews" to "3 deadlines" as if they were the
//     same quantity. Activity counts are headline numbers now (stat tiles); only
//     the deadline outcomes, which genuinely share a denominator, are a chart.
//
//  2. MISSED AND PENDING WERE THE SAME GRAY. Two different outcomes rendered
//     identically, so the chart couldn't distinguish "I blew the deadline" from
//     "it hasn't happened yet". Each outcome now carries its own status role.
//
//  COLOR-VISION NOTE — deliberate, please don't "fix" this by eyeballing:
//  hit/late/missed is a traffic-light scale, and green↔amber sits at ΔE ~5 under
//  deuteranopia (measured, not guessed). Traffic-light semantics are worth keeping
//  because they're instantly readable for most users, so identity here is carried
//  by TEXT AND SHAPE first: every outcome is direct-labeled with its name, its
//  count, and its own status symbol. Color is redundant reinforcement, never the
//  only channel — which is the standing rule for reserved status colors.
//

import Charts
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
            .background(CadenceColor.ground)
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
                VStack(alignment: .leading, spacing: CadenceSpacing.xl) {
                    ScreenHeader(title: "Analytics", subtitle: "Plain counts — nothing scored or ranked.") {
                        coursePicker
                    }

                    if let result, hasAnyData(result) {
                        statTiles(result)
                        deadlineOutcomesCard(result)
                    } else {
                        EmptyStateView(
                            icon: "chart.bar.xaxis",
                            title: "Nothing to Show Yet",
                            message: "This course doesn't have any deadlines, topics, or reviews yet."
                        )
                        .frame(maxWidth: .infinity, minHeight: 240)
                    }
                }
                .padding(CadenceSpacing.xl)
                .frame(maxWidth: 820, alignment: .leading)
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
        .fixedSize()
        .labelsHidden()
    }

    // MARK: - Stat tiles

    /// Headline counts. These are single numbers, not comparisons — a bar of
    /// length 14 against an unrelated maximum said less than the number itself.
    private func statTiles(_ result: CourseAnalyticsResult) -> some View {
        HStack(spacing: CadenceSpacing.lg) {
            StatTile(label: "Topics Logged", value: result.topicsLogged, icon: "brain.head.profile")
            StatTile(label: "Reviews Completed", value: result.reviewsCompleted, icon: "checkmark.circle")
            StatTile(label: "Deadlines Tracked", value: result.totalDeadlines, icon: "checklist")
        }
    }

    // MARK: - Deadline outcomes

    private func deadlineOutcomesCard(_ result: CourseAnalyticsResult) -> some View {
        let outcomes = DeadlineOutcome.all(from: result)
        let total = outcomes.reduce(0) { $0 + $1.count }

        return CadenceCard(padded: false) {
            CardHeader(title: "Deadline Outcomes", icon: "checklist") {
                Text("^[\(total) deadline](inflect: true)")
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
            }

            if total == 0 {
                Text("No deadlines tracked for this course yet.")
                    .font(CadenceFont.body)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .padding(CadenceSpacing.lg)
            } else {
                VStack(alignment: .leading, spacing: CadenceSpacing.lg) {
                    compositionBar(outcomes, total: total)
                    outcomeChart(outcomes)
                }
                .padding(CadenceSpacing.lg)
            }
        }
    }

    /// A single 100%-wide strip showing the split at a glance, with a 2px surface
    /// gap between segments so adjacent fills never blend into one another.
    private func compositionBar(_ outcomes: [DeadlineOutcome], total: Int) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(outcomes.filter { $0.count > 0 }) { outcome in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(outcome.status.color)
                        .frame(width: max(2, proxy.size.width * CGFloat(outcome.count) / CGFloat(total)))
                }
            }
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel("Deadline composition")
        .accessibilityValue(
            outcomes.filter { $0.count > 0 }
                .map { "\($0.label) \($0.count)" }
                .joined(separator: ", ")
        )
    }

    /// One directly-labeled row per outcome, on the deadline total's own scale.
    private func outcomeChart(_ outcomes: [DeadlineOutcome]) -> some View {
        Chart(outcomes) { outcome in
            BarMark(
                x: .value("Count", outcome.count),
                y: .value("Outcome", outcome.label)
            )
            .foregroundStyle(outcome.status.color)
            .cornerRadius(4)
            .annotation(position: .trailing, alignment: .leading) {
                Text("\(outcome.count)")
                    .font(CadenceFont.metric)
                    .monospacedDigit()
                    // Values wear text tokens, never the series color.
                    .foregroundStyle(CadenceColor.textSecondary)
            }
        }
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(CadenceColor.border)
                AxisValueLabel().foregroundStyle(CadenceColor.textTertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisValueLabel {
                    if let label = value.as(String.self),
                       let outcome = outcomes.first(where: { $0.label == label })
                    {
                        // The status symbol travels with the label, so the row is
                        // identifiable without relying on the bar's hue.
                        Label(label, systemImage: outcome.status.symbol)
                            .font(CadenceFont.caption)
                            .foregroundStyle(CadenceColor.textSecondary)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: CGFloat(outcomes.count) * 34 + 30)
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

/// One deadline outcome bucket, with the status role that gives it both a color
/// and a distinct symbol.
private struct DeadlineOutcome: Identifiable {
    let label: String
    let count: Int
    let status: CadenceStatus

    var id: String {
        label
    }

    static func all(from result: CourseAnalyticsResult) -> [DeadlineOutcome] {
        var outcomes: [DeadlineOutcome] = [
            DeadlineOutcome(label: "Hit", count: result.deadlinesHit, status: .success),
            DeadlineOutcome(label: "Late", count: result.deadlinesLate, status: .warning),
            DeadlineOutcome(label: "Missed", count: result.deadlinesMissed, status: .danger),
            // Was the same gray as "Missed" — a pending deadline is not a failure.
            DeadlineOutcome(label: "Pending", count: result.deadlinesPending, status: .info),
        ]
        if result.deadlinesOnTimeUnknown > 0 {
            outcomes.append(
                DeadlineOutcome(
                    label: "Completed (date unknown)",
                    count: result.deadlinesOnTimeUnknown,
                    status: .neutral
                )
            )
        }
        return outcomes
    }
}

/// A headline count. Deliberately not a bar — there's nothing to compare it
/// against, and giving it a bar implied a scale it doesn't have.
private struct StatTile: View {
    let label: String
    let value: Int
    let icon: String

    var body: some View {
        CadenceCard {
            VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
                HStack(spacing: CadenceSpacing.xs) {
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundStyle(CadenceColor.textTertiary)
                        .accessibilityHidden(true)
                    Text(label)
                        .font(CadenceFont.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
                Text("\(value)")
                    .font(CadenceFont.display)
                    .monospacedDigit()
                    .foregroundStyle(CadenceColor.textPrimary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }
}

#Preview {
    AnalyticsView()
        .environment(VaultManager())
        .modelContainer(for: [Course.self, Deadline.self, Topic.self], inMemory: true)
        .frame(width: 900, height: 700)
}
