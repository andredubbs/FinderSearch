import Darwin
import XCTest
@testable import FinderSearch

/// Scanner behaviour the Storage review depends on: clone-aware totals, bounded
/// node counts, and rules matched against the scanned tree.
final class StorageScanTests: XCTestCase {
    private func fixture() throws -> URL {
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(FileManager.default.temporaryDirectory.path, &resolved))
        let root = URL(fileURLWithPath: String(cString: resolved))
            .appendingPathComponent("FinderSearch-storage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ url: URL, bytes: Int) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Varied content so APFS cannot store it as a sparse or compressed file.
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { raw in
            for index in 0..<bytes { raw[index] = UInt8(truncatingIfNeeded: index &* 2654435761 >> 7) }
        }
        try data.write(to: url)
    }

    private func scan(_ root: URL, _ options: DiskScanOptions) async throws -> DiskUsageSnapshot {
        try await DiskUsageScanner.scan(
            root: root, control: DiskScanControl(), options: options, progress: { _ in })
    }

    private func node(_ snapshot: DiskUsageSnapshot, _ path: String) throws -> DiskUsageNode {
        try XCTUnwrap(snapshot.nodes.first { $0.path == path && $0.kind != .smallFiles }, path)
    }

    func testFullClonesCountTheirBlocksOnce() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("a/original.bin")
        let copy = root.appendingPathComponent("b/copy.bin")
        try write(original, bytes: 400_000)
        try FileManager.default.createDirectory(
            at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard clonefile(original.path, copy.path, 0) == 0 else {
            throw XCTSkip("Volume does not support clones (errno \(errno))")
        }
        let snapshot = try await scan(root, .exact)
        let first = try node(snapshot, original.path)
        let second = try node(snapshot, copy.path)
        XCTAssertEqual(first.sharing, .cloneOriginal)
        XCTAssertEqual(second.sharing, .cloneCopy)
        XCTAssertEqual(second.allocatedBytes, 0, "A full clone's blocks are counted once")
        XCTAssertEqual(second.logicalBytes, 400_000, "Each copy still holds its content")
        let root0 = snapshot.nodes[0]
        XCTAssertLessThan(root0.allocatedBytes, 2 * first.allocatedBytes)
        XCTAssertEqual(root0.logicalBytes, 800_000)
    }

    func testSmallFilesAreGroupedWithoutChangingTotals() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<10 { try write(root.appendingPathComponent("small-\(index).txt"), bytes: 3_000) }
        try write(root.appendingPathComponent("big.bin"), bytes: 300_000)
        let exact = try await scan(root, .exact)
        var options = DiskScanOptions.exact
        options.foldFilesBelow = 100_000
        let grouped = try await scan(root, options)

