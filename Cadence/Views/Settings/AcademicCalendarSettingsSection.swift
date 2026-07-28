//
//  AcademicCalendarSettingsSection.swift
//  Cadence
//
//  Editor for the no-class days in `<vault>/Cadence/calendar.yaml` (docs/roadmap.md G6).
//
//  Without this the format would exist but the feature wouldn't: recording a holiday would
//  mean hand-editing YAML. The file stays hand-editable — that's the point of the format —
//  but the common case shouldn't require it.
//
//  Writes straight through on each change rather than batching behind a Save button. The
//  list is small, each edit is self-contained, and a settings pane with unsaved state is a
//  reliable way to lose an edit to a window close.
//

import SwiftUI

struct AcademicCalendarSettingsSection: View {
    @Environment(VaultManager.self) private var vaultManager
    @Environment(AcademicCalendarStore.self) private var store
    @Environment(VaultChangePublisher.self) private var changePublisher

    @State private var errorMessage: String?

    var body: some View {
        Section {
            if vaultManager.currentVaultURL == nil {
                Text("Choose a vault folder to record no-class days.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sortedExclusions, id: \.date) { exclusion in
                    exclusionRow(exclusion)
                }

                Button {
                    addExclusion()
                } label: {
                    Label("Add No-Class Day", systemImage: "plus")
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(CadenceColor.danger)
            }
        } header: {
            Text("No-Class Days")
        } footer: {
            Text("Holidays, reading weeks, breaks. These apply to every course: on these days nothing shows on Today and the next-class countdown skips ahead. Stored as \(AcademicCalendar.relativePath) in your vault, so you can also edit them in any text editor.\n\nClass notifications are scheduled as repeating weekly alerts, so they still fire on these days — only a course whose term has ended goes silent.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// Sorted for a stable, scannable list — the underlying array is in file order.
    private var sortedExclusions: [AcademicCalendar.Exclusion] {
        store.calendar.exclusions.sorted { $0.date < $1.date }
    }

    private func exclusionRow(_ exclusion: AcademicCalendar.Exclusion) -> some View {
        HStack(spacing: CadenceSpacing.sm) {
            DatePicker(
                "",
                selection: binding(for: exclusion, keyPath: \.date),
                displayedComponents: .date
            )
            .labelsHidden()

            TextField("Reason (optional)", text: binding(for: exclusion, keyPath: \.reason))
                .textFieldStyle(.roundedBorder)

            Button {
                remove(exclusion)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(CadenceColor.textTertiary)
            .help("Remove this day")
            .accessibilityLabel("Remove no-class day")
        }
    }

    /// Binds one field of one exclusion, writing the whole calendar back on change.
    ///
    /// Rows are identified by their ORIGINAL date rather than by index: the list is
    /// displayed sorted, so editing a date reorders it mid-edit and an index-based binding
    /// would start writing to whichever row slid into that position.
    private func binding<Value>(
        for exclusion: AcademicCalendar.Exclusion,
        keyPath: WritableKeyPath<AcademicCalendar.Exclusion, Value>
    ) -> Binding<Value> {
        Binding(
            get: {
                (store.calendar.exclusions.first { $0.date == exclusion.date } ?? exclusion)[keyPath: keyPath]
            },
            set: { newValue in
                var updated = store.calendar
                guard let index = updated.exclusions.firstIndex(where: { $0.date == exclusion.date }) else { return }
                updated.exclusions[index][keyPath: keyPath] = newValue
                persist(updated)
            }
        )
    }

    private func addExclusion() {
        var updated = store.calendar
        // Nudge past any day already listed, so a second "Add" doesn't create a duplicate
        // date — which the date-keyed bindings above could not tell apart.
        var candidate = Calendar.current.startOfDay(for: .now)
        while updated.exclusions.contains(where: { Calendar.current.isDate($0.date, inSameDayAs: candidate) }) {
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: candidate) else { break }
            candidate = next
        }
        updated.exclusions.append(.init(date: candidate, reason: ""))
        persist(updated)
    }

    private func remove(_ exclusion: AcademicCalendar.Exclusion) {
        var updated = store.calendar
        updated.exclusions.removeAll { $0.date == exclusion.date }
        persist(updated)
    }

    private func persist(_ updated: AcademicCalendar) {
        guard let vaultURL = vaultManager.currentVaultURL else { return }
        do {
            try store.save(updated, vaultURL: vaultURL)
            errorMessage = nil
            changePublisher.record(.settingsChanged)
        } catch {
            errorMessage = "Couldn't save: \(error.localizedDescription)"
        }
    }
}
