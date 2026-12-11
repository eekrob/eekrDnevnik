import Foundation
import XCTest
@testable import DnevnikCore

final class ApiCompatibilityTests: XCTestCase {
    func testCollegeDiscoveryWithWrappedResponses() async throws {
        let client = DnevnikClient(transport: { path, _ in
            let body: String
            switch path {
            case "users/me": body = #"{"data":{"user":{"id_str":"123","personId_str":"456"}}}"#
            case "users/me/edu-groups": body = #"{"unexpected":true}"#
            case "users/me/schools": body = #"{"unexpected":true}"#
            case "users/me/school-memberships": body = #"{"data":{"schools":[{"eduGroupMemberships":[{"eduGroup":{"id_str":"789","name":"College"}}]}]}}"#
            case "edu-groups/789": body = #"{"result":{"id_str":"789","schoolId_str":"987"}}"#
            default: return ApiReply(status: 404, body: Data())
            }
            return ApiReply(status: 200, body: Data(body.utf8))
        }, delay: { _ in })
        let account = try await client.account("test")
        XCTAssertEqual(account.person, "456")
        XCTAssertEqual(account.groupId, "789")
        XCTAssertEqual(account.schoolId, "987")
    }

    func testWrappedRowsRejectUnknownShape() throws {
        let input: Record = ["result": ["days": [["date": "2026-12-04"]]]]
        XCTAssertEqual(try rows(input, "days").first?.text("date"), "2026-12-04")
        XCTAssertThrowsError(try rows(["unexpected": true], "days"))
    }

    func testAttachmentReferencesAndInlineObjects() throws {
        let source: Record = ["id_str": "42", "text": "Read", "files": ["100", 101, ["id_str": "100"], ["name": "photo.jpg", "downloadUrl": "https://example.com/photo.jpg"], "999"]]
        let pack: Record = ["files": [
            ["id_str": "100", "name": "notes.pdf", "downloadUrl": "https://example.com/notes.pdf"],
            ["id_str": "101", "name": "exercise.docx", "downloadUrl": "https://example.com/exercise.docx"]
        ]]
        let task = normalizeHomework(source, pack)
        XCTAssertEqual(task.attachments.map(\.name), ["notes.pdf", "exercise.docx", "photo.jpg"])
        let plain = normalizeHomework(["id_str": "42", "text": "Read"], [:])
        XCTAssertEqual(mergeHomework([plain], [task])?.first?.attachments.count, 3)
        XCTAssertNil(mergeHomework(nil, nil))
    }

    func testHomeworkRecoversAttachmentIdsAndKeepsDownloadSeparateFromBrowser() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let input = try Data(contentsOf: root.appendingPathComponent("shared/fixtures/homework-attachments.json"))
        let fixture = try XCTUnwrap(try JSONSerialization.jsonObject(with: input) as? Record)
        let range = try JSONSerialization.data(withJSONObject: XCTUnwrap(fixture["range"]))
        let byId = try JSONSerialization.data(withJSONObject: XCTUnwrap(fixture["byId"]))
        let client = DnevnikClient(transport: { path, _ in
            if path.hasPrefix("users/me/school/987/homeworks?") { return ApiReply(status: 200, body: range) }
            if path == "users/me/school/homeworks?homeworkId=42&homeworkId=44" { return ApiReply(status: 200, body: byId) }
            return ApiReply(status: 404, body: Data())
        }, delay: { _ in })
        let account = Account(id: "123", person: "456", name: "College", groups: [], schools: [], schoolId: "987", groupId: "789")
        let clock = StudyClock(zone: TimeZone(secondsFromGMT: 0)!)
        let rows = try await client.homework(account, "2026-12-05", clock, "test") ?? []
        let files = try XCTUnwrap(rows.first?.attachments)
        XCTAssertEqual(files.map(\.name), ["Рабочий лист.pdf", "Фотография.png", "Описание.txt", "Упражнение.docx"])
        XCTAssertEqual(files.first?.url, "https://files.dnevnik.ru/material.pdf?sig=a%2Bb")
        XCTAssertEqual(files.first?.browserUrl, "https://dnevnik.ru/file/900")
        XCTAssertEqual(rows.first?.hasUnresolvedFiles, false)
        XCTAssertEqual(rows.last?.attachments.count, 1)
        XCTAssertEqual(rows.last?.attachments.first?.downloadAvailable, false)
        XCTAssertEqual(rows.last?.hasUnresolvedFiles, true)

