import Foundation

enum SyncSection: String, CaseIterable, Codable, Sendable {
    case schedule, bells, grades, final, homework, attendance, analytics, attachments, periods
    var label: String {
        switch self {
        case .schedule: return "Расписание"
        case .bells: return "Звонки"
        case .grades: return "Оценки"
        case .final: return "Итоговые оценки"
        case .homework: return "Домашние задания"
        case .attendance: return "Посещаемость"
        case .analytics: return "Аналитика"
        case .attachments: return "Вложения"
        case .periods: return "Учебные периоды"
        }
    }
}
struct SectionSync: Codable, Sendable {
    var attempted: Int64 = 0
    var succeeded: Int64 = 0
    var status: Int? = nil
    var from: String? = nil
    var to: String? = nil
    var complete: Bool? = nil
    var available: Bool? { status.map { ![403, 404].contains($0) } }
    func due(_ now: Int64, _ interval: Int64 = 1_200_000) -> Bool {
        now - max(succeeded, attempted) >= interval
    }
}
enum SyncMode: String, Codable, CaseIterable, Sendable {
    case automatic, economy, wifi, foreground, manual
    var label: String {
        switch self {
        case .automatic: "Автоматический"
        case .economy: "Энергосберегающий"
        case .wifi: "Только Wi-Fi"
        case .foreground: "При открытии"
        case .manual: "Ручной"
        }
    }
}
// Foreground polling is intentionally independent of iOS background scheduling.
extension SyncMode {
    func pollingInterval(economy: Int64) -> Int64 {
        self == .economy ? economy : 60_000
    }
}
// An accepted request is not proof that a notification arrived at the device.
enum NoticeReceipt: String, Codable, Sendable {
    case submitting, rejected, pending, received, unconfirmed
}
struct NoticeTestRecord: Codable, Sendable {
    let id: String
    let due: Date
    var accepted: Bool? = nil
    var received: Bool = false
    var error: String? = nil
    func receipt(now: Date, pending: Bool, delivered: Bool) -> NoticeReceipt {
        if received || delivered { return .received }
        if accepted == false { return .rejected }
        if pending { return .pending }
        if accepted == nil { return .submitting }
        return now <= due.addingTimeInterval(5) ? .submitting : .unconfirmed
    }
}
enum NoticeProfile: String, CaseIterable, Sendable {
    case all, schedule, grades, important, quiet, custom
    var label: String {
        switch self {
        case .all: "Все уведомления"
        case .schedule: "Только расписание"
        case .grades: "Только успеваемость"
        case .important: "Только важное"
        case .quiet: "Тихий режим"
        case .custom: "Пользовательский"
        }
    }
    static let importantExcluded = ["start","end","lesson-start","lesson-end","break-start","break-end","restore","topic"]
    func apply(to prefs: inout Preferences) {
        guard self != .custom else { return }
        prefs.notifications = true
        prefs.quiet = self == .quiet
        prefs.disabledNoticeTypes = self == .important ? Self.importantExcluded : []
        switch self {
        case .schedule: prefs.enabledEvents = [.schedule]
        case .grades: prefs.enabledEvents = [.grades]
        case .important: prefs.enabledEvents = [.schedule, .system]
        default: prefs.enabledEvents = EventCategory.allCases
        }
    }
}
extension Preferences {
    var noticeProfile: NoticeProfile {
        guard notifications else { return .custom }
        if quiet { return .quiet }
        let categories = Set(enabledEvents ?? EventCategory.allCases)
        let disabled = Set(disabledNoticeTypes ?? [])
        if categories == Set([.schedule, .system]), disabled == Set(NoticeProfile.importantExcluded) { return .important }
        guard disabled.isEmpty else { return .custom }
        if categories == Set(EventCategory.allCases) { return .all }
        if categories == Set([.schedule]) { return .schedule }
        if categories == Set([.grades]) { return .grades }
        return .custom
    }
}
enum EventCategory: String, CaseIterable, Codable, Sendable {
    case grades, schedule, homework, attendance, system
    var label: String {
        switch self {
        case .grades: "Оценки"
        case .schedule: "Расписание"
        case .homework: "Задания"
        case .attendance: "Посещаемость"
        case .system: "Система"
        }
    }
}
struct AcademicEvent: Codable, Identifiable, Sendable {
    let id: String
    let category: EventCategory
    let objectId: String
    let title: String
    let detail: String
    let detected: Int64
    var date: String? = nil
    var before: String? = nil
    var after: String? = nil
    var read = false
    var archived = false
    var pinned = false
    var favorite: Bool? = nil
    var important: Bool {
        if category == .system { return ["auth","sync"].contains(objectId) && title != "Синхронизация восстановлена" }
        if category == .schedule { return ["Отмена", "Перенос", "Время", "Убрано из расписания"].contains { title.components(separatedBy: " · ").contains($0) } }
        return title == "Оценка удалена" || title == "Изменился срок задания"
    }
}
enum EventEngine {
    private static func stable(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) }
    }
    static func grades(_ previous: [Grade], _ incoming: [Grade], baseline: SectionSync, at: Int64,
                       from: String, to: String, complete: Bool = false) -> [AcademicEvent] {
        guard baseline.succeeded > 0, let oldFrom = baseline.from, let oldTo = baseline.to else { return [] }
        let old = Dictionary(previous.filter { stable($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var events = incoming.filter { stable($0.id) }.compactMap { grade -> AcademicEvent? in
            let date = String(grade.date.prefix(10))
            guard !date.isEmpty, date >= max(oldFrom, from), date <= to else { return nil }
            let prior = old[grade.id]
            guard prior?.value != grade.value else { return nil }
            return AcademicEvent(id: "grades-\(at)-\(grade.id)", category: .grades, objectId: grade.id,
                                 title: prior == nil ? "Новая оценка" : "Оценка изменена",
                                 detail: grade.subject + " · " + (prior.map { $0.value + " → " } ?? "") + grade.value,
                                 detected: at, date: grade.date, before: prior?.value, after: grade.value)
        }
        if complete && oldFrom == from && oldTo == to && incoming.allSatisfy({ stable($0.id) }) {
            let ids = Set(incoming.map(\.id))
            events += old.values.filter { !ids.contains($0.id) && from <= String($0.date.prefix(10)) && String($0.date.prefix(10)) <= to }
                .map { grade in AcademicEvent(id: "grades-\(at)-\(grade.id)-removed", category: .grades,
                    objectId: grade.id, title: "Оценка удалена", detail: grade.subject + " · " + grade.value,
                    detected: at, date: grade.date, before: grade.value) }
        }
        return events
    }
    static func homework(_ previous: [Homework], _ incoming: [Homework], baseline: SectionSync, at: Int64) -> [AcademicEvent] {
        guard baseline.succeeded > 0, let from = baseline.from, let to = baseline.to else { return [] }
        let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return incoming.filter { stable($0.id) }.compactMap { task in
            let prior = old[task.id]
            guard prior != nil || (from...to).contains(task.date) else { return nil }
            let addedFiles = Set(task.fileIds ?? []).subtracting(prior?.fileIds ?? [])
            let title: String
            if prior == nil { title = "Новое задание" }
            else if prior?.date != task.date { title = "Изменился срок задания" }
            else if prior?.text != task.text { title = "Задание изменено" }
            else if !addedFiles.isEmpty { title = "Добавлено вложение" }
            else { return nil }
            return AcademicEvent(id: "homework-\(at)-\(task.id)", category: .homework, objectId: task.id,
                                 title: title, detail: task.subject, detected: at, date: task.date,
                                 before: prior?.date, after: task.date)
        }
    }
    static func schedule(_ changes: [Change]) -> [AcademicEvent] {
        changes.compactMap { change in
            guard let lesson = change.after ?? change.before else { return nil }
            return AcademicEvent(id: "schedule-" + change.id, category: .schedule, objectId: lesson.id,
                                 title: change.kinds.joined(separator: " · "), detail: lesson.name + " · " + lesson.details,
                                 detected: change.date, date: lesson.date, before: change.before?.details, after: change.after?.details)
        }
    }
}
extension Snapshot {
    func section(_ section: SyncSection) -> SectionSync { syncSections?[section.rawValue] ?? SectionSync() }
    mutating func record(_ section: SyncSection, at now: Int64, status: Int, from: String? = nil, to: String? = nil, complete: Bool? = nil) {
        var info = self.section(section)
        info.attempted = now
        info.status = status
        if status == 200 { info.succeeded = now; info.from = from; info.to = to; info.complete = complete }
        var sections = syncSections ?? [:]
        sections[section.rawValue] = info
        syncSections = sections
    }
    // Migration deliberately leaves the queue empty: existing historical events are not sent again.
    mutating func enqueueNotices(_ incoming: [AcademicEvent], previouslyKnown: Set<String>,
                                 prefs: Preferences, clock: StudyClock, now: Date) {
        guard prefs.notifications, !prefs.quiet, prefs.allowsDay(now, clock: clock) else { return }
        let ids = incoming.filter { !previouslyKnown.contains($0.id) && prefs.shouldNotify($0) }.map(\.id)
        guard !ids.isEmpty else { return }
        queuedNoticeIds = (queuedNoticeIds ?? []).union(ids)
    }
    func pendingNotices(prefs: Preferences, clock: StudyClock, now: Date) -> [AcademicEvent] {
        guard prefs.notifications, !prefs.quiet, prefs.allowsDay(now, clock: clock) else { return [] }
        let ids = queuedNoticeIds ?? []
        return (events ?? []).filter {
            ids.contains($0.id) && $0.detected >= epochMs(now) - 86_400_000 && prefs.shouldNotify($0)
        }.sorted { ($0.detected, $0.id) < ($1.detected, $1.id) }
    }
    mutating func appendEvents(_ incoming: [AcademicEvent], at: Int64, retention: Int) {
        var seen = Set<String>()
        let threshold = at - Int64(max(1, min(365, retention))) * 86_400_000
        events = (incoming + (events ?? [])).filter { ($0.pinned || $0.favorite == true || $0.detected >= threshold) && seen.insert($0.id).inserted }
            .sorted { ($0.detected, $0.id) > ($1.detected, $1.id) }
    }
}
func mergeGrades(_ previous: [Grade], _ incoming: [Grade]) -> [Grade] {
    var seen = Set<String>()
    return (incoming + previous).filter { seen.insert($0.id).inserted }.sorted { $0.date > $1.date }
}
let defaultGradeColors = ["5":"4CAF70", "4":"9ACC78", "3":"F6AE52", "2":"F06464", "1":"B55375", "other":"8197AC"]
func gradeColorHex(_ value: String, custom: [String:String] = [:]) -> String {
    let base = value.count == 2 && (value.hasSuffix("+") || value.hasSuffix("-")) ? String(value.prefix(1)) : value
    let key = defaultGradeColors[base] == nil ? "other" : base
    return custom[key].flatMap { $0.count == 6 && UInt32($0, radix: 16) != nil ? $0 : nil } ?? defaultGradeColors[key]!
}

func journalCSV(_ rows: [JournalRow], official: [String: Double] = [:]) -> String {
    func quote(_ text: String) -> String {
        let dangerous = text.first.map { "=+-@\t\r".contains($0) } ?? false
        let cleaned = dangerous ? "'" + text : text
        return "\"" + cleaned.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    let table = rows.map { [$0.subject, $0.marks.map(\.value).joined(separator: " "),
                            (official[$0.subject] ?? average($0.marks)).map { String(format: "%.2f", $0) } ?? "",
                            $0.finalMarks.map(\.value).joined(separator: " ")] }
    return "\u{FEFF}" + ([["Предмет", "Оценки", "Средний (официальный при наличии)", "Итог"]] + table)
        .map { $0.map(quote).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n"
}

let dashboardBlockLabels: [String: String] = [
    "live": "Текущее занятие и таймер", "schedule": "Учебный день", "changes": "Изменения", "grades": "Успеваемость",
    "homework": "Задания", "events": "События", "sync": "Синхронизация",
    "current": "Текущая пара", "next": "Следующая пара", "endTimer": "До конца занятия", "startTimer": "До начала занятия",
    "break": "Перемена", "lessonProgress": "Прогресс занятия", "dayProgress": "Прогресс дня", "remaining": "Оставшиеся пары",
    "today": "Расписание сегодня", "tomorrow": "Расписание завтра", "nextDay": "Ближайший учебный день",
    "average": "Средний балл", "final": "Итоговые оценки", "rank": "Рейтинг", "attendance": "Посещаемость", "goals": "Учебные цели"
]
let standardDashboard = ["live","schedule","changes","grades","homework","events"]

struct NoticeType: Identifiable, Sendable {
    let id: String
    let label: String
    let category: EventCategory
}
let noticeTypes: [NoticeType] = [
    NoticeType(id: "grade-new", label: "Новая оценка", category: .grades),
    NoticeType(id: "grade-change", label: "Оценка изменена", category: .grades),
    NoticeType(id: "grade-remove", label: "Оценка удалена", category: .grades),
    NoticeType(id: "final", label: "Итоговая оценка", category: .grades),
    NoticeType(id: "average-up", label: "Средний балл вырос", category: .grades),
    NoticeType(id: "average-down", label: "Средний балл снизился", category: .grades),
    NoticeType(id: "rank", label: "Изменилось место в группе", category: .grades),
    NoticeType(id: "goal", label: "Достигнута учебная цель", category: .grades),
    NoticeType(id: "cancel", label: "Отмена", category: .schedule),
    NoticeType(id: "restore", label: "Восстановление", category: .schedule),
    NoticeType(id: "move", label: "Перенос", category: .schedule),
    NoticeType(id: "time", label: "Время", category: .schedule),
    NoticeType(id: "day-start", label: "Изменилось начало учебного дня", category: .schedule),
    NoticeType(id: "day-end", label: "Изменилось окончание учебного дня", category: .schedule),
    NoticeType(id: "subject", label: "Замена предмета", category: .schedule),
    NoticeType(id: "room", label: "Кабинет", category: .schedule),
    NoticeType(id: "teacher", label: "Преподаватель", category: .schedule),
    NoticeType(id: "topic", label: "Тема", category: .schedule),
    NoticeType(id: "add", label: "Добавлено", category: .schedule),
    NoticeType(id: "remove", label: "Убрано из расписания", category: .schedule),
    NoticeType(id: "start", label: "Скоро начало занятия", category: .schedule),
    NoticeType(id: "end", label: "Скоро конец занятия", category: .schedule),
    NoticeType(id: "lesson-start", label: "Начало занятия", category: .schedule),
    NoticeType(id: "lesson-end", label: "Окончание занятия", category: .schedule),
    NoticeType(id: "break-start", label: "Начало перемены", category: .schedule),
    NoticeType(id: "break-end", label: "Окончание перемены", category: .schedule),
    NoticeType(id: "task-new", label: "Новое задание", category: .homework),
    NoticeType(id: "task-change", label: "Задание изменено", category: .homework),
    NoticeType(id: "task-date", label: "Изменился срок задания", category: .homework),
    NoticeType(id: "task-file", label: "Добавлено вложение", category: .homework),
    NoticeType(id: "homework", label: "Напоминание о задании", category: .homework),
    NoticeType(id: "due-soon", label: "Приближается срок задания", category: .homework),
    NoticeType(id: "overdue", label: "Срок задания прошёл", category: .homework),
    NoticeType(id: "personal", label: "Учебное напоминание", category: .homework),
    NoticeType(id: "absent", label: "Зафиксирован пропуск", category: .attendance),
    NoticeType(id: "attendance-change", label: "Изменена отметка посещаемости", category: .attendance),
    NoticeType(id: "late", label: "Зафиксировано опоздание", category: .attendance),
    NoticeType(id: "attendance-new", label: "Новая отметка посещаемости", category: .attendance),
    NoticeType(id: "auth", label: "Необходим повторный вход", category: .system),
    NoticeType(id: "release", label: "Доступно обновление", category: .system),
    NoticeType(id: "sync", label: "Ошибка синхронизации", category: .system),
    NoticeType(id: "resumed", label: "Синхронизация восстановлена", category: .system),
    NoticeType(id: "file-ok", label: "Файл загружен", category: .system),
    NoticeType(id: "file-error", label: "Ошибка загрузки файла", category: .system),
    NoticeType(id: "timer", label: "Таймер задания", category: .system),
]
extension Preferences {
    func allowsDay(_ date: Date, clock: StudyClock) -> Bool {
        guard let weekday = clock.weekday(clock.day(date)) else { return false }
        return (notificationDays ?? Array(1...7)).contains(weekday == 0 ? 7 : weekday)
    }
    func redact(_ category: EventCategory) -> Bool {
        if biometric || hideEventDetails != false { return true }
        switch category {
        case .grades: return hideGradeDetails != false
        case .homework: return hideHomeworkDetails != false
        default: return hidePersonalDetails != false
        }
    }
    func shouldNotify(_ event: AcademicEvent) -> Bool {
        !event.read && !event.archived && allowsNotice(event) &&
        !(event.title == "Приближается срок задания" && allowsNotice("homework", category: .homework))
    }
    func allowsNotice(_ id: String, category: EventCategory) -> Bool {
        (enabledEvents ?? EventCategory.allCases).contains(category) && !(disabledNoticeTypes ?? []).contains(id)
    }
    func allowsNotice(_ event: AcademicEvent) -> Bool {
        guard (enabledEvents ?? EventCategory.allCases).contains(event.category) else { return false }
        let titles = event.title.components(separatedBy: " · ")
        let types = noticeTypes.filter { type in type.category == event.category && titles.contains(type.label) }
        if event.title == "Итоговая оценка изменена" { return allowsNotice("final", category: .grades) }
        return types.isEmpty || types.contains { allowsNotice($0.id, category: $0.category) }
    }
}
struct LessonNotice: Sendable {
    let id: String
    let kind: String
    let at: Date
    let title: String
    let detail: String
}
func lessonNotices(_ lessons: [Lesson], clock: StudyClock, lead: Int) -> [LessonNotice] {
    var notices = [LessonNotice]()
    func add(_ lesson: Lesson, at: Date, kind: String, title: String) {
        notices.append(LessonNotice(id: lesson.id, kind: kind, at: at, title: title, detail: lesson.name))
    }
    let leadSeconds = TimeInterval(max(1, min(60, lead)) * 60)
    let active = lessons.filter { !$0.cancelled }.sorted(by: lessonOrder)
    for lesson in active {
        if let start = lesson.startAt(clock) {
            add(lesson, at: start.addingTimeInterval(-leadSeconds), kind: "start", title: "Скоро начало занятия")
            add(lesson, at: start, kind: "lesson-start", title: "Начало занятия")
        }
        if let end = lesson.endAt(clock) {
            add(lesson, at: end.addingTimeInterval(-leadSeconds), kind: "end", title: "Скоро конец занятия")
            add(lesson, at: end, kind: "lesson-end", title: "Окончание занятия")
        }
    }
    for (_, day) in Dictionary(grouping: active, by: \.date) {
        guard day.allSatisfy({ $0.startAt(clock) != nil && $0.endAt(clock) != nil }) else { continue }
        for (previous, next) in zip(day, day.dropFirst()) {
            guard let end = previous.endAt(clock), let start = next.startAt(clock), end < start else { continue }
            add(previous, at: end, kind: "break-start", title: "Начало перемены")
            add(next, at: start, kind: "break-end", title: "Окончание перемены")
        }
    }
    return notices
}

enum NotificationEngine {
    static func quietEnd(now: Date, clock: StudyClock, start: Int?, end: Int?) -> Date? {
        guard let start, let end, (0...23).contains(start), (0...23).contains(end), start != end else { return nil }
        let day = clock.day(now)
        guard let startTime = clock.at(day, String(format: "%02d:00", start)),
              let endTime = clock.at(day, String(format: "%02d:00", end)) else { return nil }
        if start < end { return now >= startTime && now < endTime ? endTime : nil }
        if now < endTime { return endTime }
        if now >= startTime { return clock.at(clock.shift(day, 1), String(format: "%02d:00", end)) }
        return nil
    }
}

extension EventEngine {
    static func analytics(_ previous: PeriodAnalytics?, _ incoming: PeriodAnalytics, period: ReportingPeriod, at: Int64, recentFrom: String? = nil) -> [AcademicEvent] {
        guard let previous else { return [] }
        var events = [AcademicEvent]()
        if let cutoff = recentFrom, let old = previous.marks, let new = incoming.marks,
           let oldFrom = previous.marksFrom, let oldTo = previous.marksTo, let from = incoming.marksFrom, let to = incoming.marksTo,
           previous.marksComplete == true {
            let baseline = SectionSync(attempted: at, succeeded: max(1,at-1), status: 200, from: oldFrom, to: oldTo, complete: true)
            events += grades(old, new, baseline: baseline, at: at, from: from, to: to, complete: incoming.marksComplete == true)
                .filter { event in event.date.map { String($0.prefix(10)) < cutoff } ?? false }
        }

        if let oldFinal = previous.final, let newFinal = incoming.final {
            let old = Dictionary(oldFinal.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for grade in newFinal where !grade.id.isEmpty && grade.id.allSatisfy(\.isNumber) {
                let prior = old[grade.id]
                if prior?.value != grade.value {
                    events.append(AcademicEvent(id: "final-\(period.id)-\(at)-\(grade.id)", category: .grades, objectId: grade.id,
                                                title: prior == nil ? "Итоговая оценка" : "Итоговая оценка изменена",
                                                detail: grade.subject + " · " + (prior.map { $0.value + " → " } ?? "") + grade.value,
                                                detected: at, date: grade.date, before: prior?.value, after: grade.value))
                }
            }
        }
        if let old = previous.marks, let next = incoming.marks,
           (Set(old.map(\.id)).isSubset(of: Set(next.map(\.id))) ||
            (previous.marksComplete == true && incoming.marksComplete == true && previous.marksFrom == incoming.marksFrom && previous.marksTo == incoming.marksTo)),
           let before = average(old), let after = average(next), abs(before - after) >= 0.005 {
            events.append(AcademicEvent(id: "average-\(period.id)-\(at)", category: .grades, objectId: period.id,
                                        title: after > before ? "Средний балл вырос" : "Средний балл снизился",
                                        detail: period.name + " · расчёт по кэшу",
                                        detected: at, before: String(format:"%.2f", before), after: String(format:"%.2f", after)))
        }
        if let old = previous.ranks, let ranks = incoming.ranks {
            let values = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for rank in ranks {
                guard let past = values[rank.id], past.position != rank.position else { continue }
                events.append(AcademicEvent(id: "rank-\(period.id)-\(at)-\(rank.id)", category: .grades, objectId: rank.id,
                                            title: "Изменилось место в группе", detail: rank.subject,
                                            detected: at, before: "\(past.position) из \(past.participants)", after: "\(rank.position) из \(rank.participants)"))
            }
        }
        if let oldRecords = previous.attendanceRecords, let next = incoming.attendanceRecords {
            let old = Dictionary(oldRecords.map { ($0.lessonId,$0) }, uniquingKeysWith: { a,_ in a })
            for record in next {
                let prior = old[record.lessonId]
                guard prior?.status != record.status else { continue }
                let title: String
                if prior != nil { title = "Изменена отметка посещаемости" }
                else if record.status.lowercased() == "absent" { title = "Зафиксирован пропуск" }
                else if record.status.lowercased() == "late" { title = "Зафиксировано опоздание" }
                else { title = "Новая отметка посещаемости" }
                events.append(AcademicEvent(id: "attendance-\(period.id)-\(at)-\(record.lessonId)", category: .attendance,
                                            objectId: record.lessonId, title: title, detail: (record.subject ?? "Занятие") + " · " + record.status,
                                            detected: at, date: record.created ?? record.date, before: prior?.status, after: record.status))
            }
        }
        return events
    }
}
extension PeriodAnalytics {
    func merging(_ incoming: PeriodAnalytics) -> PeriodAnalytics {
        let comparable = incoming.marksComplete == true && marksComplete == true && marksFrom != nil && marksTo != nil &&
            marksFrom == incoming.marksFrom && marksTo == incoming.marksTo
        let old = (marks ?? []).filter { mark in
            guard comparable, let start = marksFrom, let finish = marksTo else { return true }
            let day = String(mark.date.prefix(10))
            return mark.id.isEmpty || !mark.id.allSatisfy(\.isNumber) || day < start || day > finish
        }
        let merged = incoming.marks.map { mergeGrades(old, $0) } ?? marks
        return PeriodAnalytics(marks: merged,
                        final: incoming.final.map { mergeGrades(final ?? [], $0) } ?? final, attendance: incoming.attendance ?? attendance, ranks: incoming.ranks ?? ranks,
                        officialAverages: incoming.officialAverages ?? officialAverages, subjects: incoming.subjects ?? subjects,
                        attendanceRecords: incoming.attendanceRecords.map { incoming in
                            var keys = Set<String>()
                            return (incoming + (attendanceRecords ?? [])).filter { keys.insert($0.lessonId).inserted }
                        } ?? attendanceRecords,
                        marksFrom: incoming.marks != nil ? incoming.marksFrom : marksFrom,
                        marksTo: incoming.marks != nil ? incoming.marksTo : marksTo,
                        marksComplete: incoming.marks != nil ? incoming.marksComplete : marksComplete)
    }
}

func nextSummary(now: Date, clock: StudyClock, hour: Int, weekly: Bool) -> Date? {
    let today = clock.day(now)
    for offset in 0...7 {
        let day = clock.shift(today, offset)
        if weekly && clock.weekday(day) != 0 { continue }
        if let date = clock.at(day, String(format: "%02d:00", min(23,max(0,hour)))), date > now { return date }
    }
    return nil
}

extension EventEngine {
    static func system(_ previous: Snapshot, _ incoming: Snapshot, at: Int64) -> [AcademicEvent] {
        let old = SyncSection.allCases.map { previous.section($0) }
        let updated = SyncSection.allCases.map { incoming.section($0) }
        if !old.contains(where: { $0.status == 401 }), updated.contains(where: { $0.status == 401 }) {
            return [AcademicEvent(id: "system-auth-\(at)", category: .system, objectId: "auth", title: "Необходим повторный вход",
                                  detail: "API отклонил авторизацию", detected: at)]
        }
        func temporary(_ state: SectionSync) -> Bool { state.status.map { $0 == 0 || $0 == 429 || $0 >= 500 } ?? false }
        if !old.contains(where: temporary) && updated.contains(where: { temporary($0) && $0.succeeded > 0 }) {
            return [AcademicEvent(id: "system-sync-\(at)", category: .system, objectId: "sync", title: "Ошибка синхронизации",
                                  detail: "Сохранённые данные остаются доступны", detected: at)]
        }
        if old.contains(where: temporary) && !updated.contains(where: temporary) {
            return [AcademicEvent(id: "system-resumed-\(at)", category: .system, objectId: "sync", title: "Синхронизация восстановлена",
                                  detail: "Учебные данные обновлены", detected: at)]
        }
        return []
    }
    static func goals(_ before: Snapshot, _ after: Snapshot, at: Int64) -> [AcademicEvent] {
        let old = Dictionary((before.study?.goals ?? []).map { ($0.id,$0) },uniquingKeysWith: { a,_ in a })
        return (after.study?.goals ?? []).compactMap { goal in
            guard goal.target > 0, goal.count >= goal.target, let prior = old[goal.id], prior.count < goal.target else { return nil }
            return AcademicEvent(id: "goal-\(at)-\(goal.id)", category: .grades, objectId: goal.id,
                                 title: "Достигнута учебная цель", detail: goal.title, detected: at)
        }
    }
}

func retainLessonMetadata(_ previous: [Lesson], _ incoming: [Lesson]) -> [Lesson] {
    let old = Dictionary(previous.map { ($0.id,$0) },uniquingKeysWith: { first,_ in first })
    return incoming.map { row in
        guard let prior = old[row.id] else { return row }
        var lesson = row
        if row.date == prior.date && row.number == prior.number {
            if lesson.start.isEmpty { lesson.start = prior.start }
            if lesson.end.isEmpty { lesson.end = prior.end }
        }
        if row.statusKnown == false { lesson.cancelled = prior.cancelled }
        if lesson.name == "Предмет не указан" { lesson.name = prior.name }
        if lesson.room.isEmpty { lesson.room = prior.room }
        if lesson.teacher.isEmpty && (lesson.teacherIds == nil || lesson.teacherIds == prior.teacherIds) { lesson.teacher = prior.teacher }
        lesson.subjectId = lesson.subjectId ?? prior.subjectId
        lesson.teacherIds = lesson.teacherIds ?? prior.teacherIds
        lesson.topic = lesson.topic ?? prior.topic
        return lesson
    }
}


extension EventEngine {
    static func dayBoundaries(_ previous: [Lesson], _ incoming: [Lesson], clock: StudyClock, at: Int64) -> [AcademicEvent] {
        let before = Dictionary(grouping: previous, by: \.date)
        let after = Dictionary(grouping: incoming, by: \.date)
        var result = [AcademicEvent]()
        for date in Set(before.keys).intersection(after.keys).sorted() {
            guard let old = before[date], let new = after[date],
                  Set(old.map(\.id)).isSubset(of: Set(new.map(\.id))) else { continue }
            let oldActive = old.filter { !$0.cancelled }, newActive = new.filter { !$0.cancelled }
            func known(_ rows: [Lesson]) -> Bool {
                !rows.isEmpty && rows.allSatisfy { $0.startAt(clock) != nil && $0.endAt(clock) != nil }
            }
            guard known(oldActive), known(newActive) else { continue }
            let firstOld = oldActive.min { $0.startAt(clock)! < $1.startAt(clock)! }!
            let firstNew = newActive.min { $0.startAt(clock)! < $1.startAt(clock)! }!
            let lastOld = oldActive.max { $0.endAt(clock)! < $1.endAt(clock)! }!
            let lastNew = newActive.max { $0.endAt(clock)! < $1.endAt(clock)! }!
            if firstOld.startAt(clock) != firstNew.startAt(clock) {
                result.append(AcademicEvent(id: "schedule-day-start-\(date)-\(at)", category: .schedule, objectId: firstNew.id,
                    title: "Изменилось начало учебного дня", detail: "\(date) · \(firstOld.start) → \(firstNew.start)", detected: at,
                    date: date, before: firstOld.start, after: firstNew.start))
            }
            if lastOld.endAt(clock) != lastNew.endAt(clock) {
                result.append(AcademicEvent(id: "schedule-day-end-\(date)-\(at)", category: .schedule, objectId: lastNew.id,
                    title: "Изменилось окончание учебного дня", detail: "\(date) · \(lastOld.end) → \(lastNew.end)", detected: at,
                    date: date, before: lastOld.end, after: lastNew.end))
            }
        }
        return result
    }
    static func deadlines(_ snapshot: Snapshot, clock: StudyClock, at: Int64, lead: Int) -> (watch: [String: Int64], events: [AcademicEvent]) {
        var watch = [String: Int64](), events = [AcademicEvent]()
        let margin = Int64(max(1,min(1440,lead))) * 60_000
        let last = snapshot.deadlineChecked ?? 0
        for task in snapshot.tasks where !snapshot.done.contains(task.id) {
            guard clock.at(task.date, "00:00") != nil, let date = clock.at(clock.shift(task.date, 1), "00:00") else { continue }
            let due = epochMs(date)
            watch[task.id] = due
            guard last > 0, last <= at, snapshot.deadlineWatch?[task.id] == due else { continue }
            let title: String, kind: String
            if last < due && due <= at { title = "Срок задания прошёл"; kind = "overdue" }
            else if last < due - margin && due - margin <= at && at < due { title = "Приближается срок задания"; kind = "soon" }
            else { continue }
            events.append(AcademicEvent(id: "deadline-\(kind)-\(task.id)-\(due)", category: .homework, objectId: task.id,
                title: title, detail: task.subject + " · локальная отметка выполнения", detected: at, date: task.date))
        }
        return (watch, events)
    }
}
