import Foundation
import XCTest
@testable import DnevnikCore

final class CoreTests: XCTestCase {
    private let clock = StudyClock(zone: TimeZone(identifier: "Asia/Omsk")!)
    private let day = "2026-09-07"
    private func fixture(_ name: String) throws -> Data {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: root.appendingPathComponent("shared/fixtures/\(name).json"))
    }
    private func lessons() throws -> [Lesson] {
        let reply = try JSONSerialization.jsonObject(with: fixture("schedule"))
        let day = try XCTUnwrap(rows(reply, "days").first)
        return try rows(day, "lessons").map { try normalizeLesson($0, day, [], clock) }
    }
    func testJournalKeepsEveryMarkInDateOrderAndIncludesFinalOnlySubjects() {
        let recents = [
            Grade(id: "2", subject: "Русский", value: "5", date: "2026-09-10", weight: 2),
            Grade(id: "1", subject: "Русский", value: "2", date: "2026-09-01")
        ]
        let rows = journalRows(recents, [Grade(id: "f", subject: "Математика", value: "4", date: "")])
        XCTAssertEqual(rows.map(\.subject), ["Математика", "Русский"])
        XCTAssertEqual(rows[0].finalMarks.map(\.value), ["4"])
        XCTAssertEqual(rows[1].marks.map(\.value), ["2", "5"])
        XCTAssertEqual(average(rows[1].marks), 4)
    }

    func testWidgetShowsSevenLessonsAndPagesEveryRowOnSmallSizes() {
        let lessons = Array(1...7)
        let large = WidgetListPlan(height: 265, count: lessons.count, header: 24, footer: 26, preferCompact: false)
        XCTAssertEqual(pageOf(lessons, 0, large.capacity), lessons)
        let small = WidgetListPlan(height: 104, count: lessons.count, header: 24, footer: 26, preferCompact: true)
        XCTAssertLessThan(small.capacity, lessons.count)
        XCTAssertEqual((0..<pageCount(lessons.count, small.capacity)).flatMap { pageOf(lessons, $0, small.capacity) }, lessons)
    }

    func testCancellationAndMoveKeepOriginalTimes() throws {
        let plan = try lessons()
        XCTAssertEqual(plan[0].id, "76543210000000011")
        XCTAssertEqual(plan[1].teacher, "И. И. Иванов")
        let now = try XCTUnwrap(clock.at(day, "08:45"))
        XCTAssertNil(dayState(plan, now, clock).current)
        XCTAssertEqual(dayState(plan, now, clock).next?.start, "10:05")
        var changed = plan
        changed[1].number = 1
        changed[1].start = "08:30"
        changed[1].end = "09:50"
        changed[1].name = "Практикум"
        changed[1].room = "313"
        XCTAssertEqual(dayState(changed, now, clock).current?.id, changed[1].id)
        XCTAssertEqual(differences(plan, changed, 10).first?.kinds, ["Перенос", "Время", "Замена предмета", "Кабинет"])
    }
    func testPauseUsesCurrentLessonEnd() throws {
        let plan = try lessons()
        let during = try XCTUnwrap(clock.at(day, "10:15"))
        let between = try XCTUnwrap(clock.at(day, "11:30"))
        XCTAssertEqual(dayState(plan, during, clock).breakMinutes, 15)
        XCTAssertEqual(dayState(plan, between, clock).breakMinutes, 15)
        XCTAssertEqual(dayState(plan, between, clock).state, "Перемена")
    }
    func testAllCancelledAndPageCoverage() throws {
        let now = try XCTUnwrap(clock.at(day, "10:15"))
        let plan = try lessons().map { value in var item = value; item.cancelled = true; return item }
        XCTAssertNil(dayState(plan, now, clock).current)
        XCTAssertNil(dayState(plan, now, clock).next)
        XCTAssertEqual(dayState(plan, now, clock).cancelled, 3)
        for count in 0...16 {
            for capacity in 1...10 {
                let list = Array(0..<count)
                XCTAssertEqual((0..<pageCount(list.count, capacity)).flatMap { pageOf(list, $0, capacity) }, list)
            }
        }
    }
    func testWeekAndTimeZone() throws {
        let now = try XCTUnwrap(clock.at(day, "08:30"))
        XCTAssertEqual(StudyClock(zone: TimeZone(secondsFromGMT: 0)!).at(day, "02:30"), now)
        XCTAssertEqual(clock.monday("2026-09-13"), day)
        XCTAssertEqual(clock.shift("2026-12-31", 1), "2027-01-01")
        XCTAssertNil(clock.at("2026-02-30", "08:00"))
    }
    func testOAuthValidatesCallbackState() {
        XCTAssertEqual(OAuth.token("https://example.invalid/#access_token=abcde1234"), "abcde1234")
        XCTAssertEqual(OAuth.token("eekrdnevnik://oauth/callback#access_token=abcde1234&state=nonce", expectedState: "nonce"), "abcde1234")
        XCTAssertNil(OAuth.token("eekrdnevnik://oauth/callback#access_token=abcde1234&state=wrong", expectedState: "nonce"))
        XCTAssertNil(OAuth.token("eekrdnevnik://other/callback#access_token=abcde1234&state=nonce", expectedState: "nonce"))
        XCTAssertNil(OAuth.token("eekrdnevnik://oauth/callback?access_token=abcde1234#access_token=another1234"))
    }
    func testCollegeGroupFallbackAndPersonalSchedule() async throws {
        let profile = try fixture("profile")
        let memberships = try fixture("memberships")
        let schedule = try fixture("schedule")
        let client = DnevnikClient(transport: { path, _ in
            switch path {
            case "users/me": return ApiReply(status: 200, body: profile)
            case "users/me/edu-groups", "users/me/schools": return ApiReply(status: 403, body: Data())
            case "users/me/school-memberships": return ApiReply(status: 200, body: memberships)
            default: return ApiReply(status: path.contains("/schedules?") ? 200 : 404, body: schedule)
            }
        })
        let account = try await client.account("test-token")
        XCTAssertEqual(account.schoolId, "76543210000000033")
        XCTAssertEqual(account.groupId, "76543210000000034")
        let week = try await client.schedule(account, day, clock, "test-token")
        XCTAssertEqual(week.week.rows.count, 3)
        XCTAssertEqual(week.homework?.first?.subject, "Информатика и вычислительная техника")
    }
    func testRetryAndSanitizedDiagnostics() async {
        for status in [0, 401, 403, 404, 429, 500] {
            let client = DnevnikClient(transport: { _, _ in ApiReply(status: status, body: Data()) }, delay: { _ in })
            do { _ = try await client.account("test-token"); XCTFail("Expected HTTP failure") }
            catch { XCTAssertEqual((error as? ApiFailure)?.status, status) }
            let log = await client.diagnostics()
            XCTAssertEqual(log.count, [0, 429, 500].contains(status) ? 3 : 1)
            XCTAssertEqual(Set(log.map(\.method)), ["Профиль"])
        }
    }
    func testWeightedGradesAndCacheRoundTrip() throws {
        let marks = [Grade(id: "1", subject: "А", value: "5", date: "", weight: 2),
                     Grade(id: "2", subject: "Б", value: "2", date: ""),
                     Grade(id: "3", subject: "В", value: "1", date: "", included: false)]
        XCTAssertEqual(average(marks), 4)
        var saved = Snapshot()
        saved.weeks[day] = StudyWeek(source: "person", rows: try lessons(), fetched: 12)
        saved.done.insert("local-1")
        let restored = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored.lessons, saved.lessons)
        XCTAssertTrue(restored.done.contains("local-1"))
    }
}