        XCTAssertEqual(grouped.nodes[0].allocatedBytes, exact.nodes[0].allocatedBytes)
        XCTAssertEqual(grouped.nodes[0].logicalBytes, exact.nodes[0].logicalBytes)
        XCTAssertEqual(grouped.scannedEntries, exact.scannedEntries)
        XCTAssertEqual(grouped.nodes.count, 3, "root, big.bin and one group")
        let group = try XCTUnwrap(grouped.nodes.first { $0.kind == .smallFiles })
        XCTAssertEqual(group.descendantCount, 10)
        XCTAssertEqual(group.name, "10 smaller files")
        XCTAssertEqual(group.logicalBytes, 30_000)
        XCTAssertEqual(grouped.nodes[0].descendantCount, 11)
    }

    func testSmallFoldersCollapseButKeepTheirTotals() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root.appendingPathComponent("tiny/one/a.txt"), bytes: 2_000)
        try write(root.appendingPathComponent("tiny/two/b.txt"), bytes: 2_000)
        try write(root.appendingPathComponent("large/c.bin"), bytes: 600_000)
        let exact = try await scan(root, .exact)
        var options = DiskScanOptions.exact
        options.collapseFoldersBelow = 100_000
        let collapsed = try await scan(root, options)

        XCTAssertEqual(collapsed.nodes[0].allocatedBytes, exact.nodes[0].allocatedBytes)
        let tiny = try node(collapsed, root.appendingPathComponent("tiny").path)
        XCTAssertEqual(tiny.kind, .collapsed)
        XCTAssertTrue(tiny.children.isEmpty)
        XCTAssertEqual(tiny.descendantCount, 4, "two folders and two files")
        XCTAssertEqual(
            tiny.allocatedBytes, try node(exact, root.appendingPathComponent("tiny").path).allocatedBytes)
        XCTAssertNil(collapsed.nodes.first { $0.path.hasSuffix("/tiny/one") })
        XCTAssertNotNil(collapsed.nodes.first { $0.path.hasSuffix("/large/c.bin") })
        for (index, node) in collapsed.nodes.enumerated() {
            XCTAssertEqual(node.id, index)
            for child in node.children { XCTAssertEqual(collapsed.nodes[child].parentID, index) }
        }
    }

    func testNodeLimitStopsDescendingAndSaysSo() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<5 { try write(root.appendingPathComponent("d\(index)/f.bin"), bytes: 1_000) }
        var options = DiskScanOptions.exact
        options.maxNodes = 3
        let snapshot = try await scan(root, options)
        XCTAssertGreaterThan(snapshot.skippedEntries, 0)
        XCTAssertTrue(snapshot.issues.first?.contains("memory") == true, "\(snapshot.issues)")
    }

    func testRulesMatchFromScannedEvidence() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        try write(home.appendingPathComponent("app/package.json"), bytes: 10)
        try write(home.appendingPathComponent("app/.git/HEAD"), bytes: 10)
        try write(home.appendingPathComponent("Library/Application Support/Tool/package.json"), bytes: 10)
        try write(home.appendingPathComponent("Library/Application Support/Tool/node_modules/z.js"), bytes: 10)
        try write(home.appendingPathComponent("app/node_modules/x/index.js"), bytes: 10)
        try write(home.appendingPathComponent("loose/node_modules/y.js"), bytes: 10)
        try write(home.appendingPathComponent("Library/Caches/com.example.plain/blob"), bytes: 10)
        try write(home.appendingPathComponent("Library/Caches/com.example.state/db/store.sqlite"), bytes: 10)
        try write(home.appendingPathComponent(".claude/projects/p/s.jsonl"), bytes: 10)
        try write(home.appendingPathComponent("repo/.git/HEAD"), bytes: 10)
        try write(home.appendingPathComponent("repo/data/cache/page.html"), bytes: 10)
        try write(home.appendingPathComponent("repo/tool/logs/run.log"), bytes: 10)
        try write(home.appendingPathComponent("Backups/old/proj/__pycache__/m.pyc"), bytes: 10)
        try write(home.appendingPathComponent("app/node_modules/pino/logs/x.js"), bytes: 10)
        try write(home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-x/Logs/Build/b.xcactivitylog"), bytes: 10)

        var options = DiskScanOptions.exact
        options.classify = true
        options.home = home.path
        let snapshot = try await scan(root, options)
        func rule(_ relative: String) throws -> UInt8 {
            try node(snapshot, home.appendingPathComponent(relative).path).ruleID
        }
        XCTAssertEqual(try rule("app/node_modules"), StorageRules.nodeModules.id)
        XCTAssertEqual(try rule("loose/node_modules"), 0, "No package.json beside it: not recognised")
        XCTAssertEqual(
            try rule("Library/Application Support/Tool/node_modules"), 0,
            "An app's own packages are not offered: the app may not reinstall them")
        XCTAssertEqual(try rule("Library/Caches/com.example.plain"), StorageRules.appCache.id)
        XCTAssertEqual(try rule("Library/Caches/com.example.state"), StorageRules.cacheWithDatabase.id)
        XCTAssertEqual(try rule(".claude/projects"), StorageRules.conversationHistory.id)
        XCTAssertEqual(try rule("repo"), StorageRules.sourceProject.id)
        XCTAssertEqual(try rule("repo/data"), StorageRules.projectDataCache.id)
        XCTAssertEqual(try rule("repo/tool/logs"), StorageRules.logs.id)
        XCTAssertEqual(try rule("Backups"), StorageRules.backup.id)
        XCTAssertEqual(try rule("Backups/old/proj/__pycache__"), StorageRules.pythonBytecode.id)
        XCTAssertEqual(try rule("app/node_modules/pino/logs"), 0, "A package's logs folder is not history")
        XCTAssertEqual(
            try rule("Library/Developer/Xcode/DerivedData/App-x/Logs"), 0,
            "Xcode build logs inside DerivedData are rebuilt with it")
        XCTAssertEqual(try rule("Library/Developer/Xcode/DerivedData"), StorageRules.derivedData.id)
        let derived = try node(snapshot, home.appendingPathComponent("Library/Developer/Xcode/DerivedData").path)
        XCTAssertFalse(derived.subtreeMarkers.contains(.containsProtected))
    }
}

/// Opt-in measurement on a real folder: `STORAGE_SCAN_ROOT=/path swift test --filter StorageScanMeasure`.
final class StorageScanMeasure: XCTestCase {
    func testMeasureRealFolder() async throws {
        guard let path = ProcessInfo.processInfo.environment["STORAGE_SCAN_ROOT"] else {
            throw XCTSkip("Set STORAGE_SCAN_ROOT to measure a real scan")
        }
        let started = Date()
        let snapshot = try await DiskUsageScanner.scan(
            root: URL(fileURLWithPath: path), control: DiskScanControl(),
            options: .storage(for: URL(fileURLWithPath: path)),
            progress: { _ in })
        var rules: [UInt8: (count: Int, bytes: UInt64)] = [:]
        for node in snapshot.nodes where node.ruleID != 0 {
            rules[node.ruleID, default: (0, 0)].count += 1
            rules[node.ruleID, default: (0, 0)].bytes += node.allocatedBytes
        }
        print("MEASURE entries=\(snapshot.scannedEntries) nodes=\(snapshot.nodes.count) skipped=\(snapshot.skippedEntries) seconds=\(Int(Date().timeIntervalSince(started))) allocatedGB=\(snapshot.nodes[0].allocatedBytes / 1_000_000_000)")
        for (id, value) in rules.sorted(by: { $0.value.bytes > $1.value.bytes }) {
            print("MEASURE rule \(StorageRules.rule(id)!.title): \(value.count) folders, \(value.bytes / 1_000_000) MB (nested counted again)")
        }
    }
}
