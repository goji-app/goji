import Foundation

struct BackupIssue: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

// Stored independently per destination. A missing or unreadable receipt never grants ownership.
struct Receipt: Codable {
    let owner: String
    let album: String
    let name: String
    let asset: String? // nil is a Telegram topic created by this installation
    let stamp: String
    let topic: Int64
    var message: Int64?
    var filename: String?
    var missingSince: Date?

    var confirmed: Bool {
        guard UUID(uuidString: owner) != nil else { return false }
        if asset == nil { return topic > 0 && message == nil && filename == nil }
        if let message { return topic > 0 && message > 0 && filename == nil }
        if let filename {
            let suffix = filename.dropFirst(owner.count + 1)
            return topic == 0 && filename.hasPrefix(owner + ".") && !suffix.isEmpty &&
                suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        return false
    }

    enum Decision: Equatable { case keep, persist, remove }

    // Only two successful, independent scans separated in time may authorize removal.
    mutating func reconcile(selected: Bool, complete: Bool, missing: Bool, now: Date) -> Decision {
        guard confirmed else { return .keep }
        guard selected, complete, missing else {
            guard missingSince != nil else { return .keep }
            missingSince = nil
            return .persist
        }
        guard let since = missingSince, since <= now else {
            missingSince = now
            return .persist
        }
        return now.timeIntervalSince(since) >= 60 ? .remove : .keep
    }
    var key: [String] { [album, name, asset ?? "", stamp, String(topic)] }
}

struct BackupLedger {
    let folder: URL
    var records: [String: Receipt] = [:]

    init(destination: String, directory: URL? = nil) throws {
        let root = try directory ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        guard !destination.isEmpty, destination.allSatisfy({ $0.isHexDigit }) else {
            throw BackupIssue("Недопустимый идентификатор хранилища.")
        }
        folder = root.appendingPathComponent("AlbumReceipts-v1").appendingPathComponent(destination)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var location = folder
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try location.setResourceValues(flags)
        #endif
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where file.pathExtension == "json" {
            let item = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file))
            guard UUID(uuidString: item.owner) != nil, file.lastPathComponent == item.owner + ".json" else {
                throw BackupIssue("Повреждён журнал резервных копий. Синхронизация остановлена.")
            }
            records[item.owner] = item
        }
    }

    mutating func write(_ item: Receipt) throws {
        guard UUID(uuidString: item.owner) != nil else { throw BackupIssue("Недопустимый идентификатор копии.") }
        let url = folder.appendingPathComponent(item.owner + ".json")
        #if os(iOS)
        try JSONEncoder().encode(item).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try JSONEncoder().encode(item).write(to: url, options: .atomic)
        #endif
        records[item.owner] = item
    }

    mutating func forget(_ item: Receipt) throws {
        guard records[item.owner] != nil else { return }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(item.owner + ".json"))
        records[item.owner] = nil
    }
}

