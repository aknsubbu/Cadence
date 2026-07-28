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
                // Was `.frame(maxWidth: 820)`, which centered an 820pt column
                // inside the detail pane while `.background(ground)` only covered
                // the column — leaving a visibly lighter band of raw window
                // background down the left of the screen. Every other section
                // fills the pane, so this one now does too.
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            gradeTile(result)
        }
    }

    /// Score across graded work.
    ///
    /// Shows an em dash, not "0%", when nothing has been marked yet. Zero is a real
    /// score and would read as failing; the honest answer before anything is graded is
    /// "we don't know". The subtitle names how many items it covers so the figure can't
    /// be mistaken for a projected final grade — Cadence has no course-level category
    /// weights, so it cannot compute one.
    @ViewBuilder
    private func gradeTile(_ result: CourseAnalyticsResult) -> some View {
        let percent = result.gradePercent
        CadenceCard {
            VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
                HStack(spacing: CadenceSpacing.xs) {
                    Image(systemName: "percent")
                        .font(.caption)
                        .foregroundStyle(CadenceColor.textTertiary)
                        .accessibilityHidden(true)
                    Text("Graded Work")
                        .font(CadenceFont.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
                Text(percent.map { String(format: "%.0f%%", $0) } ?? "\u{2014}")
                    .font(CadenceFont.display)
                    .monospacedDigit()
                    .foregroundStyle(percent == nil ? CadenceColor.textTertiary : CadenceColor.textPrimary)
                Text(result.gradedCount == 0
                    ? "Nothing graded yet"
                    : "\(format(result.pointsEarned))/\(format(result.pointsPossible)) across ^[\(result.gradedCount) item](inflect: true)")
                    .font(.caption2)
                    .foregroundStyle(CadenceColor.textTertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(percent.map { String(format: "Graded work: %.0f percent", $0) } ?? "Graded work: nothing graded yet")
    }

    /// Drops a trailing ".0" so whole-number scores read as "18/20", not "18.0/20.0".
    private func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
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
                    // A one-segment strip says nothing the rows don't, and reads
                    // as a stray colored rule across the card. Only earn its place
                    // when there's an actual split to show.
                    if outcomes.filter({ $0.count > 0 }).count > 1 {
                        compositionBar(outcomes, total: total)
                    }
                    outcomeRows(outcomes, total: total)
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
    ///
    /// WAS a `Chart` of horizontal `BarMark`s. Swift Charts positions a bar's
    /// `.annotation(position: .trailing)` at the bar's end — which for a
    /// zero-count outcome is the plot origin, so every "0" stacked up at the left
    /// gutter and collided with the next row's axis label. With four outcomes and
    /// usually at most one of them non-zero, that was the normal case, not an edge
    /// case: the card rendered as a column of loose labels and stray digits.
    ///
    /// Hand-rolled rows keep everything the chart was meant to carry — one shared
    /// scale, direct labels, the status symbol per row — and put the count in a
    /// fixed trailing column where a zero has somewhere to sit.
    private func outcomeRows(_ outcomes: [DeadlineOutcome], total: Int) -> some View {
        VStack(spacing: CadenceSpacing.sm) {
            ForEach(outcomes) { outcome in
                HStack(spacing: CadenceSpacing.md) {
                    Label {
                        Text(outcome.label)
                            .font(CadenceFont.body)
                            .foregroundStyle(
                                outcome.count > 0
                                    ? CadenceColor.textPrimary
                                    : CadenceColor.textTertiary
                            )
                    } icon: {
                        Image(systemName: outcome.status.symbol)
                            .font(.caption)
                            .foregroundStyle(
                                outcome.count > 0 ? outcome.status.color : CadenceColor.textQuaternary
                            )
                    }
                    .labelStyle(.titleAndIcon)
                    .frame(width: 190, alignment: .leading)

                    // The track is always full width, so an empty outcome still
                    // reads as "zero out of the same scale" rather than as a
                    // missing row.
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            // A trough is recessed, so it takes the sunken step.
                            // `surfaceCardHover` is the ELEVATED step, which made
                            // an empty track read as a raised light-gray bar —
                            // exactly the thing a zero-count row shouldn't look
                            // like.
                            Capsule()
                                .fill(CadenceColor.surfaceSunken)
                            if outcome.count > 0 {
                                Capsule()
                                    .fill(outcome.status.color)
                                    .frame(
                                        width: max(
                                            6,
                                            proxy.size.width * CGFloat(outcome.count) / CGFloat(max(total, 1))
                                        )
                                    )
                            }
                        }
                    }
                    .frame(height: 8)

                    Text("\(outcome.count)")
                        .font(CadenceFont.metric)
                        .monospacedDigit()
                        // Values wear text tokens, never the series color.
                        .foregroundStyle(
                            outcome.count > 0 ? CadenceColor.textSecondary : CadenceColor.textQuaternary
                        )
                        .frame(width: 28, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(outcome.label)
                .accessibilityValue("\(outcome.count) of \(total)")
            }
        }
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
