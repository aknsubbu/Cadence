//
//  NotificationManager.swift
//  Cadence
//
//  Sprint 7 (spec §3.7, §3.8). The real, `UNUserNotificationCenter`-backed
//  orchestrator, mirroring `CalendarSyncManager`: a single canonical MainActor
//  `@Observable` owning permission state, injected via `.environment`. The pure
//  scheduling math lives in `ClassNotificationPlanner`/`DigestContentBuilder`
//  specifically so it stays unit-testable without notification permission —
//  this file is manual-verification only.
//
//  Permission flow (no nagging, spec §8 Sprint 7): `requestAuthorization()` is
//  only ever invoked by the Settings toggle, never at launch. `activate()`
//  silently re-syncs the authorization state and, if previously granted and
//  still enabled, reschedules from current data — it never prompts.
//
//  Reschedule strategy: full teardown + rebuild, no incremental diffing (per
//  the approved plan). Every call to `rescheduleAll` removes every pending
//  request under the class-alert and digest identifier prefixes, then re-adds
//  from the given snapshot. This keeps the ~10 weekly class triggers plus ~7
//  one-shot digest triggers well under the OS's 64-pending cap.
//
//  Digest limitation (also called out in the Settings footer): the digest body
//  is computed NOW, from whatever data Cadence has when it (re)builds the
//  rolling window — there is no background process recomputing it at fire
//  time. A digest scheduled while the app was last open may read stale if
//  data changed and Cadence hasn't been reopened since.
//

import Foundation
import Observation
import SwiftData
import UserNotifications

@MainActor
@Observable
final class NotificationManager: NSObject {
    enum AuthorizationState: Equatable {
        case notDetermined
        case authorized
        case denied
        case provisional
    }

    /// Rolling window length for the digest (spec §8 Sprint 7: "~7 one-shot triggers").
    private static let digestWindowDays = 7
    private static let digestIdentifierPrefix = "cadence.digest."

    private(set) var authorizationState: AuthorizationState = .notDetermined

    @ObservationIgnored private let center: UNUserNotificationCenter
    @ObservationIgnored private let settingsStore: NotificationSettingsStore
    @ObservationIgnored private let modelContext: ModelContext
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let scheduler: DebounceScheduler
    @ObservationIgnored private let debounceInterval: Duration
    @ObservationIgnored private var debounceHandle: DebounceHandle?

    init(
        modelContext: ModelContext,
        settingsStore: NotificationSettingsStore = NotificationSettingsStore(),
        center: UNUserNotificationCenter = .current(),
        scheduler: DebounceScheduler = TaskDebounceScheduler(),
        debounceInterval: Duration = .seconds(3),
        calendar: Calendar = .current
    ) {
        self.modelContext = modelContext
        self.settingsStore = settingsStore
        self.center = center
        self.scheduler = scheduler
        self.debounceInterval = debounceInterval
        self.calendar = calendar
        super.init()
        center.delegate = self
    }

    // MARK: - Permission

    /// Re-reads the system's current authorization status without prompting.
    func refreshAuthorizationState() async {
        let settings = await center.notificationSettings()
        authorizationState = Self.map(settings.authorizationStatus)
    }

