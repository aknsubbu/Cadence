//
//  DeadlinesView.swift
//  Cadence
//
//  Deadline tracker (spec §3.3, §8 Sprint 2): add/edit/complete/delete deadlines,
//  with countdown text and overdue items flagged. Every create/edit/complete/delete
//  additionally syncs a Calendar event via `CalendarSyncManager` (EventKit) — see
//  DeadlineCalendarSync.swift for the pure decision logic this view drives. Sync
//  never blocks or gates CRUD: a deadline always saves locally first; a failed or
//  skipped sync only shows a banner, never blocks the edit or crashes.
//
//  GROUPED, NOT FLAT. The list was one flat run sorted by due date, with each row
//  carrying its own date — so working out what was actually late meant reading
//  every row's countdown. Rows now sit under Overdue / Today / This Week / Later
//  headers (`DeadlineSection`), which is how every other deadline tool presents
//  this and makes "am I behind?" answerable at a glance.
//
//  Completed deadlines are hidden by default. They previously stayed inline
//  forever, so the list only ever grew.
//
//  All grouping/filtering here is presentation over the existing pure
//  `DeadlineListLogic` — no scheduling or overdue logic was reimplemented.
//

import AppKit
import SwiftData
import SwiftUI

struct DeadlinesView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(CalendarSyncManager.self) private var calendarSync
    @Environment(VaultChangePublisher.self) private var changePublisher

    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Course.name) private var courses: [Course]

    @State private var editorContext: DeadlineEditorContext?
    @State private var deadlineToDelete: Deadline?
    @State private var selectedDate: Date?
    @State private var courseFilter: String?
    @State private var showsCompleted = false
    @State private var isCalendarExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let banner = syncBannerKind {
                syncBannerView(banner)
                    .padding([.horizontal, .top], CadenceSpacing.xl)
            }

            if !deadlines.isEmpty {
                controlBar
                    .padding(.horizontal, CadenceSpacing.xl)
                    .padding(.top, CadenceSpacing.lg)

                if isCalendarExpanded {
                    DeadlineCalendarView(
                        deadlines: deadlines.map(DeadlineSnapshot.init),
                        selectedDate: $selectedDate
                    )
                    .padding(.horizontal, CadenceSpacing.xl)
                    .padding(.top, CadenceSpacing.md)
                }
            }

            listArea
        }
        .background(CadenceColor.ground)
        .navigationTitle("Deadlines")
        .toolbar {
            ToolbarItem {
                Button {
                    editorContext = .new
                } label: {
                    Label("Add Deadline", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editorContext) { context in
            switch context {
            case .new:
                DeadlineEditorView(courses: courses, defaultDueDate: selectedDate, onSave: syncAfterSave)
            case let .existing(deadline):
                DeadlineEditorView(courses: courses, deadlineToEdit: deadline, onSave: syncAfterSave)
            }
        }
        .confirmationDialog(
            "Delete \(deadlineToDelete?.title ?? "this deadline")?",
            isPresented: Binding(
                get: { deadlineToDelete != nil },
                set: {
                    if !$0 {
                        deadlineToDelete = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Deadline", role: .destructive) {
                if let deadlineToDelete {
                    delete(deadlineToDelete)
                }
                deadlineToDelete = nil
            }
            Button("Cancel", role: .cancel) { deadlineToDelete = nil }
        } message: {
            Text("This also removes its synced event from the Calendar app. This can't be undone.")
        }
        .task {
            calendarSync.refreshAuthorizationState()
            // First-ever visit: `.notDetermined` means the user has never been
            // asked. `requestFullAccessToEvents` only surfaces the system prompt
            // once (later calls just report status), so it's safe and necessary to
            // call it proactively here — otherwise sync would silently fail forever
            // for anyone who never opens Settings.
            if calendarSync.authorizationState == .notDetermined {
                await calendarSync.requestAccess()
            }
        }
    }

    // MARK: - Controls

    private var controlBar: some View {
        HStack(spacing: CadenceSpacing.md) {
            Button {
                withAnimation(.snappy) { isCalendarExpanded.toggle() }
            } label: {
                Label(
                    isCalendarExpanded ? "Hide Calendar" : "Show Calendar",
                    systemImage: isCalendarExpanded ? "calendar.badge.minus" : "calendar"
                )
                .font(CadenceFont.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(CadenceColor.textSecondary)

            Menu {
                Button("All Courses") { courseFilter = nil }
                if !courses.isEmpty {
                    Divider()
                    ForEach(courses) { course in
                        Button {
                            courseFilter = course.code
                        } label: {
                            if courseFilter == course.code {
                                Label(course.code, systemImage: "checkmark")
                            } else {
                                Text(course.code)
                            }
                        }
                    }
                }
            } label: {
                Text(courseFilter ?? "All Courses")
                    .font(CadenceFont.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Toggle("Show completed", isOn: $showsCompleted)
                .toggleStyle(.checkbox)
                .font(CadenceFont.caption)

            Spacer()

            if selectedDate != nil {
                Button("Clear day filter") { selectedDate = nil }
                    .buttonStyle(.link)
                    .font(CadenceFont.caption)
            }
        }
    }

    // MARK: - List

    @ViewBuilder
    private var listArea: some View {
        if deadlines.isEmpty {
            EmptyStateView(
                icon: "checklist",
                title: "No Deadlines Yet",
                message: "Assignments and exams you add will appear here, grouped by how soon they're due."
            ) {
                Button("Add Deadline") { editorContext = .new }
                    .buttonStyle(.borderedProminent)
                    .tint(CadenceColor.accent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if groupedSections.isEmpty {
            EmptyStateView(
                icon: "line.3.horizontal.decrease.circle",
                title: "Nothing Matches",
                message: emptyFilterMessage
            ) {
                Button("Reset Filters", action: resetFilters)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: CadenceSpacing.lg, pinnedViews: [.sectionHeaders]) {
                    ForEach(groupedSections, id: \.section) { group in
                        Section {
                            VStack(spacing: CadenceSpacing.sm) {
                                ForEach(group.deadlines, id: \.id) { deadline in
                                    DeadlineRowView(
                                        deadline: deadline,
                                        courseName: courseName(for: deadline.courseCode),
                                        onToggleComplete: { toggleComplete(deadline) },
                                        onEdit: { editorContext = .existing(deadline) },
                                        onDelete: { deadlineToDelete = deadline }
                                    )
                                }
                            }
                        } header: {
                            sectionHeader(group.section, count: group.deadlines.count)
                        }
                    }
                }
                .padding(CadenceSpacing.xl)
            }
        }
    }

    private func sectionHeader(_ section: DeadlineSection, count: Int) -> some View {
        HStack(spacing: CadenceSpacing.sm) {
            SectionLabel(section.title)
            CountBadge(count: count, status: section.status)
            Spacer()
        }
        .padding(.vertical, CadenceSpacing.xs)
        .background(CadenceColor.ground)
    }

    private var emptyFilterMessage: String {
        if selectedDate != nil {
            return "No deadlines on the selected day match your filters."
        }
        if courseFilter != nil {
            return "No deadlines for this course match your filters."
        }
        return "Everything is complete. Turn on \u{201C}Show completed\u{201D} to see finished deadlines."
    }

    private func resetFilters() {
        courseFilter = nil
        selectedDate = nil
        showsCompleted = true
    }

    // MARK: - Grouping

    private struct DeadlineGroup {
        let section: DeadlineSection
        let deadlines: [Deadline]
    }

    /// Applies the day/course/completed filters, then buckets what's left by
    /// urgency. Ordering within a bucket stays the `@Query`'s due-date sort.
    private var groupedSections: [DeadlineGroup] {
        let calendar = Calendar.current
        let filtered = deadlines.filter { deadline in
            if let selectedDate, !calendar.isDate(deadline.dueDate, inSameDayAs: selectedDate) {
                return false
            }
            if let courseFilter, deadline.courseCode != courseFilter {
                return false
            }
            if !showsCompleted, deadline.isComplete {
                return false
            }
            return true
        }

        return DeadlineSection.allCases.compactMap { section in
            let matching = filtered.filter {
                section.contains(DeadlineSnapshot($0), now: .now, calendar: calendar)
            }
            return matching.isEmpty ? nil : DeadlineGroup(section: section, deadlines: matching)
        }
    }

    // MARK: - Sync status banner

    /// What, if anything, the banner should show: a permission problem (blocks all
    /// sync) takes priority over a one-off sync failure — both are surfaced, never
    /// silent.
    private enum SyncBannerKind {
        case permissionIssue
        case syncError(String)
    }

    private var syncBannerKind: SyncBannerKind? {
        switch calendarSync.authorizationState {
        case .denied, .restricted, .unknown:
            .permissionIssue
        case .authorized, .notDetermined:
            calendarSync.lastSyncError.map(SyncBannerKind.syncError)
        }
    }

    private func syncBannerView(_ kind: SyncBannerKind) -> some View {
        HStack(alignment: .top, spacing: CadenceSpacing.md) {
            Image(systemName: "calendar.badge.exclamationmark")
                .foregroundStyle(CadenceColor.warning)
            VStack(alignment: .leading, spacing: CadenceSpacing.xs) {
                switch kind {
                case .permissionIssue:
                    Text("Calendar Access Needed")
                        .font(CadenceFont.rowTitle)
                        .foregroundStyle(CadenceColor.textPrimary)
                    Text("Cadence can't sync deadlines to the Calendar app until access is granted. Deadlines still save in Cadence either way.")
                        .font(CadenceFont.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                    Button("Open System Settings\u{2026}") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(CadenceFont.caption)

                case let .syncError(reason):
                    Text("Calendar Sync Failed")
                        .font(CadenceFont.rowTitle)
                        .foregroundStyle(CadenceColor.textPrimary)
                    Text(reason)
                        .font(CadenceFont.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(CadenceSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.warning.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.warning.opacity(0.3))
        )
    }

    // MARK: - Actions

    private func courseName(for code: String) -> String {
        courses.first(where: { $0.code == code })?.name ?? code
    }

    private func toggleComplete(_ deadline: Deadline) {
        deadline.isComplete.toggle()
        deadline.completedDate = deadline.isComplete ? .now : nil
        do {
            try modelContext.save()
        } catch {
            return
        }
        changePublisher.record(.deadlineChanged(courseCode: deadline.courseCode))
        syncAfterSave(deadline)
    }

    private func delete(_ deadline: Deadline) {
        let snapshot = DeadlineSnapshot(deadline)
        modelContext.delete(deadline)
        try? modelContext.save()
        changePublisher.record(.deadlineChanged(courseCode: snapshot.courseCode))
        Task { @MainActor in
            let outcome = await DeadlineCalendarSync.apply(action: .delete, to: snapshot, using: calendarSync)
            if case let .failed(reason) = outcome {
                calendarSync.recordSyncFailure(reason)
            }
        }
    }

    /// Runs the EventKit sync for a just-saved deadline and, on a fresh create,
    /// persists the returned event identifier back onto the model.
    private func syncAfterSave(_ deadline: Deadline) {
        let snapshot = DeadlineSnapshot(deadline)
        Task { @MainActor in
            let outcome = await DeadlineCalendarSync.apply(action: .save, to: snapshot, using: calendarSync)
            switch outcome {
            case let .created(identifier):
                deadline.eventIdentifier = identifier
                try? modelContext.save()
            case .updated:
                break
            case .skipped:
                break
            case .deleted:
                // Never returned for a `.save` action; exhaustiveness only.
                break
            case let .failed(reason):
                calendarSync.recordSyncFailure(reason)
            }
        }
    }
}

/// The urgency buckets the deadline list is grouped into.
///
/// Pure presentation over `DeadlineListLogic.isOverdue` plus plain calendar
/// comparisons — no new scheduling rules. Completed deadlines always land in
/// `.completed` regardless of their date, so a finished item never sits in
/// "Overdue" shouting at the user.
enum DeadlineSection: String, CaseIterable, Identifiable {
    case overdue
    case today
    case thisWeek
    case later
    case completed

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .overdue: "Overdue"
        case .today: "Today"
        case .thisWeek: "This Week"
        case .later: "Later"
        case .completed: "Completed"
        }
    }

    var status: CadenceStatus {
        switch self {
        case .overdue: .danger
        case .today: .warning
        case .thisWeek: .info
        case .later: .neutral
        case .completed: .success
        }
    }

    func contains(_ deadline: DeadlineSnapshot, now: Date, calendar: Calendar = .current) -> Bool {
        if deadline.isComplete {
            return self == .completed
        }
        if DeadlineListLogic.isOverdue(deadline, now: now) {
            return self == .overdue
        }
        if calendar.isDate(deadline.dueDate, inSameDayAs: now) {
            return self == .today
        }
        // "This week" means the next 7 days, not the remainder of the calendar
        // week — a Sunday deadline shouldn't fall out of the bucket just because
        // it's Saturday.
        if let weekOut = calendar.date(byAdding: .day, value: 7, to: now), deadline.dueDate <= weekOut {
            return self == .thisWeek
        }
        return self == .later
    }
}

/// Drives which sheet `DeadlineEditorView` presents — add-new vs. edit-existing.
private enum DeadlineEditorContext: Identifiable {
    case new
    case existing(Deadline)

    var id: String {
        switch self {
        case .new: "new"
        case let .existing(deadline): deadline.id.uuidString
        }
    }
}

/// One row: complete toggle, title/course, countdown, edit-on-tap, and a delete
/// button that only appears on hover — it used to sit permanently on every row,
/// putting a destructive control in the resting state of the entire list.
private struct DeadlineRowView: View {
    let deadline: Deadline
    let courseName: String
    let onToggleComplete: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    private var snapshot: DeadlineSnapshot {
        DeadlineSnapshot(deadline)
    }

    private var isOverdue: Bool {
        DeadlineListLogic.isOverdue(snapshot, now: .now)
    }

    private var countdownText: String {
        DeadlineListLogic.countdownText(for: snapshot, now: .now)
    }

    private var countdownColor: Color {
        if deadline.isComplete {
            return CadenceColor.textTertiary
        }
        return isOverdue ? CadenceColor.danger : CadenceColor.textSecondary
    }

    var body: some View {
        HStack(spacing: CadenceSpacing.md) {
            Button(action: onToggleComplete) {
                Image(systemName: deadline.isComplete ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(deadline.isComplete ? CadenceColor.success : CadenceColor.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(deadline.isComplete ? "Mark incomplete" : "Mark complete")

            VStack(alignment: .leading, spacing: 3) {
                Text(deadline.title)
                    .font(CadenceFont.rowTitle)
                    .foregroundStyle(deadline.isComplete ? CadenceColor.textTertiary : CadenceColor.textPrimary)
                    .strikethrough(deadline.isComplete)
                Text(courseName)
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
            }

            Spacer(minLength: CadenceSpacing.sm)

            VStack(alignment: .trailing, spacing: 3) {
                Text(deadline.dueDate, format: .dateTime.month(.abbreviated).day())
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
                Text(countdownText)
                    .font(CadenceFont.metric)
                    .foregroundStyle(countdownColor)
            }

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(CadenceColor.textTertiary)
            .opacity(isHovering ? 1 : 0)
            .accessibilityLabel("Delete \(deadline.title)")
        }
        .padding(.horizontal, CadenceSpacing.lg)
        .padding(.vertical, CadenceSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(isHovering ? CadenceColor.surfaceCardHover : CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(isOverdue && !deadline.isComplete
                    ? CadenceColor.danger.opacity(0.4)
                    : CadenceColor.border)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        // The delete button is hover-revealed, so it needs to stay reachable for
        // anyone not using a pointer.
        .contextMenu {
            Button("Edit\u{2026}", action: onEdit)
            Button(deadline.isComplete ? "Mark Incomplete" : "Mark Complete", action: onToggleComplete)
            Divider()
            Button("Delete\u{2026}", role: .destructive, action: onDelete)
        }
    }
}

#Preview {
    DeadlinesView()
        .modelContainer(for: [Course.self, Deadline.self], inMemory: true)
        .environment(CalendarSyncManager())
        .environment(VaultChangePublisher())
        .frame(width: 820, height: 700)
}
