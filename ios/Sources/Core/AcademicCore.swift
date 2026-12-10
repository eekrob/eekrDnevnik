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
    mutating func record(_ section: SyncSection, at now: Int64, status: Int, from: String? = nil, to: String? = nil) {
        var info = self.section(section)
        info.attempted = now
        info.status = status
        if status == 200 { info.succeeded = now; info.from = from; info.to = to }
        var sections = syncSections ?? [:]
        sections[section.rawValue] = info
        syncSections = sections
    }
    mutating func appendEvents(_ incoming: [AcademicEvent], at: Int64, retention: Int) {
        var seen = Set<String>()
        let threshold = at - Int64(max(1, min(365, retention))) * 86_400_000
        events = (incoming + (events ?? [])).filter { ($0.pinned || $0.detected >= threshold) && seen.insert($0.id).inserted }
            .sorted { ($0.detected, $0.id) > ($1.detected, $1.id) }
    }
}
func mergeGrades(_ previous: [Grade], _ incoming: [Grade]) -> [Grade] {
    var seen = Set<String>()
    return (incoming + previous).filter { seen.insert($0.id).inserted }.sorted { $0.date > $1.date }
}
let defaultGradeColors = ["5":"4CAF70", "4":"9ACC78", "3":"F6AE52", "2":"F06464", "1":"B55375", "other":"8197AC"]
func gradeColorHex(_ value: String, custom: [String:String] = [:]) -> String {
    let key = defaultGradeColors[value] == nil ? "other" : value
    return custom[key].flatMap { $0.count == 6 && UInt32($0, radix: 16) != nil ? $0 : nil } ?? defaultGradeColors[key]!
}

func journalCSV(_ rows: [JournalRow]) -> String {
    func quote(_ text: String) -> String {
        let dangerous = text.first.map { "=+-@\t\r".contains($0) } ?? false
        let cleaned = dangerous ? "'" + text : text
        return "\"" + cleaned.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    let table = rows.map { [$0.subject, $0.marks.map(\.value).joined(separator: " "),
                            average($0.marks).map { String(format: "%.2f", $0) } ?? "",
                            $0.finalMarks.map(\.value).joined(separator: " ")] }
    return "\u{FEFF}" + ([["Предмет", "Оценки", "Средний (расчётный)", "Итог"]] + table)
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
    static func analytics(_ previous: PeriodAnalytics?, _ incoming: PeriodAnalytics, period: ReportingPeriod, at: Int64) -> [AcademicEvent] {
        guard let previous else { return [] }
        var events = [AcademicEvent]()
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
           Set(old.map(\.id)).isSubset(of: Set(next.map(\.id))),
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
        if let old = previous.attendance, let next = incoming.attendance, old != next, old.values.reduce(0,+) <= next.values.reduce(0,+) {
            events.append(AcademicEvent(id: "attendance-\(period.id)-\(at)", category: .attendance, objectId: period.id,
                                        title: "Изменилась статистика посещаемости", detail: period.name, detected: at,
                                        before: old.keys.sorted().map { "\($0): \(old[$0] ?? 0)" }.joined(separator: ", "),
                                        after: next.keys.sorted().map { "\($0): \(next[$0] ?? 0)" }.joined(separator: ", ")))
        }
        return events
    }
}
extension PeriodAnalytics {
    func merging(_ incoming: PeriodAnalytics) -> PeriodAnalytics {
        PeriodAnalytics(marks: incoming.marks.map { mergeGrades(marks ?? [], $0) } ?? marks,
                        final: incoming.final.map { mergeGrades(final ?? [], $0) } ?? final, attendance: incoming.attendance ?? attendance, ranks: incoming.ranks ?? ranks)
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
