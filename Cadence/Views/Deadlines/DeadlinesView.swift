//
//  DeadlinesView.swift
//  Cadence
//
//  Deadline tracker (spec §3.3, §8 Sprint 2): add/edit/complete/delete
//  deadlines, sorted by due date with countdown text, overdue items flagged
//  red. Every create/edit/complete/delete additionally syncs a Calendar event
//  via `CalendarSyncManager` (EventKit) — see DeadlineCalendarSync.swift for
//  the pure decision logic this view drives. Sync never blocks or gates CRUD:
//  a deadline always saves locally first; a failed/skipped sync only shows a
//  banner, never blocks the edit or crashes.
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

    /// Deadlines due on `selectedDate`, or every deadline when nothing's
    /// selected — this is what the list below the calendar actually renders.
    private var filteredDeadlines: [Deadline] {
        guard let selectedDate else { return deadlines }
        let calendar = Calendar.current
        return deadlines.filter { calendar.isDate($0.dueDate, inSameDayAs: selectedDate) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let banner = syncBannerKind {
                syncBannerView(banner)
                    .padding([.horizontal, .top], 24)
            }

            if !deadlines.isEmpty {
                DeadlineCalendarView(deadlines: deadlines.map(DeadlineSnapshot.init), selectedDate: $selectedDate)
                    .padding([.horizontal, .top], 24)
            }

            if let selectedDate {
                HStack {
                    Text("Deadlines on \(selectedDate.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .font(.system(.subheadline, weight: .bold))
                        .foregroundStyle(CadenceColor.textSecondary)
                    Spacer()
                    Button("Show All") { self.selectedDate = nil }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
            }

            if deadlines.isEmpty {
                EmptyStateView(
                    icon: "checklist",
                    title: "No Deadlines Yet",
                    message: "Assignments and exams you add will appear here, sorted by due date."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredDeadlines.isEmpty {
                Text("No deadlines on this day.")
                    .font(.subheadline)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredDeadlines) { deadline in
                            DeadlineRowView(
                                deadline: deadline,
                                courseName: courseName(for: deadline.courseCode),
                                onToggleComplete: { toggleComplete(deadline) },
                                onEdit: { editorContext = .existing(deadline) },
                                onDelete: { deadlineToDelete = deadline }
                            )
                        }
                    }
                    .padding(24)
                }
            }
        }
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
            // asked. `requestFullAccessToEvents` only surfaces the system
            // prompt once (later calls just report status), so it's safe and
            // necessary to call it proactively here — otherwise sync would
            // silently fail forever for anyone who never opens Settings, which
            // is the one path that used to call `requestAccess()`.
            if calendarSync.authorizationState == .notDetermined {
                await calendarSync.requestAccess()
            }
        }
    }

    // MARK: - Sync status banner

    /// What, if anything, the banner should show: a permission problem (blocks
    /// all sync) takes priority over a one-off sync failure (e.g. a linked
    /// event was deleted outside Cadence) — both are surfaced, never silent.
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
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "calendar.badge.exclamationmark")
                .foregroundStyle(CadenceColor.accent)
            VStack(alignment: .leading, spacing: 4) {
                switch kind {
                case .permissionIssue:
                    Text("Calendar Access Needed")
                        .font(.system(.subheadline, weight: .bold))
                        .foregroundStyle(CadenceColor.textPrimary)
                    Text("Cadence can't sync deadlines to the Calendar app until access is granted. Deadlines still save in Cadence either way.")
                        .font(.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                    Button("Open System Settings\u{2026}") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)

                case let .syncError(reason):
                    Text("Calendar Sync Failed")
                        .font(.system(.subheadline, weight: .bold))
                        .foregroundStyle(CadenceColor.textPrimary)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.accent.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.accent.opacity(0.3))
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

    /// Runs the EventKit sync for a just-saved deadline and, on a fresh
    /// create, persists the returned event identifier back onto the model.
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

/// One row: complete toggle, title/course/due-date, countdown text (red when
/// overdue), edit-on-tap, and a delete button.
private struct DeadlineRowView: View {
    let deadline: Deadline
    let courseName: String
    let onToggleComplete: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var snapshot: DeadlineSnapshot {
        DeadlineSnapshot(deadline)
    }

    private var isOverdue: Bool {
        DeadlineListLogic.isOverdue(snapshot, now: .now)
    }

    private var countdownText: String {
        DeadlineListLogic.countdownText(for: snapshot, now: .now)
    }

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onToggleComplete) {
                Image(systemName: deadline.isComplete ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(deadline.isComplete ? CadenceColor.accent : CadenceColor.textTertiary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(deadline.title)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(deadline.isComplete ? CadenceColor.textTertiary : CadenceColor.textPrimary)
                    .strikethrough(deadline.isComplete)
                Text(courseName)
                    .font(.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                Text(deadline.dueDate, format: .dateTime.month(.abbreviated).day().year())
                    .font(.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
                Text(countdownText)
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(isOverdue ? .red : (deadline.isComplete ? CadenceColor.textTertiary : CadenceColor.accent))
            }

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(CadenceColor.textTertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(isOverdue ? Color.red.opacity(0.4) : CadenceColor.border)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }
}

#Preview {
    DeadlinesView()
        .modelContainer(for: [Course.self, Deadline.self], inMemory: true)
        .environment(CalendarSyncManager())
        .environment(VaultChangePublisher())
}
