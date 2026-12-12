import ActivityKit
import Foundation

struct StudyActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let status: String
        let title: String
        let room: String
        let number: Int
        let begin: Date
        let end: Date
        let next: String
        var kind: String?
        var remaining: Int?
        var nextTime: String?
    }
    let day: String
}
