import SwiftUI
import BackgroundTasks
import UserNotifications

struct DiagnosticsDetails: View {
    @ObservedObject var store: DnevnikStore
    @State private var permission = "unknown"
    @State private var pending: Bool?
    @State private var message = ""
    var body: some View {
        Group {
        EekrCaption(ProcessInfo.processInfo.operatingSystemVersionString)
        EekrCaption(store.account == nil ? "Авторизация · нет аккаунта" : "Авторизация · подключено")
        EekrCaption("Файлы · " + ByteCountFormatter.string(fromByteCount: store.fileBytes, countStyle: .file))
        EekrCaption("Уведомления · " + permission)
        EekrCaption("Фоновая задача · " + (pending.map { $0 ? "запланирована" : "нет запроса" } ?? "проверяется"))
        if #available(iOS 26.0, *) { EekrCaption("Графика · поддерживается нативный Liquid Glass") }
        else { EekrCaption("Графика · eekr Glass") }
        #if EEKR_LIVE_ACTIVITIES
        EekrCaption("Live Activities: " + (LiveController.enabled ? "доступны" : "отключены в iOS"))
        #else
        EekrCaption("Lite · без расширений; App Intents в основном приложении")
        #endif
        Button("Проверить API") { Task { await store.refresh(force: true) } }.buttonStyle(EekrButtonStyle()).disabled(store.account == nil || store.busy)
        Button("Проверить хранилище") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("eekr-check-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                try Data("check".utf8).write(to: url, options: [.atomic, .completeFileProtection])
                message = (try Data(contentsOf: url)) == Data("check".utf8) ? "Хранилище доступно" : "Ошибка проверки"
            } catch { message = "Ошибка хранилища" }
        }.buttonStyle(EekrButtonStyle())
        Button("Очистить устаревшие временные файлы") {
            let folder = FileManager.default.temporaryDirectory
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let old = files.filter { url in
                url.lastPathComponent.hasPrefix("eekr-") && ((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) > 86_400 } ?? false)
            }
            var removed = 0
            for url in old { if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 } }
            message = "Удалено временных файлов: \(removed)"
        }.buttonStyle(EekrButtonStyle())
        ShareLink(item: store.exportDiagnostics(permission: permission, pending: pending)) { Label("Экспорт подробной диагностики", systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle())
        if !message.isEmpty { EekrCaption(message) }
        }.task {
            let status = await UNUserNotificationCenter.current().notificationSettings()
            permission = String(describing: status.authorizationStatus)
            BGTaskScheduler.shared.getPendingTaskRequests { requests in
                let found = requests.contains { $0.identifier == BackgroundSync.identifier }
                Task { @MainActor in pending = found }
            }
        }
    }
}