    /// Presents the system permission prompt. Only ever call this from an
    /// explicit user action (the Settings master toggle) — never at launch.
    func requestAuthorization() async {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .badge, .sound])
            await refreshAuthorizationState()
            if granted {
                await rescheduleAllFromStore()
            }
        } catch {
            authorizationState = .denied
        }
    }

    private static func map(_ status: UNAuthorizationStatus) -> AuthorizationState {
        switch status {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized: .authorized
        case .provisional: .provisional
        case .ephemeral: .authorized
        @unknown default: .denied
        }
    }

    private var canSchedule: Bool {
        authorizationState == .authorized || authorizationState == .provisional
    }

    // MARK: - Lifecycle

    /// Starts background machinery: silently refreshes permission state and,
    /// if previously authorized and still enabled, reschedules from current
    /// data. Never prompts. Call once after construction (app launch),
    /// mirroring `VersionControlModel.activate()`.
    func activate() async {
        await refreshAuthorizationState()
        guard settingsStore.notificationsEnabled, canSchedule else { return }
        await rescheduleAllFromStore()
    }

    /// Wires this manager into the shared change hub — every reported vault
    /// change (debounced) reschedules class alerts and the digest window from
    /// fresh data, since both a course edit (schedule) and a deadline/topic
    /// edit (digest content) can change what should be scheduled.
    func subscribeToVaultChanges(_ publisher: VaultChangePublisher) {
        publisher.subscribe { [weak self] _ in
            self?.scheduleDebouncedReschedule()
        }
    }

    private func scheduleDebouncedReschedule() {
        debounceHandle?.cancel()
        debounceHandle = scheduler.schedule(after: debounceInterval) { [weak self] in
            Task { await self?.rescheduleAllFromStore() }
        }
    }

    // MARK: - Scheduling

    /// Public entry point for callers that already have fresh SwiftData rows
    /// (e.g. right after a notification-settings change). Tears down every
    /// previously-scheduled class alert and digest notification, then rebuilds
    /// from scratch according to current settings.
    func rescheduleAll(courses: [Course], topics: [Topic], deadlines: [Deadline]) async {
        await removeAllPending()

        guard settingsStore.notificationsEnabled, canSchedule else { return }

        let sessions = UpcomingSession.all(from: courses)
        let topicSnapshots = topics.map(ReviewTopicSnapshot.init)
        let deadlineSnapshots = deadlines.map(DeadlineSnapshot.init)

        if settingsStore.classAlertsEnabled {
            await scheduleClassAlerts(sessions: sessions)
        }
        if settingsStore.digestEnabled {
            await scheduleDigestWindow(topics: topicSnapshots, deadlines: deadlineSnapshots)
        }
    }

    private func rescheduleAllFromStore() async {
        let courses = (try? modelContext.fetch(FetchDescriptor<Course>())) ?? []
        let topics = (try? modelContext.fetch(FetchDescriptor<Topic>())) ?? []
        let deadlines = (try? modelContext.fetch(FetchDescriptor<Deadline>())) ?? []
        await rescheduleAll(courses: courses, topics: topics, deadlines: deadlines)
    }

    private func removeAllPending() async {
        let pending = await center.pendingNotificationRequests()
        let identifiers = pending.map(\.identifier).filter {
            $0.hasPrefix(ClassNotificationPlanner.identifierPrefix) || $0.hasPrefix(Self.digestIdentifierPrefix)
        }
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func scheduleClassAlerts(sessions: [UpcomingSession]) async {
        // `now` makes the planner drop courses whose term has ended — otherwise last
        // semester's 9am lecture keeps waking the user in January.
        let planned = ClassNotificationPlanner.plan(
            for: sessions,
            minutesBeforeClass: settingsStore.minutesBeforeClass,
            now: .now
        )
        for notification in planned {
            var components = DateComponents()
            components.weekday = notification.weekday
            components.hour = notification.hour
            components.minute = notification.minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)

            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            content.sound = .default

            let request = UNNotificationRequest(identifier: notification.id, content: content, trigger: trigger)
            await add(request)
        }
    }

    private func scheduleDigestWindow(topics: [ReviewTopicSnapshot], deadlines: [DeadlineSnapshot]) async {
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)

        for offset in 0 ..< Self.digestWindowDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfToday) else { continue }
            guard let content = DigestContentBuilder.digest(
                forDayStarting: day,
                topics: topics,
                deadlines: deadlines,
                calendar: calendar
            ) else { continue }

            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = settingsStore.digestHour
            components.minute = settingsStore.digestMinute

            // A one-shot trigger whose date components already resolve to a past
            // moment never fires — skip it outright rather than scheduling dead
            // weight.
            guard let triggerDate = calendar.date(from: components), triggerDate > now else { continue }

            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)

            let notificationContent = UNMutableNotificationContent()
            notificationContent.title = content.title
            notificationContent.body = content.body
            notificationContent.sound = .default

            let identifier = Self.digestIdentifierPrefix + Self.dayIdentifier(day, calendar: calendar)
            let request = UNNotificationRequest(identifier: identifier, content: notificationContent, trigger: trigger)
            await add(request)
        }
    }

    private func add(_ request: UNNotificationRequest) async {
        await withCheckedContinuation { continuation in
            center.add(request) { _ in
                // Best-effort: an individual schedule failure (e.g. a malformed
                // trigger) is not surfaced further — there is no equivalent of
                // CalendarSyncManager's `lastSyncError` in this sprint's plan, and
                // silently skipping one notification is preferable to crashing
                // the whole reschedule pass.
                continuation.resume()
            }
        }
    }

    private static func dayIdentifier(_ day: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationManager: UNUserNotificationCenterDelegate {
    /// Shows the banner while Cadence is foregrounded (spec §3.7 — a "quick
    /// check" without needing Notification Center). Explicitly `nonisolated`
    /// and touches no `self` MainActor state: this delegate callback can be
    /// invoked outside of Swift's async isolation machinery, so reading
    /// actor-isolated state here is the intermittent-SIGTRAP trap this
    /// project's build settings warn about.
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
