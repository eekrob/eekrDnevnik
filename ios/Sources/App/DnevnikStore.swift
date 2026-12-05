import Foundation
import SwiftUI
import WidgetKit

private struct BellCache: Codable { let fetched: Int64; let data: Data }

@MainActor final class DnevnikStore: ObservableObject {
    static let shared = DnevnikStore()
    @Published private(set) var accounts = [Account]()
    @Published private(set) var account: Account?
    @Published private(set) var mode = "none"
    @Published private(set) var data = Snapshot()
    @Published private(set) var prefs = Preferences()
    @Published private(set) var busy = false
    @Published private(set) var offline = false
    @Published private(set) var status = ""
    @Published private(set) var diagnostics = [Diagnostic]()
    let downloads = StudyDownloads()
    @Published var route = "home"
    private var database: Storage?
    private let api = DnevnikClient()
    private var generation = UUID()
    private let defaults = UserDefaults.standard

    var linked: Bool { account != nil || mode == "demo" || mode == "manual" }
    var demo: Bool { mode == "demo" }
    var manual: Bool { mode == "manual" }
    var cacheSize: Int { database?.size ?? 0 }

    init() {
        do {
            let db = try Storage()
            database = db
            accounts = try db.get("accounts") ?? []
            prefs = try db.get("preferences") ?? Preferences()
            setMode(defaults.string(forKey: "active.mode") ?? "none")
            #if DEBUG
            if demo {
                if defaults.string(forKey: "preview.route") == "schedule" { route = "schedule" }
                if let theme = defaults.string(forKey: "preview.theme"), EekrPalette.names.contains(theme) { prefs.theme = theme }
            }
            #endif
        } catch { status = "Локальное хранилище недоступно" }
    }

    func choose(_ id: String) {
        generation = UUID()
        busy = false
        offline = false
        diagnostics = []
        status = ""
        WidgetSnapshot.remove()
        StudyNotifications.clear()
        Task { await LiveController.stop() }
        setMode(id)
        publish()
    }

    private func setMode(_ id: String) {
        account = accounts.first { $0.id == id }
        mode = account?.id ?? (["demo", "manual"].contains(id) ? id : "none")
        defaults.set(mode, forKey: "active.mode")
        if demo { data = sample(prefs.clock.day(Date()), prefs.clock) }
        else if let key = account?.cacheKey ?? (manual ? "manual" : nil) {
            let cached: Snapshot = (try? database?.get("snapshot-" + key)) ?? Snapshot()
            data = account == nil ? cached : cached.withoutDemoData()
        } else { data = Snapshot() }
        if account?.groupId.isEmpty == true { status = "Дневник.ру не вернул доступную учебную группу" }
    }

    @discardableResult func connect(_ token: String) async -> Bool {
        guard !busy, let database else { return false }
        busy = true
        status = ""
        let id = generation
        defer { if generation == id { busy = false } }
        do {
            var discovered = try await api.account(token)
            guard generation == id else { return false }
            if let previous = accounts.first(where: { $0.id == discovered.id }),
               let group = discovered.groups.first(where: { $0.id == previous.groupId }) {
                discovered.groupId = group.id
                discovered.schoolId = group.schoolId.isEmpty ? previous.schoolId : group.schoolId
            }
            try Keychain.save(token, id: discovered.id)
            let updated = accounts.filter { $0.id != discovered.id } + [discovered]
            try database.put(updated, key: "accounts", owner: "system")
            accounts = updated
            choose(discovered.id)
            await refresh(force: true)
            return true
        } catch is CancellationError {} catch { await report(error, generation: id) }
        return false
    }

    func select(group id: String, school: String? = nil) {
        guard var account, let database, let group = account.groups.first(where: { $0.id == id }) else { return }
        let fallback = account.schools.first { $0.id == school }?.id ?? (account.schools.count == 1 ? account.schools[0].id : "")
        let selectedSchool = group.schoolId.isEmpty ? fallback : group.schoolId
        guard account.groupId != group.id || account.schoolId != selectedSchool else { return }
        account.groupId = group.id
        account.schoolId = selectedSchool
        do {
            let all = accounts.map { $0.id == account.id ? account : $0 }
            try database.put(all, key: "accounts", owner: "system")
            accounts = all
            choose(account.id)
            Task { await refresh(force: true) }
        } catch { status = "Не удалось сохранить группу" }
    }

