import Foundation

struct Institution: Codable, Identifiable, Sendable { let id: String; let name: String; var offsetSeconds: Int? = nil }
struct StudyGroup: Codable, Identifiable, Sendable { let id: String; let name: String; let schoolId: String }
struct Account: Codable, Identifiable, Sendable {
    let id: String
    let person: String
    let name: String
    let groups: [StudyGroup]
    let schools: [Institution]
    var schoolId: String
    var groupId: String
    var cacheKey: String { "\(id)-\(groupId)-\(schoolId)" }
}

struct Lesson: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var date: String
    var number: Int
    var name: String
    var start = ""
    var end = ""
    var room = ""
    var teacher = ""
    var cancelled = false
    var teacherIds: String? = nil
    var topic: String? = nil
    var subjectId: String? = nil
    var statusKnown: Bool? = nil
    var details: String {
        let time = [start, end].filter { !$0.isEmpty }.joined(separator: "–")
        return [time, room, teacher].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    func startAt(_ clock: StudyClock) -> Date? { clock.at(date, start) }
    func endAt(_ clock: StudyClock) -> Date? {
        clock.at(!start.isEmpty && !end.isEmpty && end < start ? clock.shift(date, 1) : date, end)
    }
}

struct Grade: Codable, Identifiable, Sendable {
    let id: String
    let subject: String
    let value: String
    let date: String
    var weight: Double? = nil
    var included = true
    var lessonId: String? = nil
    var lessonDate: String? = nil
    var subjectId: String? = nil
    var teacher: String? = nil
    var workType: String? = nil
    var gradingType: String? = nil
    var localizedValue: String? = nil
    var number: Int? = nil
}
struct Attachment: Codable, Sendable {
    let name: String
    let url: String
    var id: String? = nil
    var browserUrl: String? = nil
    var browserOnly: Bool? = nil
    var fileType: String? = nil
    var downloadAvailable: Bool { browserOnly != true }
}
struct Homework: Codable, Identifiable, Sendable {
    let id: String
    let subject: String
    let text: String
    let date: String
    var attachments = [Attachment]()
    var priority = 0
    var fileIds: [String]? = nil
    var hasUnresolvedFiles: Bool {
        (fileIds ?? []).contains { id in !attachments.contains { $0.id == id && $0.downloadAvailable } }
    }
}
struct Change: Codable, Identifiable, Sendable {
    let date: Int64
    let kinds: [String]
    let before: Lesson?
    let after: Lesson?
    var id: String { "\(date)-\(before?.id ?? "")-\(after?.id ?? "")-\(kinds.joined())" }
}
struct StudyWeek: Codable, Sendable {
    let source: String
    var rows: [Lesson]
    let fetched: Int64
}
struct Diagnostic: Codable, Sendable {
    let method: String
    let status: Int
    let durationMs: Int
}
struct ReportingPeriod: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let start: String
    let end: String
    var number: Int? = nil
    var type: String? = nil
}

struct GroupRank: Codable, Identifiable, Sendable {
    let id: String
    let subject: String
    let position: Int
    let participants: Int
}

struct PeriodAnalytics: Codable, Sendable {
    var marks: [Grade]?
    var final: [Grade]?
    var attendance: [String: Int]?
    var ranks: [GroupRank]?
    var officialAverages: [String: Double]?
    var subjects: [String]?
    var attendanceRecords: [AttendanceRecord]?
    var marksFrom: String?
    var marksTo: String?
    var marksComplete: Bool?
}
struct AttendanceRecord: Codable, Sendable, Identifiable {
    let lessonId: String
    let status: String
    var date: String?
    var created: String?
    var subject: String?
    var comment: String?
    var id: String { lessonId }
}

struct ScheduleAppearance: Codable, Sendable {
    var anchor = ""
    var odd = true
    var colors = [String: String]()

    func weekLabel(_ day: String, _ clock: StudyClock) -> String? {
        guard let start = clock.at(clock.monday(anchor), "12:00"), let end = clock.at(clock.monday(day), "12:00") else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = clock.zone
        let weeks = (calendar.dateComponents([.day], from: start, to: end).day ?? 0) / 7
        return (weeks.isMultiple(of: 2) == odd) ? "Нечётная неделя" : "Чётная неделя"
    }
}

struct StudyEntryItem: Codable, Identifiable, Sendable {
    var id = UUID().uuidString
    var title: String
    var detail = ""
    var done = false
    var count = 0
    var target = 0
    var deadline: Date?
}