        let limited = DnevnikClient(transport: { path, _ in
            if path == "users/me/school/homeworks?homeworkId=42" { return ApiReply(status: 200, body: byId) }
            return ApiReply(status: 403, body: Data())
        }, delay: { _ in })
        let supplemental = normalizeHomework(["id_str": "42", "text": "Из расписания", "files": [902]], [:])
        let recovered = try await limited.homework(account, "2026-12-05", clock, "test", supplemental: [supplemental])
        XCTAssertEqual(recovered?.first?.text, "Из расписания")
        XCTAssertEqual(recovered?.first?.attachments.first?.name, "Упражнение.docx")
    }

    func testPeriodReportFiltersAttendanceAndUsesAuthorizedRank() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let input = try Data(contentsOf: root.appendingPathComponent("shared/fixtures/analytics.json"))
        let routes = try XCTUnwrap(try JSONSerialization.jsonObject(with: input) as? Record)
        let bodies = try routes.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        let client = DnevnikClient(transport: { path, _ in
            if let body = bodies[path] { return ApiReply(status: 200, body: body) }
            return ApiReply(status: 403, body: Data())
        }, delay: { _ in })
        let account = Account(id: "123", person: "456", name: "College", groups: [], schools: [], schoolId: "987", groupId: "789")
        let clock = StudyClock(zone: TimeZone(secondsFromGMT: 0)!)
        let periods = try await client.periods(account, clock, "test")
        let period = try XCTUnwrap(periods.first)
        let report = try await client.analytics(account, period, "2026-12-05", [], "test")
        XCTAssertEqual(report.marks?.count, 2)
        XCTAssertEqual(report.final?.first?.subject, "Математика")
        XCTAssertEqual(report.attendance, ["late": 1])
        XCTAssertEqual(report.ranks?.first?.position, 2)
        XCTAssertEqual(report.ranks?.first?.participants, 3)
        XCTAssertEqual(report.officialAverages?["Математика"], 4.5)
        XCTAssertEqual(report.attendanceRecords?.first?.lessonId, "30")
        let journal = try await client.journal(account, period, "2026-12-05", [], "test")
        XCTAssertEqual(journal.marks?.count, 2)
        XCTAssertEqual(journal.final?.first?.value, report.final?.first?.value)
        XCTAssertEqual(journal.ranks?.first?.position, 2)
        XCTAssertEqual(journal.officialAverages?["Математика"], 4.5)
        XCTAssertEqual(journal.attendance, ["late": 1])

        let locked = DnevnikClient(transport: { _, _ in ApiReply(status: 403, body: Data()) }, delay: { _ in })
        let denied = try await locked.analytics(account, period, "2026-12-05", [], "test")
        XCTAssertNil(denied.marks)
        XCTAssertNil(denied.attendance)
        XCTAssertNil(denied.ranks)
    }

    func testWeekParityBeforeAnchor() {
        let clock = StudyClock(zone: TimeZone(secondsFromGMT: 0)!)
        let rules = ScheduleAppearance(anchor: "2026-12-02", odd: false)
        XCTAssertEqual(rules.weekLabel("2026-11-25", clock), "Нечётная неделя")
        XCTAssertEqual(rules.weekLabel("2026-12-06", clock), "Чётная неделя")
        XCTAssertEqual(rules.weekLabel("2026-12-14", clock), "Чётная неделя")
        XCTAssertNil(ScheduleAppearance().weekLabel("2026-12-14", clock))
    }
    func testOfficialIDListsAndMarkMetadata() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try Data(contentsOf: root.appendingPathComponent("shared/fixtures/academic-api.json"))
        let routes = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? Record)
        let bodies = try routes.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        let client = DnevnikClient(transport: { path, _ in
            if let body = bodies[path] { return ApiReply(status: 200, body: body) }
            return ApiReply(status: 404, body: Data())
        }, delay: { _ in })
        let account = try await client.account("test")
        XCTAssertEqual(account.groupId, "76543210000000001")
        XCTAssertEqual(account.schoolId, "76543210000000002")
        XCTAssertEqual(account.schools.first?.offsetSeconds, 21600)
        let reply = try await client.gradesSnapshot(account, "2026-09-01","2026-09-07",[],"test")
        let grade = try XCTUnwrap(reply.grades.first)
        XCTAssertTrue(reply.complete)
        XCTAssertEqual(grade.value, "4+")
        XCTAssertEqual(grade.date, "2026-09-07T14:30:00")
        XCTAssertEqual(grade.lessonDate, "2026-09-05")
        XCTAssertEqual(grade.workType, "Практическая работа")
        XCTAssertEqual(grade.weight, 2)
        XCTAssertNil(average([grade]))
        XCTAssertEqual(gradeColorHex("4+"), gradeColorHex("4"))
    }
}
