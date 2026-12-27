import XCTest
import CryptoKit
@testable import GramDrive

final class FilePartsTests: XCTestCase {
    let key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))

    func testAndroidLimits() throws {
        for premium in [false,true] {
            let cap = FileParts.regular * (premium ? 2 : 1)
            XCTAssertFalse(FileParts.split(cap,premium:premium,encrypted:false))
            XCTAssertTrue(FileParts.split(cap+1,premium:premium,encrypted:false))
            XCTAssertTrue(FileParts.split(cap,premium:premium,encrypted:true))
            XCTAssertFalse(FileParts.split(cap-1048576,premium:premium,encrypted:true))
        }
        let exact = try FileParts(size:FileParts.unit*4)
        XCTAssertEqual(exact.count,4)
        XCTAssertEqual(exact.length(3),FileParts.unit)
    }

    // JVM FileParts and StreamCrypto, key 00...1f. Offsets refer to plaintext.
    func testAndroidManifest() throws {
        let wire = "xCVx+02td80wbZz/rpf7B/N8A++IFanTiWax/RRCzLFqiV6DrPcQacpl5HsZg8vP0xqnl5cLFpw8CdCm45TSat4rOtMMsuP3mVKCwS7iSox/b3DWDH0VU6lpFdJabneBLMp5TiMl"
        let bytes = try DriveFormat.decodePayload(wire,key:key)
        let m = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        let parts = try FileParts(size:2147483679)
        XCTAssertEqual(try parts.index(m),4)
        XCTAssertEqual(parts.length(4),31)
        XCTAssertEqual(parts.offset(4),2147483648)
        for field in ["ps","po","pi","s","pc","v"] {
            var broken = m
            broken[field] = -1
            XCTAssertThrowsError(try parts.index(broken))
        }
        XCTAssertEqual(try parts.index(["s":2147483679,"v":2,"pc":5,"ps":536870912]),0)
    }

    func testJoinAndroidEncryptedParts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let parts = try FileParts(size:11,width:5)
        let output = root.appendingPathComponent("all")
        let chunks = ["VERFMQFoAw1cpY5cyoAAABWtzGvqvUM41sgbpMk8+VlV5vfa0oM=",
                      "VERFMQGf4X6ZCIxD84AAABV5AfdECgRVZWzzL0jsQexusDcp+4c=",
                      "VERFMQGSRNbUz7LMP4AAABEhEJ6QHYKEKc/qK6RoEna4Qg=="]
        for (i,str) in chunks.enumerated() {
            let raw = root.appendingPathComponent("cipher\(i)")
            let plain = root.appendingPathComponent("plain\(i)")
            try XCTUnwrap(Data(base64Encoded:str)).write(to:raw)
            try DriveFormat.transform(raw,to:plain,key:key,encrypt:false)
            if i == 1 { XCTAssertThrowsError(try parts.copy(2,from:plain,to:output,joining:true)) }
            try parts.copy(i,from:plain,to:output,joining:true)
            XCTAssertThrowsError(try parts.copy(i,from:plain,to:output,joining:true))
        }
        XCTAssertEqual(try Data(contentsOf:output),Data("firstsecond".utf8))
    }

    func testResumeAndTruncation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = root.appendingPathComponent("source")
        let result = root.appendingPathComponent("result")
        let bytes = Data(repeating:123,count:2097159)
        try bytes.write(to:source)
        let parts = try FileParts(size:Int64(bytes.count),width:1048577)
        for i in 0..<parts.count {
            let url = root.appendingPathComponent("p\(i)")
            try parts.copy(i,from:source,to:url,joining:false)
            if i == 1 {
                XCTAssertThrowsError(try parts.copy(i,from:source,to:result,joining:true))
                XCTAssertEqual(try Data(contentsOf:result).count,1048577)
            }
            try parts.copy(i,from:url,to:result,joining:true)
        }
        XCTAssertEqual(try FileParts.hash(source),try FileParts.hash(result))
    }
}
