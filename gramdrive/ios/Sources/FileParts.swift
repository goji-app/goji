import Foundation
import CryptoKit

// Matches Android FileParts, TelegramLimits and StreamCrypto.storedSize.
struct FileParts {
    static let unit: Int64 = 512 * 1024 * 1024
    static let regular: Int64 = 4000 * 512 * 1024
    let size: Int64
    let width: Int64
    let count: Int

    init(size: Int64, width: Int64 = FileParts.unit) throws {
        guard size > 0, width > 0, (size - 1) / width < Int64(Int32.max) else {
            throw BackupIssue("Недопустимый размер файла.")
        }
        self.size = size
        self.width = width
        count = Int((size - 1) / width) + 1
    }

    static func split(_ size: Int64, premium: Bool, encrypted: Bool) -> Bool {
        let limit = regular * (premium ? 2 : 1)
        if size > limit { return true }
        guard size > 0, encrypted else { return false }
        let frames = (size - 1) / 1048576 + 1
        return size + 13 + frames * 20 > limit
    }

    func offset(_ i: Int) -> Int64 { Int64(i) * width }
    func length(_ i: Int) -> Int64 { min(width, size - offset(i)) }

    func fields(_ i: Int) -> [String: Int64] {
        ["v":2,"pc":Int64(count),"pi":Int64(i),"po":offset(i),"ps":length(i)]
    }

    func index(_ fields: [String:Any]) throws -> Int {
        func value(_ key: String) -> Int64 {
            (fields[key] as? NSNumber)?.int64Value ?? (fields[key] == nil ? 0 : -1)
        }
        let i = Int(value("pi"))
        guard value("v") == 2, value("s") == size, value("pc") == Int64(count),
              (0..<count).contains(i), value("po") == offset(i), value("ps") == length(i) else {
            throw BackupIssue("Некорректная нумерация или размер частей.")
        }
        return i
    }

    static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1048576), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    // On interruption the partial output is rolled back to the last complete boundary.
    func copy(_ i: Int, from source: URL, to destination: URL, joining: Bool) throws {
        guard (0..<count).contains(i) else { throw BackupIssue("Нет такой части.") }
        let start = joining ? offset(i) : 0
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard try input.seekToEnd() == UInt64(joining ? length(i) : size) else {
            throw BackupIssue("Размер исходных данных изменился.")
        }
        try input.seek(toOffset: UInt64(joining ? 0 : offset(i)))
        if start == 0 {
            #if os(iOS)
            try Data().write(to:destination,options:[.withoutOverwriting,.completeFileProtection])
            #else
            try Data().write(to:destination,options:.withoutOverwriting)
            #endif
        }
        let output = try FileHandle(forWritingTo:destination)
        defer { try? output.close() }
        guard try output.seekToEnd() == UInt64(start) else { throw BackupIssue("Неверная позиция сборки.") }
        do {
            var left = length(i)
            while left > 0 {
                try Task.checkCancellation()
                guard let block = try input.read(upToCount:Int(min(left,1048576))), !block.isEmpty else {
                    throw BackupIssue("Получена неполная часть.")
                }
                try output.write(contentsOf:block)
                left -= Int64(block.count)
            }
            try output.synchronize()
        } catch {
            try? output.truncate(atOffset:UInt64(start))
            if start == 0 { try? FileManager.default.removeItem(at:destination) }
            throw error
        }
    }
}
