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
    static func update(_ data: Snapshot, _ clock: StudyClock) async {
        guard !Activity<StudyActivity>.activities.isEmpty else { return }
        guard let content = makeState(data, clock) else { await stop(); return }
        for activity in Activity<StudyActivity>.activities {
            if activity.attributes.day == clock.day(Date()) {
                await activity.update(ActivityContent(state: content, staleDate: content.end))
            } else { await activity.end(nil, dismissalPolicy: .immediate) }
        }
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
                                          end: target, next: day.current == nil ? "" : String((day.next?.name ?? "").prefix(150)))
    }
    enum LiveError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Нет занятия с известным временем или Live Activities выключены" }
    }
}
