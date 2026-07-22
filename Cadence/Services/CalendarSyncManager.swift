//
//  CalendarSyncManager.swift
//  Cadence
//
//  The real, `EKEventStore`-backed `DeadlineCalendarSyncing` conformer (spec
//  §3.3 — calendar sync is required, not optional). Owns permission state and
//  the target Calendar ("Cadence", created on demand, or a user-chosen
//  alternative from Settings), mirroring VaultManager: a single canonical
//  MainActor `@Observable` that every UI layer reads/drives, injected via
//  `.environment`. The permission-decision/sync-decision *logic* lives in
//  DeadlineCalendarSync.swift, kept pure and off this class specifically so it
//  stays unit-testable without calendar permission — this file is
//  manual-verification only.
//
//  Uses the macOS 14 full-access API (`requestFullAccessToEvents`), not the
//  deprecated `requestAccess(to:)`.
//

import EventKit
import Foundation
import Observation

@MainActor
@Observable
final class CalendarSyncManager: DeadlineCalendarSyncing {
    enum AuthorizationState: Equatable {
        case notDetermined
        case authorized
        case denied
        case restricted
        case unknown
    }

    /// One writable calendar, surfaced to Settings' target-calendar picker.
    struct CalendarOption: Identifiable, Hashable {
        let id: String
        let title: String
    }

    enum SyncError: LocalizedError {
        case noAvailableSource
        case eventNotFound

        var errorDescription: String? {
            switch self {
            case .noAvailableSource:
                "Cadence couldn't find a place to create its Calendar."
            case .eventNotFound:
                "The linked calendar event is missing — it may have been deleted outside Cadence."
            }
        }
    }

    static let defaultCalendarTitle = "Cadence"
    private static let selectedCalendarKey = "com.aknsubbu.Cadence.calendarSync.selectedCalendarIdentifier"

    private(set) var authorizationState: AuthorizationState = .notDetermined
    private(set) var availableCalendars: [CalendarOption] = []
    /// Non-`nil` after the most recent sync attempt that failed — surfaced by
    /// the Deadlines banner and Settings status row. Cleared on next success.
    private(set) var lastSyncError: String?

    private let eventStore: EKEventStore
    private let defaults: UserDefaults

    init(eventStore: EKEventStore = EKEventStore(), defaults: UserDefaults = .standard) {
        self.eventStore = eventStore
        self.defaults = defaults
        refreshAuthorizationState()
    }

    // MARK: - Permission

    func refreshAuthorizationState() {
        authorizationState = Self.map(EKEventStore.authorizationStatus(for: .event))
        if authorizationState == .authorized {
            refreshAvailableCalendars()
        }
    }

    /// Presents the system permission prompt (only effective once — after a
    /// user decision, macOS routes further attempts to System Settings).
    func requestAccess() async {
        do {
            let granted = try await eventStore.requestFullAccessToEvents()
            authorizationState = granted ? .authorized : .denied
            if granted {
                refreshAvailableCalendars()
            }
        } catch {
            lastSyncError = error.localizedDescription
            authorizationState = .denied
        }
    }

    private static func map(_ status: EKAuthorizationStatus) -> AuthorizationState {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .fullAccess: .authorized
        case .writeOnly: .authorized
        @unknown default: .unknown
        }
    }

    // MARK: - Target calendar

    var selectedCalendarIdentifier: String? {
        get { defaults.string(forKey: Self.selectedCalendarKey) }
        set { defaults.set(newValue, forKey: Self.selectedCalendarKey) }
    }

    func refreshAvailableCalendars() {
        availableCalendars = eventStore.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .map { CalendarOption(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title < $1.title }
    }

    /// User-facing selection from Settings' picker.
    func selectCalendar(identifier: String) {
        selectedCalendarIdentifier = identifier
    }

    /// Resolves the calendar deadlines sync into: the user's chosen calendar if
    /// still valid, otherwise the dedicated "Cadence" calendar (found or
    /// created on demand), per spec §3.3/§3.13.
    private func resolveCalendar() throws -> EKCalendar {
        if let identifier = selectedCalendarIdentifier,
           let existing = eventStore.calendar(withIdentifier: identifier)
        {
            return existing
        }

        if let match = eventStore.calendars(for: .event).first(where: { $0.title == Self.defaultCalendarTitle }) {
            selectedCalendarIdentifier = match.calendarIdentifier
            return match
        }

        let calendar = EKCalendar(for: .event, eventStore: eventStore)
        calendar.title = Self.defaultCalendarTitle
        guard let source = preferredSource() else {
            throw SyncError.noAvailableSource
        }
        calendar.source = source
        try eventStore.saveCalendar(calendar, commit: true)
        selectedCalendarIdentifier = calendar.calendarIdentifier
        refreshAvailableCalendars()
        return calendar
    }

    private func preferredSource() -> EKSource? {
        eventStore.defaultCalendarForNewEvents?.source
            ?? eventStore.sources.first { $0.sourceType == .local }
            ?? eventStore.sources.first
    }

    // MARK: - DeadlineCalendarSyncing

    //
    // `DeadlineCalendarSyncing` is declared `nonisolated` (so the mock used by
    // CadenceTests can conform without hopping actors), but these witnesses
    // still need this class's MainActor-isolated state (`eventStore`,
    // `lastSyncError`, `resolveCalendar()`). Explicit `@MainActor` here is the
    // documented way for an actor-isolated method to satisfy a nonisolated
    // async protocol requirement — Swift inserts the actor hop at call sites.

    @MainActor
    func createEvent(for deadline: DeadlineSnapshot) async throws -> String {
        let calendar = try resolveCalendar()
        let event = EKEvent(eventStore: eventStore)
        apply(deadline, to: event)
        event.calendar = calendar
        try eventStore.save(event, span: .thisEvent)
        lastSyncError = nil
        return event.eventIdentifier
    }

    @MainActor
    func updateEvent(identifier: String, for deadline: DeadlineSnapshot) async throws {
        guard let event = eventStore.event(withIdentifier: identifier) else {
            throw SyncError.eventNotFound
        }
        apply(deadline, to: event)
        try eventStore.save(event, span: .thisEvent)
        lastSyncError = nil
    }

    @MainActor
    func deleteEvent(identifier: String) async throws {
        guard let event = eventStore.event(withIdentifier: identifier) else {
            // Already gone (e.g. removed outside Cadence) — nothing to do.
            return
        }
        try eventStore.remove(event, span: .thisEvent)
        lastSyncError = nil
    }

    private func apply(_ deadline: DeadlineSnapshot, to event: EKEvent) {
        event.title = deadline.isComplete ? "\u{2713} \(deadline.title)" : deadline.title
        event.notes = "Course: \(deadline.courseCode)\nSynced from Cadence."
        event.isAllDay = false
        event.startDate = deadline.dueDate
        event.endDate = deadline.dueDate.addingTimeInterval(30 * 60)
    }

    /// Records a sync failure so the Deadlines banner / Settings status can
    /// surface it. Called by UI code after `DeadlineCalendarSync.apply(...)`
    /// returns `.failed`.
    func recordSyncFailure(_ reason: String) {
        lastSyncError = reason
    }
}
