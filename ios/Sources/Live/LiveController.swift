import ActivityKit
import Foundation

@MainActor enum LiveController {
    private static var generation = 0
    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    static func start(_ data: Snapshot, _ clock: StudyClock) async throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              let current = makeState(data, clock) else { throw LiveError.unavailable }
        let ticket = await replaceExisting()
        guard generation == ticket else { throw CancellationError() }
        _ = try Activity.request(attributes: StudyActivity(day: clock.day(Date())),
                                 content: ActivityContent(state: current, staleDate: current.end), pushType: nil)
    }
    static func startTimer(_ workspace: StudyWorkspace, _ clock: StudyClock) async throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, let content = timerState(workspace) else { throw LiveError.unavailable }
        let ticket = await replaceExisting()
        guard generation == ticket else { throw CancellationError() }
        _ = try Activity.request(attributes: StudyActivity(day: clock.day(Date())),
                                 content: ActivityContent(state: content, staleDate: content.end), pushType: nil)
    }

    static func update(_ data: Snapshot, _ clock: StudyClock) async {
        for activity in Activity<StudyActivity>.activities {
            let content = activity.content.state.kind == "homework" ? data.study.flatMap { timerState($0) } : makeState(data, clock)
            if let content, activity.attributes.day == clock.day(Date()) || content.kind == "homework" {
                if activity.content.state != content { await activity.update(ActivityContent(state: content, staleDate: content.end)) }
            } else { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private static func timerState(_ workspace: StudyWorkspace) -> StudyActivity.ContentState? {
        let now = Date()
        guard let end = workspace.timerEnd, end > now else { return nil }
        let original = Activity<StudyActivity>.activities.first { $0.content.state.kind == "homework" }?.content.state
        let start = min(workspace.timerStarted ?? (original?.end == end ? original?.begin : nil) ?? now, now)
        return StudyActivity.ContentState(status: workspace.timerIsBreak == true ? "Перерыв" : "Таймер задания", title: workspace.timerIsBreak == true ? "Pomodoro · отдых" : "Время на учёбу", room: "", number: 0,
                                          begin: start, end: end, next: "", kind: "homework")
    }
    private static func replaceExisting() async -> Int {
        generation += 1
        let ticket = generation
        for item in Activity<StudyActivity>.activities { await item.end(nil, dismissalPolicy: .immediate) }
        return ticket
    }
    static func stop() async { _ = await replaceExisting() }
    private static func makeState(_ data: Snapshot, _ clock: StudyClock) -> StudyActivity.ContentState? {
        let now = Date()
        let day = dayState(data.lessons, now, clock)
        guard let focus = day.current ?? day.next, let target = day.target, target > now else { return nil }
        let prior = Activity<StudyActivity>.activities.first { $0.content.state.kind != "homework" }?.content.state
        let start = day.current?.startAt(clock) ?? (prior?.end == target ? prior?.begin ?? now : now)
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
