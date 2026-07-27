//
//  DeadlineEditorView.swift
//  Cadence
//
//  Manual deadline add/edit sheet (spec §3.3, §8 Sprint 2), mirroring
//  CourseEditorView's shape. `onSave` runs after the local SwiftData save
//  succeeds and is where the caller (DeadlinesView) kicks off the EventKit
//  sync — this view never talks to CalendarSyncManager directly, keeping the
//  sync trigger centralized in one place.
//

import SwiftData
import SwiftUI

struct DeadlineEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultChangePublisher.self) private var changePublisher

    let courses: [Course]
    let deadlineToEdit: Deadline?
    /// Called with the saved `Deadline` after it's been inserted/updated and
    /// persisted locally.
    let onSave: (Deadline) -> Void

    @State private var title: String
    @State private var courseCode: String
    @State private var dueDate: Date
    @State private var validationMessage: String?

    init(
        courses: [Course],
        deadlineToEdit: Deadline? = nil,
        defaultDueDate: Date? = nil,
        onSave: @escaping (Deadline) -> Void
    ) {
        self.courses = courses
        self.deadlineToEdit = deadlineToEdit
        self.onSave = onSave
        _title = State(initialValue: deadlineToEdit?.title ?? "")
        _courseCode = State(initialValue: deadlineToEdit?.courseCode ?? courses.first?.code ?? "")
        _dueDate = State(initialValue: deadlineToEdit?.dueDate ?? Self.defaultDueDate(onDay: defaultDueDate))
    }

    private var isEditing: Bool {
        deadlineToEdit != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if courses.isEmpty {
                    Section {
                        Text("Add a course first — every deadline needs one to belong to.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("Deadline") {
                        TextField("Title (e.g. Problem Set 3)", text: $title)
                        Picker("Course", selection: $courseCode) {
                            ForEach(courses) { course in
                                Text(course.name.isEmpty ? course.code : course.name).tag(course.code)
                            }
                        }
                        DatePicker("Due", selection: $dueDate)
                    }
                }

                if let validationMessage {
                    Text(validationMessage)
                        .foregroundStyle(CadenceColor.danger)
                        .font(.footnote)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isEditing ? "Edit Deadline" : "Add Deadline")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(courses.isEmpty)
                }
            }
        }
        .frame(width: 460, height: 280)
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            validationMessage = "Title can't be empty."
            return
        }
        guard !courseCode.isEmpty else {
            validationMessage = "Choose a course."
            return
        }

        let deadline: Deadline
        if let deadlineToEdit {
            deadlineToEdit.title = trimmedTitle
            deadlineToEdit.courseCode = courseCode
            deadlineToEdit.dueDate = dueDate
            deadline = deadlineToEdit
        } else {
            let newDeadline = Deadline(courseCode: courseCode, title: trimmedTitle, dueDate: dueDate)
            modelContext.insert(newDeadline)
            deadline = newDeadline
        }

        do {
            try modelContext.save()
        } catch {
            validationMessage = "Couldn't save that deadline."
            return
        }

        changePublisher.record(.deadlineChanged(courseCode: courseCode))
        dismiss()
        onSave(deadline)
    }

    /// Defaults a new deadline to 11:59 PM on `day` (or today, if `day` is
    /// `nil`) — a common assignment due-time convention (matches
    /// docs/on-disk-format.md's example dueDate). `day` lets a date picked in
    /// DeadlineCalendarView pre-fill the due date while keeping the same
    /// end-of-day time convention.
    private static func defaultDueDate(onDay day: Date? = nil) -> Date {
        let calendar = Calendar.current
        let endOfDay = calendar.date(
            bySettingHour: 23, minute: 59, second: 0,
            of: day ?? .now
        )
        return endOfDay ?? .now
    }
}

#Preview {
    DeadlineEditorView(courses: [], onSave: { _ in })
        .environment(VaultChangePublisher())
}
