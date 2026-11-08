import XCTest
@testable import FinderSearch

/// How rules, your decisions and Levo's findings combine into one label, and
/// what may go in the cleanup basket.
final class StorageReviewTests: XCTestCase {
    private struct Spec {
        let path: String
        let parent: Int?
        var rule: StorageRule? = nil
        var bytes: UInt64 = 1_000
        var kind: DiskUsageNode.Kind = .entry
        var subtree: StorageMarkers = []
        var isDirectory = true
    }

    /// Builds a snapshot from specs in id order; parent totals are not rolled up
    /// because labels never read them.
    private func snapshot(_ specs: [Spec]) -> DiskUsageSnapshot {
        var nodes: [DiskUsageNode] = specs.enumerated().map { index, spec in
            DiskUsageNode(
                id: index, parentID: spec.parent, path: spec.path,
                name: (spec.path as NSString).lastPathComponent, isDirectory: spec.isDirectory,
                logicalBytes: spec.bytes, allocatedBytes: spec.bytes, children: [], kind: spec.kind,
                subtreeMarkers: spec.subtree, ruleID: spec.rule?.id ?? 0, inode: UInt64(index + 100))
        }
        for (index, spec) in specs.enumerated() {
            if let parent = spec.parent {
                nodes[parent] = DiskUsageNode(
                    id: parent, parentID: nodes[parent].parentID, path: nodes[parent].path,
                    name: nodes[parent].name, isDirectory: true,
                    logicalBytes: nodes[parent].logicalBytes,
                    allocatedBytes: nodes[parent].allocatedBytes,
                    children: nodes[parent].children + [index], kind: nodes[parent].kind,
                    subtreeMarkers: nodes[parent].subtreeMarkers, ruleID: nodes[parent].ruleID,
                    inode: nodes[parent].inode)
            }
        }
        return DiskUsageSnapshot(
            nodes: nodes, rootID: 0, rootPath: specs[0].path, scannedEntries: nodes.count - 1,
            skippedEntries: 0, issues: [], capacityBytes: nil, availableBytes: nil)
    }

    private func review(
        _ specs: [Spec], decisions: [String: StorageVerdict] = [:], levo: [LevoFinding] = []
    ) -> StorageReview {
        StorageReview(
            snapshot: snapshot(specs),
            decisions: decisions.mapValues { StorageDecision(verdict: $0, decidedAt: Date()) },
            levo: Dictionary(uniqueKeysWithValues: levo.map { ($0.path, $0) }))
    }

    private let home = "/Users/test"

    func testStrictlyProtectedFolderWinsOverRulesInside() {
        let review = review([
            Spec(path: home, parent: nil),
            Spec(path: home + "/tool", parent: 0),
            Spec(path: home + "/tool/logs", parent: 1, rule: StorageRules.logs),
            Spec(path: home + "/tool/logs/__pycache__", parent: 2, rule: StorageRules.pythonBytecode),
        ])
        let label = review.label(for: 3)
        XCTAssertEqual(label?.verdict, .keep)
        XCTAssertTrue(label?.isInherited == true)
        XCTAssertNotNil(review.removalBlocker(for: 3))
        XCTAssertEqual(review.candidates(), [])
    }

    func testSoftProtectionAllowsOnlyRebuildableFolders() {
        let review = review([
            Spec(path: home, parent: nil),
            Spec(path: home + "/Documents", parent: 0, rule: StorageRules.personalFiles),
            Spec(path: home + "/Documents/app/node_modules", parent: 1, rule: StorageRules.nodeModules),
            Spec(path: home + "/Documents/thing", parent: 1, rule: StorageRules.appCache),
            Spec(path: home + "/Documents/notes.txt", parent: 1, isDirectory: false),
        ])
        XCTAssertEqual(review.label(for: 2)?.verdict, .removable)
        XCTAssertEqual(review.label(for: 3)?.verdict, .keep, "A cache inside your files follows the folder")
        XCTAssertEqual(review.label(for: 4)?.verdict, .keep)
        XCTAssertEqual(review.candidates(), [2])
    }

    func testYourKeepProtectsEverythingInside() {
        let review = review(
            [
                Spec(path: home, parent: nil),
                Spec(path: home + "/research", parent: 0),
                Spec(path: home + "/research/target", parent: 1, rule: StorageRules.cargoTarget),
            ], decisions: [home + "/research": .keep])
        XCTAssertEqual(review.label(for: 2)?.verdict, .keep)
        XCTAssertEqual(review.label(for: 2)?.source, .inherited(path: home + "/research", byYou: true))
        XCTAssertEqual(review.candidates(), [])
    }

    func testKeepInsideBlocksTheFolderAround() {
        let review = review(
            [
                Spec(path: home, parent: nil),
                Spec(path: home + "/Library/Caches/app", parent: 0, rule: StorageRules.appCache),
                Spec(path: home + "/Library/Caches/app/receipts", parent: 1),
            ], decisions: [home + "/Library/Caches/app/receipts": .keep])
        XCTAssertNotNil(review.removalBlocker(for: 1))
        XCTAssertEqual(review.label(for: 2)?.verdict, .keep)
    }

