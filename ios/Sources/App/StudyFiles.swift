import Foundation
import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import CryptoKit
import VisionKit

enum StudyFiles {
    static let limit: Int64 = 100 * 1024 * 1024
    static func folder(_ owner: String) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let key = SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appendingPathComponent("StudyFiles", isDirectory: true).appendingPathComponent(key, isDirectory: true)
    }
    static func list(_ owner: String) -> [URL] {
        guard let root = try? folder(owner), let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else { return [] }
        return dirs.flatMap { dir in
            (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)) ?? []
        }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    static func clear(_ owner: String) throws {
        let url = try folder(owner)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    private static func sha256(_ url: URL) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 64 * 1024), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize()
    }
    static func save(_ source: URL, name: String, owner: String) throws -> URL {
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize, Int64(size) <= limit else { throw StudyFileError.invalidFile }
        let matching = list(owner).filter { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size }
        if !matching.isEmpty {
            let hash = try sha256(source)
            if let existing = matching.first(where: { (try? sha256($0)) == hash }) { return existing }
        }
        let forbidden = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let cleaned = name.components(separatedBy: forbidden).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "Вложение" : cleaned
        let originalExtension = (safe as NSString).pathExtension
        let ext = (1...12).contains(originalExtension.count) ? "." + originalExtension : ""
        var stem = ext.isEmpty ? safe : (safe as NSString).deletingPathExtension
        while (stem + ext).utf8.count > 240 { stem.removeLast() }
        let filename = stem + ext
        let dir = try folder(owner).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var root = try folder(owner)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        do {
            let target = dir.appendingPathComponent(filename)
            try FileManager.default.copyItem(at: source, to: target)
            return target
        } catch { try? FileManager.default.removeItem(at: dir); throw error }
    }
    static func backupFiles(_ owner: String) throws -> [PortableFile] {
        let urls = list(owner)
        guard urls.count <= 200 else { throw StudyBackup.Failure.invalid }
        var files = [PortableFile]()
        var total = 0
        for url in urls {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true, let size = values.fileSize, size <= StudyBackup.fileLimit - total else { throw StudyBackup.Failure.invalid }
            let bytes = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard bytes.count <= StudyBackup.fileLimit - total else { throw StudyBackup.Failure.invalid }
            total += bytes.count
            files.append(PortableFile(name: url.lastPathComponent, data: bytes))
        }
        try StudyBackup.validate(files)
        return files
    }
    static func restoreFile(_ file: PortableFile, owner: String) throws {
        guard file.valid else { throw StudyBackup.Failure.invalid }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try file.data.write(to: url, options: [.atomic, .completeFileProtection])
        _ = try save(url, name: file.name, owner: owner)
    }
    static func remove(_ url: URL) throws { try FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    private static func resumePath(_ owner: String, _ attachment: Attachment) throws -> URL {
        let directory = try folder(owner).appendingPathComponent(".downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var root = try folder(owner)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        let stale = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in stale where (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map({ Date().timeIntervalSince($0) > 604_800 }) == true {
            try? FileManager.default.removeItem(at: item)
        }
        let key = SHA256.hash(data: Data(attachment.url.utf8)).map { String(format:"%02x",$0) }.joined()
        return directory.appendingPathComponent(key)
    }
    @MainActor static func download(_ attachment: Attachment, owner: String, progress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        guard attachment.downloadAvailable, let url = URL(string: attachment.url), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { throw StudyFileError.invalidLink }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 180
        let session = URLSession(configuration: config, delegate: StudyFileDelegate(progress: progress), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let path = try resumePath(owner, attachment)
        let resume = (try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 <= 2 * 1024 * 1024 ? try? Data(contentsOf: path) : nil }
        let pair: (URL, URLResponse)
        do {
            if let resume {
                do { pair = try await session.download(resumeFrom: resume) }
                catch {
                    try Task.checkCancellation()
                    if (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] == nil {
                        try? FileManager.default.removeItem(at: path)
                        pair = try await session.download(from: url)
                    } else { throw error }
                }
            } else { pair = try await session.download(from: url) }
        } catch {
            if !Task.isCancelled, let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data, data.count <= 2 * 1024 * 1024 {
                try? data.write(to: path, options: [.atomic, .completeFileProtection])
            } else { try? FileManager.default.removeItem(at: path) }
            throw error
        }
        let (temporary, response) = pair
        try? FileManager.default.removeItem(at: path)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 || (resume != nil && http.statusCode == 206) else { throw StudyFileError.unavailable }
        let file = try FileHandle(forReadingFrom: temporary)
        defer { try? file.close() }
        let prefix = try file.read(upToCount: 4096) ?? Data()
        guard isHomeworkPayload(prefix, attachment: attachment, contentType: http.mimeType) else { throw StudyFileError.invalidResponse }
        let mimeExtension = http.mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
        let filename = homeworkDownloadName(attachment, disposition: http.value(forHTTPHeaderField: "Content-Disposition"),
                                            mimeExtension: mimeExtension, responseURL: http.url)
        try Task.checkCancellation()
        return try save(temporary, name: filename, owner: owner)
    }
}
private final class StudyFileDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Double?) -> Void
    private var lastProgress = 0.0
    init(progress: @escaping @Sendable (Double?) -> Void) { self.progress = progress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > StudyFiles.limit || totalBytesExpectedToWrite > StudyFiles.limit {
            downloadTask.cancel()
        } else {
            guard totalBytesExpectedToWrite > 0 else { return }
            let fraction = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            if fraction - lastProgress >= 0.02 {
                lastProgress = fraction
                progress(fraction)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil else { completionHandler(nil); return }
        completionHandler(request)
    }
}
enum StudyFileError: LocalizedError, Equatable {
    case invalidFile, invalidLink, unavailable, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidFile: "Поддерживаются обычные файлы до 100 МБ"
        case .invalidLink: "Некорректная ссылка"
        case .unavailable: "Файл недоступен для скачивания"
        case .invalidResponse: "Сервер не вернул содержимое файла"
        }
    }
}

