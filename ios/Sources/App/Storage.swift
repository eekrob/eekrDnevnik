import Foundation
import SQLite3
import Security

enum StoreFailure: Error { case storage, keychain(OSStatus) }
final class Storage {
    private var connection: OpaquePointer?
    let url: URL
    init() throws {
        var root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true).appendingPathComponent("eekrDnevnik", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        url = root.appendingPathComponent("study.sqlite")
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK
        else { sqlite3_close(connection); throw StoreFailure.storage }
        _ = sqlite3_busy_timeout(connection, 2000)
        try execute("PRAGMA secure_delete = ON")
        try execute("CREATE TABLE IF NOT EXISTS storage (key TEXT PRIMARY KEY, owner TEXT NOT NULL, data BLOB NOT NULL)")
    }
    deinit { sqlite3_close(connection) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw StoreFailure.storage }
    }
    private func statement<T>(_ sql: String, _ block: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw StoreFailure.storage }
        defer { sqlite3_finalize(statement) }
        return try block(statement)
    }
    private var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }
    private func bind(_ value: String, _ index: Int32, _ stmt: OpaquePointer) {
        _ = value.withCString { sqlite3_bind_text(stmt, index, $0, -1, transient) }
    }
    private func data(_ index: Int32, _ stmt: OpaquePointer) -> Data {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
    }
    func get<T: Decodable>(_ key: String, as: T.Type = T.self) throws -> T? {
        try statement("SELECT data FROM storage WHERE key = ?1") { stmt in
            bind(key, 1, stmt)
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: return try JSONDecoder().decode(T.self, from: data(0, stmt))
            case SQLITE_DONE: return nil
            default: throw StoreFailure.storage
            }
        }
    }
    func put<T: Encodable>(_ value: T, key: String, owner: String) throws {
        let serialized = try JSONEncoder().encode(value)
        try statement("INSERT OR REPLACE INTO storage (key,owner,data) VALUES (?1,?2,?3)") { stmt in
            bind(key, 1, stmt)
            bind(owner, 2, stmt)
            _ = serialized.withUnsafeBytes { sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count), transient) }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreFailure.storage }
        }
    }
    func delete(owner: String) throws {
        try statement("DELETE FROM storage WHERE owner = ?1") { stmt in
            bind(owner, 1, stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreFailure.storage }
        }
    }
    var size: Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
}

enum Keychain {
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "eekrdnevnik.oauth.v1", kSecAttrAccount as String: id]
    }
    static func token(_ id: String) -> String? {
        var query = query(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &output) == errSecSuccess, let data = output as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ token: String, id: String) throws {
        let query = query(id)
        let data = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            var item = query.merging(data) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw StoreFailure.keychain(added) }
        } else { throw StoreFailure.keychain(status) }
    }
    static func delete(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreFailure.keychain(status) }
    }
}
