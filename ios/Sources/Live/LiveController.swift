import ActivityKit
import Foundation

@MainActor enum LiveController {
    static func start(_ data: Snapshot, _ clock: StudyClock) throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              let current = makeState(data, clock) else { throw LiveError.unavailable }
        guard Activity<StudyActivity>.activities.isEmpty else { return }
        _ = try Activity.request(attributes: StudyActivity(day: clock.day(Date())),
                                 content: ActivityContent(state: current, staleDate: current.end), pushType: nil)
    }
    static func startTimer(_ end: Date?, _ clock: StudyClock) async throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, let content = timerState(end) else { throw LiveError.unavailable }
        await stop()
        _ = try Activity.request(attributes: StudyActivity(day: clock.day(Date())),
                                 content: ActivityContent(state: content, staleDate: content.end), pushType: nil)
    }

    static func update(_ data: Snapshot, _ clock: StudyClock) async {
        for activity in Activity<StudyActivity>.activities {
            let content = activity.content.state.kind == "homework" ? timerState(data.study?.timerEnd) : makeState(data, clock)
            if let content, activity.attributes.day == clock.day(Date()) || content.kind == "homework" {
                await activity.update(ActivityContent(state: content, staleDate: content.end))
            } else { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private static func timerState(_ end: Date?) -> StudyActivity.ContentState? {
        let now = Date()
        guard let end, end > now else { return nil }
        let original = Activity<StudyActivity>.activities.first { $0.content.state.kind == "homework" }?.content.state
        let start = original?.end == end ? (original?.begin ?? now) : now
        return StudyActivity.ContentState(status: "Таймер задания", title: "Время на учёбу", room: "", number: 0,
                                          begin: start, end: end, next: "", kind: "homework")
    }
    static func stop() async {
        for item in Activity<StudyActivity>.activities { await item.end(nil, dismissalPolicy: .immediate) }
    }
    private static func makeState(_ data: Snapshot, _ clock: StudyClock) -> StudyActivity.ContentState? {
        let now = Date()
        let day = dayState(data.lessons, now, clock)
        guard let focus = day.current ?? day.next, let target = day.target else { return nil }
        let start = day.current?.startAt(clock) ?? now
        return StudyActivity.ContentState(status: day.state, title: String(focus.name.prefix(150)),
                                          room: String(focus.room.prefix(50)), number: focus.number, begin: start,
                                          end: target, next: day.current == nil ? "" : String((day.next?.name ?? "").prefix(150)),
                                          remaining: day.remaining, nextTime: day.current == nil ? nil : day.next?.start)
    }
    enum LiveError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Нет занятия с известным временем или Live Activities выключены" }
    }
}
