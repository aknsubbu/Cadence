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
    /// Points are entered as text so the fields can be genuinely EMPTY. A `Double` bound
    /// through a number formatter shows 0, and "0 out of 0" is a different claim from
    /// "not graded yet" — the first would drag an ungraded assignment into the average.
    @State private var pointsEarnedText: String
    @State private var pointsPossibleText: String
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
        _pointsEarnedText = State(initialValue: Self.text(from: deadlineToEdit?.pointsEarned))
        _pointsPossibleText = State(initialValue: Self.text(from: deadlineToEdit?.pointsPossible))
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

                    Section {
                        LabeledContent("Score") {
                            HStack(spacing: CadenceSpacing.sm) {
                                TextField("—", text: $pointsEarnedText)
                                    .frame(width: 70)
                                    .multilineTextAlignment(.trailing)
                                Text("out of")
                                    .foregroundStyle(.secondary)
                                TextField("—", text: $pointsPossibleText)
                                    .frame(width: 70)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    } header: {
                        Text("Grading")
                    } footer: {
                        Text("Optional. Leave the score blank until it's marked \u{2014} an ungraded assignment is excluded from your average rather than counted as zero.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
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
            deadlineToEdit.pointsEarned = Self.points(from: pointsEarnedText)
            deadlineToEdit.pointsPossible = Self.points(from: pointsPossibleText)
            deadline = deadlineToEdit
        } else {
            let newDeadline = Deadline(
                courseCode: courseCode,
                title: trimmedTitle,
                dueDate: dueDate,
                pointsEarned: Self.points(from: pointsEarnedText),
                pointsPossible: Self.points(from: pointsPossibleText)
            )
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
    /// Blank or unparseable text means "not set" — never 0, which would read as a real
    /// score of zero. A negative value is likewise treated as unset rather than clamped,
    /// since there is no sensible negative score.
    static func points(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let value = Double(trimmed), value >= 0 else { return nil }
        return value
    }

    /// Renders a stored value back into the field, dropping a pointless ".0" so an
    /// integer score round-trips as "18" rather than "18.0".
    static func text(from value: Double?) -> String {
        guard let value else { return "" }
        return value == value.rounded() ? String(Int(value)) : String(value)
    }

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
