import XCTest
import CryptoKit
@testable import GramDrive

final class DriveCryptoTests: XCTestCase {
    // Produced by the project's JVM KeyBackupCodec.encode, StreamCrypto.encryptBytes
    // and StreamCrypto.encryptStream with the fixture key 00 01 ... 1f.
    private let backup = "VERLQgIBAAknwMw+zIqi30xMYLaqyExiRhUABGhpbnRgsnfsASkH9USQcrGt2+D4dtqCwkR43ib9MX1SNBHrDrK+ks+m/Bg6BbJPc0I0shbkJdQt5yZ6iEwcAkM="
    private let payload = "F/rDYNF4XGVlK/ZtbShJX+UmKKVW69VD76fbmbGeCOd/4sJRrQU0RXazDpj84AcE3J0="
    private let stream = "VERFMQGLJA+/VYOA0oAAABrUueB1tkVd+BFtr5ONDbEXnHpWaSm3COx+Rg=="
    private let key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))

    func testAndroidKeyAndManifest() throws {
        let bytes = try XCTUnwrap(Data(base64Encoded: backup))
        let item = try DriveFormat.Backup(bytes)
        XCTAssertTrue(item.own)
        XCTAssertEqual(item.hint, "hint")
        XCTAssertThrowsError(try item.recover("wrong"))
        let actual = try item.recover("Пароль😀")
        XCTAssertEqual(actual, key)
        let json = try DriveFormat.decodePayload(payload, key: actual)
        XCTAssertEqual(String(decoding: json, as: UTF8.self), #"{"n":"a.jpg","e":true}"#)
        let encoded = try DriveFormat.encodePayload(json, key: actual)
        XCTAssertEqual(try DriveFormat.decodePayload(encoded, key: key), json)
        var legacy = bytes
        legacy.remove(at: 5)
        legacy[4] = 1
        let v1 = try DriveFormat.Backup(legacy)
        XCTAssertFalse(v1.own)
        XCTAssertEqual(try v1.recover("Пароль😀"), key)
        XCTAssertThrowsError(try DriveFormat.Backup(Data(bytes.dropLast())))
        XCTAssertThrowsError(try DriveFormat.Backup(Data()))
    }

    func testExportMatchesAndroidVersionTwoLayout() throws {
        let password = "Пароль😀-для-теста"
        let first = try DriveFormat.Backup.exportOwn(key, password: password)
        let second = try DriveFormat.Backup.exportOwn(key, password: password)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.count, 88)
        XCTAssertEqual(Array(first.prefix(10)), [0x54, 0x44, 0x4b, 0x42, 2, 1, 0, 9, 0x27, 0xc0])
        XCTAssertEqual(Array(first[26..<28]), [0, 0])
        let item = try DriveFormat.Backup(first)
        XCTAssertTrue(item.own)
        XCTAssertEqual(try item.recover(password), key)
        var corrupt = first
        corrupt[87] ^= 1
        XCTAssertThrowsError(try DriveFormat.Backup(corrupt).recover(password))
    }

    func testAndroidStreamAndInvalidFrames() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source")
        let plain = dir.appendingPathComponent("plain")
        let bytes = try XCTUnwrap(Data(base64Encoded: stream))
        try bytes.write(to: source)
        try DriveFormat.transform(source, to: plain, key: key, encrypt: false)
        XCTAssertEqual(try Data(contentsOf: plain), Data("GramDrive!".utf8))
        XCTAssertThrowsError(try DriveFormat.transform(source, to: plain, key: key, encrypt: false))
        XCTAssertEqual(try Data(contentsOf: plain), Data("GramDrive!".utf8))
        try FileManager.default.removeItem(at: plain)
        var altered = bytes
        altered[18] ^= 1
        for invalid in [altered, Data(bytes.dropLast()), bytes + Data([0]), Data()] {
            try invalid.write(to: source)
            XCTAssertThrowsError(try DriveFormat.transform(source, to: plain, key: key, encrypt: false))
            XCTAssertFalse(FileManager.default.fileExists(atPath: plain.path))
        }
    }

    func testRoundTripAtFrameBoundaries() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source")
        for size in [0, 1, DriveFormat.chunk - 1, DriveFormat.chunk, DriveFormat.chunk + 1, DriveFormat.chunk * 2] {
            let data = Data(repeating: 47, count: size)
            try data.write(to: source)
            let encrypted = dir.appendingPathComponent("sealed-\(size)")
            let restored = dir.appendingPathComponent("restored-\(size)")
            try DriveFormat.transform(source, to: encrypted, key: key, encrypt: true)
            let count = max(1, (size + DriveFormat.chunk - 1) / DriveFormat.chunk)
            XCTAssertEqual(try Data(contentsOf: encrypted).count, 13 + size + count * 20)
            try DriveFormat.transform(encrypted, to: restored, key: key, encrypt: false)
            XCTAssertEqual(try Data(contentsOf: restored), data)
        }
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }
}
