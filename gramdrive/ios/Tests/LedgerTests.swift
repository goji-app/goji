import Foundation
import XCTest
@testable import GramDrive

final class LedgerTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1000)
    private func sample() -> Receipt {
        Receipt(owner: UUID().uuidString, album: "A", name: "Paris", asset: "001", stamp: "v1",
                topic: 17, message: 100)
    }

    func testTwoIndependentScans() {
        var item = sample()
        XCTAssertEqual(item.reconcile(selected: true, complete: true, missing: true, now: time), .persist)
        XCTAssertEqual(item.reconcile(selected: true, complete: true, missing: true, now: time.addingTimeInterval(59)), .keep)
        XCTAssertEqual(item.reconcile(selected: true, complete: true, missing: true, now: time.addingTimeInterval(60)), .remove)
    }

    func testPartialAccessDeselectionAndReappearanceCancelRemoval() {
        for (selected, complete, missing) in [(true, false, true), (false, true, true), (true, true, false)] {
            var item = sample()
            item.missingSince = time
            let later = time.addingTimeInterval(120)
            XCTAssertEqual(item.reconcile(selected: selected, complete: complete, missing: missing, now: later), .persist)
            XCTAssertNil(item.missingSince)
            XCTAssertEqual(item.reconcile(selected: true, complete: true, missing: true, now: later), .persist)
        }
    }

    func testUnconfirmedUploadsAndForeignFilenamesAreNeverDeleted() {
        var item = sample()
        item.message = nil
        item.missingSince = time
        XCTAssertEqual(item.reconcile(selected: true, complete: true, missing: true, now: time.addingTimeInterval(120)), .keep)
        let id = UUID().uuidString
        var http = Receipt(owner: id, album: "A", name: "Paris", asset: "001", stamp: "v1", topic: 0)
        http.filename = UUID().uuidString + ".heic"
        XCTAssertFalse(http.confirmed)
        http.filename = id + ".jpg/other"
        XCTAssertFalse(http.confirmed)
        http.filename = id + ".heic"
        XCTAssertTrue(http.confirmed)
    }

    func testRestartScopesAndCorruptReceipt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ledger = try BackupLedger(destination: "abc", directory: directory)
        var item = sample()
        item.missingSince = time
        try ledger.write(item)
        var restarted = try BackupLedger(destination: "abc", directory: directory)
        XCTAssertEqual(restarted.records[item.owner]?.missingSince, time)
        XCTAssertTrue(try BackupLedger(destination: "def", directory: directory).records.isEmpty)
        try restarted.forget(item)
        XCTAssertTrue(try BackupLedger(destination: "abc", directory: directory).records.isEmpty)
        try Data("invalid".utf8).write(to: ledger.folder.appendingPathComponent("invalid.json"))
        XCTAssertThrowsError(try BackupLedger(destination: "abc", directory: directory))
        XCTAssertThrowsError(try BackupLedger(destination: "../x", directory: directory))
    }
}