    func signOut() {
        guard let account, let database else { return }
        generation = UUID()
        do {
            try Keychain.delete(account.id)
            try database.delete(owner: account.id)
            downloads.clear(account.id)
            try StudyFiles.clear(account.id)
            let remaining = accounts.filter { $0.id != account.id }
            try database.put(remaining, key: "accounts", owner: "system")
            accounts = remaining
            let temporary = FileManager.default.temporaryDirectory
            let exports = try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)
            for item in exports ?? [] where item.lastPathComponent.hasPrefix("eekr-") &&
                ["png", "pdf"].contains(item.pathExtension) {
                try? FileManager.default.removeItem(at: item)
            }
            choose("none")
            Task { await api.clearDiagnostics() }
        } catch { status = "Не удалось удалить аккаунт. Повтори выход." }
    }

    func refresh(_ date: String? = nil, force: Bool = false, horizon: Int = 1) async {
        guard !busy, let selected = account, !selected.groupId.isEmpty, let database else { return }
        guard let token = Keychain.token(selected.id) else {
            status = ApiFailure(status: 401, endpoint: "Профиль").localizedDescription
            return
        }
        let now = epochMs()
        let clock = prefs.clock
        let today = clock.day(Date())
        let first = clock.monday(date ?? today)
        let dates = (0...min(4, max(0, horizon))).map { clock.shift(first, $0 * 7) }.filter {
            force || now - (data.weeks[$0]?.fetched ?? 0) > 600_000
        }
        let extras = date == nil && (force || now - data.optionalSync > 1_200_000)
        guard !dates.isEmpty || extras else { return }
        let id = generation
        busy = true
        status = ""
        offline = false
        defer { if generation == id { busy = false } }
        var updated = data
        var foundHomework: [Homework]?
        var foundGrades: [Grade]?
        var changes = [Change]()
        var errors = [ApiFailure]()
        var observed = false
        do {
            let stored: BellCache? = try database.get("bells-" + selected.cacheKey)
            var bells = stored.flatMap { now - $0.fetched < 21_600_000 ? $0.data : nil }
            for week in dates {
                do {
                    try Task.checkCancellation()
                    let incoming = try await api.schedule(selected, week, clock, token, cachedBells: bells)
                    guard generation == id else { return }
                    if let lookup = incoming.bells, bells == nil {
                        bells = lookup
                        try database.put(BellCache(fetched: now, data: lookup), key: "bells-" + selected.cacheKey, owner: selected.id)
                    }
                    if week == clock.monday(today) { foundHomework = incoming.homework }
                    if let previous = updated.weeks[week], incoming.week.source == previous.source {
                        changes += differences(previous.rows, incoming.week.rows, now)
                    }
                    updated.weeks[week] = incoming.week
                    observed = true
                } catch let failure as ApiFailure {
                    errors.append(failure)
                    if [0, 401, 429].contains(failure.status) { break }
                }
            }
            if extras && !errors.contains(where: { [0, 401, 429].contains($0.status) }) {
                let lessons = updated.lessons
                async let grades = api.grades(selected, today, clock, lessons, token)
                let supplemental = foundHomework
                async let homework = api.homework(selected, today, clock, token, supplemental: supplemental)
                do { foundGrades = try await grades }
                catch let failure as ApiFailure { errors.append(failure) }
                do { foundHomework = try await homework }
                catch let failure as ApiFailure {
                    if ![403, 404].contains(failure.status) || foundHomework == nil { errors.append(failure) }
                }
                if foundGrades != nil || foundHomework != nil {
                    updated.optionalSync = now
                    observed = true
                }
            }
            try Task.checkCancellation()
            guard generation == id else { return }
            if observed {
                let addedGrades = data.optionalSync == 0 ? 0 : foundGrades?.filter { grade in
                    !data.grades.contains { $0.id == grade.id && $0.value == grade.value }
                }.count ?? 0
                let addedTasks = data.optionalSync == 0 ? 0 : foundHomework?.filter { task in
                    !data.homework.contains { $0.id == task.id }
                }.count ?? 0
                if let foundGrades { updated.grades = foundGrades }
                if let foundHomework {
                    var seen = Set<String>()
                    updated.homework = foundHomework.filter { seen.insert($0.id).inserted }
                }
                updated.weeks = Dictionary(uniqueKeysWithValues: updated.weeks.sorted { $0.value.fetched > $1.value.fetched }
                    .prefix(45).map { ($0.key, $0.value) })
                updated.notes = data.notes
                updated.done = data.done
                updated.localTasks = data.localTasks
                updated.changes = Array((Array(changes.reversed()) + data.changes).prefix(200))
                updated.lastSync = now
                try database.put(updated, key: "snapshot-" + selected.cacheKey, owner: selected.id)
                data = updated
                publish()
                await StudyNotifications.plan(updated, prefs)
                await StudyNotifications.changes(changes.count, addedGrades, addedTasks, prefs)
                guard generation == id else { return }
                await LiveController.update(updated, prefs.clock)
            }
            if let failure = errors.first(where: { $0.status == 401 }) ?? errors.first { await report(failure, generation: id) }
            else {
                let report = await api.diagnostics()
                if generation == id { diagnostics = report }
            }
        } catch is CancellationError {} catch { await report(error, generation: id) }
    }

    private func report(_ error: Error, generation id: UUID) async {
        let items = await api.diagnostics()
        guard generation == id else { return }
        diagnostics = items
        status = (error as? ApiFailure)?.localizedDescription ?? "Не удалось сохранить данные"
        offline = (error as? ApiFailure).map { [0, 429].contains($0.status) || $0.status >= 500 } ?? false
    }

    func loadDirectory() async throws {
        guard let account, !account.groupId.isEmpty, let token = Keychain.token(account.id) else { return }
        let id = generation
        let teachers = try await api.teachers(account, token)
        guard generation == id else { throw CancellationError() }
        edit { $0.directory = teachers }
    }

    func loadTopic(_ lesson: Lesson) async throws -> String? {
        guard let account, let token = Keychain.token(account.id) else { return nil }
        let id = generation
        let topic = try await api.topic(lesson, token)
        guard generation == id else { throw CancellationError() }
        if let topic {
            edit { data in
                let week = prefs.clock.monday(lesson.date)
                if let index = data.weeks[week]?.rows.firstIndex(where: { $0.id == lesson.id }) {
                    data.weeks[week]?.rows[index].topic = topic
                }
            }
        }
        return topic
    }

    func reloadAttachment(_ task: String, _ file: Attachment, owner: String) async throws -> Attachment? {
        guard let account, account.id == owner, let token = Keychain.token(owner) else { return nil }
        let id = generation
        let rows = try await api.homeworkByIDs([task], token)
        guard generation == id else { throw CancellationError() }
        let files = rows?.first?.attachments ?? []
        return files.first { file.id != nil ? $0.id == file.id : $0.url == file.url || $0.name == file.name }
    }

    func loadPeriods() async throws {
        guard let account, !account.groupId.isEmpty, let token = Keychain.token(account.id) else { return }
        let id = generation
        let periods = try await api.periods(account, prefs.clock, token)
        guard generation == id else { throw CancellationError() }
        edit { $0.reportingPeriods = periods }
    }

    func loadJournal(_ period: ReportingPeriod) async throws {
        guard let account, !account.person.isEmpty, !account.groupId.isEmpty else {
            throw ApiFailure(status: 404, endpoint: "Журнал оценок")
        }
        guard let token = Keychain.token(account.id) else { throw ApiFailure(status: 401, endpoint: "Журнал оценок") }
        let id = generation
        let report = try await api.journal(account, period, prefs.clock.day(Date()), data.lessons, token)
        try Task.checkCancellation()
        guard generation == id else { throw CancellationError() }
        edit {
            var cached = $0.analytics ?? [:]
            var periodData = cached[period.id] ?? PeriodAnalytics()
            periodData.marks = report.marks
            periodData.final = report.final ?? periodData.final
            cached[period.id] = periodData
            $0.analytics = cached
        }
    }

    func loadAnalytics(_ period: ReportingPeriod) async throws {
        guard let account, !account.person.isEmpty, !account.groupId.isEmpty,
              let token = Keychain.token(account.id) else { return }
        let id = generation
        let result = try await api.analytics(account, period, prefs.clock.day(Date()), data.lessons, token)
        guard generation == id else { throw CancellationError() }
        edit {
            var cached = $0.analytics ?? [:]
            cached[period.id] = result
            $0.analytics = cached
        }
    }

    func edit(_ change: (inout Snapshot) -> Void) {
        guard linked else { return }
        var next = data
        change(&next)
        do {
            if !demo {
                let key = account?.cacheKey ?? "manual"
                try database?.put(next, key: "snapshot-" + key, owner: account?.id ?? key)
            }
            data = next
            publish()
            let settings = prefs
            Task {
                await StudyNotifications.plan(next, settings)
                if !settings.biometric { await LiveController.update(next, settings.clock) }
            }
        } catch { status = "Не удалось сохранить изменение" }
    }

    func configure(_ change: (inout Preferences) -> Void) {
        var next = prefs
        change(&next)
        do {
            try database?.put(next, key: "preferences", owner: "system")
            prefs = next
            publish()
            let snapshot = data
            if next.biometric { Task { await LiveController.stop() } }
            Task { await StudyNotifications.plan(snapshot, next) }
        } catch { status = "Не удалось сохранить настройки" }
    }

    private func publish() {
        do {
            if linked { try WidgetSnapshot(data: data, prefs: prefs, linked: true, demo: demo).save() }
            else { WidgetSnapshot.remove() }
        } catch { WidgetSnapshot.remove() }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func importSettings(_ text: String) -> Bool {
        guard let value = try? JSONDecoder().decode(Preferences.self, from: Data(text.utf8)),
              EekrPalette.names.contains(value.theme),
              (1...60).contains(value.leadMinutes), (0.45...1).contains(value.opacity),
              value.zone.isEmpty || TimeZone(identifier: value.zone) != nil,
              value.accent.isEmpty || (value.accent.count == 6 && UInt32(value.accent, radix: 16) != nil) else { return false }
        configure { prefs in
            let locked = prefs.biometric
            prefs = value
            prefs.biometric = locked
            var seen = Set<String>()
            prefs.dashboard = prefs.dashboard.filter { ["live", "schedule", "changes", "grades", "homework"].contains($0) && seen.insert($0).inserted }
        }
        return true
    }

    func exportSettings() -> String {
        var value = prefs
        value.biometric = false
        return (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    func exportDiagnostics() -> String {
        (try? JSONEncoder().encode(diagnostics)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

func sample(_ date: String, _ clock: StudyClock) -> Snapshot {
    let subjects = ["Математика", "Информатика", "Иностранный язык", "История", "Физика", "География"]
    let rows = (0...6).flatMap { offset -> [Lesson] in
        let day = clock.shift(date, offset)
        if offset > 0 && [0, 6].contains(clock.weekday(day) ?? 0) { return [] }
        return (1...(offset == 0 ? 6 : 3)).map { number in
            let start = 510 + (number - 1) * 95
            let end = start + 80
            return Lesson(id: "demo-\(offset)-\(number)", date: day, number: number, name: subjects[number - 1],
                          start: String(format: "%02d:%02d", start / 60, start % 60),
                          end: String(format: "%02d:%02d", end / 60, end % 60),
                          room: String(210 + number), teacher: number.isMultiple(of: 2) ? "А. А. Соколова" : "Н. В. Морозов",
                          cancelled: offset == 0 && number == 1)
        }
    }
    let weeks = Dictionary(grouping: rows) { clock.monday($0.date) }.mapValues { StudyWeek(source: "demo", rows: $0, fetched: 0) }
    let grades = [Grade(id: "demo-5", subject: subjects[1], value: "5", date: date),
                  Grade(id: "demo-4", subject: subjects[0], value: "4", date: clock.shift(date, -1))]
    let tasks = [Homework(id: "demo-task", subject: subjects[1], text: "Подготовить вывод по лабораторной работе.", date: clock.shift(date, 1))]
    var history = [Change]()
    if let first = rows.first {
        var old = first
        old.cancelled = false
        history.append(Change(date: 0, kinds: ["Отмена"], before: old, after: first))
    }
    return Snapshot(weeks: weeks, grades: grades, homework: tasks, changes: history)
}
