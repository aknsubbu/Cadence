//
//  NotificationSettingsStore.swift
//  Cadence
//
//  Sprint 7. The persisted notification preferences (spec §3.13 "Notification
//  timing preferences"): master toggle, per-class lead time, digest time, and
//  the two sub-toggles. App-local config (not vault file data), so it lives in
//  UserDefaults and never triggers a vault commit — mirrors
//  `ObsidianSettingsStore`/`GitSettingsStore`.
//
//  `nonisolated` + `@unchecked Sendable`: immutable state over a thread-safe
//  `UserDefaults`, matching those stores — safe to construct as a default
//  argument from a nonisolated context and read from the main actor alike.
//
//  Permission flow note (spec §8 Sprint 7 / no nagging): `notificationsEnabled`
//  defaults to `false`. `NotificationManager.requestAuthorization()` is only
//  ever invoked when the user flips this toggle on in Settings — never at
//  launch.
//

import Foundation

final nonisolated class NotificationSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults

    private let notificationsEnabledKey = "com.aknsubbu.Cadence.notifications.enabled"
    private let minutesBeforeClassKey = "com.aknsubbu.Cadence.notifications.minutesBeforeClass"
    private let digestHourKey = "com.aknsubbu.Cadence.notifications.digestHour"
    private let digestMinuteKey = "com.aknsubbu.Cadence.notifications.digestMinute"
    private let classAlertsEnabledKey = "com.aknsubbu.Cadence.notifications.classAlertsEnabled"
    private let digestEnabledKey = "com.aknsubbu.Cadence.notifications.digestEnabled"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Master toggle. Defaults to `false` — no nagging, no permission prompt
    /// until the user explicitly opts in.
    var notificationsEnabled: Bool {
        get { defaults.object(forKey: notificationsEnabledKey) as? Bool ?? false }
        set { defaults.set(newValue, forKey: notificationsEnabledKey) }
    }

    /// Minutes before a class its alert fires. Defaults to 15 (spec §3.8).
    var minutesBeforeClass: Int {
        get { defaults.object(forKey: minutesBeforeClassKey) as? Int ?? 15 }
        set { defaults.set(newValue, forKey: minutesBeforeClassKey) }
    }

    /// Hour-of-day (0-23) the daily digest fires. Defaults to 8am (spec §3.8).
    var digestHour: Int {
        get { defaults.object(forKey: digestHourKey) as? Int ?? 8 }
        set { defaults.set(newValue, forKey: digestHourKey) }
    }

    /// Minute-of-hour the daily digest fires. Defaults to `:00`.
    var digestMinute: Int {
        get { defaults.object(forKey: digestMinuteKey) as? Int ?? 0 }
        set { defaults.set(newValue, forKey: digestMinuteKey) }
    }

    /// Sub-toggle for per-class alerts, under the master toggle. Defaults `true`.
    var classAlertsEnabled: Bool {
        get { defaults.object(forKey: classAlertsEnabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: classAlertsEnabledKey) }
    }

    /// Sub-toggle for the daily digest, under the master toggle. Defaults `true`.
    var digestEnabled: Bool {
        get { defaults.object(forKey: digestEnabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: digestEnabledKey) }
    }
}
