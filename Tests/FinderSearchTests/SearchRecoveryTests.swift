import Foundation
import XCTest
@testable import FinderSearch

final class SearchRecoveryTests: XCTestCase {
    func testAbsentHoldDoesNotBlockSearch() {
        XCTAssertNil(Engine.recoveryHoldReason(home: "/does-not-exist/fsearch-test"))
    }
    func testExistingRecoveryHoldPreventsSearchRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let marker = root.appendingPathComponent(".local/state/automation-run/paused/fsearch")
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: marker)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(Engine.recoveryHoldReason(home: root.path)?.contains("paused") == true)
    }
}
