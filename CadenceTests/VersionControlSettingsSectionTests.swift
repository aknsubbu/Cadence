//
//  VersionControlSettingsSectionTests.swift
//  CadenceTests
//
//  The auto-push interval labels shown in the Settings picker (spec §3.12). Pure
//  formatting, so covered as a unit test rather than manual verification.
//

@testable import Cadence
import Testing

struct VersionControlSettingsSectionTests {
    @Test func disabledIsLabeledDisabled() {
        #expect(VersionControlSettingsSection.intervalLabel(0) == "Disabled")
    }

    @Test func minutesUnderAnHourReadAsMinutes() {
        #expect(VersionControlSettingsSection.intervalLabel(15) == "Every 15 minutes")
        #expect(VersionControlSettingsSection.intervalLabel(30) == "Every 30 minutes")
    }

    @Test func oneHourReadsAsSingularHour() {
        #expect(VersionControlSettingsSection.intervalLabel(60) == "Every hour")
    }

    @Test func multipleHoursReadAsPluralHours() {
        #expect(VersionControlSettingsSection.intervalLabel(120) == "Every 2 hours")
    }

    @Test func oneDayReadsAsEveryDayNotMinutesOrHours() {
        #expect(VersionControlSettingsSection.intervalLabel(1440) == "Every day")
    }

    @Test func autoPushOptionsIncludeOneDay() {
        #expect(VersionControlModel.autoPushIntervalOptions.contains(1440))
    }
}
