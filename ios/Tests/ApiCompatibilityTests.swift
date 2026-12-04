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
}
