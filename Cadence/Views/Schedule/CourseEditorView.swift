//
//  CourseEditorView.swift
//  Cadence
//
//  Manual course add/edit sheet (spec §3.1, §8 Sprint 1). Enforces the two
//  app-logic invariants called out in the Sprint 0 handoff: `code` uniqueness
//  and folder-name safety (CourseCodeValidator) — there is deliberately no
//  schema-level constraint (see Course.swift).
//

import SwiftData
import SwiftUI

struct CourseEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultChangePublisher.self) private var changePublisher

    let existingCourses: [Course]
    let courseToEdit: Course?

    @State private var code: String
    @State private var name: String
    @State private var defaultInstructor: String
    @State private var colorHex: String
    @State private var sessions: [SessionBlock]
    /// Term bounds are opt-in: a course with no term set behaves exactly as it did
    /// before terms existed (meets forever), so the toggle starts off for old data.
    @State private var hasTerm: Bool
    @State private var termStart: Date
    @State private var termEnd: Date
    @State private var validationError: CourseCodeValidator.ValidationError?
    @State private var showDeleteConfirmation = false

    init(existingCourses: [Course], courseToEdit: Course? = nil) {
        self.existingCourses = existingCourses
        self.courseToEdit = courseToEdit
        _code = State(initialValue: courseToEdit?.code ?? "")
        _name = State(initialValue: courseToEdit?.name ?? "")
        _defaultInstructor = State(initialValue: courseToEdit?.defaultInstructor ?? "")
        _colorHex = State(initialValue: courseToEdit?.colorHex ?? (CoursePalette.presets.first ?? "#ec3013"))
        _sessions = State(initialValue: courseToEdit?.sessions ?? [])
        let start = courseToEdit?.termStart
        let end = courseToEdit?.termEnd
        _hasTerm = State(initialValue: start != nil || end != nil)
        _termStart = State(initialValue: start ?? .now)
        // Defaults to roughly a semester out, so switching the toggle on doesn't produce
        // a zero-length term that immediately hides the course.
        _termEnd = State(initialValue: end ?? Calendar.current.date(byAdding: .month, value: 4, to: start ?? .now) ?? .now)
    }

    private var isEditing: Bool {
        courseToEdit != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Course") {
                    TextField("Code (e.g. FundAlgo)", text: $code)
                    TextField("Name", text: $name)
                    TextField("Default Instructor", text: $defaultInstructor)
                    colorPicker
                }

                Section {
                    Toggle("Set term dates", isOn: $hasTerm)
                    if hasTerm {
                        DatePicker("First day", selection: $termStart, displayedComponents: .date)
                        DatePicker("Last day", selection: $termEnd, in: termStart..., displayedComponents: .date)
                    }
                } header: {
                    Text("Term")
                } footer: {
                    Text(hasTerm
                        ? "Both days are inclusive. Outside them this course won't appear on Today, won't drive the next-class countdown, and won't send class notifications."
                        : "Without term dates this course meets every week forever \u{2014} including after the semester ends.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach($sessions) { $block in
                        SessionBlockEditorRow(block: $block) {
                            sessions.removeAll { $0.id == block.id }
                        }
                    }
                    Button {
                        sessions.append(SessionBlock())
                    } label: {
                        Label("Add Session", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Sessions")
                } footer: {
                    Text("No fixed meeting time? Skip this — you can still track deadlines, resources, and notes for this course.")
                }

                if let validationError {
                    Text(validationError.errorDescription ?? "Invalid course code.")
                        .foregroundStyle(CadenceColor.danger)
                        .font(.footnote)
                }

                if isEditing {
                    Section {
                        Button("Delete Course\u{2026}", role: .destructive) {
                            showDeleteConfirmation = true
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isEditing ? "Edit Course" : "Add Course")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .confirmationDialog(
                "Delete \(courseToEdit?.name ?? "this course")?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Course", role: .destructive, action: deleteCourse)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This also removes any deadlines and review topics linked to this course. This can't be undone.")
            }
        }
        .frame(width: 520, height: 580)
    }

    private var colorPicker: some View {
        HStack(spacing: 10) {
            ForEach(CoursePalette.presets, id: \.self) { hex in
                Circle()
                    .fill(Color(hex: hex))
                    .frame(width: 22, height: 22)
                    .overlay(
                        Circle()
                            .strokeBorder(CadenceColor.textPrimary, lineWidth: colorHex == hex ? 2 : 0)
                    )
                    .onTapGesture { colorHex = hex }
                    .accessibilityLabel(hex)
            }
        }
        .padding(.vertical, 2)
    }

    private func save() {
        if let error = CourseCodeValidator.validate(
            code: code,
            excludingCourseID: courseToEdit?.id,
            existingCourses: existingCourses
        ) {
            validationError = error
            return
        }

        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        if let courseToEdit {
            courseToEdit.code = trimmedCode
            courseToEdit.name = trimmedName
            courseToEdit.defaultInstructor = defaultInstructor
            courseToEdit.colorHex = colorHex
            courseToEdit.sessions = sessions
            courseToEdit.termStart = hasTerm ? termStart : nil
            courseToEdit.termEnd = hasTerm ? termEnd : nil
        } else {
            let newCourse = Course(
                code: trimmedCode,
                name: trimmedName,
                defaultInstructor: defaultInstructor,
                colorHex: colorHex,
                sessions: sessions,
                termStart: hasTerm ? termStart : nil,
                termEnd: hasTerm ? termEnd : nil
            )
            modelContext.insert(newCourse)
        }

        do {
            try modelContext.save()
            changePublisher.record(isEditing ? .courseEdited(code: trimmedCode) : .courseAdded(code: trimmedCode))
            dismiss()
        } catch {
            validationError = nil
        }
    }

    /// Deletes the course and, per the Sprint 0 handoff (no cascade delete
    /// exists — `Course`/`Deadline`/`Topic` join via a loose `courseCode`
    /// string), any Deadline/Topic rows that would otherwise be orphaned.
    private func deleteCourse() {
        guard let courseToEdit else { return }
        let code = courseToEdit.code

        let deadlineDescriptor = FetchDescriptor<Deadline>(predicate: #Predicate { $0.courseCode == code })
        let topicDescriptor = FetchDescriptor<Topic>(predicate: #Predicate { $0.courseCode == code })

        if let orphanedDeadlines = try? modelContext.fetch(deadlineDescriptor) {
            for deadline in orphanedDeadlines {
                modelContext.delete(deadline)
            }
        }
        if let orphanedTopics = try? modelContext.fetch(topicDescriptor) {
            for topic in orphanedTopics {
                modelContext.delete(topic)
            }
        }

        modelContext.delete(courseToEdit)
        try? modelContext.save()
        changePublisher.record(.courseDeleted(code: code))
        dismiss()
    }
}

/// One row in the session-block editor: weekday, type, start/end time, room,
/// and an optional per-block instructor override.
private struct SessionBlockEditorRow: View {
    @Binding var block: SessionBlock
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Day", selection: $block.weekday) {
                    ForEach(Weekday.allCases) { day in
                        Text(day.displayName).tag(day)
                    }
                }
                .labelsHidden()
                .frame(width: 130)

                Picker("Type", selection: $block.sessionType) {
                    ForEach(SessionType.allCases) { type in
                        Text(type.displayName).tag(type)
                    }
                }
                .labelsHidden()
                .frame(width: 120)

                Spacer()

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                DatePicker("Start", selection: startBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                Text("\u{2013}")
                    .foregroundStyle(.secondary)
                DatePicker("End", selection: endBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                Spacer()
            }

            TextField("Location", text: $block.location)
            TextField("Instructor override (optional)", text: instructorOverrideBinding)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var startBinding: Binding<Date> {
        Binding(
            get: { Self.date(fromMinutes: block.startMinutes) },
            set: { block.startMinutes = Self.minutes(from: $0) }
        )
    }

    private var endBinding: Binding<Date> {
        Binding(
            get: { Self.date(fromMinutes: block.endMinutes) },
            set: { block.endMinutes = Self.minutes(from: $0) }
        )
    }

    private var instructorOverrideBinding: Binding<String> {
        Binding(
            get: { block.instructorOverride ?? "" },
            set: { block.instructorOverride = $0.isEmpty ? nil : $0 }
        )
    }

    /// Anchors minutes-from-midnight to a fixed reference date so `DatePicker`
    /// (which needs a full `Date`) round-trips cleanly through `.hourAndMinute`.
    private static func date(fromMinutes minutes: Int) -> Date {
        var components = DateComponents()
        components.year = 2000
        components.month = 1
        components.day = 1
        components.hour = minutes / 60
        components.minute = minutes % 60
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private static func minutes(from date: Date) -> Int {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }
}

#Preview {
    CourseEditorView(existingCourses: [])
        .environment(VaultChangePublisher())
}
