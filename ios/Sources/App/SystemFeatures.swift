import AuthenticationServices
import BackgroundTasks
import EventKit
import LocalAuthentication
import SwiftUI
import UIKit
import UserNotifications

@MainActor final class LoginBrowser: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow ?? scenes.first?.keyWindow ?? ASPresentationAnchor()
    }
    func start(_ client: String, completion: @escaping @MainActor (String?) -> Void) -> Bool {
        let trimmed = client.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "^[A-Za-z0-9._-]{6,128}$", options: .regularExpression) != nil else { return false }
        session?.cancel()
        let state = UUID().uuidString
        var url = URLComponents(string: "https://login.dnevnik.ru/oauth2")
        url?.queryItems = [
            URLQueryItem(name: "response_type", value: "token"), URLQueryItem(name: "client_id", value: trimmed),
            URLQueryItem(name: "scope", value: "CommonInfo,EducationalInfo"),
            URLQueryItem(name: "redirect_uri", value: "eekrdnevnik://oauth/callback"), URLQueryItem(name: "state", value: state)
        ]
        guard let target = url?.url else { return false }
        let auth = ASWebAuthenticationSession(url: target, callbackURLScheme: "eekrdnevnik") { callback, _ in
            let token = callback.flatMap { OAuth.token($0.absoluteString, expectedState: state) }
            Task { @MainActor in completion(token) }
        }
        auth.presentationContextProvider = self
        auth.prefersEphemeralWebBrowserSession = true
        session = auth
        return auth.start()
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
