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

    func start(_ client: String, store: DnevnikStore) {
        guard !active, !store.busy else { return }
        let nonce = UUID().uuidString
        guard let url = OAuth.authorizationURL(client: client, state: nonce) else {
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
    static let prefix = "eekr-study-"
    static func request() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
    static func permissionDescription() async -> String {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized:
            return settings.alertSetting == .enabled ? "Разрешены" : "Разрешены без баннеров"
        case .provisional: return "Тихая доставка (предварительный доступ)"
        case .ephemeral: return "Временное разрешение"
        case .denied: return "Запрещены в настройках iOS"
        case .notDetermined: return "Разрешение ещё не запрошено"
        @unknown default: return "Не удалось определить разрешение"
        }
    }
    static func clear() {
        revision += 1
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
    }
    static func plan(_ snapshot: Snapshot, _ prefs: Preferences, clock: StudyClock) async {
        revision += 1
        let current = revision
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let old = pending.filter { $0.identifier.hasPrefix(prefix) }.map(\.identifier)
        let eventById = Dictionary((snapshot.events ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let obsoleteEvents = pending.filter { item in
            guard item.identifier.hasPrefix("event-") else { return false }
            if !prefs.notifications || prefs.quiet { return true }
            guard let event = (item.content.userInfo["eventId"] as? String).flatMap({ eventById[$0] }) else { return false }
            return event.archived || event.read || !prefs.allowsNotice(event)
        }.map(\.identifier)
        guard current == revision else { return }
        center.removePendingNotificationRequests(withIdentifiers: obsoleteEvents)
        guard prefs.notifications else {
            center.removePendingNotificationRequests(withIdentifiers: old)
            return
        }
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
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
    @discardableResult static func test() async -> String {
        guard await request() else { return "iOS не разрешила уведомления. Открой системные настройки." }
        let content = UNMutableNotificationContent()
        content.title = "eekrDnevnik"
        content.body = "Проверка уведомлений"
        content.sound = .default
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "eekr-test", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
            return "Тестовое уведомление запланировано через секунду."
        } catch {
            return "iOS не приняла тестовое уведомление: " + error.localizedDescription
        }
    }
    static func events(_ events: [AcademicEvent], _ prefs: Preferences, clock: StudyClock) async {
        guard prefs.notifications, !prefs.quiet, prefs.allowsDay(Date(), clock: clock) else { return }
        let current = revision
        var items = events.filter { prefs.allowsNotice($0) && !($0.title == "Приближается срок задания" && prefs.allowsNotice("homework", category: .homework)) }
        let grades = items.filter { $0.category == .grades }
        if prefs.groupGradeNotifications == true && grades.count > 1 {
            items.removeAll { $0.category == .grades }
            items.append(AcademicEvent(id: "digest-" + grades[0].id, category: .grades, objectId: "",
                                       title: "Изменения оценок", detail: "Записей: \(grades.count)", detected: grades[0].detected))
        }
        let quietEnd = NotificationEngine.quietEnd(now: Date(), clock: clock, start: prefs.quietStart, end: prefs.quietEnd)
        if let quietEnd, !prefs.allowsDay(quietEnd, clock: clock) { return }
        for event in items {
            guard current == revision else { return }
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = prefs.redact(event.category) ? "Открой eekrDnevnik для подробностей" : event.detail
            content.sound = prefs.noticeSound == false ? nil : .default
            content.threadIdentifier = event.category.rawValue
            content.userInfo = ["eventId": event.id]
            let trigger = quietEnd.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false) }
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "event-" + event.id, content: content, trigger: trigger))
        }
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
