import Foundation
import XCTest
@testable import DnevnikCore

final class AcademicCoreTests: XCTestCase {
    private struct Fixture: Decodable {
        let from: String
        let to: String
        let before: [Grade]
        let after: [Grade]
    }
    private func fixture() throws -> Fixture {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: root.appendingPathComponent("shared/fixtures/academic-events.json")))
    }
    func testFirstLoadPartialAndComparableComplete() throws {
        let f = try fixture()
        let first = EventEngine.grades([], f.after, baseline: SectionSync(), at: 2000, from: f.from, to: f.to)
        XCTAssertTrue(first.isEmpty)
        let baseline = SectionSync(attempted: 1000, succeeded: 1000, status: 200, from: f.from, to: f.to)
        let partial = EventEngine.grades(f.before, f.after, baseline: baseline, at: 2000, from: f.from, to: f.to)
        XCTAssertEqual(partial.map(\.title), ["Оценка изменена", "Новая оценка"])
        XCTAssertEqual(partial.first?.before, "3")
        XCTAssertEqual(partial.last?.after, "4/5")
        XCTAssertEqual(EventEngine.grades(f.before, f.after, baseline: baseline, at: 2000, from: f.from, to: f.to, complete: true).count, 3)
        XCTAssertEqual(mergeGrades(f.before, f.after).count, 3)
        XCTAssertTrue(EventEngine.grades(mergeGrades(f.before, f.after), f.after, baseline: baseline, at: 3000, from: f.from, to: f.to).isEmpty)
    }
    func testIndependentSyncAndMigration() throws {
        var data = Snapshot()
        data.record(.grades, at: 1000, status: 200)
        data.record(.homework, at: 2000, status: 503)
        data.record(.grades, at: 3000, status: 429)
        XCTAssertEqual(data.section(.grades).succeeded, 1000)
        XCTAssertEqual(data.section(.grades).status, 429)
        XCTAssertEqual(data.section(.homework).succeeded, 0)
        XCTAssertEqual(data.section(.schedule).attempted, 0)
        let old = try JSONEncoder().encode(Snapshot())
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        legacy.removeValue(forKey: "syncSections")
        legacy.removeValue(forKey: "events")
        XCTAssertEqual(try JSONDecoder().decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: legacy)).section(.grades).succeeded, 0)
    }
    func testMidnightAndEventDedup() throws {
        let clock = StudyClock(zone: TimeZone(identifier: "Asia/Omsk")!)
        let lesson = Lesson(id: "1", date: "2026-09-07", number: 1, name: "Практикум", start: "23:30", end: "00:30")
        XCTAssertEqual(dayState([lesson], try XCTUnwrap(clock.at("2026-09-08", "00:05")), clock).current?.id, "1")
        var data = Snapshot()
        let event = AcademicEvent(id: "x", category: .grades, objectId: "1", title: "Новая оценка", detail: "5", detected: 1000)
        data.appendEvents([event, event], at: 1000, retention: 90)
        XCTAssertEqual(data.events?.count, 1)
        XCTAssertEqual(gradeColorHex("4/5"), defaultGradeColors["other"])
    }
    func testQuietHoursOverMidnight() throws {
        let clock = StudyClock(zone: TimeZone(identifier: "Asia/Omsk")!)
        let now = try XCTUnwrap(clock.at("2026-09-07", "23:45"))
        XCTAssertEqual(NotificationEngine.quietEnd(now: now, clock: clock, start: 22, end: 7), clock.at("2026-09-08", "07:00"))
        XCTAssertNil(NotificationEngine.quietEnd(now: try XCTUnwrap(clock.at("2026-09-08", "12:00")), clock: clock, start: 22, end: 7))
    }
    func testNotificationTypesAndLessonBoundaries() throws {
        let clock = StudyClock(zone: TimeZone(identifier: "Asia/Omsk")!)
        let lessons = [
            Lesson(id: "1", date: "2026-09-07", number: 1, name: "A", start: "08:30", end: "10:00"),
            Lesson(id: "2", date: "2026-09-07", number: 2, name: "B", start: "10:15", end: "11:45"),
            Lesson(id: "3", date: "2026-09-07", number: 3, name: "C", start: "12:00", end: "13:30", cancelled: true)
        ]
        let notices = lessonNotices(lessons, clock: clock, lead: 15)
        XCTAssertEqual(notices.count, 10)
        XCTAssertEqual(notices.first { $0.kind == "break-start" }?.at, clock.at("2026-09-07", "10:00"))
        XCTAssertFalse(notices.contains { $0.id == "3" })
        var prefs = Preferences()
        prefs.disabledNoticeTypes = ["cancel"]
        let event = AcademicEvent(id: "1", category: .schedule, objectId: "1", title: "Отмена", detail: "", detected: 0)
        XCTAssertFalse(prefs.allowsNotice(event))
        XCTAssertTrue(prefs.allowsNotice("room", category: .schedule))
        prefs.enabledEvents = [.grades]
        XCTAssertFalse(prefs.allowsNotice("start", category: .schedule))
    }
    func testNotificationProfilesEnableAndRoundTrip() throws {
        var prefs = Preferences()
        XCTAssertFalse(prefs.notifications)
        for profile in NoticeProfile.allCases where profile != .custom {
            profile.apply(to: &prefs)
            XCTAssertTrue(prefs.notifications)
            XCTAssertEqual(prefs.noticeProfile, profile)
            let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
            XCTAssertEqual(restored.noticeProfile, profile)
        }
        NoticeProfile.grades.apply(to: &prefs)
        XCTAssertFalse(prefs.quiet)
        XCTAssertTrue(prefs.allowsNotice("grade-new", category: .grades))
        XCTAssertFalse(prefs.allowsNotice("start", category: .schedule))
        prefs.disabledNoticeTypes = ["grade-new"]
        XCTAssertEqual(prefs.noticeProfile, .custom)
        NoticeProfile.all.apply(to: &prefs)
        XCTAssertTrue(prefs.allowsNotice("start", category: .schedule))
    }
    func testNotificationReceiptDoesNotTreatAcceptedAsDelivered() {
        let start = Date(timeIntervalSince1970: 100)
        var record = NoticeTestRecord(id: "test", due: start.addingTimeInterval(10))
        XCTAssertEqual(record.receipt(now: start, pending: false, delivered: false), .submitting)
        record.accepted = true
        XCTAssertEqual(record.receipt(now: start, pending: true, delivered: false), .pending)
        XCTAssertEqual(record.receipt(now: start.addingTimeInterval(20), pending: false, delivered: false), .unconfirmed)
        XCTAssertEqual(record.receipt(now: start, pending: false, delivered: true), .received)
        record.received = true
        XCTAssertEqual(record.receipt(now: start.addingTimeInterval(20), pending: false, delivered: false), .received)
        record.received = false
        record.accepted = false
        XCTAssertEqual(record.receipt(now: start, pending: false, delivered: false), .rejected)
    }
    func testNoticeOutboxMigrationRetryAndFilters() throws {
        let now = Date(timeIntervalSince1970: 100_000)
        let clock = StudyClock(zone: TimeZone(secondsFromGMT: 0)!)
        var prefs = Preferences()
        NoticeProfile.all.apply(to: &prefs)
        var snapshot = Snapshot()
        let old = AcademicEvent(id: "old", category: .grades, objectId: "1", title: "Новая оценка", detail: "5", detected: epochMs(now))
        let new = AcademicEvent(id: "new", category: .grades, objectId: "2", title: "Новая оценка", detail: "4", detected: epochMs(now))
        snapshot.appendEvents([old], at: epochMs(now), retention: 90)
        XCTAssertTrue(snapshot.pendingNotices(prefs: prefs, clock: clock, now: now).isEmpty)
        snapshot.enqueueNotices([new, old, new], previouslyKnown: ["old"], prefs: prefs, clock: clock, now: now)
        snapshot.appendEvents([new], at: epochMs(now), retention: 90)
        let restored = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(restored.pendingNotices(prefs: prefs, clock: clock, now: now).map(\.id), ["new"])
        XCTAssertTrue(restored.pendingNotices(prefs: prefs, clock: clock, now: now.addingTimeInterval(86_401)).isEmpty)
        NoticeProfile.schedule.apply(to: &prefs)
        XCTAssertTrue(restored.pendingNotices(prefs: prefs, clock: clock, now: now).isEmpty)
        snapshot.queuedNoticeIds = []
        NoticeProfile.all.apply(to: &prefs)
        XCTAssertTrue(snapshot.pendingNotices(prefs: prefs, clock: clock, now: now).isEmpty)
    }
    func testForegroundMinuteInterval() {
        for mode in [SyncMode.automatic, .wifi, .foreground] {
            XCTAssertEqual(mode.pollingInterval(economy: 3_600_000), 60_000)
        }
        XCTAssertEqual(SyncMode.economy.pollingInterval(economy: 3_600_000), 3_600_000)
        let baseline = SectionSync(attempted: 1000, succeeded: 1000, status: 200)
        XCTAssertFalse(baseline.due(60_999, 60_000))
        XCTAssertTrue(baseline.due(61_000, 60_000))
    }
    func testJournalCompleteRangeDoesNotKeepConfirmedDeletedMark() {
        let mark = Grade(id: "42", subject: "Физика", value: "4", date: "2026-09-07")
        let old = PeriodAnalytics(marks: [mark], marksFrom: "2026-09-01", marksTo: "2026-09-30", marksComplete: true)
        let partial = PeriodAnalytics(marks: [], marksFrom: "2026-09-01", marksTo: "2026-09-30", marksComplete: false)
        XCTAssertEqual(old.merging(partial).marks?.count, 1)
        let complete = PeriodAnalytics(marks: [], marksFrom: "2026-09-01", marksTo: "2026-09-30", marksComplete: true)
        XCTAssertEqual(old.merging(complete).marks?.count, 0)
        let period = ReportingPeriod(id: "p", name: "Семестр", start: "2026-09-01", end: "2026-09-30")
        XCTAssertEqual(EventEngine.analytics(old, complete, period: period, at: 2000, recentFrom: "2026-10-01").map(\.title), ["Оценка удалена"])
        XCTAssertTrue(EventEngine.analytics(old, complete, period: period, at: 2000, recentFrom: "2026-09-01").isEmpty)
        let different = PeriodAnalytics(marks: [], marksFrom: "2026-09-01", marksTo: "2026-10-01", marksComplete: true)
        XCTAssertEqual(old.merging(different).marks?.count, 1)
    }
    func testNoticePrivacyAndWeekdays() throws {
        let clock = StudyClock(zone: TimeZone(identifier: "Asia/Omsk")!)
        let monday = try XCTUnwrap(clock.at("2026-09-07", "08:00"))
        let sunday = try XCTUnwrap(clock.at("2026-09-06", "08:00"))
        var prefs = Preferences()
        prefs.notificationDays = [1,2,3,4,5]
        prefs.hideEventDetails = false; prefs.hideHomeworkDetails = false; prefs.hideGradeDetails = true
        XCTAssertTrue(prefs.allowsDay(monday, clock: clock))
        XCTAssertFalse(prefs.allowsDay(sunday, clock: clock))
        XCTAssertTrue(prefs.redact(.grades)); XCTAssertFalse(prefs.redact(.homework))
        prefs.biometric = true
        XCTAssertTrue(prefs.redact(.homework))
    }
    func testDayBoundaryAndDeadlineBaseline() throws {
        let clock = StudyClock(zone: TimeZone(identifier: "Asia/Omsk")!)
        let first = Lesson(id: "1", date: "2026-09-07", number: 1, name: "A", start: "08:30", end: "10:00")
        let second = Lesson(id: "2", date: "2026-09-07", number: 2, name: "B", start: "10:15", end: "11:45")
        var changed = first; changed.cancelled = true
        XCTAssertEqual(EventEngine.dayBoundaries([first, second], [changed, second], clock: clock, at: 1000).map(\.title), ["Изменилось начало учебного дня"])
        XCTAssertTrue(EventEngine.dayBoundaries([first, second], [second], clock: clock, at: 1000).isEmpty)
        var snapshot = Snapshot()
        snapshot.localTasks = [Homework(id: "local-1", subject: "A", text: "Домашнее задание", date: "2026-09-07")]
        let before = epochMs(try XCTUnwrap(clock.at("2026-09-07", "22:00")))
        let initial = EventEngine.deadlines(snapshot, clock: clock, at: before, lead: 60)
        XCTAssertTrue(initial.events.isEmpty)
        snapshot.deadlineWatch = initial.watch; snapshot.deadlineChecked = before
        let after = epochMs(try XCTUnwrap(clock.at("2026-09-08", "00:10")))
        XCTAssertEqual(EventEngine.deadlines(snapshot, clock: clock, at: after, lead: 60).events.map(\.title), ["Срок задания прошёл"])
        snapshot.done.insert("local-1")
        XCTAssertTrue(EventEngine.deadlines(snapshot, clock: clock, at: after, lead: 60).events.isEmpty)
    }
    func testPortableFilesAndTraversalProtection() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try Data(contentsOf: root.appendingPathComponent("shared/fixtures/study-backup-v2.json"))
        let opened = try StudyBackup.open(fixture, password: "fixture-demo-passphrase")
        XCTAssertEqual(opened.version, 2)
        XCTAssertEqual(opened.files?.first?.name, "пример.txt")
        XCTAssertEqual(opened.files?.first?.data, Data("Учебный файл".utf8))
        XCTAssertThrowsError(try StudyBackup.validate([PortableFile(name: "../bad", data: Data())]))
        XCTAssertThrowsError(try StudyBackup.validate([PortableFile(name: "big", data: Data(count: StudyBackup.fileLimit+1))]))
    }
    func testPortableEncryptedBackup() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try Data(contentsOf: root.appendingPathComponent("shared/fixtures/study-backup.json"))
        let password = "fixture-demo-passphrase"
        let opened = try StudyBackup.open(fixture, password: password)
        XCTAssertEqual(opened.notes["fixture-id"], "Тестовый конспект")
        var snapshot = Snapshot()
        opened.merge(into: &snapshot)
        let roundtrip = try StudyBackup.open(StudyBackup.seal(PortableStudy(snapshot), password: password), password: password)
        XCTAssertEqual(roundtrip.notes, opened.notes)
        XCTAssertThrowsError(try StudyBackup.open(fixture, password: "incorrect-demo-password"))
    }
}
