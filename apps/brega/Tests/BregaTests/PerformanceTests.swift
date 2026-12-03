import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Responsiveness of the app's side of a list (N-07, #244): turning the
/// core's tasks into app models and choosing a list's tasks, for 5,000
/// tasks. The core's side is timed by `brega-uniffi/tests/perf_baseline.rs`.
final class PerformanceTests: XCTestCase {
    private static let taskCount = 5_000

    /// 5,000 tasks as the core returns them: a third unplanned, the rest
    /// spread over four months, some due, some done, half estimated.
    private func coreTasks() -> [BregaTask] {
        let today = Day.today()
        let stamp = "2026-06-01T09:30:12.123456789Z"
        return (0..<Self.taskCount).map { i in
            let offset = i % 120 - 60
            return BregaTask(
                id: UUID().uuidString.lowercased(),
                sid: UInt32(i + 1),
                title: "Fixture task \(i)",
                notes: i % 5 == 0 ? "Some notes." : nil,
                status: i % 5 < 2 ? .done : .pending,
                areaId: i % 4 == 0 ? nil : "area-\(i % 20)",
                projectId: nil,
                headingId: nil,
                parentId: nil,
                startDate: nil,
                deadline: i % 7 == 0 ? today.adding(days: offset + 3).description : nil,
                scheduledFor: i % 3 == 0 ? nil : today.adding(days: offset).description,
                recurrence: nil,
                priority: i % 4 == 0 ? .high : nil,
                estimateMinutes: i % 2 == 0 ? 30 : nil,
                evening: false,
                udas: "{}",
                tags: [],
                dependsOn: [],
                urgency: 0,
                createdAt: stamp,
                modifiedAt: stamp,
                doneAt: i % 5 < 2 ? stamp : nil,
                cancelledAt: nil,
                deletedAt: nil
            )
        }
    }

    /// What a list load does after the core call: map, then filter and sort.
    func testMappingAndFilteringFiveThousandTasksIsFast() {
        let records = coreTasks()
        let areas = Set((0..<20).map { "area-\($0)" })
        let filters: [TaskFilter] = [.today, .inbox, .upcoming, .logbook, .area(id: "area-3")]

        var slowest: TimeInterval = 0
        for filter in filters {
            var samples: [TimeInterval] = []
            for _ in 0..<5 {
                let start = Date()
                let tasks = records.map(\.asModel)
                _ = tasks.applying(filter, activeAreaIds: areas)
                samples.append(Date().timeIntervalSince(start))
            }
            let median = samples.sorted()[samples.count / 2]
            print("PERF list \(filter): \(String(format: "%.1f", median * 1000)) ms")
            slowest = max(slowest, median)
        }
        // A regression guard, not the 50 ms budget (half of N-07's 100 ms):
        // this debug build runs ~3× slower on shared CI runners than on a
        // Mac (about 80 ms against 26 ms), and the slow parsing it guards
        // against took 550 ms on that Mac.
        XCTAssertLessThan(slowest, 0.200, "slowest list took \(slowest * 1000) ms")
    }

    // MARK: - The fast paths agree with Foundation

    func testFastTimestampParsingMatchesTheFormatter() {
        let reference = ISO8601DateFormatter()
        reference.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        for text in [
            "2026-06-01T09:30:12.123456789Z", "2026-06-01T09:30:12.5Z", "2026-06-01T09:30:12Z",
            "2024-02-29T23:59:59.999Z", "1970-01-01T00:00:00Z", "1969-12-31T23:59:59Z",
            "2026-03-08T02:30:00-05:00", "2026-11-01T01:30:00.25+05:30", "2099-12-31T00:00:00Z",
        ] {
            let expected = reference.date(from: text) ?? plain.date(from: text)
            let fast = BregaDate.fastParse(text)
            XCTAssertNotNil(fast, text)
            XCTAssertEqual(fast?.timeIntervalSince1970 ?? 0, expected?.timeIntervalSince1970 ?? 1, accuracy: 0.001, text)
        }
        for bad in ["2026-02-30T00:00:00Z", "2026-06-01 09:30:12Z", "2026-06-01T09:30Z", "2026-06-01T25:00:00Z",
                    "2026-06-01T09:30:12.Z", "2026-06-01T09:30:12+0100", "2026-06-01", ""] {
            XCTAssertNil(BregaDate.fastParse(bad), bad)
        }
    }

    func testDayValidationMatchesTheCalendar() {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "UTC")!
        for year in [1900, 2000, 2023, 2024, 2100] {
            for month in 1...12 {
                for day in 27...32 {
                    let c = DateComponents(year: year, month: month, day: day)
                    let real = gregorian.date(from: c).map { gregorian.component(.day, from: $0) == day } ?? false
                    XCTAssertEqual(Day.isValid(year: year, month: month, day: day), real, "\(year)-\(month)-\(day)")
                    if real {
                        let start = gregorian.date(from: c)!.timeIntervalSince1970
                        XCTAssertEqual(Day.daysFromEpoch(year: year, month: month, day: day), Int(start / 86_400))
                    }
                }
            }
        }
    }
}
