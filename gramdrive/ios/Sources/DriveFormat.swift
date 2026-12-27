import Foundation
import CryptoKit
import CommonCrypto
import Security

struct CryptoFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String = "Неверный формат или повреждённые данные.") { errorDescription = text }
}

// Binary layout from StreamCrypto.kt, KeyBackupCodec.kt and PassphraseKdf.kt.
// All multi-byte fields in these formats are big-endian.
enum DriveFormat {
    static let chunk = 1 << 20
    private static let header = Data([0x54, 0x44, 0x45, 0x31, 1])

    private static func bytes(_ n: UInt32) -> Data {
        withUnsafeBytes(of: n.bigEndian) { Data($0) }
    }

    private static func number(_ bytes: Data) -> UInt32 {
        bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    struct Backup: Sendable {
        let own: Bool
        let hint: String
        private let salt: Data
        private let iterations: UInt32
        private let sealed: Data

        init(_ data: Data) throws {
            let d = Data(data)
            guard d.count >= 87, d.starts(with: "TDKB".utf8), [1, 2].contains(d[4]) else { throw CryptoFailure() }
            let scope = d[4] == 1 ? 0 : d[5]
            guard scope <= 1 else { throw CryptoFailure() }
            own = scope == 1
            let i = d[4] == 1 ? 5 : 6
            iterations = number(d[i..<i+4])
            let length = Int(number(d[i+20..<i+22]))
            guard (10_000...10_000_000).contains(iterations), length <= 512,
                  d.count == i + 22 + length + 60 else { throw CryptoFailure() }
            salt = Data(d[i+4..<i+20])
            hint = String(decoding: d[i+22..<i+22+length], as: UTF8.self)
            sealed = Data(d.suffix(60))
        }

        private static func derive(_ password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
            guard !password.isEmpty else { throw CryptoFailure("Введите пароль резервной копии.") }
            var key = [UInt8](repeating: 0, count: 32)
            defer { key.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in _ = raw.initializeMemory(as: UInt8.self, repeating: 0) } }
            let status = password.withCString { pass in
                salt.withUnsafeBytes { raw in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass, password.utf8.count,
                        raw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &key, 32)
                }
            }
            guard status == kCCSuccess else { throw CryptoFailure("Не удалось обработать пароль.") }
            return SymmetricKey(data: key)
        }

        static func exportOwn(_ key: SymmetricKey, password: String) throws -> Data {
            guard key.bitCount == 256 else { throw CryptoFailure() }
            var random = [UInt8](repeating: 0, count: 16)
            guard SecRandomCopyBytes(kSecRandomDefault, 16, &random) == errSecSuccess else { throw CryptoFailure() }
            let salt = Data(random)
            let rounds: UInt32 = 600_000
            let wrappingKey = try derive(password, salt: salt, iterations: rounds)
            let keyBytes = key.withUnsafeBytes { Data($0) }
            guard let box = try AES.GCM.seal(keyBytes, using: wrappingKey).combined else { throw CryptoFailure() }
            var result = Data("TDKB".utf8)
            result.append(contentsOf: [2, 1])
            result.append(DriveFormat.bytes(rounds))
            result.append(salt)
            result.append(contentsOf: [0, 0]) // no plaintext hint
            result.append(box)
            return result
        }

        func recover(_ password: String) throws -> SymmetricKey {
            let wrappingKey = try Self.derive(password, salt: salt, iterations: iterations)
            do {
                let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: wrappingKey)
                return SymmetricKey(data: plain)
            } catch { throw CryptoFailure("Неверный пароль или резервная копия повреждена.") }
        }
    }

    static func decodePayload(_ text: String, key: SymmetricKey) throws -> Data {
        guard let data = Data(base64Encoded: text) else { throw CryptoFailure() }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
    }

    static func encodePayload(_ data: Data, key: SymmetricKey) throws -> String {
        guard let result = try AES.GCM.seal(data, using: key).combined else { throw CryptoFailure() }
        return result.base64EncodedString()
    }

    private static func read(_ file: FileHandle, _ count: Int) throws -> Data {
        var result = Data()
        while result.count < count, let part = try file.read(upToCount: count - result.count), !part.isEmpty {
            result.append(part)
        }
        return result
    }

    static func transform(_ source: URL, to destination: URL, key: SymmetricKey, encrypt: Bool) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        // Never overwrite an existing destination, including the input.
        #if os(iOS)
        try Data().write(to: destination, options: [.withoutOverwriting, .completeFileProtection])
        #else
        try Data().write(to: destination, options: .withoutOverwriting)
        #endif
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at: destination) } }
        let output = try FileHandle(forWritingTo: destination)
        defer { if !success { try? output.close() } }
        let salt: Data
        if encrypt {
            var random = [UInt8](repeating: 0, count: 8)
            guard SecRandomCopyBytes(kSecRandomDefault, 8, &random) == errSecSuccess else { throw CryptoFailure() }
            salt = Data(random)
            try output.write(contentsOf: header + salt)
        } else {
            let head = try read(input, 13)
            guard head.count == 13, head.starts(with: header) else { throw CryptoFailure() }
            salt = Data(head.suffix(8))
        }
        var index: UInt32 = 0
        var current = encrypt ? try read(input, chunk) : Data()
        while true {
            try Task.checkCancellation()
            let nonce = try AES.GCM.Nonce(data: salt + bytes(index))
            let aad = bytes(1) + bytes(index)
            if encrypt {
                let next = current.count == chunk ? try read(input, chunk) : Data()
                let last = next.isEmpty
                let box = try AES.GCM.seal(current, using: key, nonce: nonce, authenticating: aad + Data([last ? 1 : 0]))
                let marker: UInt32 = UInt32(box.ciphertext.count + 16) | (last ? 0x80000000 : 0)
                try output.write(contentsOf: bytes(marker))
                try output.write(contentsOf: box.ciphertext)
                try output.write(contentsOf: box.tag)
                if last { break }
                current = next
            } else {
                let prefix = try read(input, 4)
                guard prefix.count == 4 else { throw CryptoFailure() }
                let marker = number(prefix)
                let last = marker & 0x80000000 != 0
                let count = Int(marker & 0x7fffffff)
                guard (16...(chunk + 16)).contains(count) else { throw CryptoFailure() }
                let sealed = try read(input, count)
                guard sealed.count == count else { throw CryptoFailure() }
                let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
                let plain = try AES.GCM.open(box, using: key, authenticating: aad + Data([last ? 1 : 0]))
                try output.write(contentsOf: plain)
                if last {
                    guard try read(input, 1).isEmpty else { throw CryptoFailure() }
                    break
                }
            }
            guard index < UInt32.max else { throw CryptoFailure() }
            index += 1
        }
        try output.close()
        success = true
    }
}

