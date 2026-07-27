//
//  NotificationSettingsSection.swift
//  Cadence
//
//  Settings §3.13 "Notification timing preferences", added by Sprint 7 — a
//  self-contained `Section`-returning view wired into SettingsView.swift with a
//  single line, matching the CalendarSync/ObsidianVaultName/VersionControl
//  section pattern.
//
//  Permission flow (no nagging): the master toggle is off by default and only
//  requests system permission when switched on here — never at launch (see
//  NotificationManager). Denial surfaces an "Open System Settings" row, same
//  as CalendarSyncSettingsSection's denied handling.
//

import AppKit
import SwiftData
import SwiftUI

struct NotificationSettingsSection: View {
    @Environment(NotificationManager.self) private var notificationManager
    @Query private var courses: [Course]
    @Query private var deadlines: [Deadline]
    @Query private var topics: [Topic]

    private let store = NotificationSettingsStore()

    @State private var notificationsEnabled = false
    @State private var minutesBeforeClass = 15
    @State private var digestHour = 8
    @State private var digestMinute = 0
    @State private var classAlertsEnabled = true
    @State private var digestEnabled = true

    private static let leadTimeOptions = [5, 10, 15, 20, 30, 45, 60]

    var body: some View {
        Section {
            masterToggleRow

            if notificationsEnabled, notificationManager.authorizationState == .authorized {
                classAlertsRow
                if classAlertsEnabled {
                    leadTimeRow
                }
                digestRow
                if digestEnabled {
                    digestTimeRow
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Digest counts are a snapshot from the last time Cadence was open, not recomputed live when the notification fires.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: loadFromStore)
    }

    // MARK: - Rows

    @ViewBuilder
    private var masterToggleRow: some View {
        switch notificationManager.authorizationState {
        case .authorized, .provisional:
            Toggle("Enable Notifications", isOn: masterToggleBinding)

        case .notDetermined:
            LabeledContent("Enable Notifications") {
                Button("Grant Notification Access\u{2026}") {
                    Task {
                        await notificationManager.requestAuthorization()
                        guard notificationManager.authorizationState == .authorized else { return }
                        notificationsEnabled = true
                        store.notificationsEnabled = true
                        await reschedule()
                    }
                }
            }

        case .denied:
            LabeledContent("Enable Notifications") {
                VStack(alignment: .trailing, spacing: 6) {
                    Label("Access denied", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(CadenceColor.warning)
                        .labelStyle(.titleAndIcon)
                    Button("Open System Settings\u{2026}") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    private var classAlertsRow: some View {
        Toggle("Class Alerts", isOn: classAlertsEnabledBinding)
    }

    private var leadTimeRow: some View {
        LabeledContent("Alert Before Class") {
            Picker("Alert Before Class", selection: minutesBeforeClassBinding) {
                ForEach(Self.leadTimeOptions, id: \.self) { minutes in
                    Text("\(minutes) min").tag(minutes)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 140)
        }
    }

    private var digestRow: some View {
        Toggle("Daily Digest", isOn: digestEnabledBinding)
    }

    private var digestTimeRow: some View {
        LabeledContent("Digest Time") {
            DatePicker("Digest Time", selection: digestTimeBinding, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.stepperField)
        }
    }

    // MARK: - Bindings

    private var masterToggleBinding: Binding<Bool> {
        Binding(
            get: { notificationsEnabled },
            set: { newValue in
                notificationsEnabled = newValue
                store.notificationsEnabled = newValue
                Task { await reschedule() }
            }
        )
    }

    private var classAlertsEnabledBinding: Binding<Bool> {
        Binding(
            get: { classAlertsEnabled },
            set: { newValue in
                classAlertsEnabled = newValue
                store.classAlertsEnabled = newValue
                Task { await reschedule() }
            }
        )
    }

    private var digestEnabledBinding: Binding<Bool> {
        Binding(
            get: { digestEnabled },
            set: { newValue in
                digestEnabled = newValue
                store.digestEnabled = newValue
                Task { await reschedule() }
            }
        )
    }

    private var minutesBeforeClassBinding: Binding<Int> {
        Binding(
            get: { minutesBeforeClass },
            set: { newValue in
                minutesBeforeClass = newValue
                store.minutesBeforeClass = newValue
                Task { await reschedule() }
            }
        )
    }

    private var digestTimeBinding: Binding<Date> {
        Binding(
            get: {
                var components = DateComponents()
                components.hour = digestHour
                components.minute = digestMinute
                return Calendar.current.date(from: components) ?? .now
            },
            set: { newDate in
                let components = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                digestHour = components.hour ?? 8
                digestMinute = components.minute ?? 0
                store.digestHour = digestHour
                store.digestMinute = digestMinute
                Task { await reschedule() }
            }
        )
    }

    // MARK: - Helpers

    private func loadFromStore() {
        notificationsEnabled = store.notificationsEnabled
        minutesBeforeClass = store.minutesBeforeClass
        digestHour = store.digestHour
        digestMinute = store.digestMinute
        classAlertsEnabled = store.classAlertsEnabled
        digestEnabled = store.digestEnabled
        Task { await notificationManager.refreshAuthorizationState() }
    }

    private func reschedule() async {
        await notificationManager.rescheduleAll(courses: courses, topics: topics, deadlines: deadlines)
    }
}

#Preview {
    NotificationSettingsPreview()
}

/// Preview wrapper: builds the manager off an in-memory container. Isolated in
/// its own view so the container-failure path (never force-unwrapped) stays
/// out of `NotificationSettingsSection`, mirroring `RootView`'s `RootPreview`.
private struct NotificationSettingsPreview: View {
    @State private var container = try? PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "NotificationSettingsPreview")

    var body: some View {
        if let container {
            let notificationManager = NotificationManager(modelContext: container.mainContext)
            Form {
                NotificationSettingsSection()
            }
            .formStyle(.grouped)
            .modelContainer(container)
            .environment(notificationManager)
        } else {
            Text("Preview container unavailable")
        }
    }
}
