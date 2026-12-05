import AppIntents
import Foundation
import WidgetKit

enum WidgetMode: String, AppEnum {
    case today, tomorrow, week, current, next, timer, grades, scheduleGrades, average, homework, changes, progress, dashboard
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Раздел")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .today: "Сегодня", .tomorrow: "Завтра", .week: "Неделя", .current: "Текущее занятие", .next: "Следующее занятие",
        .timer: "Таймер", .grades: "Оценки", .scheduleGrades: "Расписание и оценки", .average: "Средний балл", .homework: "Задания",
        .changes: "Изменения", .progress: "Учебный день", .dashboard: "Сводка"
    ]
    var label: String {
        switch self {
        case .today: "Сегодня"
        case .tomorrow: "Завтра"
        case .week: "Неделя"
        case .current: "Текущее занятие"
        case .next: "Следующее занятие"
        case .timer: "Таймер"
        case .grades: "Оценки"
        case .scheduleGrades: "Расписание и оценки"
        case .average: "Средний балл"
        case .homework: "Задания"
        case .changes: "Изменения"
        case .progress: "Учебный день"
        case .dashboard: "Сводка"
        }
    }
    var route: String {
        switch self {
        case .homework: "homework"
        case .grades, .average: "grades"
        case .changes: "changes"
        case .dashboard, .progress, .timer, .current, .next: "home"
        default: "schedule"
        }
    }
}

struct WidgetProfile: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Профиль")
    static let defaultQuery = ProfileQuery()
    let id: String
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}
struct ProfileQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetProfile] { list.filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [WidgetProfile] { list }
    private var list: [WidgetProfile] { ([WidgetStyle.standard] + WidgetStyle.saved).map { WidgetProfile(id: $0.id, title: $0.title) } }
}
struct WidgetSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "eekr Widgets"
    static let description = IntentDescription("Выбери учебный раздел и профиль оформления.")
    @Parameter(title: "Раздел", default: .today) var mode: WidgetMode
    @Parameter(title: "Профиль") var profile: WidgetProfile?
}
struct WidgetPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Перелистнуть страницу виджета"
    static let isDiscoverable = false
    @Parameter(title: "Ключ страницы") var key: String
    @Parameter(title: "Номер страницы") var page: Int
    init() {}
    init(_ key: String, _ page: Int) { self.key = key; self.page = page }
    func perform() async throws -> some IntentResult {
        guard key.hasPrefix("widget.page."), key.count < 180 else { return .result() }
        WidgetSnapshot.defaults?.set(max(0, page), forKey: key)
        WidgetCenter.shared.reloadTimelines(ofKind: "eekrDnevnik.widget")
        return .result()
    }
}
struct ToggleWidgetDay: AppIntent {
    static let title: LocalizedStringResource = "Переключить день виджета"
    static let isDiscoverable = false
    @Parameter(title: "Профиль") var key: String

    init() {}
    init(_ key: String) { self.key = key }

    func perform() async throws -> some IntentResult {
        guard key.hasPrefix("widget.alternate."), key.count < 180 else { return .result() }
        if let defaults = WidgetSnapshot.defaults {
            defaults.set(!defaults.bool(forKey: key), forKey: key)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "eekrDnevnik.widget")
        return .result()
    }
}
struct StudyEntry: TimelineEntry {
    let date: Date
    let data: WidgetSnapshot?
    let mode: WidgetMode
    let style: WidgetStyle
}
struct StudyWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StudyEntry {
        StudyEntry(date: Date(), data: nil, mode: .today, style: .standard)
    }
    func snapshot(for configuration: WidgetSettings, in context: Context) async -> StudyEntry {
        entry(Date(), configuration, WidgetSnapshot.read())
    }
    func timeline(for configuration: WidgetSettings, in context: Context) async -> Timeline<StudyEntry> {
        let data = WidgetSnapshot.read()
        let now = Date()
        let clock = data?.prefs.clock ?? StudyClock(zone: .current)
        var dates = (data?.data.lessons ?? []).filter { !$0.cancelled }.flatMap { [$0.startAt(clock), $0.endAt(clock)].compactMap { $0 } }
        if let midnight = clock.at(clock.shift(clock.day(now), 1), "00:00") { dates.append(midnight) }
        let future = Set(dates.filter { $0 > now && $0.timeIntervalSince(now) <= 86_400 }).sorted().prefix(24)
        return Timeline(entries: ([now] + Array(future)).map { entry($0, configuration, data) }, policy: .after(now.addingTimeInterval(3600)))
    }
    private func entry(_ date: Date, _ configuration: WidgetSettings, _ data: WidgetSnapshot?) -> StudyEntry {
        let style = WidgetStyle.saved.first { $0.id == configuration.profile?.id } ?? .standard
        return StudyEntry(date: date, data: data, mode: configuration.mode, style: style)
    }
}