struct StudyWorkspace: Codable, Sendable {
    var notebook = [StudyEntryItem]()
    var checklists = [String: [StudyEntryItem]]()
    var reminders = [StudyEntryItem]()
    var goals = [StudyEntryItem]()
    var flashcards = [StudyEntryItem]()
    var timerEnd: Date?
    var timerStarted: Date?
    var timerIsBreak: Bool?
    var completedStudySeconds: Int?
}

struct Snapshot: Codable, Sendable {
    var weeks = [String: StudyWeek]()
    var grades = [Grade]()
    var homework = [Homework]()
    var changes = [Change]()
    var notes = [String: String]()
    var done = Set<String>()
    var localTasks = [Homework]()
    var lastSync: Int64 = 0
    var optionalSync: Int64 = 0
    var syncSections: [String: SectionSync]?
    var events: [AcademicEvent]?
    var queuedNoticeIds: Set<String>?
    var deadlineWatch: [String: Int64]?
    var deadlineChecked: Int64?
    var lastKnownReleaseTag: String?
    var reportingPeriods: [ReportingPeriod]?
    var analytics: [String: PeriodAnalytics]?
    var scheduleAppearance: ScheduleAppearance?
    var directory: [String]?
    var study: StudyWorkspace?
    var lessons: [Lesson] { weeks.values.flatMap(\.rows).sorted(by: lessonOrder) }
    var tasks: [Homework] { (homework + localTasks).sorted { $0.date < $1.date } }

    func withoutDemoData() -> Snapshot {
        var clean = self
        clean.weeks = weeks.filter { $0.value.source != "demo" }.mapValues { week in
            var result = week
            result.rows.removeAll { $0.id.hasPrefix("demo-") }
            return result
        }
        clean.grades.removeAll { $0.id.hasPrefix("demo-") }
        clean.homework.removeAll { $0.id.hasPrefix("demo-") }
        clean.changes.removeAll { $0.before?.id.hasPrefix("demo-") == true || $0.after?.id.hasPrefix("demo-") == true }
        clean.notes = notes.filter { !$0.key.hasPrefix("demo-") }
        clean.done = done.filter { !$0.hasPrefix("demo-") }
        if let checks = study?.checklists { clean.study?.checklists = checks.filter { !$0.key.hasPrefix("demo-") } }
        return clean
    }

}
struct Preferences: Codable, Sendable {
    var theme = "System"
    var zone = ""
    var pairs = true
    var notifications = false
    var leadMinutes = 10
    var quiet = false
    var biometric = false
    var accent = ""
    var opacity = 1.0
    var compact = false
    var motion = true
    var haptics = true
    var dashboard = ["live", "schedule", "changes", "grades", "homework", "events"]
    var syncMode: SyncMode?
    var gradeColors: [String: String]?
    var historyDays: Int?
    var enabledEvents: [EventCategory]?
    var hideEventDetails: Bool?
    var carouselLimit: Int?
    var quietStart: Int?
    var quietEnd: Int?
    var groupGradeNotifications: Bool?
    var showFinalInCarousel: Bool?
    var showGradeWeight: Bool?
    var showGradeDate: Bool?
    var offlineWeeks: Int?
    var dailySummary: Bool?
    var weeklySummary: Bool?
    var summaryHour: Int?
    var homeworkLead: Int?
    var disabledNoticeTypes: [String]?
    var dashboardDensity: String?
    var journalMode: String?
    var carouselSize: String?
    var showGradeWork: Bool?
    var showGradeAverage: Bool?
    var showGradeAttendance: Bool?
    var showGradeRank: Bool?
    var carouselDateGroups: Bool?
    var carouselHaptics: Bool?
    var eventPreviewLimit: Int?
    var eventPreviewCategories: [EventCategory]?
    var eventPreviewUnreadOnly: Bool?
    var eventGroupMode: String?
    var eventOldestFirst: Bool?
    var notificationDays: [Int]?
    var hideGradeDetails: Bool?
    var hideHomeworkDetails: Bool?
    var hidePersonalDetails: Bool?
    var noticeSound: Bool?
    var clock: StudyClock { StudyClock(zone: TimeZone(identifier: zone) ?? .current) }
}

func lessonOrder(_ a: Lesson, _ b: Lesson) -> Bool {
    (a.date, a.start.isEmpty ? "99:99" : a.start, a.number, a.id) <
        (b.date, b.start.isEmpty ? "99:99" : b.start, b.number, b.id)
}

func epochMs(_ date: Date = Date()) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

