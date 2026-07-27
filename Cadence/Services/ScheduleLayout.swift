//
//  ScheduleLayout.swift
//  Cadence
//
//  Lane assignment for overlapping sessions on the weekly grid.
//
//  THE BUG THIS FIXES: the grid positioned every block at full column width and
//  offset it vertically by start time. Two sessions meeting at the same hour on the
//  same day therefore drew directly on top of each other — the later one simply hid
//  the earlier one, with no indication anything was underneath. That's not rare
//  (a lecture and a recitation that clash, a lab overlapping a seminar); it silently
//  lost data on screen.
//
//  Blocks are now assigned side-by-side "lanes", the way every calendar app handles
//  this. Pure value-in/value-out logic so the packing is unit-testable without a
//  rendered view — the same reason `NextClassCalculator` and `DeadlineListLogic` are
//  services rather than view code.
//

import Foundation

enum ScheduleLayout {
    /// One session's horizontal placement within its day column.
    struct Placement: Equatable, Identifiable {
        let session: UpcomingSession
        /// Zero-based lane, left to right.
        let lane: Int
        /// How many lanes the session's overlap cluster needs — the divisor for
        /// the column width.
        let laneCount: Int

        var id: UUID {
            session.id
        }
    }

    /// Assigns each session a lane such that no two overlapping sessions share one.
    ///
    /// Sessions are grouped into clusters of transitively-overlapping blocks; lane
    /// count is computed per cluster, so one clash in the morning doesn't shrink an
    /// unrelated afternoon block. Within a cluster, lanes are filled greedily by
    /// start time — the first lane whose previous session has already ended.
    ///
    /// Zero-length and inverted blocks (`end <= start`) are treated as occupying at
    /// least a moment, so a malformed session still gets a lane instead of
    /// vanishing or corrupting the packing.
    static func placements(for sessions: [UpcomingSession]) -> [Placement] {
        guard !sessions.isEmpty else { return [] }

        let sorted = sessions.sorted {
            $0.startMinutes == $1.startMinutes
                ? $0.endMinutes < $1.endMinutes
                : $0.startMinutes < $1.startMinutes
        }

        var result: [Placement] = []
        var cluster: [(session: UpcomingSession, lane: Int)] = []
        var laneEnds: [Int] = []
        var clusterEnd = Int.min

        func flushCluster() {
            let laneCount = max(1, laneEnds.count)
            result.append(contentsOf: cluster.map {
                Placement(session: $0.session, lane: $0.lane, laneCount: laneCount)
            })
            cluster.removeAll()
            laneEnds.removeAll()
            clusterEnd = Int.min
        }

        for session in sorted {
            let start = session.startMinutes
            let end = max(session.endMinutes, session.startMinutes + 1)

            // A start at or after every current lane's end means this cluster is
            // closed and a fresh one begins.
            if start >= clusterEnd, !cluster.isEmpty {
                flushCluster()
            }

            let lane = laneEnds.firstIndex { $0 <= start } ?? laneEnds.count
            if lane == laneEnds.count {
                laneEnds.append(end)
            } else {
                laneEnds[lane] = end
            }

            cluster.append((session, lane))
            clusterEnd = max(clusterEnd, end)
        }

        flushCluster()
        return result
    }
}
