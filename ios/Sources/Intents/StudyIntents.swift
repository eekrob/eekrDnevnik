import AppIntents
import Foundation

enum StudyCommand: String, AppEnum {
    case current, next, untilEnd, untilStart, today, tomorrow, onDate, first, last, remaining, pause, cancelled, changes, room, grades, average, homework, weekParity, upcomingDeadlines, homeworkTimer
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Запрос")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .current: "Текущая пара", .next: "Следующая пара", .untilEnd: "До конца пары", .untilStart: "До следующей пары",
        .today: "Расписание сегодня", .tomorrow: "Расписание завтра", .onDate: "Расписание на дату",
        .first: "Начало занятий", .last: "Конец учебного дня", .remaining: "Сколько пар осталось",
        .pause: "Продолжительность перемены", .cancelled: "Отменённые пары", .changes: "Изменения",
        .room: "Кабинет следующего занятия", .grades: "Последние оценки", .average: "Средний балл", .homework: "Домашние задания",
        .weekParity: "Чётность недели", .upcomingDeadlines: "Ближайшие задания", .homeworkTimer: "Таймер задания"
    ]
}
private struct VoiceAnswer: Encodable {
    let action: String
    var date: String?
    var time: String?
    var count: Int?
    var minutes: Int?
    var text: String?
    var value: Double?
    var lessons: [Lesson]?
    var grades: [Grade]?
    var homework: [Homework]?
    var changes: [Change]?
    var syncedAt: Int64?
    var demo: Bool?
    func json() -> String { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}" }
}

struct ReadStudyIntent: AppIntent {
    static let title: LocalizedStringResource = "Получить учебные данные"
    static let description = IntentDescription("Выдаёт JSON из локального кэша для других действий «Команд».")
    @Parameter(title: "Действие", default: .today) var command: StudyCommand
    @Parameter(title: "Дата") var date: Date?
    init() {}
    init(_ command: StudyCommand) { self.command = command }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let store = DnevnikStore.shared
        var result = VoiceAnswer(action: command.rawValue)
        guard store.linked, !store.prefs.biometric else {
            result.text = "Открой eekrDnevnik для доступа к учебным данным"
            return .result(value: result.json(), dialog: IntentDialog("Открой eekrDnevnik для доступа к учебным данным"))
        }
        let snapshot = store.data
        let clock = store.prefs.clock
        let now = Date()
        let today = clock.day(now)
        let tomorrow = clock.shift(today, 1)
        let requested = date.map(clock.day) ?? today
        let day = dayState(snapshot.lessons, now, clock)
        let next = day.next ?? day.nextDay
        result.syncedAt = snapshot.lastSync
        result.demo = store.demo
        func schedule(_ date: String) -> [Lesson] { snapshot.lessons.filter { $0.date == date } }
        func minutes(_ end: Date?) -> Int? { end.map { max(0, Int(ceil($0.timeIntervalSince(now) / 60))) } }
        var spoken = "Данных в кэше нет"
        switch command {
        case .current, .next:
            if let lesson = command == .current ? day.current : next {
                result.lessons = [lesson]
                spoken = "\(lesson.name) · \(lesson.start)"
            }
        case .untilEnd, .untilStart:
            result.minutes = minutes(command == .untilEnd ? day.current?.endAt(clock) : next?.startAt(clock))
            if let value = result.minutes { spoken = "Минут осталось: \(value)" }
        case .today, .tomorrow, .onDate:
            let date = command == .today ? today : command == .tomorrow ? tomorrow : requested
            let lessons = schedule(date)
            result.date = date
            result.lessons = lessons
            spoken = lessons.isEmpty ? "Занятий в кэше нет" : "Занятий в расписании: \(lessons.count)"
        case .first, .last:
            let active = schedule(requested).filter { !$0.cancelled }
            result.time = command == .first ? active.map(\.start).filter { !$0.isEmpty }.min()
                : active.map(\.end).filter { !$0.isEmpty }.max()
            result.date = requested
            if let time = result.time { spoken = time }
        case .remaining:
            result.count = day.remaining
            spoken = "Занятий осталось: \(day.remaining)"
        case .pause:
            result.minutes = day.breakMinutes
            if let value = day.breakMinutes { spoken = "Перемена длится \(value) мин" }
        case .cancelled:
            let lessons = schedule(requested).filter(\.cancelled)
            result.lessons = lessons
            result.date = requested
            spoken = "Отменено занятий: \(lessons.count)"
        case .changes:
            result.changes = Array(snapshot.changes.prefix(30))
            spoken = "Изменений: \(result.changes?.count ?? 0)"
        case .room:
            if let lesson = next, !lesson.room.isEmpty {
                result.text = lesson.room
                result.lessons = [lesson]
                spoken = "Кабинет \(lesson.room)"
            }
        case .grades:
            result.grades = Array(snapshot.grades.prefix(12))
            if let grade = snapshot.grades.first { spoken = "Последняя оценка \(grade.value) · \(grade.subject)" }
        case .average:
            result.value = average(snapshot.grades)
            if let mark = result.value { spoken = "Средний балл \(formattedAverage(mark))" }
        case .homework:
            let date = self.date == nil ? tomorrow : requested
            let tasks = snapshot.tasks.filter { $0.date == date && !snapshot.done.contains($0.id) }
            result.homework = tasks.map { task in var copy = task; copy.attachments = []; return copy }
            result.date = date
            spoken = "Невыполненных заданий: \(tasks.count)"
        case .weekParity:
            spoken = snapshot.scheduleAppearance?.weekLabel(requested, clock) ?? "Настрой чётность в расписании"
            result.date = requested
        case .upcomingDeadlines:
            let tasks = snapshot.tasks.filter { !snapshot.done.contains($0.id) && $0.date >= today }.prefix(5)
            result.homework = tasks.map { task in var copy = task; copy.attachments = []; return copy }
            if let first = tasks.first { spoken = "Ближайшее задание: \(first.subject), \(first.date)" }
            else { spoken = "Ближайших заданий в кэше нет" }
        case .homeworkTimer:
            if let end = snapshot.study?.timerEnd {
                result.minutes = minutes(end)
                spoken = end > now ? "До конца таймера \(result.minutes ?? 0) мин" : "Время вышло"
            } else { spoken = "Таймер задания не запущен" }
        }
        if result.text == nil { result.text = spoken }
        return .result(value: result.json(), dialog: IntentDialog("\(spoken)"))
    }
}