struct StudyClock: Sendable {
    let zone: TimeZone
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = zone
        value.firstWeekday = 2
        return value
    }
    func day(_ date: Date) -> String {
        let fields = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", fields.year ?? 0, fields.month ?? 0, fields.day ?? 0)
    }
    func at(_ day: String, _ time: String) -> Date? {
        let d = day.split(separator: "-").compactMap { Int($0) }
        let t = time.split(separator: ":").compactMap { Int($0) }
        guard d.count == 3, t.count == 2, (0...23).contains(t[0]), (0...59).contains(t[1]) else { return nil }
        let result = calendar.date(from: DateComponents(year: d[0], month: d[1], day: d[2], hour: t[0], minute: t[1]))
        guard let result, self.day(result) == day else { return nil }
        return result
    }
    func shift(_ day: String, _ days: Int) -> String {
        guard let date = at(day, "12:00"), let shifted = calendar.date(byAdding: .day, value: days, to: date) else { return day }
        return self.day(shifted)
    }
    func weekday(_ day: String) -> Int? { at(day, "12:00").map { calendar.component(.weekday, from: $0) - 1 } }
    func monday(_ day: String) -> String { shift(day, -(((weekday(day) ?? 0) + 6) % 7)) }
    func firstMonth(_ day: String) -> String { String(day.prefix(7)) + "-01" }
    func month(_ day: String, _ change: Int) -> String {
        guard let date = at(firstMonth(day), "12:00"),
              let shifted = calendar.date(byAdding: .month, value: change, to: date) else { return day }
        return self.day(shifted)
    }
}

struct DayState {
    let current: Lesson?
    let next: Lesson?
    let nextDay: Lesson?
    let active: [Lesson]
    let cancelled: Int
    let target: Date?
    let progress: Double
    let dayProgress: Double
    let state: String
    let remaining: Int
    let breakMinutes: Int?
}
func dayState(_ rows: [Lesson], _ now: Date, _ clock: StudyClock) -> DayState {
    let date = clock.day(now)
    let today = rows.filter { $0.date == date || ($0.date == clock.shift(date, -1) && ($0.endAt(clock).map { $0 > now } ?? false)) }
    let active = today.filter { !$0.cancelled }.sorted(by: lessonOrder)
    let current = active.first { lesson in
        guard let start = lesson.startAt(clock), let end = lesson.endAt(clock) else { return false }
        return start <= now && now < end
    }
    let next = active.first { $0.startAt(clock).map { $0 > now } ?? false }
    let nextDay = rows.filter { $0.date > date && !$0.cancelled }.min(by: lessonOrder)
    let end = active.compactMap { $0.endAt(clock) }.max()
    let start = active.compactMap { $0.startAt(clock) }.min()
    let previous = active.compactMap { $0.endAt(clock) }.filter { $0 <= now }.max()
    let lastEnd = current?.endAt(clock) ?? previous
    let pause = lastEnd.flatMap { last in next?.startAt(clock).map { max(0, Int($0.timeIntervalSince(last) / 60)) } }
    let state: String
    if current != nil { state = "Идёт занятие" }
    else if next != nil && previous != nil { state = "Перемена" }
    else if next != nil { state = "До начала занятий" }
    else if today.isEmpty { state = "На сегодня занятий нет" }
    else if active.isEmpty { state = "Все занятия отменены" }
    else if active.contains(where: { $0.start.isEmpty || $0.end.isEmpty }) { state = "Уточни время занятий" }
    else { state = "Учебный день закончился" }
    func fraction(_ start: Date?, _ end: Date?) -> Double {
        guard let start, let end, end > start else { return 0 }
        return min(1, max(0, now.timeIntervalSince(start) / end.timeIntervalSince(start)))
    }
    return DayState(current: current, next: next, nextDay: nextDay, active: active,
                    cancelled: today.count - active.count, target: current?.endAt(clock) ?? next?.startAt(clock),
                    progress: fraction(current?.startAt(clock), current?.endAt(clock)),
                    dayProgress: fraction(start, end), state: state,
                    remaining: active.filter { $0.endAt(clock).map { $0 > now } ?? true }.count, breakMinutes: pause)
}
func differences(_ before: [Lesson], _ after: [Lesson], _ date: Int64) -> [Change] {
    let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let current = Set(after.map(\.id))
    let changes = after.compactMap { lesson -> Change? in
        guard let previous = old[lesson.id] else { return Change(date: date, kinds: ["Добавлено"], before: nil, after: lesson) }
        var kinds = [String]()
        if previous.cancelled != lesson.cancelled { kinds.append(lesson.cancelled ? "Отмена" : "Восстановление") }
        if previous.number != lesson.number || previous.date != lesson.date { kinds.append("Перенос") }
        if previous.start != lesson.start || previous.end != lesson.end { kinds.append("Время") }
        if previous.name != lesson.name { kinds.append("Замена предмета") }
        if previous.room != lesson.room { kinds.append("Кабинет") }
        if previous.teacher != lesson.teacher || previous.teacherIds != lesson.teacherIds { kinds.append("Преподаватель") }
        if let topic = lesson.topic, let oldTopic = previous.topic, topic != oldTopic { kinds.append("Тема") }
        return kinds.isEmpty ? nil : Change(date: date, kinds: kinds, before: previous, after: lesson)
    }
    return changes + before.filter { !current.contains($0.id) }.map { Change(date: date, kinds: ["Убрано из расписания"], before: $0, after: nil) }
}
func average(_ grades: [Grade]) -> Double? {
    let numbers = grades.compactMap { mark -> (Double, Double)? in
        guard mark.included, mark.gradingType == nil || mark.gradingType?.lowercased() == "mark5", let value = Int(mark.value), (1...5).contains(value) else { return nil }
        let weight = mark.weight.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? 1
        return (Double(value), weight)
    }
    guard let scale = numbers.map({ $0.1 }).max() else { return nil }
    return numbers.reduce(0) { $0 + $1.0 * ($1.1 / scale) } /
        numbers.reduce(0) { $0 + $1.1 / scale }
}
struct JournalRow: Identifiable {
    let subject: String
    let marks: [Grade]
    let finalMarks: [Grade]
    var id: String { subject }
}

