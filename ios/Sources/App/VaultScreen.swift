import SwiftUI
import UniformTypeIdentifiers

struct VaultScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var password = ""
    @State private var encrypted = ""
    @State private var share: URL?
    @State private var importing = false
    @State private var busy = false
    @State private var message = ""
    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrCard {
                    Text("eekr Vault").font(EekrType.brand(20))
                    EekrCaption("Резервная копия конспектов, целей, карточек, напоминаний и локальных заданий. Без токенов, файлов, профиля и удалённого журнала.")
                    EekrCaption("Импорт объединяет данные выбранного аккаунта: существующие записи не перезаписываются.")
                    EekrField(label: "Пароль копии (от 12 байт)", value: $password, secure: true)
                    EekrCaption("AES-GCM · отдельный пароль; восстановить забытый пароль невозможно.")
                    Button("Создать зашифрованную копию") { create() }.buttonStyle(EekrButtonStyle(emphasized: true)).disabled(!valid || busy || store.demo)
                    if let share { ShareLink(item: share) { Label("Сохранить копию", systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle()) }
                    Button("Выбрать файл копии") { importing = true }.buttonStyle(EekrButtonStyle()).disabled(busy)
                    if !encrypted.isEmpty { EekrCaption("Файл выбран") }
                    Button("Импортировать в текущий аккаунт") { restore() }.buttonStyle(EekrButtonStyle()).disabled(!valid || busy || encrypted.isEmpty || store.demo)
                    if busy { ProgressView() }
                    if !message.isEmpty { EekrCaption(message, tone: palette.warning) }
                }
            }
            .navigationTitle("Резервное копирование")
            .toolbar { Button("Готово") { dismiss() } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard let count = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, count <= 32 * 1024 * 1024 else { throw StudyBackup.Failure.invalid }
                    encrypted = try String(contentsOf: url, encoding: .utf8)
                    message = ""
                } catch { message = "Не удалось прочитать копию" }
            }
        }
        .onDisappear { password = ""; encrypted = ""; if let share { try? FileManager.default.removeItem(at: share) } }
    }
    private var valid: Bool { (12...1024).contains(password.utf8.count) }
    private func create() {
        let payload = PortableStudy(store.data)
        let secret = password
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                let data = try await Task.detached { try StudyBackup.seal(payload, password: secret) }.value
                if let share { try? FileManager.default.removeItem(at: share) }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("eekr-backup-\(UUID().uuidString).json")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                share = url
                message = "Копия готова"
            } catch { message = "Не удалось создать копию" }
        }
    }
    private func restore() {
        let owner = store.account?.cacheKey ?? store.mode
        let bytes = Data(encrypted.utf8)
        let secret = password
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                let value = try await Task.detached { try StudyBackup.open(bytes, password: secret) }.value
                guard owner == (store.account?.cacheKey ?? store.mode) else { message = "Аккаунт изменился"; return }
                store.edit { value.merge(into: &$0) }
                message = "Локальные данные объединены"
                password = ""
                encrypted = ""
            } catch { message = "Неверный пароль или повреждённая копия" }
        }
    }
}
