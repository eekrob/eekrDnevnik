import Foundation

struct WidgetSnapshot: Codable {
    var data: Snapshot
    var prefs: Preferences
    var linked: Bool
    var demo: Bool

    static var group: String {
        Bundle.main.object(forInfoDictionaryKey: "EekrAppGroup") as? String ?? "group.com.eekrob.eekrdnevnik"
    }
    static var defaults: UserDefaults? { UserDefaults(suiteName: group) }
    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("widget.json")
    }
    static func read() -> Self? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func save() throws {
        guard var url = Self.url else { return }
        var copy = self
        copy.data.notes = [:]
        copy.data.analytics = nil
        copy.data.reportingPeriods = nil
        copy.data.directory = nil
        copy.data.homework = copy.data.homework.map { task in var item = task; item.attachments = []; return item }
        let timerEnd = copy.data.study?.timerEnd
        copy.data.study = timerEnd.map { StudyWorkspace(timerEnd: $0) }
        if prefs.biometric { copy.data = Snapshot() }
        let contents = try JSONEncoder().encode(copy)
        try contents.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try url.setResourceValues(resources)
    }
    static func remove() { if let url { try? FileManager.default.removeItem(at: url) } }
}

struct WidgetStyle: Codable, Identifiable {
    var id: String
    var title: String
    var accent: String
    var opacity: Double
    var compact: Bool
    static let standard = Self(id: "standard", title: "Фирменный", accent: "", opacity: 1, compact: false)
    static var saved: [Self] {
        guard let data = WidgetSnapshot.defaults?.data(forKey: "widget.styles"),
              let list = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return list
    }
    static func save(_ styles: [Self]) {
        if let data = try? JSONEncoder().encode(styles) { WidgetSnapshot.defaults?.set(data, forKey: "widget.styles") }
    }
}
