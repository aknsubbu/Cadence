//
//  CalendarSyncSettingsSection.swift
//  Cadence
//
//  Settings §3.13 "Toggle for calendar sync target" + permission status, added
//  by Sprint 2. Kept as its own self-contained `Section`-returning view and
//  wired into SettingsView.swift with a single line, so Sprint 5's concurrent
//  edits to that same file (git remote / auto-push settings) stay a trivial
//  merge.
//

import AppKit
import SwiftUI

struct CalendarSyncSettingsSection: View {
    @Environment(CalendarSyncManager.self) private var calendarSync

    var body: some View {
        Section {
            statusRow
            if calendarSync.authorizationState == .authorized {
                targetCalendarRow
            }
        } header: {
            Text("Calendar Sync")
        } footer: {
            Text("Every deadline you add, edit, complete, or delete syncs to a Calendar event, so it shows up system-wide (Calendar app, notifications, Siri).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch calendarSync.authorizationState {
        case .authorized:
            LabeledContent("Access") {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

        case .notDetermined:
            LabeledContent("Access") {
                Button("Grant Calendar Access\u{2026}") {
                    Task { await calendarSync.requestAccess() }
                }
            }

        case .denied, .restricted, .unknown:
            LabeledContent("Access") {
                VStack(alignment: .trailing, spacing: 6) {
                    Label(statusDescription, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(CadenceColor.warning)
                        .labelStyle(.titleAndIcon)
                    Button("Open System Settings\u{2026}") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    private var statusDescription: String {
        switch calendarSync.authorizationState {
        case .denied: "Access denied"
        case .restricted: "Access restricted (device policy)"
        case .unknown: "Access status unknown"
        default: ""
        }
    }

    private var targetCalendarRow: some View {
        LabeledContent("Sync to") {
            if calendarSync.availableCalendars.isEmpty {
                Text("Cadence (created automatically)")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Sync to", selection: targetCalendarBinding) {
                    ForEach(calendarSync.availableCalendars) { option in
                        Text(option.title).tag(option.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }
        }
    }

    private var targetCalendarBinding: Binding<String> {
        Binding(
            get: {
                calendarSync.selectedCalendarIdentifier
                    ?? calendarSync.availableCalendars.first(where: { $0.title == CalendarSyncManager.defaultCalendarTitle })?.id
                    ?? calendarSync.availableCalendars.first?.id
                    ?? ""
            },
            set: { calendarSync.selectCalendar(identifier: $0) }
        )
    }
}

#Preview {
    Form {
        CalendarSyncSettingsSection()
    }
    .formStyle(.grouped)
    .environment(CalendarSyncManager())
}
