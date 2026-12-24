import AuthenticationServices
import BackgroundTasks
import EventKit
import LocalAuthentication
import Network
import SwiftUI
import UIKit
import UserNotifications

@MainActor final class LoginBrowser: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var message = ""
    @Published private(set) var active = false
    private var session: ASWebAuthenticationSession?
    private var state: String?
    private var started: Date?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow ?? scenes.first?.keyWindow ?? ASPresentationAnchor()
    }

    func start(_ client: String, access: OAuth.Access, store: DnevnikStore) {
        guard !active, !store.busy else { return }
        let nonce = UUID().uuidString
        guard let url = OAuth.authorizationURL(client: client, state: nonce, access: access) else {
            message = "Проверь Client ID"
            return
        }
        message = ""
        state = nonce
        started = Date()
        let auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "eekrdnevnik") { [weak self] callback, _ in
            Task { @MainActor in
                guard let self, self.state == nonce else { return }
                self.finish(callback, store: store)
            }
        }
        auth.presentationContextProvider = self
        session = auth
        active = auth.start()
        if !active {
            state = nil
            session = nil
            message = "Не удалось открыть вход. Попробуй ручной вход."
        }
    }

    func finish(_ url: URL?, store: DnevnikStore) {
        guard let state else { return }
        let age = started.map { Date().timeIntervalSince($0) } ?? -1
        started = nil
        self.state = nil
        session = nil
        active = false
        guard age >= 0, age <= 900, let url, let token = OAuth.token(url.absoluteString, expectedState: state) else {
            message = "Вход прерван или Дневник.ру не вернул токен. Попробуй ещё раз или используй ручной вход."
            return
        }
        Task { await submit(token, store: store) }
    }

    func submit(_ token: String, store: DnevnikStore) async {
        message = ""
        if await store.connect(token) { store.route = "home" }
    }

}