func journalRows(_ marks: [Grade], _ final: [Grade] = [], subjects: [String] = []) -> [JournalRow] {
    let bySubject = Dictionary(grouping: marks, by: \.subject)
    let finalBySubject = Dictionary(grouping: final, by: \.subject)
    return Set(bySubject.keys).union(finalBySubject.keys).union(subjects).sorted().map {
        JournalRow(subject: $0, marks: (bySubject[$0] ?? []).sorted { $0.date < $1.date },
                   finalMarks: (finalBySubject[$0] ?? []).sorted { $0.date < $1.date })
    }
}

enum OAuth {
    static let clientID = "b8006d75-70a9-4291-885c-13d8511bb2ae"
    static let callback = "eekrdnevnik://oauth/callback"

    enum Access: String, CaseIterable {
        case provider = "По умолчанию"
        case profile = "Только профиль"
        case study = "Профиль и учёба"

        var scope: String? {
            switch self {
            case .provider: return nil
            case .profile: return "CommonInfo"
            case .study: return "CommonInfo,EducationalInfo"
            }
        }
    }

    static func authorizationURL(client: String = clientID, state: String? = nil, access: Access = .provider) -> URL? {
        let client = client.trimmingCharacters(in: .whitespacesAndNewlines)
        guard client.range(of: "^[A-Za-z0-9._-]{6,128}$", options: .regularExpression) != nil else { return nil }
        var url = URLComponents(string: "https://login.dnevnik.ru/oauth2")
        var items = [URLQueryItem(name: "response_type", value: "token"), URLQueryItem(name: "client_id", value: client)]
        if let scope = access.scope { items.append(URLQueryItem(name: "scope", value: scope)) }
        if let state { items += [URLQueryItem(name: "redirect_uri", value: callback), URLQueryItem(name: "state", value: state)] }
        url?.queryItems = items
        return url?.url
    }

    static func token(_ input: String, expectedState: String? = nil) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if value.contains("://") {
            guard let url = URLComponents(string: value) else { return nil }
            if expectedState != nil {
                guard url.scheme == "eekrdnevnik", url.host == "oauth", url.path == "/callback", url.user == nil, url.password == nil, url.port == nil else { return nil }
            }
            var items = url.queryItems ?? []
            if let fragment = url.percentEncodedFragment, let extra = URLComponents(string: "https://example.invalid/?" + fragment)?.queryItems {
                items += extra
            }
            func entries(_ key: String) -> [String] { items.filter { $0.name == key }.compactMap(\.value) }
            guard entries("error").isEmpty, entries("access_token").count == 1,
                  expectedState == nil || entries("state") == expectedState.map({ [$0] }) else { return nil }
            candidate = entries("access_token")[0]
        } else {
            guard expectedState == nil else { return nil }
            candidate = value
        }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: ":/&?#"))
        return (8...4096).contains(candidate.count) && candidate.rangeOfCharacter(from: forbidden) == nil ? candidate : nil
    }
}
