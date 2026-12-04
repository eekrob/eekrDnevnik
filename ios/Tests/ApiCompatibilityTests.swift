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
}
