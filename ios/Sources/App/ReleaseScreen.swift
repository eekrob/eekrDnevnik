import SwiftUI

struct RepoRelease: Decodable {
    let tagName: String
    let publishedAt: String?
    let body: String?
    let assets: [Asset]
    let prerelease: Bool?

    struct Asset: Decodable, Identifiable {
        let id: Int
        let name: String
        let browserDownloadUrl: URL
    }

    var isNewer: Bool { Self.isNewer(tagName) }
    static func isNewer(_ raw: String) -> Bool {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let tag = raw.hasPrefix("v") ? String(raw.dropFirst()) : raw
        guard tag.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil else { return false }
        return tag.compare(current, options: .numeric) == .orderedDescending
    }
    static func latest() async throws -> (Int, RepoRelease?) {
        let url = URL(string: "https://api.github.com/repos/eekrob/eekrDnevnik/releases?per_page=20")!
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { return (status,nil) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let releases = try decoder.decode([RepoRelease].self, from: data)
        let compatible = releases.filter { $0.tagName.range(of: "^v?[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil }
        return (status, compatible.first)
    }
}

struct ReleaseScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var release: RepoRelease?
    @State private var message = ""
    @State private var checking = false
    private let web = URL(string: "https://github.com/eekrob/eekrDnevnik/releases")!

    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrCard {
                    Text("Обновления").font(EekrType.brand(17))
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
                    EekrCaption("Установлено · \(version)")
                    if let release {
                        Text(release.isNewer ? "Доступна версия \(release.tagName)" : "Последний релиз · \(release.tagName)")
                        if release.prerelease == true { EekrCaption("Предварительный выпуск") }
                        if let date = release.publishedAt { EekrCaption(String(date.prefix(10))) }
                        if let notes = release.body, !notes.isEmpty { Text(notes).textSelection(.enabled) }
                        ForEach(release.assets) { item in
                            if item.browserDownloadUrl.scheme == "https", item.browserDownloadUrl.host == "github.com" {
                                Link(destination: item.browserDownloadUrl) { Label(item.name, systemImage: "arrow.down.circle") }.buttonStyle(EekrButtonStyle())
                            }
                        }
                        EekrCaption("Для обновления iPhone используй тот же способ установки и подписи, что для текущей версии.")
                    }
                    if !message.isEmpty { EekrCaption(message) }
                    Link(destination: web) { Label("Открыть релизы GitHub", systemImage: "arrow.up.right.square") }.buttonStyle(EekrButtonStyle())
                    Button(checking ? "Проверяем" : "Проверить снова") { Task { await load() } }
                        .buttonStyle(EekrButtonStyle()).disabled(checking)
                }
            }.toolbar { Button("Закрыть") { dismiss() } }
            .task { await load() }
        }
    }
    private func load() async {
        checking = true
        defer { checking = false }
        do {
            let (status, latest) = try await RepoRelease.latest()
            guard status == 200 else {
                message = status == 404 ? "Открой релизы в браузере под своим аккаунтом GitHub"
                    : "Ответ GitHub · HTTP \(status)"
                return
            }
            release = latest
            if let release, release.isNewer { DnevnikStore.shared.recordRelease(release.tagName) }
            message = release == nil ? "Опубликованных релизов пока нет" : ""
        } catch is CancellationError {} catch { message = "Не удалось получить версию с GitHub" }
    }
}