@MainActor final class StudyDownloads: ObservableObject {
    struct Transfer: Identifiable {
        let id: String
        let owner: String
        let file: Attachment
        var state = State.running(nil)
        var subject: String? = nil
    }

    enum State {
        case running(Double?)
        case saved(URL)
        case failed(String)
        case cancelled
    }

    @Published private(set) var transfers = [Transfer]()
    private var jobs = [String: Task<Void, Never>]()
    var eventScope: ((String) -> String?)?
    var onResult: ((String?, String, Bool) -> Void)?
    private var loadedOwners = Set<String>()
    private struct TransferRecord: Codable {
        let id: String
        let file: Attachment
        let state: String
        var relative: String?
        var subject: String? = nil
    }
    func restore(_ owner: String) {
        guard loadedOwners.insert(owner).inserted,
              let root = try? StudyFiles.folder(owner),
              let bytes = try? Data(contentsOf: root.appendingPathComponent("transfers.json")),
              let rows = try? JSONDecoder().decode([TransferRecord].self, from: bytes) else { return }
        for row in rows {
            var state = State.failed("Загрузка прервана. Нажми «Повторить».")
            if row.state == "saved", let relative = row.relative {
                let file = root.appendingPathComponent(relative).standardizedFileURL
                if file.path.hasPrefix(root.standardizedFileURL.path + "/"), FileManager.default.fileExists(atPath: file.path) { state = .saved(file) }
            } else if row.state == "cancelled" { state = .cancelled }
            transfers.append(Transfer(id: row.id, owner: owner, file: row.file, state: state, subject: row.subject))
        }
    }
    private func persist(_ owner: String) {
        guard let root = try? StudyFiles.folder(owner) else { return }
        let rows = transfers.filter { $0.owner == owner }.prefix(100).map { transfer -> TransferRecord in
            switch transfer.state {
            case .saved(let url):
                return TransferRecord(id: transfer.id, file: transfer.file, state: "saved", relative: url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent, subject: transfer.subject)
            case .running: return TransferRecord(id: transfer.id, file: transfer.file, state: "running", subject: transfer.subject)
            case .failed: return TransferRecord(id: transfer.id, file: transfer.file, state: "failed", subject: transfer.subject)
            case .cancelled: return TransferRecord(id: transfer.id, file: transfer.file, state: "cancelled", subject: transfer.subject)
            }
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var folder = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(rows).write(to: root.appendingPathComponent("transfers.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {}
    }

    func transfer(_ file: Attachment, _ owner: String) -> Transfer? {
        transfers.first { $0.owner == owner && $0.file.url == file.url }
    }

    func start(_ file: Attachment, owner: String, subject: String? = nil, refresh: (() async throws -> Attachment?)? = nil) {
        if let old = transfer(file, owner) {
            if jobs[old.id] != nil { return }
            if case let .saved(url) = old.state, FileManager.default.fileExists(atPath: url.path) { return }
            transfers.removeAll { $0.id == old.id }
        }
        let id = UUID().uuidString
        let scope = eventScope?(owner)
        transfers.insert(Transfer(id: id, owner: owner, file: file, subject: subject), at: 0)
        persist(owner)
        jobs[id] = Task {
            defer { jobs[id] = nil }
            do {
                let progress: @Sendable (Double?) -> Void = { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.jobs[id] != nil, let transfer = self.transfers.first(where: { $0.id == id }), case .running = transfer.state else { return }
                        self.update(id, .running(fraction))
                    }
                }
                let url: URL
                do { url = try await StudyFiles.download(file, owner: owner, progress: progress) }
                catch let failure as StudyFileError where failure == .unavailable || failure == .invalidResponse {
                    guard let fresh = try await refresh?(), fresh.downloadAvailable else { throw failure }
                    url = try await StudyFiles.download(fresh, owner: owner, progress: progress)
                }
                update(id, .saved(url))
                onResult?(scope, file.name, true)
            } catch {
                if !Task.isCancelled { onResult?(scope, file.name, false) }
                update(id, Task.isCancelled ? .cancelled : .failed((error as? StudyFileError)?.localizedDescription ?? "Не удалось скачать файл"))
            }
        }
    }

    func cancel(_ id: String) { jobs[id]?.cancel() }

    func clear(_ owner: String) {
        for transfer in transfers where transfer.owner == owner { cancel(transfer.id) }
        transfers.removeAll { $0.owner == owner }
        loadedOwners.remove(owner)
    }

    private func update(_ id: String, _ state: State) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[index].state = state
        if case .running = state {} else { persist(transfers[index].owner) }
    }
}

struct StudyAttachmentRow: View {
    let file: Attachment
    let owner: String
    @ObservedObject var downloads: StudyDownloads
    var showsBrowser = true
    var subject: String? = nil
    var refresh: (() async throws -> Attachment?)? = nil
    @Environment(\.openURL) private var openURL
    @State private var preview: URL?
    @State private var opening = false
    @Environment(\.eekr) private var palette
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(file.name, systemImage: "paperclip").fixedSize(horizontal: false, vertical: true)
            if let transfer = downloads.transfer(file, owner) {
                switch transfer.state {
                case let .running(fraction):
                    if let fraction { ProgressView(value: fraction) }
                    else { ProgressView("Скачивание") }
                    Button("Отменить") { downloads.cancel(transfer.id) }.buttonStyle(EekrButtonStyle())
                case let .saved(url) where FileManager.default.fileExists(atPath: url.path):
                    Button("Открыть файл") { preview = url }.buttonStyle(EekrButtonStyle())
                    ShareLink(item: url) { Label("Поделиться", systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle())
                case let .failed(message):
                    EekrCaption(message, tone: palette.error)
                    downloadButton("Повторить")
                case .cancelled:
                    downloadButton("Повторить")
                default:
                    downloadButton("Скачать")
                }
            } else if file.downloadAvailable { downloadButton("Скачать") }
            if showsBrowser {
                Button("Открыть в браузере") {
                    opening = true
                    Task {
                        defer { opening = false }
                        let fresh = (try? await refresh?()) ?? file
                        let link = fresh.downloadAvailable ? fresh.url : fresh.browserUrl ?? fresh.url
                        if let url = URL(string: link), url.scheme == "https", url.host != nil,
                           url.user == nil, url.password == nil { openURL(url) }
                    }
                }.buttonStyle(EekrButtonStyle()).disabled(opening)
            }
        }
        .quickLookPreview($preview)
    }

