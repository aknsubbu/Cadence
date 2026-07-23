//
//  SearchDateRangeLogic.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.2). Pure conversion from the Search
//  tab's "any time / this week / this month" segmented control into the
//  `ClosedRange<Date>?` `HybridSearchService.SearchFilters.dateRange` expects. Kept as a
//  plain function over an injected `now`/`Calendar` — never `Date.now` — so it's
//  unit-testable without a view, mirroring `DeadlineListLogic`. `nonisolated` for the
//  same reason documented there: Swift Testing calls this off the main actor on a
//  target that defaults to MainActor isolation.
//

import Foundation

nonisolated enum SearchDateRangeLogic {
    /// The Search tab's date-range control. `.anyTime` imposes no filter at all —
    /// `range(for:)` returns `nil`, matching `SearchFilters.dateRange`'s "no constraint"
    /// convention.
    enum Preset: String, CaseIterable, Identifiable, Sendable, Hashable {
        case anyTime
        case thisWeek
        case thisMonth

        var id: String {
            rawValue
        }

        var title: String {
            switch self {
            case .anyTime: "Any Time"
            case .thisWeek: "This Week"
            case .thisMonth: "This Month"
            }
        }
    }

    /// Converts a preset into a concrete range anchored on `now`: from the start of the
    /// current week/month through `now` itself (never into the future), so it reads as
    /// "modified since the start of this period." `.anyTime` is unconstrained (`nil`).
    static func range(for preset: Preset, now: Date, calendar: Calendar = .current) -> ClosedRange<Date>? {
        switch preset {
        case .anyTime:
            return nil
        case .thisWeek:
            guard let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return nil }
            return start ... now
        case .thisMonth:
            guard let start = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
            return start ... now
        }
    }
}
