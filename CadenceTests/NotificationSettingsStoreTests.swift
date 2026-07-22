//
//  NotificationSettingsStoreTests.swift
//  CadenceTests
//
//  Exercises NotificationSettingsStore's defaults + persistence over a real
//  (test-scoped) UserDefaults suite, mirroring VaultManagerTests' isolation
//  pattern — never touches the shared `.standard` domain.
//

@testable import Cadence
import Foundation
import Testing

struct NotificationSettingsStoreTests {
    /// A `UserDefaults` suite unique to one test, plus a cleanup closure.
    private func makeDefaults() throws -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "CadenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - Defaults (no nagging: notifications off by default)

    @Test func defaultsMatchSpec() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = NotificationSettingsStore(defaults: defaults)

        #expect(store.notificationsEnabled == false)
        #expect(store.minutesBeforeClass == 15)
        #expect(store.digestHour == 8)
        #expect(store.digestMinute == 0)
        #expect(store.classAlertsEnabled == true)
        #expect(store.digestEnabled == true)
    }

    // MARK: - Persistence round-trips

    @Test func notificationsEnabledPersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = NotificationSettingsStore(defaults: defaults)

        store.notificationsEnabled = true
        #expect(NotificationSettingsStore(defaults: defaults).notificationsEnabled == true)
    }

    @Test func minutesBeforeClassPersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = NotificationSettingsStore(defaults: defaults)

        store.minutesBeforeClass = 30
        #expect(NotificationSettingsStore(defaults: defaults).minutesBeforeClass == 30)
    }

    @Test func digestTimePersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = NotificationSettingsStore(defaults: defaults)

        store.digestHour = 20
        store.digestMinute = 45
        let reloaded = NotificationSettingsStore(defaults: defaults)
        #expect(reloaded.digestHour == 20)
        #expect(reloaded.digestMinute == 45)
    }

    @Test func subToggleStatesPersistIndependently() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = NotificationSettingsStore(defaults: defaults)

        store.classAlertsEnabled = false
        let reloaded = NotificationSettingsStore(defaults: defaults)
        #expect(reloaded.classAlertsEnabled == false)
        #expect(reloaded.digestEnabled == true) // untouched, still default
    }

    @Test func twoStoresOverTheSameDefaultsSeeEachOthersWrites() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let writer = NotificationSettingsStore(defaults: defaults)
        let reader = NotificationSettingsStore(defaults: defaults)

        writer.digestEnabled = false
        #expect(reader.digestEnabled == false)
    }
}
