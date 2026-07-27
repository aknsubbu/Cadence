//
//  ScheduleLayoutTests.swift
//  CadenceTests
//
//  Exercises the weekly grid's lane packing. This logic exists because the grid
//  used to draw every block at full column width, so two classes at the same hour
//  rendered one on top of the other and the hidden one was simply invisible —
//  these tests pin the fix.
//
//  All inputs are minutes-from-midnight, matching `SessionBlock`.
//

@testable import Cadence
import Foundation
import Testing

struct ScheduleLayoutTests {
    private func session(
        course: String = "Course",
        start: Int,
        end: Int,
        weekday: Weekday = .monday
    ) -> UpcomingSession {
        UpcomingSession(
            id: UUID(),
            courseCode: course,
            courseName: course,
            colorHex: "#4E9AE7",
            instructor: "",
            location: "",
            sessionType: .lecture,
            weekday: weekday,
            startMinutes: start,
            endMinutes: end
        )
    }

    @Test("No sessions produces no placements")
    func emptyInput() {
        #expect(ScheduleLayout.placements(for: []).isEmpty)
    }

    @Test("A lone session takes the full column width")
    func singleSession() {
        let placements = ScheduleLayout.placements(for: [session(start: 540, end: 615)])
        #expect(placements.count == 1)
        #expect(placements[0].lane == 0)
        #expect(placements[0].laneCount == 1)
    }

    @Test("Sequential non-overlapping sessions each keep the full width")
    func sequentialSessions() {
        let placements = ScheduleLayout.placements(for: [
            session(start: 540, end: 600),
            session(start: 600, end: 660),
            session(start: 660, end: 720),
        ])
        #expect(placements.count == 3)
        #expect(placements.allSatisfy { $0.laneCount == 1 })
        #expect(placements.allSatisfy { $0.lane == 0 })
    }

    @Test("Two overlapping sessions split the column into two lanes")
    func twoOverlapping() {
        let placements = ScheduleLayout.placements(for: [
            session(course: "A", start: 540, end: 660),
            session(course: "B", start: 600, end: 720),
        ])
        #expect(placements.count == 2)
        #expect(placements.allSatisfy { $0.laneCount == 2 })
        #expect(Set(placements.map(\.lane)) == [0, 1])
    }

    @Test("Three mutually overlapping sessions need three lanes")
    func threeOverlapping() {
        let placements = ScheduleLayout.placements(for: [
            session(course: "A", start: 540, end: 720),
            session(course: "B", start: 550, end: 700),
            session(course: "C", start: 560, end: 690),
        ])
        #expect(placements.count == 3)
        #expect(placements.allSatisfy { $0.laneCount == 3 })
        #expect(Set(placements.map(\.lane)) == [0, 1, 2])
    }

    @Test("Identical times still get distinct lanes rather than stacking")
    func identicalTimes() {
        let placements = ScheduleLayout.placements(for: [
            session(course: "A", start: 540, end: 600),
            session(course: "B", start: 540, end: 600),
        ])
        #expect(Set(placements.map(\.lane)) == [0, 1])
        #expect(placements.allSatisfy { $0.laneCount == 2 })
    }

    @Test("A morning clash doesn't shrink an unrelated afternoon block")
    func clustersAreIndependent() {
        let placements = ScheduleLayout.placements(for: [
            session(course: "A", start: 540, end: 660),
            session(course: "B", start: 600, end: 720),
            session(course: "C", start: 900, end: 960),
        ])
        let afternoon = try? #require(placements.first { $0.session.courseName == "C" })
        #expect(afternoon?.laneCount == 1)
        #expect(afternoon?.lane == 0)

        let morning = placements.filter { $0.session.courseName != "C" }
        #expect(morning.allSatisfy { $0.laneCount == 2 })
    }

    @Test("A lane is reused once its previous session has ended")
    func laneReuse() {
        // A spans the whole window; B and C are sequential beside it, so both
        // should land in the same second lane rather than opening a third.
        let placements = ScheduleLayout.placements(for: [
            session(course: "A", start: 540, end: 720),
            session(course: "B", start: 550, end: 600),
            session(course: "C", start: 610, end: 700),
        ])
        #expect(placements.allSatisfy { $0.laneCount == 2 })
        let b = placements.first { $0.session.courseName == "B" }
        let c = placements.first { $0.session.courseName == "C" }
        #expect(b?.lane == c?.lane)
    }

    @Test("Touching sessions don't count as overlapping")
    func touchingBoundaries() {
        // 10:00–11:00 and 11:00–12:00 share only an instant boundary.
        let placements = ScheduleLayout.placements(for: [
            session(start: 600, end: 660),
            session(start: 660, end: 720),
        ])
        #expect(placements.allSatisfy { $0.laneCount == 1 })
    }

    @Test("A zero-length session still gets a placement")
    func degenerateSession() {
        // Malformed data must not vanish from the grid or corrupt the packing.
        let placements = ScheduleLayout.placements(for: [session(start: 600, end: 600)])
        #expect(placements.count == 1)
        #expect(placements[0].laneCount == 1)
    }

    @Test("Every input session appears exactly once in the output")
    func noSessionIsDropped() {
        let sessions = [
            session(course: "A", start: 540, end: 660),
            session(course: "B", start: 600, end: 720),
            session(course: "C", start: 630, end: 700),
            session(course: "D", start: 900, end: 960),
        ]
        let placements = ScheduleLayout.placements(for: sessions)
        #expect(placements.count == sessions.count)
        #expect(Set(placements.map(\.session.id)) == Set(sessions.map(\.id)))
    }

    @Test("Overlapping sessions never share a lane")
    func overlapsNeverShareALane() {
        let sessions = [
            session(course: "A", start: 540, end: 700),
            session(course: "B", start: 560, end: 620),
            session(course: "C", start: 600, end: 680),
            session(course: "D", start: 610, end: 640),
        ]
        let placements = ScheduleLayout.placements(for: sessions)

        for outer in placements {
            for inner in placements where inner.session.id != outer.session.id {
                let overlaps = outer.session.startMinutes < inner.session.endMinutes
                    && inner.session.startMinutes < outer.session.endMinutes
                if overlaps {
                    #expect(outer.lane != inner.lane)
                }
            }
        }
    }
}
