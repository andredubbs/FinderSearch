import XCTest

@testable import FinderSearch

/// Wording the Storage window shows: counts agree with their nouns, and the
/// moved-to-Trash report says what actually moved.
final class StorageCopyTests: XCTestCase {
    func testCountedUsesSingularOnlyForOne() {
        XCTAssertEqual(counted(0, "item"), "0 items")
        XCTAssertEqual(counted(1, "item"), "1 item")
        XCTAssertEqual(counted(2, "item"), "2 items")
        XCTAssertEqual(counted(1, "Item"), "1 Item")
        XCTAssertEqual(counted(1_204, "changed folder"), "\(1_204.formatted()) changed folders")
        XCTAssertEqual(counted(3, "child", "children"), "3 children")
    }

    func testMovedMessageAgreesWithTheCount() {
        let one = DiskUsageModel.movedMessage(moved: 1, of: 1, bytes: 12_000_000)
        XCTAssertTrue(one.hasPrefix("Moved 1 item to the Trash ("), one)
        XCTAssertTrue(one.hasSuffix("Edit ▸ Undo puts it back."), one)
        XCTAssertFalse(one.contains("items"), one)

        let some = DiskUsageModel.movedMessage(moved: 2, of: 3, bytes: 4_000_000_000)
        XCTAssertTrue(some.hasPrefix("Moved 2 of 3 items to the Trash ("), some)
        XCTAssertTrue(some.hasSuffix("puts them back."), some)

        XCTAssertEqual(DiskUsageModel.movedMessage(moved: 0, of: 2, bytes: 0), "Nothing was moved to the Trash.")
    }
}
