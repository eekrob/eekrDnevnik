import Foundation
import CoreFoundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ApiFailure: Error, LocalizedError {
    let status: Int
    let endpoint: String
    var errorDescription: String? {
        switch status {
        case 0: return "Нет связи с Дневник.ру"
        case 401: return "Токен недействителен или истёк. Подключи аккаунт заново."
        case 403: return "Дневник.ру ограничил доступ к разделу"
        case 404: return "Дневник.ру не нашёл запрошенные данные"
        case 429: return "Лимит запросов Дневник.ру. Попробуй позже."
        case 422: return "Не удалось прочитать ответ Дневник.ру: \(endpoint)"
        default: return "Дневник.ру вернул HTTP \(status)"
        }
    }
}
private func retryAfterSeconds(_ header: String?) -> Int? {
    guard let header else { return nil }
    if let seconds = Int(header.trimmingCharacters(in: .whitespacesAndNewlines)) { return max(0, seconds) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)!
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
    return formatter.date(from: header).map { max(0, Int(ceil($0.timeIntervalSinceNow))) }
}
struct ApiReply: Sendable { let status: Int; let body: Data; var retryAfter: Int? = nil }
private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection newResponse: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
actor DnevnikClient {
    typealias Transport = @Sendable (String, String) async throws -> ApiReply
    private let transport: Transport
    private let delay: @Sendable (UInt64) async throws -> Void
    private var log = [Diagnostic]()
    private var blockedUntil: Date?
    private var workTypeCache = [String: (Int64, [Record])]()

    static let http: Transport = { path, token in
        guard let url = URL(string: "https://api.dnevnik.ru/v2/" + path), url.host == "api.dnevnik.ru" else {
            throw ApiFailure(status: 422, endpoint: "Маршрут")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(token, forHTTPHeaderField: "Access-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ApiFailure(status: 0, endpoint: "HTTPS") }
        return ApiReply(status: response.statusCode, body: data,
                        retryAfter: retryAfterSeconds(response.value(forHTTPHeaderField: "Retry-After")))
    }

    init(transport: @escaping Transport = DnevnikClient.http,
         delay: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        self.transport = transport
        self.delay = delay
    }

    func diagnostics() -> [Diagnostic] { log }
    func clearDiagnostics() { log.removeAll() }

    private func fetch(_ label: String, _ path: String, _ token: String) async throws -> Any {
        if let blockedUntil, blockedUntil > Date() { throw ApiFailure(status: 429, endpoint: label) }
        for attempt in 0...2 {
            try Task.checkCancellation()
            let before = Date()
            let reply: ApiReply
            do { reply = try await transport(path, token) }
            catch is CancellationError { throw CancellationError() }
            catch { reply = ApiReply(status: 0, body: Data()) }
            log.append(Diagnostic(method: label, status: reply.status, durationMs: Int(Date().timeIntervalSince(before) * 1000)))
            if log.count > 60 { log.removeFirst(log.count - 60) }
            if reply.status == 206 { throw ApiFailure(status: 206, endpoint: label) }
            if (200...299).contains(reply.status) {
                guard let body = try? JSONSerialization.jsonObject(with: reply.body, options: [.fragmentsAllowed]) else { throw ApiFailure(status: 422, endpoint: label) }
                return body
            }
            if reply.status == 429 {
                if let seconds = reply.retryAfter, seconds > 8 {
                    blockedUntil = max(blockedUntil ?? .distantPast, Date().addingTimeInterval(Double(seconds)))
                } else if attempt == 2 {
                    blockedUntil = max(blockedUntil ?? .distantPast, Date().addingTimeInterval(Double(max(60, reply.retryAfter ?? 0))))
                }
            }
            let retry = reply.status == 0 || reply.status == 429 || (500...599).contains(reply.status)
            if !retry || attempt == 2 || (reply.retryAfter ?? 0) > 8 { throw ApiFailure(status: reply.status, endpoint: label) }
            try await delay(max(UInt64(min(8, max(0, reply.retryAfter ?? 0))) * 1_000_000_000, 350_000_000 << attempt))
        }
        throw ApiFailure(status: 0, endpoint: label)
    }

    private func optional(_ label: String, _ path: String, _ token: String) async throws -> Any? {
        do { return try await fetch(label, path, token) }
        catch let e as ApiFailure where e.status == 403 || e.status == 404 { return nil }
    }

    private func optionalRows(_ label: String, _ path: String, _ token: String, keys: [String]) async throws -> [Record]? {
        do {
            guard let raw = try await optional(label, path, token) else { return nil }
            return try responseRows(raw, keys)
        } catch let e as ApiFailure where e.status == 422 {
            log.append(Diagnostic(method: label + " · формат", status: 422, durationMs: 0))
            return nil
        }
    }

    private func discoveredRecords(_ label: String, _ path: String, _ token: String, keys: [String],
                                   lookup: String, parameter: String) async throws -> [Record]? {
        let raw: Any
        do { guard let value = try await optional(label, path, token) else { return nil }; raw = value }
        catch let failure as ApiFailure where failure.status == 422 { return nil }
        if let objects = try? responseRows(raw, keys) { return objects }
        guard let ids = identifierList(raw, keys: keys) else { return nil }
        var result = [Record]()
        var unique = Set<String>()
        let values = ids.filter { unique.insert($0).inserted }
        for offset in stride(from: 0, to: values.count, by: 25) {
            let batch = Array(values.dropFirst(offset).prefix(25))
            let query = batch.map { parameter + "=" + $0 }.joined(separator: "&")
            let details = try await optionalRows(label + " · профили", lookup + "?" + query, token, keys: keys) ?? []
            let byId = Dictionary(details.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
            result += batch.map { byId[$0] ?? ["id_str": $0] }
        }
        return result
    }

    func account(_ token: String) async throws -> Account {
        guard let profile = responseRecord(try await fetch("Профиль", "users/me", token), keys: ["user", "profile"]), !profile.identifier.isEmpty else {
            throw ApiFailure(status: 422, endpoint: "Профиль")
        }
        async let schoolsRaw = discoveredRecords("Учебные заведения", "users/me/schools", token, keys: ["schools", "organizations"], lookup: "schools", parameter: "schools")
        async let groupsRaw = discoveredRecords("Учебные группы", "users/me/edu-groups", token, keys: ["eduGroups", "groups"], lookup: "edu-groups", parameter: "eduGroups")
        var groups = try await groupsRaw?.filter { $0.text("type") != "Subgroup" }.map(normalizeGroup) ?? []
        if !groups.contains(where: { !$0.id.isEmpty }),
           let membership = try await optionalRows("Членство в учебных группах", "users/me/school-memberships", token, keys: ["schools", "schoolMemberships", "memberships"]) {
            groups = membership.flatMap { record in
                record.array("eduGroupMemberships").compactMap { item in
                    guard let raw = item["eduGroup"] as? Record else { return nil }
                    let result = normalizeGroup(raw)
                    return StudyGroup(id: result.id, name: result.name, schoolId: result.schoolId.isEmpty ? record.id("schoolId_str", "schoolId", "school") : result.schoolId)
                }
            }
        }
        var schools = try await schoolsRaw?.compactMap { record in
            record.identifier.isEmpty ? nil : Institution(id: record.identifier, name: record.text("fullName", "name"), offsetSeconds: record.schoolOffsetSeconds)
        } ?? []
        var seen = Set<String>()
        groups = groups.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        for group in groups where !group.schoolId.isEmpty && !schools.contains(where: { $0.id == group.schoolId }) {
            schools.append(Institution(id: group.schoolId, name: "Учебное заведение группы \(group.name)"))
        }
        if let first = groups.first, first.schoolId.isEmpty, schools.isEmpty {
            do {
                if let raw = try await optional("Учебное заведение группы", "edu-groups/\(first.id)", token),
                   let details = responseRecord(raw, keys: ["eduGroup", "group"]) {
                    let schoolId = normalizeGroup(details).schoolId
                    if !schoolId.isEmpty {
                        groups[0] = StudyGroup(id: first.id, name: first.name, schoolId: schoolId)
                        schools.append(Institution(id: schoolId, name: "Учебное заведение группы \(first.name)"))
                    }
                }
            } catch let e as ApiFailure where e.status == 422 {
                log.append(Diagnostic(method: "Учебное заведение группы · формат", status: 422, durationMs: 0))
            }
        }
        let first = groups.first
        let name = profile.text("shortName", "firstName", "username", "login")
        return Account(id: profile.identifier, person: profile.id("personId_str", "personId", "person"),
                       name: name.isEmpty ? "Дневник.ру" : name, groups: groups, schools: schools,
                       schoolId: first.flatMap { $0.schoolId.isEmpty ? nil : $0.schoolId } ?? (schools.count == 1 ? schools[0].id : ""),
                       groupId: first?.id ?? "")
    }

    func schoolOffset(_ schoolId: String, _ token: String) async throws -> Int? {
        guard !schoolId.isEmpty else { return nil }
        let raw = try await optional("Часовой пояс учебного заведения", "schools/\(schoolId)", token)
        return raw.flatMap { responseRecord($0, keys: ["school"])?.schoolOffsetSeconds }
    }

    func schedule(_ account: Account, _ date: String, _ clock: StudyClock, _ token: String, cachedBells: Data? = nil) async throws
    -> (week: StudyWeek, homework: [Homework]?, bells: Data?, bellStatus: Int?) {
        let end = clock.shift(date, 6)
        let range = "startDate=\(date)&endDate=\(end)T23:59:59"
        var days: [Record]? = nil
        var personalLessons: [(Record, Record)]? = nil
        if !account.person.isEmpty {
            do {
                if let raw = try await optionalRows("Личное расписание", "persons/\(account.person)/groups/\(account.groupId)/schedules?\(range)", token, keys: ["days"]) {
                    let entries = try raw.flatMap { day in try rows(day, "lessons").map { ($0, day) } }
                    _ = try entries.map { try normalizeLesson($0.0, $0.1, [], clock) }
                    days = raw
                    personalLessons = entries
                }
            } catch let e as ApiFailure where e.status == 422 {
                log.append(Diagnostic(method: "Личное расписание · формат", status: 422, durationMs: 0))
            }
        }
        func groupLessons(_ from: String, _ to: String) async throws -> [(Record, Record)] {
            let source = try await fetch("Расписание группы", "edu-groups/\(account.groupId)/lessons/\(from)/\(to)T23:59:59", token)
            let entries = try rows(source, "lessons").flatMap { item -> [(Record, Record)] in
                if item["lessons"] != nil { return try rows(item, "lessons").map { ($0, item) } }
                return [(item, source as? Record ?? [:])]
            }
            _ = try entries.map { try normalizeLesson($0.0, $0.1, [], clock) }
            return entries
        }
        let lessons: [(Record, Record)]
        if let personalLessons { lessons = personalLessons }
        else {
            do { lessons = try await groupLessons(date, end) }
            catch let failure as ApiFailure where failure.status == 422 {
                var daily = [(Record, Record)]()
                for offset in 0...6 {
                    let day = clock.shift(date, offset)
                    daily += try await groupLessons(day, day)
                }
                lessons = daily
            }
        }
        let basic = try lessons.map { try normalizeLesson($0.0, $0.1, [], clock) }
        var stored = cachedBells
        var bellStatus: Int?
        var bells = cachedBells.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [Record] } ?? []
        if cachedBells == nil && basic.contains(where: { !$0.cancelled && ($0.start.isEmpty || $0.end.isEmpty) }) {
            do {
                let raw = try await fetch("Расписание звонков", "edu-groups/\(account.groupId)/timetables", token)
                let table = try rows(raw, "Items", "items", "timetables")
                bells = table.flatMap { item in
                    item["Items"] != nil ? item.array("Items") : item["items"] != nil ? item.array("items") : [item]
                }
                if bells.isEmpty { bellStatus = 404 }
                else { stored = try JSONSerialization.data(withJSONObject: bells); bellStatus = 200 }
            } catch let failure as ApiFailure { bellStatus = failure.status }
        }
        var seen = Set<String>()
        let normalized = bells.isEmpty ? basic : try lessons.map { try normalizeLesson($0.0, $0.1, bells, clock) }
        let result = normalized.filter { $0.date >= date && $0.date <= end && seen.insert($0.id).inserted }.sorted(by: lessonOrder)
        let home = days.flatMap { list -> [Homework]? in
            guard !list.isEmpty, list.allSatisfy({ $0["homeworks"] is [Record] }) else { return nil }
            return list.flatMap { day in day.array("homeworks").map { normalizeHomework($0, day) } }
        }
        return (StudyWeek(source: days == nil ? "group" : "person", rows: result, fetched: epochMs()), home, stored, bellStatus)
    }

    func grades(_ account: Account, _ date: String, _ clock: StudyClock, _ lessons: [Lesson], _ token: String) async throws -> [Grade] {
        guard !account.person.isEmpty else { throw ApiFailure(status: 404, endpoint: "Оценки") }
        let begin = clock.shift(date, -29)
        return try await grades(account, begin, date, lessons, token)
    }

    private func grades(_ account: Account, _ begin: String, _ date: String, _ lessons: [Lesson], _ token: String) async throws -> [Grade] {
        try await gradesSnapshot(account, begin, date, lessons, token).grades
    }

    func gradesSnapshot(_ account: Account, _ begin: String, _ date: String, _ lessons: [Lesson], _ token: String) async throws -> (grades: [Grade], complete: Bool) {
        guard !account.person.isEmpty else { throw ApiFailure(status: 404, endpoint: "Оценки") }
        let response = try await fetch("Оценки", "persons/\(account.person)/edu-groups/\(account.groupId)/marks/\(begin)/\(date)T23:59:59", token)
        let raw = try rows(response, "marks")
        guard raw.allSatisfy({ mark in
            let person = mark.id("person_str", "person")
            return !mark.text("value","textValue").isEmpty && (person.isEmpty || person == account.person)
        }) else { throw ApiFailure(status: 422, endpoint: "Оценки") }
        var known = Dictionary(lessons.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if raw.contains(where: { known[$0.id("lesson_str","lesson")] == nil }) {
            do {
                if let source = try await optionalRows("Предметы для оценок", "edu-groups/\(account.groupId)/lessons/\(begin)/\(date)T23:59:59", token, keys: ["lessons"]) {
                    for item in source {
                        if let lesson = try? normalizeLesson(item, [:], [], StudyClock(zone: TimeZone(secondsFromGMT: 0)!)) { known[lesson.id] = lesson }
                    }
                }
            } catch let failure as ApiFailure where failure.status != 401 {}
        }
        var types = [String:Record]()
        if !account.schoolId.isEmpty && raw.contains(where: { !$0.id("workType").isEmpty }) {
            let now = epochMs()
            let rows: [Record]
            if let cached = workTypeCache[account.schoolId], now - cached.0 < 21_600_000 { rows = cached.1 }
            else {
                do {
                    rows = try await optionalRows("Типы работ", "work-types/\(account.schoolId)", token, keys: ["workTypes"]) ?? []
                    workTypeCache[account.schoolId] = (now, rows)
                } catch let failure as ApiFailure where failure.status != 401 { rows = [] }
            }
            types = Dictionary(rows.filter { !$0.identifier.isEmpty }.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        }
        var seen = Set<String>()
        let result = raw.compactMap { mark -> Grade? in
            let value = mark.text("value", "textValue")
            let stamp = mark.text("date")
            let lessonId = mark.id("lesson_str", "lesson")
            let key = mark.identifier.isEmpty ? "\(lessonId)-\(stamp)-\(value)" : mark.identifier
            guard seen.insert(key).inserted else { return nil }
            let subject = mark["subject"] as? Record
            let lesson = known[lessonId]
            let type = types[mark.id("workType")]
            func string(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
            let weight = (Double(mark.text("weight")) ?? Double(type?.text("weight") ?? "")).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            return Grade(id: key, subject: string(subject?.text("name")) ?? lesson?.name ?? "Предмет не указан",
                         value: value, date: stamp, weight: weight, included: mark["use_avg_calc"] as? Bool != false,
                         lessonId: string(lessonId), lessonDate: lesson?.date, subjectId: string(subject?.identifier) ?? lesson?.subjectId,
                         teacher: string(lesson?.teacher), workType: string(type?.text("title")), gradingType: string(mark.text("type")),
                         localizedValue: string(mark.text("textValue")), number: Int(mark.text("number")))
        }
        let complete = response is [Record] && raw.count == result.count && raw.allSatisfy {
            !$0.identifier.isEmpty && $0.identifier.allSatisfy(\.isNumber) && (begin...date).contains(String($0.text("date").prefix(10)))
        }
        return (result.sorted { $0.date > $1.date }, complete)
    }

    func teachers(_ account: Account, _ token: String) async throws -> [String] {
        let response = try await fetch("Преподаватели", "edu-groups/\(account.groupId)/teachers", token)
        return try rows(response, "teachers").map { person in
            let full = [person.text("lastName"), person.text("firstName"), person.text("middleName")].filter { !$0.isEmpty }.joined(separator: " ")
            return full.isEmpty ? person.text("shortName") : full
        }.filter { !$0.isEmpty }
    }

    func topic(_ lesson: Lesson, _ token: String) async throws -> String? {
        guard !lesson.id.isEmpty, lesson.id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let raw = try await fetch("Тема занятия", "lessons/\(lesson.id)", token)
        return responseRecord(raw, keys: ["lesson"]).flatMap { item in
            let topic = item.text("topic", "lessonTopic", "title")
            return topic.isEmpty || topic == lesson.name ? nil : topic
        }
    }

    func periods(_ account: Account, _ clock: StudyClock, _ token: String) async throws -> [ReportingPeriod] {
        let reply = try await fetch("Учебные периоды", "edu-groups/\(account.groupId)/reporting-periods", token)
        return try rows(reply, "reportingPeriods").compactMap { item in
            let start = String(item.text("start").prefix(10))
            let end = String(item.text("finish").prefix(10))
            guard !item.identifier.isEmpty, clock.at(start, "12:00") != nil, clock.at(end, "12:00") != nil, start <= end else { return nil }
            let name = item.text("name")
            return ReportingPeriod(id: item.identifier, name: name.isEmpty ? "\(start) — \(end)" : name, start: start, end: end, number: Int(item.text("number")), type: item.text("type").nilIfEmpty)
        }.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
    }

    func journal(_ account: Account, _ period: ReportingPeriod, _ date: String, _ lessons: [Lesson], _ token: String) async throws -> PeriodAnalytics {
        let end = min(date, period.end)
        guard end >= period.start else { return PeriodAnalytics(marks: []) }
        let marks = try await gradesSnapshot(account, period.start, end, lessons, token)
        let official = try await journalOptional { try await self.finalGrades(account, period, token) }
        let attendance = try await journalOptional { try await self.attendance(account, period.start, end, lessons, token) }
        let ranking = try await journalOptional { try await self.ranks(account, period.id, end, token) }
        var subjects = ranking?.subjects
        if subjects == nil { subjects = try await journalOptional { try await self.subjectCatalog(account, token).values.sorted() } }
        return PeriodAnalytics(marks: marks.grades, final: official, attendance: attendance?.counts, ranks: ranking?.ranks,
                               officialAverages: ranking?.averages, subjects: subjects, attendanceRecords: attendance?.records, marksFrom: period.start, marksTo: end, marksComplete: marks.complete)
    }

    func analytics(_ account: Account, _ period: ReportingPeriod, _ date: String, _ lessons: [Lesson], _ token: String) async throws -> PeriodAnalytics {
        let end = min(date, period.end)
        guard end >= period.start else { return PeriodAnalytics() }
        async let marks = limited { try await self.gradesSnapshot(account, period.start, end, lessons, token) }
        async let official = limited { try await self.finalGrades(account, period, token) }
        async let attendance = limited { try await self.attendance(account, period.start, end, lessons, token) }
        async let ranks = limited { try await self.ranks(account, period.id, end, token) }
        let report = try await attendance
        let ranking = try await ranks
        let marksResult = try await marks
        return try await PeriodAnalytics(marks: marksResult?.grades, final: official, attendance: report?.counts, ranks: ranking?.ranks,
                                         officialAverages: ranking?.averages, subjects: ranking?.subjects, attendanceRecords: report?.records,
                                         marksFrom: marksResult == nil ? nil : period.start, marksTo: marksResult == nil ? nil : end, marksComplete: marksResult?.complete)
    }

    private func journalOptional<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T? {
        do { return try await operation() }
        catch let failure as ApiFailure where failure.status != 401 { return nil }
    }

    private func limited<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T? {
        do { return try await operation() }
        catch let failure as ApiFailure where ![401, 429].contains(failure.status) { return nil }
    }

    private func finalGrades(_ account: Account, _ period: ReportingPeriod, _ token: String) async throws -> [Grade] {
        let raw = try await fetch("Итоговые оценки", "persons/\(account.person)/edu-groups/\(account.groupId)/allfinalmarks", token)
        guard let pack = raw as? Record, pack["marks"] is [Record], pack["works"] is [Record] else {
            throw ApiFailure(status: 422, endpoint: "Итоговые оценки")
        }
        let works = Dictionary(pack.array("works").filter { !$0.identifier.isEmpty }.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let subjects = Dictionary(pack.array("subjects").map { ($0.identifier, $0.text("name")) }, uniquingKeysWith: { first, _ in first })
        return pack.array("marks").compactMap { mark in
            let value = mark.text("value", "textValue")
            guard let work = works[mark.id("work_str", "work")], !value.isEmpty else { return nil }
            let day = String(mark.text("date").prefix(10))
            let assigned = work.id("reportingPeriodId_str", "reportingPeriodId", "reportingPeriod", "periodId")
            let belongs: Bool
            if !assigned.isEmpty { belongs = assigned == period.id }
            else if let number = period.number, let type = period.type, let workNumber = Int(work.text("periodNumber")), !work.text("periodType").isEmpty {
                belongs = number == workNumber && type.caseInsensitiveCompare(work.text("periodType")) == .orderedSame
            } else { belongs = day >= period.start && day <= period.end }
            guard belongs else { return nil }
            let subjectId = work.id("subjectId_str", "subjectId", "subject")
            guard !mark.identifier.isEmpty else { return nil }
            return Grade(id: mark.identifier, subject: subjects[subjectId] ?? "Предмет не указан", value: value, date: day,
                         subjectId: subjectId.nilIfEmpty, gradingType: mark.text("type").nilIfEmpty, localizedValue: mark.text("textValue").nilIfEmpty)
        }
    }

    private struct AttendanceReport: Sendable {
        let counts: [String: Int]
        let records: [AttendanceRecord]
    }
    private func attendance(_ account: Account, _ start: String, _ end: String, _ lessons: [Lesson], _ token: String) async throws -> AttendanceReport {
        let raw = try await fetch("Посещаемость", "persons/\(account.person)/lesson-log-entries?startDate=\(start)&endDate=\(end)T23:59:59", token)
        guard let pack = raw as? Record, let entries = pack["logEntries"] as? [Record] else {
            throw ApiFailure(status: 422, endpoint: "Посещаемость")
        }
        let known = Dictionary(lessons.filter { $0.date >= start && $0.date <= end }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let apiLessons = Dictionary(pack.array("lessons").filter { $0.id("group_str", "group") == account.groupId }.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        var records = [AttendanceRecord]()
        var seen = Set<String>()
        for row in entries {
            let id = row.id("lesson_str", "lesson")
            let person = row.id("person_str", "person")
            let status = row.text("status")
            guard (person.isEmpty || person == account.person), !status.isEmpty, !id.isEmpty,
                  known[id] != nil || apiLessons[id] != nil, seen.insert(id).inserted else { continue }
            records.append(AttendanceRecord(lessonId: id, status: status, date: known[id]?.date ?? apiLessons[id]?.text("date").nilIfEmpty,
                created: row.text("createdDate").nilIfEmpty, subject: known[id]?.name ?? (apiLessons[id]?["subject"] as? Record)?.text("name").nilIfEmpty,
                comment: row.text("comment").nilIfEmpty))
        }
        return AttendanceReport(counts: Dictionary(grouping: records, by: \.status).mapValues(\.count), records: records)
    }
    private func subjectCatalog(_ account: Account, _ token: String) async throws -> [String: String] {
        let raw = try await fetch("Предметы группы", "edu-groups/\(account.groupId)/subjects", token)
        return Dictionary(try rows(raw,"subjects").filter { !$0.identifier.isEmpty && !$0.text("name").isEmpty }.map { ($0.identifier, $0.text("name")) }, uniquingKeysWith: { first,_ in first })
    }
    private struct RankReport: Sendable {
        let ranks: [GroupRank]
        let averages: [String: Double]
        let subjects: [String]
    }
    private func ranks(_ account: Account, _ period: String, _ date: String, _ token: String) async throws -> RankReport {
        let raw = try await fetch("Рейтинг группы", "edu-groups/\(account.groupId)/reporting-periods/\(period)/avg-marks/\(date)", token)
        let people = try rows(raw, "averages")
        let names = try await subjectCatalog(account, token)
        var scores = [String: [String: Double]]()
        for person in people {
            let id = person.id("person_str", "person")
            guard !id.isEmpty else { continue }
            for mark in person.array("per-subject-averages") {
                let subject = mark.id("subject_str", "subject")
                if !subject.isEmpty, let grade = Double(mark.text("avg-mark-value").replacingOccurrences(of: ",", with: ".")), grade.isFinite {
                    scores[subject, default: [:]][id] = grade
                }
            }
        }
        let ranks = scores.compactMap { subject, group -> GroupRank? in
            guard let grade = group[account.person], group.count > 1 else { return nil }
            return GroupRank(id: subject, subject: names[subject] ?? "Предмет не указан",
                             position: group.values.filter { $0 > grade }.count + 1, participants: group.count)
        }.sorted { $0.subject < $1.subject }
        var own = [String:Double]()
        for (subject, group) in scores {
            if let name = names[subject], let score = group[account.person] { own[name] = score }
        }
        return RankReport(ranks: ranks, averages: own, subjects: Array(Set(names.values)).sorted())
    }

    func homework(_ account: Account, _ date: String, _ clock: StudyClock, _ token: String,
                  supplemental: [Homework]? = nil) async throws -> [Homework]? {
        try await homeworkSnapshot(account, date, clock, token, supplemental: supplemental).tasks
    }

    func homeworkSnapshot(_ account: Account, _ date: String, _ clock: StudyClock, _ token: String,
                          supplemental: [Homework]? = nil) async throws -> (tasks: [Homework]?, status: Int) {
        var primary: [Homework]? = nil
        if !account.schoolId.isEmpty {
            let end = clock.shift(date, 6)
            do {
                let response = try await fetch("Домашние задания",
                    "users/me/school/\(account.schoolId)/homeworks?startDate=\(date)&endDate=\(end)T23:59:59", token)
                primary = try parseHomework(response)
            } catch let failure as ApiFailure where supplemental != nil && [403, 404, 422].contains(failure.status) {}
        }
        guard var tasks = mergeHomework(primary, supplemental) else { return (nil, 404) }
        let missing = tasks.filter(\.hasUnresolvedFiles).map(\.id).filter { Int64($0) != nil }
        for offset in stride(from: 0, to: missing.count, by: 25) {
            let ids = missing.dropFirst(offset).prefix(25)
            do {
                guard let extra = try await homeworkByIDs(Array(ids), token) else { break }
                tasks = mergeHomework(tasks, extra) ?? tasks
            } catch let failure as ApiFailure where failure.status != 401 {
                break
            }
        }
        return (tasks, primary == nil ? 206 : 200)
    }

    func homeworkByIDs(_ ids: [String], _ token: String) async throws -> [Homework]? {
        let known = ids.filter { Int64($0) != nil }
        guard !known.isEmpty else { return nil }
        let query = known.map { "homeworkId=\($0)" }.joined(separator: "&")
        guard let response = try await optional("Вложения заданий", "users/me/school/homeworks?\(query)", token) else { return nil }
        return try parseHomework(response).filter { known.contains($0.id) }
    }

    private func parseHomework(_ response: Any) throws -> [Homework] {
        let pack = homeworkPack(response) ?? (response as? Record ?? [:])
        return mergeHomework(try rows(response, "works", "homeworks", "homework").map { normalizeHomework($0, pack) }, nil) ?? []
    }
}

typealias Record = [String: Any]
private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
extension Dictionary where Key == String, Value == Any {
    var identifier: String { id("id_str", "id", "Id") }
    var schoolOffsetSeconds: Int? {
        guard let hours = Double(text("timeZone")), hours.isFinite, (-14...14).contains(hours) else { return nil }
        return Int((hours * 3600).rounded())
    }
    func id(_ values: String...) -> String {
        for key in values {
            if let child = self[key] as? Record, !child.identifier.isEmpty { return child.identifier }
            if let number = self[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { continue }
            let value = text(key)
            if !value.isEmpty && value.allSatisfy({ $0.isASCII && $0.isNumber }) { return value }
        }
        return ""
    }
    func text(_ keys: String...) -> String {
        for key in keys {
            if let value = self[key] as? String, !value.isEmpty { return value }
            if let value = self[key] as? NSNumber { return value.stringValue }
        }
        return ""
    }
    func array(_ key: String) -> [Record] { self[key] as? [Record] ?? [] }
}
func responseRecord(_ raw: Any, keys: [String], depth: Int = 0) -> Record? {
    guard depth < 5, let record = raw as? Record else { return nil }
    if !record.identifier.isEmpty { return record }
    for key in keys + ["data", "result", "response"] {
        if let child = record[key], let found = responseRecord(child, keys: keys, depth: depth + 1) { return found }
    }
    return nil
}
func identifierList(_ raw: Any, keys: [String], depth: Int = 0) -> [String]? {
    if let array = raw as? [Any] {
        let ids = array.compactMap { item -> String? in
            if let number = item as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let text = (item as? String) ?? (item as? NSNumber)?.stringValue ?? ""
            return !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) } ? text : nil
        }
        return ids.count == array.count ? ids : nil
    }
    if depth < 5, let record = raw as? Record {
        for key in keys + ["items","Items","data","result","response"] {
            if let value = record[key], let ids = identifierList(value, keys: keys, depth: depth + 1) { return ids }
        }
    }
    return nil
}
func responseRows(_ raw: Any, _ keys: [String], depth: Int = 0) throws -> [Record] {
    if let array = raw as? [Record] { return array }
    if depth < 5, let record = raw as? Record {
        for key in keys + ["items", "Items", "data", "result", "response"] {
            if let child = record[key], let array = try? responseRows(child, keys, depth: depth + 1) { return array }
        }
    }
    throw ApiFailure(status: 422, endpoint: keys.first ?? "Формат ответа")
}
func rows(_ raw: Any, _ keys: String...) throws -> [Record] { try responseRows(raw, keys) }
private func normalizeGroup(_ record: Record) -> StudyGroup {
    let name = record.text("fullName", "name")
    return StudyGroup(id: record.identifier, name: name.isEmpty ? "Учебная группа" : name,
                 schoolId: record.id("schoolId_str", "schoolID", "schoolId", "school"))
}
private func clocks(_ value: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: "(?<![0-9])([01]?[0-9]|2[0-3]):([0-5][0-9])(?![0-9])") else { return [] }
    let source = value as NSString
    return regex.matches(in: value, range: NSRange(location: 0, length: source.length)).map { match in
        let hour = source.substring(with: match.range(at: 1))
        return (hour.count == 1 ? "0" : "") + hour + ":" + source.substring(with: match.range(at: 2))
    }
}
func normalizeLesson(_ raw: Record, _ day: Record, _ bells: [Record], _ clock: StudyClock) throws -> Lesson {
    let rawDate = raw.text("date", "lessonDate", "startDate")
    let date = String((rawDate.isEmpty ? day.text("date", "day", "lessonDate") : rawDate).prefix(10))
    guard let weekday = clock.weekday(date), !raw.identifier.isEmpty else { throw ApiFailure(status: 422, endpoint: "Расписание") }
    let number = Int(raw.text("number", "lessonNumber", "LessonNumber")) ?? 0
    let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    let matches = Set(bells.filter { bell in
        let whenDays = (bell["DaysOfWeek"] as? [Any] ?? []).map { String(describing: $0).lowercased() }
        return Int(bell.text("LessonNumber")) == number && (whenDays.isEmpty || whenDays.contains(days[weekday]) || whenDays.contains(String(weekday)))
    }.map { (clocks($0.text("Start")).first ?? "") + "|" + (clocks($0.text("Finish")).first ?? "") })
    let fallback = matches.count == 1 ? matches.first?.components(separatedBy: "|") ?? [] : []
    let hours = clocks(raw.text("hours"))
    let lookup = day.array("subjects").first { $0.identifier == raw.id("subjectId_str", "subjectId", "subject_str", "subject") }
    let name = ((raw["subject"] as? Record)?.text("name") ?? lookup?.text("name") ?? raw.text("subjectName", "title"))
    let rawTeachers = (raw["teachers_str"] as? [Any] ?? raw["teachers"] as? [Any] ?? [])
    let teacherIds = rawTeachers.map { ($0 as? Record)?.identifier ?? String(describing: $0) }.sorted()
    let teachers = teacherIds.compactMap { id -> String? in
        guard let teacher = day.array("teachers").first(where: { $0.identifier == id }) else { return nil }
        let name = teacher.text("shortName")
        return name.isEmpty ? [teacher.text("lastName"), teacher.text("firstName"), teacher.text("middleName")]
            .filter { !$0.isEmpty }.joined(separator: " ") : name
    }
    let room = raw.text("place", "room")
    let topic = raw.text("topic", "lessonTopic", "title")
    return Lesson(id: raw.identifier, date: date, number: number, name: name.isEmpty ? "Предмет не указан" : name,
                  start: clocks(raw.text("startTime", "start")).first ?? hours.first ?? fallback.first ?? "",
                  end: clocks(raw.text("endTime", "finishTime", "finish", "end")).first ?? hours.dropFirst().first ?? fallback.dropFirst().first ?? "",
                  room: room.isEmpty ? ((raw["classroom"] as? Record)?.text("name") ?? "") : room,
                  teacher: teachers.isEmpty ? raw.text("teacherName") : teachers.joined(separator: ", "),
                  cancelled: ["cancelled", "canceled"].contains(raw.text("status").lowercased()) ||
                      raw["isCancelled"] as? Bool == true || raw["isCanceled"] as? Bool == true,
                  teacherIds: teacherIds.isEmpty ? nil : teacherIds.joined(separator: ","),
                  topic: topic.isEmpty || topic == name ? nil : topic,
                  subjectId: ((raw["subject"] as? Record)?.identifier).flatMap { $0.isEmpty ? nil : $0 } ?? lookup?.identifier ?? raw.id("subjectId_str","subjectId","subject_str","subject").nilIfEmpty,
                  statusKnown: !raw.text("status").isEmpty || raw["isCancelled"] != nil || raw["isCanceled"] != nil)
}
func normalizeHomework(_ raw: Record, _ pack: Record) -> Homework {
    let lesson = pack.array("lessons").first { $0.identifier == raw.id("lesson_str", "lesson") }
    let subjectId = raw.id("subjectId").isEmpty ? lesson?.id("subjectId", "subject") : raw.id("subjectId")
    let subject = pack.array("subjects").first { $0.identifier == subjectId }?.text("name") ??
        (lesson?["subject"] as? Record)?.text("name") ?? "Домашнее задание"
    let date = String(([raw.text("targetDate"), lesson?.text("date") ?? "", pack.text("date")].first { !$0.isEmpty } ?? "").prefix(10))
    let content = raw.text("text")
    let generated = "\(date)|\(subject)|\(content)".utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    let catalog = Dictionary(pack.array("files").filter { !$0.identifier.isEmpty }.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
    let references = raw["files"] as? [Any] ?? []
    func identifier(_ reference: Any) -> String? {
        let id = (reference as? Record)?.identifier ?? (reference as? String) ?? (reference as? NSNumber)?.stringValue
        return id.flatMap { Int64($0) == nil ? nil : $0 }
    }
    let fileIds = references.compactMap(identifier)
    let files = references.compactMap { reference -> Attachment? in
        let file: Record
        if let record = reference as? Record {
            let known = record.filter { _, value in !(value is NSNull) && (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true }
            file = (catalog[record.identifier] ?? [:]).merging(known) { _, new in new }
        } else {
            guard let id = identifier(reference), let found = catalog[id] else { return nil }
            file = found
        }
        let direct = attachmentURL(file.text("downloadUrl"))
        let page = attachmentURL(file.text("pageUrl"))
        guard let url = direct ?? page else { return nil }
        let name = file.text("name")
        let id = file.identifier
        return Attachment(name: name.isEmpty ? "Вложение" : name, url: url,
                          id: id.isEmpty ? nil : id, browserUrl: page, browserOnly: direct == nil ? true : nil,
                          fileType: homeworkExtension(file.text("type")))
    }
    return Homework(id: raw.identifier.isEmpty ? String(generated, radix: 16) : raw.identifier,
                    subject: subject, text: content.isEmpty ? "Описание отсутствует" : content,
                    date: date, attachments: mergeAttachments(files), priority: raw["isImportant"] as? Bool == true ? 1 : 0,
                    fileIds: fileIds.isEmpty ? nil : fileIds)
}

private func attachmentURL(_ value: String) -> String? {
    let link = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let absolute: String
    if link.hasPrefix("//") { absolute = "https:" + link }
    else if link.hasPrefix("/") { absolute = "https://dnevnik.ru" + link }
    else { absolute = link }
    guard var url = URLComponents(string: absolute), let host = url.host?.lowercased(), !host.isEmpty,
          url.user == nil, url.password == nil, let scheme = url.scheme?.lowercased() else { return nil }
    if scheme == "http" {
        guard host == "dnevnik.ru" || host.hasSuffix(".dnevnik.ru"), url.port == nil || url.port == 80 else { return nil }
        url.port = nil
    } else if scheme != "https" { return nil }
    url.scheme = "https"
    return url.string
}

private func mergeAttachments(_ files: [Attachment]) -> [Attachment] {
    var result = [Attachment]()
    for file in files {
        if let index = result.firstIndex(where: { $0.url == file.url || (file.id != nil && $0.id == file.id) }) {
            let old = result[index]
            var preferred = old.downloadAvailable || !file.downloadAvailable ? old : file
            preferred.id = preferred.id ?? old.id ?? file.id
            preferred.browserUrl = preferred.browserUrl ?? old.browserUrl ?? file.browserUrl
            preferred.fileType = preferred.fileType ?? old.fileType ?? file.fileType
            result[index] = preferred
        } else { result.append(file) }
    }
    return result
}

private func homeworkPack(_ raw: Any, depth: Int = 0) -> Record? {
    guard depth < 5, let record = raw as? Record else { return nil }
    if ["works", "homeworks", "homework"].contains(where: { record[$0] is [Any] }) { return record }
    for key in ["data", "result", "response"] {
        if let child = record[key], let pack = homeworkPack(child, depth: depth + 1) {
            return record.merging(pack) { _, inner in inner }
        }
    }
    return nil
}
func mergeHomework(_ primary: [Homework]?, _ supplemental: [Homework]?) -> [Homework]? {
    guard primary != nil || supplemental != nil else { return nil }
    let combined = (primary ?? []) + (supplemental ?? [])
    let groups = Dictionary(grouping: combined, by: \.id)
    var seen = Set<String>()
    return combined.compactMap { original in
        guard seen.insert(original.id).inserted, let group = groups[original.id] else { return nil }
        var item = original
        item.attachments = mergeAttachments(group.flatMap(\.attachments))
        var seenFiles = Set<String>()
        let ids = group.flatMap { $0.fileIds ?? [] }.filter { seenFiles.insert($0).inserted }
        item.fileIds = ids.isEmpty ? nil : ids
        return item
    }
}
