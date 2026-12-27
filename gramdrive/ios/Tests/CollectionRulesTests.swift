import XCTest
@testable import GramDrive

final class CollectionRulesTests: XCTestCase {
    func testEveryFileHasOnePrimaryCollection() {
        for mask in 0..<16 {
            let hidden = mask & 1 != 0
            let archived = mask & 2 != 0
            let trashed = mask & 4 != 0
            let favorite = mask & 8 != 0
            let found = ["","hidden","archived","trash","favorites"].filter {
                CollectionRules.visible(hidden:hidden,archived:archived,trashed:trashed,favorite:favorite,section:$0)
            }
            if trashed { XCTAssertEqual(found,["trash"]) }
            else if hidden { XCTAssertEqual(found,["hidden"]) }
            else if archived { XCTAssertEqual(found,["archived"]) }
            else { XCTAssertEqual(found,favorite ? ["","favorites"] : [""]) }
        }
    }

    func testReservedOrUnsafeNames() {
        for bad in ["","..","  ","a/b","a:b","TELEDRIVE.KEYBACKUP","teledrive.folders.json","a\u{0}b",String(repeating:"я",count:128)] {
            XCTAssertFalse(CollectionRules.validName(bad))
        }
        XCTAssertTrue(CollectionRules.validName("Поездка 2026 🏔.heic"))
    }
}