@MainActor enum StudyNotifications {
    private static var revision = 0
    private static var clearing: Task<Void, Never>?
    static let prefix = "eekr-study-"
    private static let testKey = "eekr.notifications.latestTest"
    private static var requestError: String?
    private static var scheduleError: String?
    private static var latestTest: NoticeTestRecord? {
        get {
            guard let data = UserDefaults.standard.data(forKey: testKey) else { return nil }
            return try? JSONDecoder().decode(NoticeTestRecord.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: testKey)
            } else { UserDefaults.standard.removeObject(forKey: testKey) }
        }
    }
    private static func errorCode(_ error: Error) -> String {
        let failure = error as NSError
        return "\(failure.domain) / \(failure.code)"
    }
    private static func allowed(_ settings: UNNotificationSettings) -> Bool {
        [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
    }
    static func request() async -> Bool {
        NotificationPresenter.install()
        let center = UNUserNotificationCenter.current()
        requestError = nil
        do {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined || settings.authorizationStatus == .provisional {
                _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
            return allowed(await center.notificationSettings())
        } catch {
            requestError = errorCode(error)
            return false
        }
    }
    static func permissionDescription() async -> String {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized:
            return settings.alertSetting == .enabled && settings.alertStyle != .none ? "Разрешены" : "Разрешены без баннеров"
        case .provisional: return "Тихая доставка (предварительный доступ)"
        case .ephemeral: return "Временное разрешение"
        case .denied: return "Запрещены в настройках iOS"
        case .notDetermined: return "Разрешение ещё не запрошено"
        @unknown default: return "Не удалось определить разрешение"
        }
    }
    static func diagnostics() async -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let pending = await center.pendingNotificationRequests().filter { owned($0.identifier) }.count
        let delivered = await center.deliveredNotifications().filter { owned($0.request.identifier) }.count
        func label(_ value: UNNotificationSetting) -> String {
            switch value {
            case .enabled: "вкл."
            case .disabled: "выкл."
            default: "недоступно"
            }
        }
        let style: String
        switch settings.alertStyle {
        case .none: style = "нет"
        case .banner: style = "баннер"
        case .alert: style = "предупреждение"
        @unknown default: style = "неизвестно"
        }
        var lines = [
            "Баннеры: " + label(settings.alertSetting) + " (" + style + ")" + " · экран блокировки: " + label(settings.lockScreenSetting),
            "Центр уведомлений: " + label(settings.notificationCenterSetting) + " · звук: " + label(settings.soundSetting),
            "Сводка iOS: " + label(settings.scheduledDeliverySetting),
            "В очереди iOS: \(pending) · в центре: \(delivered)",
            "Обработчик приложения: " + (center.delegate === NotificationPresenter.shared ? "подключён" : "не подключён")
        ]
        if let requestError { lines.append("Ошибка разрешения: " + requestError) }
        if let scheduleError { lines.append("Ошибка планирования: " + scheduleError) }
        return lines.joined(separator: "\n")
    }
    private static func owned(_ id: String) -> Bool {
        id.hasPrefix(prefix) || id.hasPrefix("eekr-event-") || id.hasPrefix("event-") || id.hasPrefix("eekr-test")
    }
    private static func academic(_ request: UNNotificationRequest) -> Bool {
        request.identifier.hasPrefix(prefix) || request.identifier.hasPrefix("eekr-event-") ||
        (request.identifier.hasPrefix("event-") && request.content.userInfo["eventId"] is String)
    }
    static func recordObservation(_ id: String) {
        guard var record = latestTest, record.id == id else { return }
        record.received = true
        latestTest = record
    }
    static func clear() {
        revision += 1
        let previous = clearing
        clearing = Task {
            await previous?.value
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            center.removePendingNotificationRequests(withIdentifiers: pending.filter { academic($0) }.map(\.identifier))
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter { academic($0.request) }.map { $0.request.identifier })
        }
    }
    static func plan(_ snapshot: Snapshot, _ prefs: Preferences, clock: StudyClock) async {
        revision += 1
        let current = revision
        await clearing?.value
        guard current == revision else { return }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let old = pending.filter { $0.identifier.hasPrefix(prefix) }.map(\.identifier)
        let eventById = Dictionary((snapshot.events ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let obsoleteEvents = pending.filter { item in
            guard academic(item), !item.identifier.hasPrefix(prefix) else { return false }
            if !prefs.notifications || prefs.quiet { return true }
            let ids = (item.content.userInfo["eventIds"] as? [String]) ?? (item.content.userInfo["eventId"] as? String).map { [$0] } ?? []
            guard !ids.isEmpty else { return false }
            return ids.allSatisfy { id in eventById[id].map { !prefs.shouldNotify($0) } ?? true }
        }.map(\.identifier)
        guard current == revision else { return }
        center.removePendingNotificationRequests(withIdentifiers: obsoleteEvents)
        guard prefs.notifications else {
            center.removePendingNotificationRequests(withIdentifiers: old)
            return
        }
        guard allowed(await center.notificationSettings()), current == revision else { return }
        scheduleError = nil
        let now = Date()
        let today = clock.day(now)
        var events = [(String, String, Date, String)]()
        let schedule = snapshot.lessons.filter { (clock.shift(today, -1)...clock.shift(today, 3)).contains($0.date) }
        for notice in lessonNotices(schedule, clock: clock, lead: prefs.leadMinutes) where prefs.allowsNotice(notice.kind, category: .schedule) {
            events.append(("\(notice.kind)-\(notice.id)", notice.title, notice.at, notice.detail))
        }
        for task in snapshot.tasks where prefs.allowsNotice("homework", category: .homework) && !snapshot.done.contains(task.id) {
            if let deadline = clock.at(task.date, "23:59") {
                events.append(("homework-\(task.id)", "Напоминание о задании", deadline.addingTimeInterval(-Double(max(1,min(1440,prefs.homeworkLead ?? 60)) * 60)), task.subject))
            }
        }
        if let study = snapshot.study {
            for reminder in study.reminders where prefs.allowsNotice("personal", category: .homework) {
                if let at = reminder.deadline { events.append(("personal-\(reminder.id)", "Учебное напоминание", at, reminder.title)) }
            }
            if prefs.allowsNotice("timer", category: .system), let end = study.timerEnd { events.append(("timer", "Таймер задания", end, "Время вышло")) }
        }
        for weekly in [false, true] where (weekly ? prefs.weeklySummary == true : prefs.dailySummary == true) {
            if let at = nextSummary(now: now, clock: clock, hour: prefs.summaryHour ?? 18, weekly: weekly) {
                let count = (snapshot.events ?? []).filter { !$0.read && !$0.archived && $0.detected >= epochMs(now) - (weekly ? 604_800_000 : 86_400_000) }.count
                if count > 0 { events.append((weekly ? "summary-week" : "summary-day", weekly ? "Недельная сводка" : "Учебная сводка", at, "Непрочитанных событий: \(count)")) }
            }
        }
        let upcoming = events.filter { $0.2 > now && prefs.allowsDay($0.2, clock: clock) }
            .sorted { $0.2 < $1.2 }.prefix(40)
        let desired = Set(upcoming.map { prefix + $0.0 })
        center.removePendingNotificationRequests(withIdentifiers: old.filter { !desired.contains($0) })
        let existing = Dictionary(pending.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        for event in upcoming {
            guard current == revision else { return }
            let content = UNMutableNotificationContent()
            content.title = event.1
            let category: EventCategory = event.0.hasPrefix("homework-") || event.0.hasPrefix("personal-") ? .homework : event.0.hasPrefix("summary") || event.0 == "timer" ? .system : .schedule
            content.body = prefs.redact(category) ? "Открой eekrDnevnik для подробностей" : event.3
            content.sound = prefs.noticeSound == false || prefs.quiet || NotificationEngine.quietEnd(now: event.2, clock: clock, start: prefs.quietStart, end: prefs.quietEnd) != nil ? nil : .default
            let id = prefix + event.0
            // Keep an unchanged request queued, including during minute-by-minute polling.
            if let prior = existing[id], let trigger = prior.trigger as? UNCalendarNotificationTrigger,
               let fire = trigger.nextTriggerDate(), abs(fire.timeIntervalSince(event.2)) < 2,
               prior.content.title == content.title, prior.content.body == content.body,
               (prior.content.sound == nil) == (content.sound == nil) { continue }
            guard event.2 > Date() else { continue }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = clock.zone
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: event.2)
            components.timeZone = clock.zone
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            do { try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) }
            catch { scheduleError = errorCode(error) }
        }
    }
    static func test(delay: TimeInterval = 0, requestPermission: Bool = true) async -> String {
        NotificationPresenter.install()
        let center = UNUserNotificationCenter.current()
        let id = "eekr-test-" + UUID().uuidString
        let previous = latestTest?.id
        latestTest = NoticeTestRecord(id: id, due: Date().addingTimeInterval(delay))
        if let previous {
            center.removePendingNotificationRequests(withIdentifiers: [previous])
            center.removeDeliveredNotifications(withIdentifiers: [previous])
        }
        let authorized: Bool
        if requestPermission { authorized = await request() }
        else { authorized = allowed(await center.notificationSettings()) }
        guard var record = latestTest, record.id == id else { return "Тест заменён новым запросом" }
        guard authorized else {
            record.accepted = false
            record.error = requestError ?? "Нет системного разрешения на локальные уведомления"
            latestTest = record
            return "iOS не разрешила уведомления: " + (record.error ?? "неизвестная ошибка")
        }
        // Start the countdown after the system permission dialogue is closed.
        record = NoticeTestRecord(id: id, due: Date().addingTimeInterval(delay))
        latestTest = record
        let content = UNMutableNotificationContent()
        content.title = "eekrDnevnik"
        content.body = "Проверка локальных уведомлений"
        content.sound = .default
        content.interruptionLevel = .active
        let trigger = delay > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false) : nil
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            if var current = latestTest, current.id == id {
                current.accepted = true
                latestTest = current
            }
            return delay > 0 ? "Запрос принят iOS. Сверни приложение и подожди \(Int(delay)) с." : "Запрос принят iOS. Проверяем доставку…"
        } catch {
            if var current = latestTest, current.id == id {
                current.accepted = false
                current.error = errorCode(error)
                latestTest = current
            }
            return "iOS отклонила уведомление: " + errorCode(error)
        }
    }
    static func testReceipt() async -> (NoticeReceipt, String)? {
        guard let record = latestTest else { return nil }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().contains { $0.identifier == record.id }
        let delivered = await center.deliveredNotifications().contains { $0.request.identifier == record.id }
        if delivered { recordObservation(record.id) }
        guard let current = latestTest, current.id == record.id else { return nil }
        let receipt = current.receipt(now: Date(), pending: pending, delivered: delivered)
        let message: String
        switch receipt {
        case .submitting: message = "Запрос отправляется или ожидает подтверждения"
        case .rejected: message = "Запрос отклонён: " + (current.error ?? "неизвестная ошибка")
        case .pending: message = "iOS подтвердила запрос в очереди"
        case .received: message = "Получение подтверждено системой (баннер мог быть скрыт настройками iOS)"
        case .unconfirmed: message = "Запрос принят, но получение не подтверждено. Проверь баннеры, сводку, Фокусирование и способ установки."
        }
        return (receipt, message)
    }
    #if DEBUG && targetEnvironment(simulator)
    static func simulatorSmoke() async {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge, .provisional])
        let result = await test(delay: 8, requestPermission: false)
        let first = await testReceipt()
        try? await Task.sleep(for: .seconds(12))
        let last = await testReceipt()
        let report: [String: String] = [
            "schedule": result, "first": first?.0.rawValue ?? "none", "last": last?.0.rawValue ?? "none",
            "diagnostics": await diagnostics()
        ]
        if let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
           let data = try? JSONEncoder().encode(report) {
            try? data.write(to: folder.appendingPathComponent("notification-smoke.json"), options: .atomic)
        }
    }
    #endif

    // Return only IDs acknowledged by the OS (or already present in its queue/centre).
    // The store retains every failed event for retry, with stable IDs and a bounded age.
    static func events(_ events: [AcademicEvent], _ prefs: Preferences, clock: StudyClock) async -> Set<String> {
        guard !events.isEmpty, prefs.notifications, !prefs.quiet, prefs.allowsDay(Date(), clock: clock) else { return [] }
        let current = revision
        await clearing?.value
        guard current == revision else { return [] }
        let center = UNUserNotificationCenter.current()
        guard allowed(await center.notificationSettings()), current == revision else { return [] }
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        guard current == revision else { return [] }
        var accepted = Set<String>()
        for item in pending + delivered.map(\.request) where academic(item) && !item.identifier.hasPrefix(prefix) {
            if let ids = item.content.userInfo["eventIds"] as? [String] { accepted.formUnion(ids) }
            else if let id = item.content.userInfo["eventId"] as? String { accepted.insert(id) }
        }
        let eligible = events.filter { prefs.shouldNotify($0) }
        var items = eligible.filter { !accepted.contains($0.id) }.map { ($0, [$0.id]) }
        let grades = items.filter { $0.0.category == .grades }
        if prefs.groupGradeNotifications == true && grades.count > 1 {
            items.removeAll { $0.0.category == .grades }
            let ids = grades.flatMap { $0.1 }
            items.append((AcademicEvent(id: "digest-" + grades[0].0.id, category: .grades, objectId: "",
                                       title: "Изменения оценок", detail: "Записей: \(grades.count)", detected: grades[0].0.detected), ids))
        }
        let quietEnd = NotificationEngine.quietEnd(now: Date(), clock: clock, start: prefs.quietStart, end: prefs.quietEnd)
        if let quietEnd, !prefs.allowsDay(quietEnd, clock: clock) { return Set(events.map(\.id)) }
        for (event, ids) in items {
            guard current == revision else { break }
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = prefs.redact(event.category) ? "Открой eekrDnevnik для подробностей" : event.detail
            content.sound = prefs.noticeSound == false ? nil : .default
            content.threadIdentifier = event.category.rawValue
            content.userInfo = ["eventId": ids[0], "eventIds": ids]
            let trigger = quietEnd.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false) }
            do {
                try await center.add(UNNotificationRequest(identifier: "eekr-event-" + event.id, content: content, trigger: trigger))
                accepted.formUnion(ids)
            } catch { scheduleError = errorCode(error) }
        }
        return accepted.intersection(events.map(\.id))
    }

}