    func testRemovableFolderWithProtectedDataInsideIsHeld() {
        let review = review([
            Spec(path: home, parent: nil),
            Spec(
                path: home + "/Library/Caches/editor", parent: 0, rule: StorageRules.appCache,
                subtree: [.containsProtected]),
            Spec(path: home + "/Library/Caches/editor/logs", parent: 1, rule: StorageRules.logs),
            Spec(path: home + "/Library/Caches/editor/blobs", parent: 1),
        ])
        XCTAssertEqual(review.label(for: 1)?.verdict, .hold)
        XCTAssertEqual(review.label(for: 1)?.source, .containsProtected)
        XCTAssertEqual(review.label(for: 2)?.verdict, .keep)
        XCTAssertEqual(review.label(for: 3)?.verdict, .removable, "The parts that can go still can")
        XCTAssertEqual(review.candidates(), [], "Only rule or decision owners are listed; open the folder for its parts")
    }

    func testYourOKToRemoveMakesAnUnlabelledFolderACandidate() {
        let specs = [
            Spec(path: home, parent: nil),
            Spec(path: home + "/old-export", parent: 0, bytes: 5_000),
        ]
        XCTAssertNil(review(specs).label(for: 1))
        XCTAssertNotNil(review(specs).removalBlocker(for: 1), "Unlabelled is never offered")
        let decided = review(specs, decisions: [home + "/old-export": .removable])
        XCTAssertEqual(decided.label(for: 1)?.source, .you)
        XCTAssertEqual(decided.candidates(), [1])
    }

    func testCandidatesAreTopMostAndLargestFirst() {
        let review = review([
            Spec(path: home, parent: nil),
            Spec(path: home + "/Library/Developer/Xcode/DerivedData", parent: 0, rule: StorageRules.derivedData, bytes: 10_000),
            Spec(path: home + "/Library/Developer/Xcode/DerivedData/x/__pycache__", parent: 1, rule: StorageRules.pythonBytecode),
            Spec(path: home + "/web/node_modules", parent: 0, rule: StorageRules.nodeModules, bytes: 50_000),
            Spec(path: home + "/web/x", parent: 0, kind: .smallFiles),
        ])
        XCTAssertEqual(review.candidates(), [3, 1])
        XCTAssertNotNil(review.removalBlocker(for: 4), "Grouped small files are never offered")
        XCTAssertNotNil(review.removalBlocker(for: 0), "The scan root is never offered")
    }

    func testLevoRemovalsTheReviewKeepsAreReported() {
        let history = home + "/.claude/projects"
        let review = review(
            [
                Spec(path: home, parent: nil),
                Spec(path: home + "/.claude", parent: 0),
                Spec(path: history, parent: 1, rule: StorageRules.conversationHistory),
                Spec(path: history + "/session-a", parent: 2),
                Spec(path: home + "/web", parent: 0),
                Spec(path: home + "/web/node_modules", parent: 4, rule: StorageRules.nodeModules),
            ],
            levo: [
                LevoFinding(
                    path: history + "/session-a", recommendation: "remove", title: "a sessions",
                    group: "Agent and editor history", comesBack: "gone", selected: true),
                LevoFinding(
                    path: home + "/web/node_modules", recommendation: "remove", title: "deps",
                    group: "Project dependencies", comesBack: "rebuilds", selected: true),
                LevoFinding(
                    path: home + "/elsewhere", recommendation: "remove", title: "x", group: "",
                    comesBack: "gone", selected: false),
            ])
        let result = review.levoDisagreements()
        XCTAssertEqual(result.rows.map(\.id), [3])
        XCTAssertEqual(result.outsideScan, 1)
        XCTAssertEqual(review.levoFinding(for: 5)?.comesBack, "rebuilds")
    }

    func testDataVolumePathsMatchNormalPaths() {
        let data = DiskUsageRoots.dataVolumePath
        let review = review(
            [
                Spec(path: data, parent: nil),
                Spec(path: data + "/Users", parent: 0),
                Spec(path: data + "/Users/test", parent: 1),
            ], decisions: ["/Users/test": .keep])
        XCTAssertEqual(review.nodeID(forLogicalPath: "/Users/test"), 2)
        XCTAssertEqual(review.label(for: 2)?.source, .you)
    }

    @MainActor func testDecisionsPersistAndRefuseToOverwriteUnreadableFile() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("storage-decisions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = StorageDecisionStore(fileURL: file)
        store.set(.keep, for: "/Users/test/research")
        XCTAssertEqual(StorageDecisionStore(fileURL: file).decisions["/Users/test/research"]?.verdict, .keep)
        store.set(nil, for: "/Users/test/research")
        XCTAssertTrue(StorageDecisionStore(fileURL: file).decisions.isEmpty)

        try Data("not json".utf8).write(to: file)
        let broken = StorageDecisionStore(fileURL: file)
        XCTAssertNotNil(broken.error)
        broken.set(.hold, for: "/x")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not json")
    }

    func testLevoImportReadsItsDatabase() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("levo-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        task.arguments = [
            file.path,
            """
            CREATE TABLE items (path TEXT PRIMARY KEY, size INTEGER, newest REAL, files INTEGER, agent TEXT, verified TEXT, judged_at REAL);
            INSERT INTO items (path, verified) VALUES ('/Users/test/a', '{"recommendation":"remove","title":"A","group":"Build output","comesBack":"rebuilds","smartlySelected":true}');
            INSERT INTO items (path, verified) VALUES ('/Users/test/b', NULL);
            """,
        ]
        try task.run()
        task.waitUntilExit()
        let findings = try LevoImport.load(from: file)
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings["/Users/test/a"]?.selected, true)
        XCTAssertEqual(findings["/Users/test/a"]?.group, "Build output")
        XCTAssertThrowsError(try LevoImport.load(from: file.appendingPathExtension("missing")))
    }
}
