import Foundation
import SwiftUI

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
    @Published var focusedEvent: String?
    private var database: Storage?
    private let api = DnevnikClient()
    private var generation = UUID()
    private var flushingNotices: UUID?
    private let defaults = UserDefaults.standard
    private var schoolZoneAttempts = [String: Int64]()
    var clock: StudyClock {
        let offset = account.flatMap { selected in selected.schools.first { $0.id == selected.schoolId }?.offsetSeconds }
        return StudyClock(zone: TimeZone(identifier: prefs.zone) ?? offset.flatMap(TimeZone.init(secondsFromGMT:)) ?? .current)
    }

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
                if let preview = defaults.string(forKey: "preview.route"), ["schedule","grades","journal"].contains(preview) { route = preview == "journal" ? "grades" : preview }
                if let theme = defaults.string(forKey: "preview.theme"), EekrPalette.names.contains(theme) { prefs.theme = theme }
            }
            #endif
        } catch { status = "Локальное хранилище недоступно" }
        downloads.eventScope = { [weak self] owner in
            guard let self else { return nil }
            return self.account?.id == owner ? self.account?.cacheKey : self.manual && owner == "manual" ? "manual" : nil
        }
        downloads.onResult = { [weak self] scope, name, succeeded in
            guard let self, let scope, scope == (self.account?.cacheKey ?? self.mode), !self.demo else { return }
            let now = epochMs()
            let event = AcademicEvent(id: "file-" + UUID().uuidString, category: .system, objectId: "files",
                title: succeeded ? "Файл загружен" : "Ошибка загрузки файла", detail: name, detected: now)
            self.edit(additionalEvents: [event]) { _ in }
        }
    }

    func choose(_ id: String) {
        generation = UUID()
        busy = false
        offline = false
        diagnostics = []
        status = ""
        focusedEvent = nil
        StudyNotifications.clear()
        #if EEKR_LIVE_ACTIVITIES
        Task { await LiveController.stop() }
        #endif
        setMode(id)
        BackgroundSync.plan()
        Task { await replanNotifications() }
    }

    #if EEKR_LIVE_ACTIVITIES
    func updateLiveActivity() async {
        if !linked || prefs.biometric { await LiveController.stop() }
        else { await LiveController.update(data, clock) }
    }
    #endif
    func replanNotifications() async {
        #if EEKR_LIVE_ACTIVITIES
        await updateLiveActivity()
        #endif
        guard linked, !demo else { return }
        await StudyNotifications.plan(data, prefs, clock: clock)
        await flushNotifications()
    }

    func flushNotifications() async {
        guard linked, !demo, let database, flushingNotices != generation,
              let queued = data.queuedNoticeIds, !queued.isEmpty else { return }
        let id = generation
        flushingNotices = id
        defer { if flushingNotices == id { flushingNotices = nil } }
        let pending = data.pendingNotices(prefs: prefs, clock: clock, now: Date())
        let eligible = Set(pending.map(\.id))
        let accepted = await StudyNotifications.events(pending, prefs, clock: clock)
        guard generation == id else { return }
        let finished = queued.subtracting(eligible).union(accepted)
        guard !finished.isEmpty else { return }
        var next = data
        next.queuedNoticeIds = (data.queuedNoticeIds ?? []).subtracting(finished)
        do {
            let key = account?.cacheKey ?? "manual"
            try database.put(next, key: "snapshot-" + key, owner: account?.id ?? key)
            data = next
        } catch { status = "Не удалось сохранить состояние уведомлений" }
    }

    private func setMode(_ id: String) {
        account = accounts.first { $0.id == id }
        mode = account?.id ?? (["demo", "manual"].contains(id) ? id : "none")
        defaults.set(mode, forKey: "active.mode")
        if demo { data = sample(self.clock.day(Date()), self.clock) }
        else if let key = account?.cacheKey ?? (manual ? "manual" : nil) {
            let cached: Snapshot = (try? database?.get("snapshot-" + key)) ?? Snapshot()
            data = account == nil ? cached : cached.withoutDemoData()
        } else { data = Snapshot() }
        if let owner = account?.id ?? (manual ? "manual" : nil) { downloads.restore(owner) }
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
                ["png", "pdf", "csv"].contains(item.pathExtension) {
                try? FileManager.default.removeItem(at: item)
            }
            choose("none")
            Task { await api.clearDiagnostics() }
        } catch { status = "Не удалось удалить аккаунт. Повтори выход." }
    }

    func refresh(_ date: String? = nil, force: Bool = false, horizon: Int = 1, section: SyncSection? = nil, background: Bool = false) async {
        guard !busy, let selected = account, !selected.groupId.isEmpty, let database else { return }
        guard let token = Keychain.token(selected.id) else {
            status = ApiFailure(status: 401, endpoint: "Профиль").localizedDescription
            return
        }
        let startGeneration = generation
        let syncMode = prefs.syncMode ?? .automatic
        if !force && date == nil && (syncMode == .manual || (background && syncMode == .foreground)) { return }
        if !force && syncMode == .wifi {
            guard await NetworkStatus.wifi() else { return }
        }
        guard generation == startGeneration, !busy else { return }
        let now = epochMs()
        let interval = syncMode.pollingInterval(economy: 3_600_000)
        if date == nil && prefs.zone.isEmpty && !selected.schoolId.isEmpty &&
            selected.schools.first(where: { $0.id == selected.schoolId })?.offsetSeconds == nil &&
            (force || now - (schoolZoneAttempts[selected.cacheKey] ?? 0) > 1_800_000) {
            schoolZoneAttempts[selected.cacheKey] = now
            if let offset = try? await api.schoolOffset(selected.schoolId, token),
               generation == startGeneration, !busy {
                var schools = selected.schools
                if let index = schools.firstIndex(where: { $0.id == selected.schoolId }) { schools[index].offsetSeconds = offset }
                else { schools.append(Institution(id: selected.schoolId, name: "Учебное заведение", offsetSeconds: offset)) }
                let next = Account(id: selected.id, person: selected.person, name: selected.name, groups: selected.groups,
                                   schools: schools, schoolId: selected.schoolId, groupId: selected.groupId)
                let changed = accounts.map { $0.id == next.id ? next : $0 }
                if (try? database.put(changed, key: "accounts", owner: "system")) != nil {
                    accounts = changed
                    account = next
                }
            }
        }
        guard generation == startGeneration, !busy else { return }
        let clock = self.clock
        let today = clock.day(Date())
        let first = clock.monday(date ?? today)
        let weeksAhead = date == nil ? max(horizon, (prefs.offlineWeeks ?? 2) - 1) : horizon
        let dates = (0...min(4, max(0, weeksAhead))).map { clock.shift(first, $0 * 7) }.filter {
            (section == nil || section == .schedule || section == .bells) && (force || now - (data.weeks[$0]?.fetched ?? 0) >= syncMode.pollingInterval(economy: 3_600_000))
        }
        let fetchGrades = date == nil && (section == nil || section == .grades) && (force || data.section(.grades).due(now, interval))
        let fetchHomework = date == nil && (section == nil || section == .homework || section == .attachments) && (force || data.section(.homework).due(now, interval))
        let extras = fetchGrades || fetchHomework
        let fetchPeriods = date == nil && section == nil && (force || data.section(.periods).due(now, syncMode.pollingInterval(economy: 21_600_000)))
        let fetchAnalytics = date == nil && section == nil && (force || data.section(.analytics).due(now, syncMode.pollingInterval(economy: 43_200_000)))
        guard !dates.isEmpty || extras || fetchPeriods || fetchAnalytics else { return }
        let id = generation
        busy = true
        status = ""
        offline = false
        defer { if generation == id { busy = false } }
        var updated = data
        var foundHomework: [Homework]?
        var foundGrades: [Grade]?
        var events = [AcademicEvent]()
        var attempted = false
        var loadedPeriods = false
        var loadedPeriodId: String?
        var changes = [Change]()
        var errors = [ApiFailure]()
        var observed = false
        do {
            let stored: BellCache? = try database.get("bells-" + selected.cacheKey)
            var bells = stored.flatMap { now - $0.fetched < 21_600_000 ? $0.data : nil }
            for week in dates {
                do {
                    try Task.checkCancellation()
                    attempted = true
                    let incoming = try await api.schedule(selected, week, clock, token, cachedBells: section == .bells ? nil : bells)
                    guard generation == id else { return }
                    updated.record(.schedule, at: now, status: 200, from: week, to: clock.shift(week, 6))
                    if let bellStatus = incoming.bellStatus {
                        updated.record(.bells, at: now, status: bellStatus)
                        if bellStatus != 200 { errors.append(ApiFailure(status: bellStatus, endpoint: "Звонки")) }
                    }
                    if let lookup = incoming.bells, bells == nil || section == .bells {
                        bells = lookup
                        try database.put(BellCache(fetched: now, data: lookup), key: "bells-" + selected.cacheKey, owner: selected.id)
                    }
                    if week == clock.monday(today) { foundHomework = incoming.homework }
                    var nextWeek = incoming.week
                    if let previous = updated.weeks[week], nextWeek.source == previous.source {
                        nextWeek.rows = retainLessonMetadata(previous.rows, nextWeek.rows)
                        changes += differences(previous.rows, nextWeek.rows, now).filter { $0.after != nil }
                        events += EventEngine.dayBoundaries(previous.rows, nextWeek.rows, clock: clock, at: now)
                    }
                    updated.weeks[week] = nextWeek
                    observed = true
                } catch let failure as ApiFailure {
                    updated.record(.schedule, at: now, status: failure.status)
                    errors.append(failure)
                    if [0, 401, 429].contains(failure.status) { break }
                }
            }
            if extras && !errors.contains(where: { [0, 401, 429].contains($0.status) }) {
                if fetchGrades {
                    attempted = true
                    do {
                        let from = clock.shift(today, -29)
                        let reply = try await api.gradesSnapshot(selected, from, today, updated.lessons, token)
                        foundGrades = reply.grades
                        let baseline = data.section(.grades)
                        events += EventEngine.grades(data.grades, reply.grades, baseline: baseline, at: now, from: from, to: today,
                                                    complete: reply.complete && baseline.complete == true)
                        updated.record(.grades, at: now, status: 200, from: from, to: today, complete: reply.complete)
                        observed = true
                    } catch let failure as ApiFailure {
                        updated.record(.grades, at: now, status: failure.status)
                        errors.append(failure)
                    }
                }
                if fetchHomework && !errors.contains(where: { [0, 401, 429].contains($0.status) }) {
                    attempted = true
                    do {
                        let reply = try await api.homeworkSnapshot(selected, today, clock, token, supplemental: foundHomework)
                        foundHomework = reply.tasks
                        if let tasks = foundHomework {
                            if reply.status == 200 { events += EventEngine.homework(data.homework, tasks, baseline: data.section(.homework), at: now) }
                            updated.record(.homework, at: now, status: reply.status, from: today, to: clock.shift(today, 6))
                            updated.record(.attachments, at: now, status: tasks.contains(where: \.hasUnresolvedFiles) ? 206 : 200)
                            observed = true
                        } else { updated.record(.homework, at: now, status: 404) }
                    } catch let failure as ApiFailure {
                        foundHomework = nil
                        updated.record(.homework, at: now, status: failure.status)
                        errors.append(failure)
                    }
                }
            }
            if fetchPeriods && !errors.contains(where: { [0, 401, 429].contains($0.status) }) {
                attempted = true
                do {
                    let periods = try await api.periods(selected, clock, token)
                    updated.reportingPeriods = periods
                    updated.record(.periods, at: now, status: 200)
                    loadedPeriods = true
                    observed = true
                } catch let failure as ApiFailure {
                    updated.record(.periods, at: now, status: failure.status)
                    errors.append(failure)
                }
            }
            if fetchAnalytics && !errors.contains(where: { [0, 401, 429].contains($0.status) }),
               let period = updated.reportingPeriods?.last(where: { $0.start <= today && today <= $0.end }) {
                attempted = true
                do {
                    let report = try await api.analytics(selected, period, today, updated.lessons, token)
                    guard generation == id else { return }
                    let old = data.analytics?[period.id]
                    let merged = (old ?? PeriodAnalytics()).merging(report)
                    events += EventEngine.analytics(old, report, period: period, at: now, recentFrom: clock.shift(today, -29))
                    var reports = data.analytics ?? [:]
                    reports[period.id] = merged
                    updated.analytics = reports
                    loadedPeriodId = period.id
                    updated.record(.analytics, at: now, status: report.marks != nil && report.final != nil && report.attendance != nil && report.ranks != nil ? 200 : 206)
                    updated.record(.final, at: now, status: report.final != nil ? 200 : 206)
                    updated.record(.attendance, at: now, status: report.attendance != nil ? 200 : 206)
                    observed = true
                } catch let failure as ApiFailure {
                    updated.record(.analytics, at: now, status: failure.status)
                    errors.append(failure)
                }
            }
            try Task.checkCancellation()
            guard generation == id else { return }
            if observed || attempted {
                if let foundGrades {
                    let removed = Set(events.filter { $0.category == .grades && $0.title == "Оценка удалена" }.map(\.objectId))
                    updated.grades = mergeGrades(data.grades.filter { !removed.contains($0.id) }, foundGrades)
                }
                if let foundHomework, fetchHomework, updated.section(.homework).attempted == now && [200, 206].contains(updated.section(.homework).status ?? 0) {
                    updated.homework = mergeHomework(foundHomework, data.homework) ?? data.homework
                }
                events += EventEngine.schedule(changes)
                events += EventEngine.system(data, updated, at: now)
                updated.weeks = Dictionary(uniqueKeysWithValues: updated.weeks.sorted { $0.value.fetched > $1.value.fetched }
                    .prefix(45).map { ($0.key, $0.value) })
                updated.events = data.events
                updated.queuedNoticeIds = data.queuedNoticeIds
                updated.enqueueNotices(events, previouslyKnown: Set((data.events ?? []).map(\.id)), prefs: prefs, clock: clock, now: Date())
                updated.appendEvents(events, at: now, retention: prefs.historyDays ?? 90)
                updated.study = data.study
                if let loadedPeriodId, let report = updated.analytics?[loadedPeriodId] {
                    var all = data.analytics ?? [:]
                    all[loadedPeriodId] = report
                    updated.analytics = all
                } else { updated.analytics = data.analytics }
                if !loadedPeriods { updated.reportingPeriods = data.reportingPeriods }
                updated.directory = data.directory
                updated.scheduleAppearance = data.scheduleAppearance
                updated.notes = data.notes
                updated.done = data.done
                updated.localTasks = data.localTasks
                updated.changes = Array((Array(changes.reversed()) + data.changes).prefix(200))
                if observed { updated.lastSync = now }
                try database.put(updated, key: "snapshot-" + selected.cacheKey, owner: selected.id)
                data = updated
                await replanNotifications()
                guard generation == id else { return }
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

    func refreshSection(_ section: SyncSection) async throws {
        let accountGeneration = generation
        if [.schedule, .bells, .grades, .homework, .attachments].contains(section) {
            await refresh(force: true, section: section)
            return
        }
        do {
            if section == .periods { try await loadPeriods(); return }
            if data.reportingPeriods?.isEmpty != false { try await loadPeriods() }
            let today = self.clock.day(Date())
            guard let period = data.reportingPeriods?.last(where: { $0.start <= today && today <= $0.end }) ??
                    data.reportingPeriods?.last(where: { $0.start <= today }) else {
                throw ApiFailure(status: 404, endpoint: section.label)
            }
            if section == .final { try await loadJournal(period) }
            else { try await loadAnalytics(period) }
        } catch {
            if generation == accountGeneration, let failure = error as? ApiFailure { edit { $0.record(section, at: epochMs(), status: failure.status) } }
            throw error
        }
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
                let week = self.clock.monday(lesson.date)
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
        let periods = try await api.periods(account, self.clock, token)
        guard generation == id else { throw CancellationError() }
        edit { $0.reportingPeriods = periods; $0.record(.periods, at: epochMs(), status: 200) }
    }

    func loadJournal(_ period: ReportingPeriod) async throws {
        guard let account, !account.person.isEmpty, !account.groupId.isEmpty else {
            throw ApiFailure(status: 404, endpoint: "Журнал оценок")
        }
        guard let token = Keychain.token(account.id) else { throw ApiFailure(status: 401, endpoint: "Журнал оценок") }
        let id = generation
        let report = try await api.journal(account, period, self.clock.day(Date()), data.lessons, token)
        try Task.checkCancellation()
        guard generation == id else { throw CancellationError() }
        let eventRows = EventEngine.analytics(data.analytics?[period.id], report, period: period, at: epochMs(), recentFrom: clock.shift(clock.day(Date()), -29))
        edit(additionalEvents: eventRows) {
            var cached = $0.analytics ?? [:]
            cached[period.id] = (cached[period.id] ?? PeriodAnalytics()).merging(report)
            $0.analytics = cached
            $0.record(.final, at: epochMs(), status: report.final != nil ? 200 : 206)
            $0.record(.attendance, at: epochMs(), status: report.attendance != nil ? 200 : 206)
        }
    }

    func loadAnalytics(_ period: ReportingPeriod) async throws {
        guard let account, !account.person.isEmpty, !account.groupId.isEmpty,
              let token = Keychain.token(account.id) else { return }
        let id = generation
        let result = try await api.analytics(account, period, self.clock.day(Date()), data.lessons, token)
        guard generation == id else { throw CancellationError() }
        let eventRows = EventEngine.analytics(data.analytics?[period.id], result, period: period, at: epochMs(), recentFrom: clock.shift(clock.day(Date()), -29))
        edit(additionalEvents: eventRows) {
            var cached = $0.analytics ?? [:]
            cached[period.id] = (cached[period.id] ?? PeriodAnalytics()).merging(result)
            $0.record(.analytics, at: epochMs(), status: result.marks != nil && result.final != nil && result.attendance != nil && result.ranks != nil ? 200 : 206)
            $0.record(.final, at: epochMs(), status: result.final != nil ? 200 : 206)
            $0.record(.attendance, at: epochMs(), status: result.attendance != nil ? 200 : 206)
            $0.analytics = cached
        }
    }

    func checkDeadlines() {
        guard linked, !demo else { return }
        let now = epochMs()
        let checked = EventEngine.deadlines(data, clock: clock, at: now, lead: prefs.homeworkLead ?? 60)
        guard !checked.events.isEmpty || checked.watch != (data.deadlineWatch ?? [:]) || now - (data.deadlineChecked ?? 0) >= 300_000 else { return }
        edit(additionalEvents: checked.events) { snapshot in
            snapshot.deadlineChecked = now
            snapshot.deadlineWatch = checked.watch
        }
    }
    func checkReleaseIfNeeded() async {
        guard linked, !demo else { return }
        let revision = generation
        let last = defaults.double(forKey: "release.lastCheck")
        if Date().timeIntervalSince1970 - last < 43_200 {
            if let tag = defaults.string(forKey: "release.latestTag"), RepoRelease.isNewer(tag) { recordRelease(tag) }
            return
        }
        defaults.set(Date().timeIntervalSince1970, forKey: "release.lastCheck")
        guard let response = try? await RepoRelease.latest(), response.0 == 200, let release = response.1 else { return }
        defaults.set(release.tagName, forKey: "release.latestTag")
        guard generation == revision else { return }
        if release.isNewer { recordRelease(release.tagName) }
    }
    func recordRelease(_ tag: String) {
        guard linked, !demo, data.lastKnownReleaseTag != tag else { return }
        let now = epochMs()
        let event = AcademicEvent(id: "release-" + tag, category: .system, objectId: "release", title: "Доступно обновление", detail: tag, detected: now)
        edit(additionalEvents: [event]) { $0.lastKnownReleaseTag = tag }
    }
    func edit(additionalEvents: [AcademicEvent] = [], _ change: (inout Snapshot) -> Void) {
        guard linked else { return }
        var next = data
        change(&next)
        let now = epochMs()
        let newEvents = demo ? [] : EventEngine.goals(data, next, at: now) + additionalEvents
        if !newEvents.isEmpty {
            next.enqueueNotices(newEvents, previouslyKnown: Set((data.events ?? []).map(\.id)), prefs: prefs, clock: clock, now: Date())
            next.appendEvents(newEvents, at: now, retention: prefs.historyDays ?? 90)
        }
        do {
            if !demo {
                let key = account?.cacheKey ?? "manual"
                try database?.put(next, key: "snapshot-" + key, owner: account?.id ?? key)
            }
            data = next
            let revision = generation
            Task {
                guard generation == revision else { return }
                await replanNotifications()
            }
        } catch { status = "Не удалось сохранить изменение" }
    }

    func configure(_ change: (inout Preferences) -> Void) {
        var next = prefs
        change(&next)
        do {
            try database?.put(next, key: "preferences", owner: "system")
            prefs = next
            let revision = generation
            Task { if generation == revision { await replanNotifications() } }
        } catch { status = "Не удалось сохранить настройки" }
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
            prefs.dashboard = prefs.dashboard.filter { dashboardBlockLabels[$0] != nil && seen.insert($0).inserted }
        }
        return true
    }

    func exportSettings() -> String {
        var value = prefs
        value.biometric = false
        return (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    var fileBytes: Int64 {
        let owner = account?.id ?? mode
        return StudyFiles.list(owner).reduce(Int64(0)) { total, url in total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    func exportDiagnostics(permission: String = "unknown", pending: Bool? = nil) -> String {
        let sync = SyncSection.allCases.map { section -> [String: Any] in
            let info = data.section(section)
            return ["section": section.rawValue, "status": info.status ?? -1, "attempted": info.attempted, "succeeded": info.succeeded]
        }
        let glass: String
        if #available(iOS 26.0, *) { glass = "native" } else { glass = "eekr Glass" }
        let report: [String: Any] = [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.2",
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "os": ProcessInfo.processInfo.operatingSystemVersionString, "authorized": account != nil,
            "cacheBytes": cacheSize, "fileBytes": fileBytes, "sync": sync, "syncMode": (prefs.syncMode ?? .automatic).rawValue,
            "notificationPermission": permission, "backgroundPending": pending.map { $0 as Any } ?? NSNull(),
            "glass": glass, "widgetExtension": false, "liveActivities": false, "appIntentsBuiltIn": true,
            "api": diagnostics.map { ["operation": $0.method, "status": $0.status, "durationMs": $0.durationMs] }
        ]
        return (try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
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
