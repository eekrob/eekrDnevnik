import Foundation
import CryptoKit
import CommonCrypto
import Security

struct PortableEntry: Codable, Sendable {
    var id: String
    var title: String
    var detail: String
    var done: Bool
    var count: Int
    var target: Int
    var deadline: Int64?
    init(_ value: StudyEntryItem) {
        id = value.id; title = value.title; detail = value.detail; done = value.done
        count = value.count; target = value.target; deadline = value.deadline.map(epochMs)
    }
    var item: StudyEntryItem {
        StudyEntryItem(id: id, title: title, detail: detail, done: done, count: count, target: target,
                       deadline: deadline.map { Date(timeIntervalSince1970: Double($0) / 1000) })
    }
}
struct PortableTask: Codable, Sendable {
    let id: String
    let subject: String
    let text: String
    let date: String
    let priority: Int
    init(_ task: Homework) {
        id = task.id; subject = task.subject; text = task.text; date = task.date; priority = task.priority
    }
    var item: Homework { Homework(id: id, subject: subject, text: text, date: date, priority: priority) }
}
struct PortableFile: Codable, Sendable {
    let name: String
    let data: Data
    var valid: Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 240 &&
        name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
    }
}
struct PortableStudy: Codable, Sendable {
    let version: Int
    let notes: [String: String]
    let localTasks: [PortableTask]
    let done: [String]
    let notebook: [PortableEntry]
    let checklists: [String: [PortableEntry]]
    let reminders: [PortableEntry]
    let goals: [PortableEntry]
    let flashcards: [PortableEntry]
    let files: [PortableFile]?
    init(_ data: Snapshot, files: [PortableFile]? = nil) {
        let workspace = data.study ?? StudyWorkspace()
        version = files == nil ? 1 : 2
        self.files = files
        notes = data.notes
        localTasks = data.localTasks.map(PortableTask.init)
        done = Array(data.done.intersection(Set(data.localTasks.map(\.id))))
        notebook = workspace.notebook.map(PortableEntry.init)
        checklists = workspace.checklists.mapValues { $0.map(PortableEntry.init) }
        reminders = workspace.reminders.map(PortableEntry.init)
        goals = workspace.goals.map(PortableEntry.init)
        flashcards = workspace.flashcards.map(PortableEntry.init)
    }
    func merge(into data: inout Snapshot) {
        func unique(_ original: [StudyEntryItem], _ incoming: [PortableEntry]) -> [StudyEntryItem] {
            var seen = Set<String>()
            return (original + incoming.map(\.item)).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        }
        data.notes.merge(notes) { old, _ in old }
        var ids = Set(data.localTasks.map(\.id))
        data.localTasks += localTasks.filter { $0.id.hasPrefix("local-") && ids.insert($0.id).inserted }.map(\.item)
        data.done.formUnion(done.filter { ids.contains($0) })
        var work = data.study ?? StudyWorkspace()
        work.notebook = unique(work.notebook, notebook)
        work.reminders = unique(work.reminders, reminders)
        work.goals = unique(work.goals, goals)
        work.flashcards = unique(work.flashcards, flashcards)
        for (id, entries) in checklists { work.checklists[id] = unique(work.checklists[id] ?? [], entries) }
        data.study = work
    }
}
enum StudyBackup {
    private struct Envelope: Codable { let version: Int; let salt: Data; let combined: Data }
    private static let aad = Data("eekrDnevnik.backup.v1".utf8)
    private static let maxSize = 16 * 1024 * 1024
    static let fileLimit = 8 * 1024 * 1024
    static func validate(_ files: [PortableFile]?) throws {
        guard let files else { return }; guard files.count <= 200 else { throw Failure.invalid }
        var total = 0
        for file in files {
            guard file.valid, file.data.count <= fileLimit - total else { throw Failure.invalid }; total += file.data.count
        }
    }
    enum Failure: Error, LocalizedError {
        case invalid
        var errorDescription: String? { "Проверь пароль и формат резервной копии" }
    }
    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        let pw = Array(password.utf8)
        guard (12...1024).contains(pw.count), salt.count == 16 else { throw Failure.invalid }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = pw.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                bytes.withUnsafeMutableBytes { output in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.bindMemory(to: Int8.self).baseAddress, passwordBuffer.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBuffer.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        output.bindMemory(to: UInt8.self).baseAddress, output.count)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.invalid }
        defer { bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        return SymmetricKey(data: bytes)
    }
    static func seal(_ payload: PortableStudy, password: String) throws -> Data {
        try validate(payload.files)
        let bytes = try JSONEncoder().encode(payload)
        guard bytes.count <= maxSize else { throw Failure.invalid }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw Failure.invalid }
        let box = try AES.GCM.seal(bytes, using: key(password, salt: salt), authenticating: aad)
        guard let combined = box.combined else { throw Failure.invalid }
        return try JSONEncoder().encode(Envelope(version: 1, salt: salt, combined: combined))
    }
    static func open(_ encoded: Data, password: String) throws -> PortableStudy {
        guard encoded.count <= maxSize * 2 else { throw Failure.invalid }
        let envelope = try JSONDecoder().decode(Envelope.self, from: encoded)
        guard envelope.version == 1, (28...(maxSize + 28)).contains(envelope.combined.count) else { throw Failure.invalid }
        let box = try AES.GCM.SealedBox(combined: envelope.combined)
        let bytes = try AES.GCM.open(box, using: key(password, salt: envelope.salt), authenticating: aad)
        let payload = try JSONDecoder().decode(PortableStudy.self, from: bytes)
        guard [1,2].contains(payload.version), payload.version == 2 || payload.files == nil else { throw Failure.invalid }
        try validate(payload.files)
        return payload
    }
}
