import AuthenticationServices
import BackgroundTasks
import EventKit
import LocalAuthentication
import SwiftUI
import UIKit
import UserNotifications

@MainActor final class LoginBrowser: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var message = ""
    @Published private(set) var active = false
    private var session: ASWebAuthenticationSession?
    private var state: String?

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
        self.state = nil
        session = nil
        active = false
        guard let url, let token = OAuth.token(url.absoluteString, expectedState: state) else {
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
    static func clear() {
        revision += 1
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
    }
    static func plan(_ snapshot: Snapshot, _ prefs: Preferences) async {
        revision += 1
        let current = revision
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }.map(\.identifier)
        guard current == revision else { return }
        center.removePendingNotificationRequests(withIdentifiers: old)
        guard prefs.notifications else { return }
        let now = Date()
        let clock = prefs.clock
        let today = clock.day(now)
        var events = [(String, String, Date, String)]()
        for lesson in snapshot.lessons where !lesson.cancelled && (today...clock.shift(today, 3)).contains(lesson.date) {
            let delay = TimeInterval(prefs.leadMinutes * 60)
            if let start = lesson.startAt(clock)?.addingTimeInterval(-delay) {
                events.append(("start-\(lesson.id)", "Скоро начало занятия", start, lesson.name))
            }
            if let end = lesson.endAt(clock)?.addingTimeInterval(-delay) {
                events.append(("end-\(lesson.id)", "Скоро конец занятия", end, lesson.name))
            }
        }
        for task in snapshot.tasks where !snapshot.done.contains(task.id) {
            if let deadline = clock.at(task.date, "18:00") { events.append(("homework-\(task.id)", "Срок задания", deadline, task.subject)) }
        }
        if let study = snapshot.study {
            for reminder in study.reminders {
                if let at = reminder.deadline { events.append(("personal-\(reminder.id)", "Учебное напоминание", at, reminder.title)) }
            }
            if let end = study.timerEnd { events.append(("timer", "Таймер задания", end, "Время вышло")) }
        }
        for event in events.filter({ $0.2 > now }).sorted(by: { $0.2 < $1.2 }).prefix(55) {
            guard current == revision else { return }
            let content = UNMutableNotificationContent()
            content.title = event.1
            content.body = event.3
            content.sound = prefs.quiet ? nil : .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, event.2.timeIntervalSinceNow), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: prefix + event.0, content: content, trigger: trigger))
        }
    }
    static func changes(_ schedule: Int, _ grades: Int, _ homework: Int, _ prefs: Preferences) async {
        guard prefs.notifications else { return }
        let items = [("changes", "Изменилось расписание", schedule), ("grades", "Новые оценки", grades), ("tasks", "Новые задания", homework)]
        for item in items where item.2 > 0 {
            let content = UNMutableNotificationContent()
            content.title = item.1
            content.body = "Записей: \(item.2)"
            content.sound = prefs.quiet ? nil : .default
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: item.0, content: content, trigger: nil))
        }
    }
}

enum BackgroundSync {
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.eekrob.eekrdnevnik") + ".refresh" }
    static func plan() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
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