    private func downloadButton(_ title: String) -> some View {
        Button(title) { downloads.start(file, owner: owner, subject: subject, refresh: refresh) }.buttonStyle(EekrButtonStyle())
    }
}

struct StudyFilesScreen: View {
    let owner: String
    @ObservedObject var downloads: StudyDownloads
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var files: [URL] = []
    @State private var groupBySubject = true
    @State private var query = ""
    @State private var importing = false
    @State private var scanning = false
    @State private var recognize = false
    @State private var preview: URL?
    @State private var message = ""
    private func subject(_ url: URL) -> String {
        let tags = downloads.transfers.filter { transfer in
            guard transfer.owner == owner, case let .saved(file) = transfer.state else { return false }
            return file.standardizedFileURL == url.standardizedFileURL
        }.compactMap(\.subject)
        return tags.isEmpty ? "Без предмета" : Array(Set(tags)).sorted().joined(separator: " · ")
    }
    private var visibleFiles: [URL] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.filter { term.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(term) || subject($0).localizedCaseInsensitiveContains(term) }
            .sorted { groupBySubject && subject($0) != subject($1) ? subject($0) < subject($1) : $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    var body: some View {
        NavigationStack {
            ScreenPages {
                let transfers = downloads.transfers.filter { $0.owner == owner }
                if !transfers.isEmpty {
                    EekrCard {
                        Text("Загрузки").font(EekrType.brand(14))
                        ForEach(transfers) { transfer in
                            StudyAttachmentRow(file: transfer.file, owner: owner, downloads: downloads, showsBrowser: false, subject: transfer.subject)
                        }
                    }
                }
                EekrField(label: "Поиск по названию или предмету", value: $query)
                Toggle("Группировать по предметам", isOn: $groupBySubject)
                if VNDocumentCameraViewController.isSupported {
                    Toggle("Распознавать текст скана", isOn: $recognize)
                    Button("Сканировать конспект в PDF") { scanning = true }.buttonStyle(EekrButtonStyle())
                }
                Button { importing = true } label: { Label("Добавить файл", systemImage: "plus") }.buttonStyle(EekrButtonStyle(emphasized: true))
                if !message.isEmpty { EekrCaption(message, tone: palette.error) }
                if files.isEmpty { EekrEmpty(title: "Файлов пока нет", detail: "Скачай вложение из задания или добавь свой документ.") }
                if !files.isEmpty && visibleFiles.isEmpty { EekrCaption("Ничего не найдено") }
                ForEach(visibleFiles, id: \.self) { file in
                    if groupBySubject, visibleFiles.first(where: { subject($0) == subject(file) }) == file { EekrCaption(subject(file), tone: palette.accent) }
                    EekrCard {
                        Label(file.lastPathComponent, systemImage: "doc")
                        if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            EekrCaption(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        }
                        Button("Открыть") { preview = file }.buttonStyle(EekrButtonStyle())
                        ShareLink(item: file) { Label("Поделиться", systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle())
                        Button("Удалить", role: .destructive) {
                            do { try StudyFiles.remove(file); reload() } catch { message = "Не удалось удалить файл" }
                        }.buttonStyle(EekrButtonStyle(destructive: true))
                    }
                }
            }
            .navigationTitle("eekr Files")
            .toolbar { Button("Готово") { dismiss() } }
            .onAppear { reload() }
            .onReceive(downloads.$transfers) { _ in reload() }
            .quickLookPreview($preview)
            .sheet(isPresented: $scanning) {
                DocumentScanner { scan in
                    scanning = false
                    guard let scan else { return }
                    let recognizeText = recognize
                    Task {
                        do { try await Task.detached { try DocumentScan.save(scan, owner: owner, recognize: recognizeText) }.value; message = "" }
                        catch { message = "Не удалось обработать скан" }
                        reload()
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                do {
                    for url in try result.get() {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        _ = try StudyFiles.save(url, name: url.lastPathComponent, owner: owner)
                    }
                    message = ""
                } catch { message = (error as? StudyFileError)?.localizedDescription ?? "Не удалось импортировать файл" }
                reload()
            }
        }
    }
    private func reload() { files = StudyFiles.list(owner) }
}