enum BackgroundSync {
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.eekrob.eekrdnevnik") + ".refresh" }
    @MainActor static func plan() {
        let mode = DnevnikStore.shared.prefs.syncMode ?? .automatic
        guard mode != .manual && mode != .foreground, DnevnikStore.shared.account != nil else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: (mode == .economy ? 120 : 1) * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
enum DeviceProtection {
    static func available() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }
    static func unlock() async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Открыть учебные данные")) ?? false
    }
}

@MainActor enum CalendarExport {
    static func save(_ lesson: Lesson, _ clock: StudyClock) async throws {
        _ = try await save([lesson], clock)
    }

    static func save(_ lessons: [Lesson], _ clock: StudyClock) async throws -> Int {
        let eligible = lessons.compactMap { lesson -> (Lesson, Date, Date)? in
            guard !lesson.cancelled, let start = lesson.startAt(clock), let end = lesson.endAt(clock), start < end else { return nil }
            return (lesson, start, end)
        }
        guard !eligible.isEmpty else { throw CalendarError.time }
        let store = EKEventStore()
        guard try await store.requestWriteOnlyAccessToEvents(), let calendar = store.defaultCalendarForNewEvents else { throw CalendarError.access }
        var unique = Set<String>()
        for (lesson, start, end) in eligible where unique.insert(lesson.id + "|" + lesson.date).inserted {
            let event = EKEvent(eventStore: store)
            event.title = lesson.name
            event.location = lesson.room
            event.startDate = start
            event.endDate = end
            event.timeZone = clock.zone
            event.calendar = calendar
            try store.save(event, span: .thisEvent, commit: false)
        }
        try store.commit()
        return unique.count
    }
    enum CalendarError: LocalizedError {
        case time, access
        var errorDescription: String? {
            self == .time ? "Время занятия не указано" : "Календарь не разрешил сохранить событие"
        }
    }
}

enum NetworkStatus {
    static func wifi() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
            var completed = false
            monitor.pathUpdateHandler = { path in
                guard !completed else { return }
                completed = true
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied)
            }
            monitor.start(queue: DispatchQueue(label: "eekr.network"))
        }
    }
}