struct RefreshStudyIntent: AppIntent {
    static let title: LocalizedStringResource = "Обновить расписание"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let store = DnevnikStore.shared
        guard !store.prefs.biometric, store.account != nil else {
            return .result(value: "{\"ok\":false}", dialog: IntentDialog("Аккаунт недоступен для фонового обновления"))
        }
        await store.refresh(force: true)
        let ok = store.status.isEmpty && !store.busy
        return .result(value: ok ? "{\"ok\":true}" : "{\"ok\":false}", dialog: IntentDialog("\(ok ? "Данные обновлены" : "Проверь статус синхронизации")"))
    }
}

enum StudySection: String, AppEnum {
    case home, schedule, grades, homework, changes, settings
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Раздел")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .home: "Главная", .schedule: "Расписание", .grades: "Оценки", .homework: "Задания", .changes: "Изменения", .settings: "Настройки"
    ]
}
struct OpenStudyIntent: AppIntent {
    static let title: LocalizedStringResource = "Открыть учебный раздел"
    static let openAppWhenRun = true
    @Parameter(title: "Раздел", default: .schedule) var section: StudySection
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        DnevnikStore.shared.route = section.rawValue
        return .result(value: "{\"section\":\"\(section.rawValue)\"}")
    }
}
struct StartStudyLiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Запустить eekr Live"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = DnevnikStore.shared
        guard !store.prefs.biometric else { return .result(value: "{\"ok\":false}") }
        try LiveController.start(store.data, store.prefs.clock)
        return .result(value: "{\"ok\":true}")
    }
}
struct StopStudyLiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Остановить eekr Live"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        await LiveController.stop()
        return .result(value: "{\"ok\":true}")
    }
}
struct StudyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReadStudyIntent(.current), phrases: ["Текущая пара в \(.applicationName)"],
                    shortTitle: "Текущая пара", systemImageName: "clock")
        AppShortcut(intent: ReadStudyIntent(.next), phrases: ["Какая следующая пара в \(.applicationName)", "Следующая пара в \(.applicationName)"],
                    shortTitle: "Следующая пара", systemImageName: "arrow.right")
        AppShortcut(intent: ReadStudyIntent(.untilEnd), phrases: ["Сколько времени до конца пары в \(.applicationName)", "Сколько до конца пары в \(.applicationName)"],
                    shortTitle: "До конца пары", systemImageName: "timer")
        AppShortcut(intent: ReadStudyIntent(.tomorrow), phrases: ["Расписание на завтра в \(.applicationName)"],
                    shortTitle: "Расписание на завтра", systemImageName: "calendar")
        AppShortcut(intent: ReadStudyIntent(.grades), phrases: ["Какие оценки в \(.applicationName)"],
                    shortTitle: "Последние оценки", systemImageName: "chart.bar")
        AppShortcut(intent: ReadStudyIntent(.weekParity), phrases: ["Какая неделя в \(.applicationName)"],
                    shortTitle: "Чётность недели", systemImageName: "calendar.badge.clock")
        AppShortcut(intent: ReadStudyIntent(.upcomingDeadlines), phrases: ["Ближайшие задания в \(.applicationName)"],
                    shortTitle: "Ближайшие задания", systemImageName: "checklist")
        AppShortcut(intent: ReadStudyIntent(.homeworkTimer), phrases: ["Таймер задания в \(.applicationName)"],
                    shortTitle: "Таймер задания", systemImageName: "timer")
        AppShortcut(intent: RefreshStudyIntent(), phrases: ["Обнови расписание в \(.applicationName)"],
                    shortTitle: "Обновить", systemImageName: "arrow.clockwise")
    }
}
