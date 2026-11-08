import Darwin
import XCTest
@testable import FinderSearch

/// Saved scans and patching them from the folders that changed.
final class StorageBaselineTests: XCTestCase {
    private func fixture() throws -> URL {
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(FileManager.default.temporaryDirectory.path, &resolved))
        let root = URL(fileURLWithPath: String(cString: resolved))
            .appendingPathComponent("FinderSearch-baseline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ url: URL, bytes: Int) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5a, count: bytes).write(to: url)
    }

    private var options: DiskScanOptions {
        var options = DiskScanOptions.exact
        options.classify = true
        options.foldFilesBelow = 2_000
        return options
    }

    private func scan(_ root: URL, update: DiskScanUpdate? = nil) async throws -> DiskUsageSnapshot {
        try await DiskUsageScanner.scan(
            root: root, control: DiskScanControl(), options: options, update: update,
            progress: { _ in })
    }

    /// Path → (allocated, logical, descendants, rule) for comparing two scans.
    private func summary(_ snapshot: DiskUsageSnapshot) -> [String: [UInt64]] {
        var result: [String: [UInt64]] = [:]
        for node in snapshot.nodes {
            let key = node.kind == .smallFiles ? node.path + "#small" : node.path
            result[key] = [
                node.allocatedBytes, node.logicalBytes, UInt64(node.descendantCount),
                UInt64(node.ruleID), UInt64(node.children.count),
            ]
        }
        return result
    }

    private func populate(_ root: URL) throws {
        try write(root.appendingPathComponent("a/one.bin"), bytes: 50_000)
        try write(root.appendingPathComponent("a/deep/two.bin"), bytes: 20_000)
        try write(root.appendingPathComponent("a/deep/small.txt"), bytes: 100)
        try write(root.appendingPathComponent("b/three.bin"), bytes: 30_000)
        try write(root.appendingPathComponent("b/inner/four.bin"), bytes: 10_000)
        try write(root.appendingPathComponent("c/__pycache__/m.pyc"), bytes: 5_000)
    }

    func testCodecRoundTripsASnapshot() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(root)
        let snapshot = try await scan(root)
        let header = StorageBaseline.Header(
            rootPath: snapshot.rootPath, eventID: 42, journalID: "J", scannedAt: Date(),
            settingsKey: StorageBaseline.settingsKey(options), scannedEntries: snapshot.scannedEntries,
            skippedEntries: snapshot.skippedEntries, issues: snapshot.issues,
            capacityBytes: snapshot.capacityBytes, availableBytes: snapshot.availableBytes)
        let data = try StorageBaselineCodec.encode(StorageBaseline(header: header, snapshot: snapshot))
        let decoded = try StorageBaselineCodec.decode(data)
        XCTAssertEqual(decoded.header.eventID, 42)
        XCTAssertEqual(summary(decoded.snapshot), summary(snapshot))
        XCTAssertEqual(decoded.snapshot.nodes.map(\.path), snapshot.nodes.map(\.path))
        XCTAssertEqual(decoded.snapshot.nodes.map(\.children), snapshot.nodes.map(\.children))
        XCTAssertThrowsError(try StorageBaselineCodec.decode(data.prefix(40)))
    }

    func testPatchingChangedFoldersMatchesAFullScan() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(root)
        let baseline = try await scan(root)

        // Change one deep folder, add one, remove one.
        try write(root.appendingPathComponent("a/deep/new.bin"), bytes: 70_000)
        try write(root.appendingPathComponent("d/added.bin"), bytes: 9_000)
        try FileManager.default.removeItem(at: root.appendingPathComponent("b/inner"))
        let changes = StorageChangeSet(
            dirty: [root.path, root.appendingPathComponent("a/deep").path,
                    root.appendingPathComponent("b").path])

        let patched = try await scan(root, update: DiskScanUpdate(baseline: baseline, changes: changes))
        let fresh = try await scan(root)
        XCTAssertEqual(summary(patched), summary(fresh))
        XCTAssertEqual(patched.scannedEntries, fresh.scannedEntries)
        for (index, node) in patched.nodes.enumerated() {
            XCTAssertEqual(node.id, index)
            for child in node.children { XCTAssertEqual(patched.nodes[child].parentID, index) }
        }
    }

    func testUnchangedFoldersAreCopiedNotRead() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(root)
        let baseline = try await scan(root)
        // Changed on disk, but not reported: the patch must trust the saved scan here,
        // which proves untouched folders are not listed again.
        try write(root.appendingPathComponent("b/three.bin"), bytes: 90_000)
        try write(root.appendingPathComponent("a/deep/new.bin"), bytes: 70_000)
        let changes = StorageChangeSet(dirty: [root.appendingPathComponent("a/deep").path])
        let patched = try await scan(root, update: DiskScanUpdate(baseline: baseline, changes: changes))
        let b = try XCTUnwrap(patched.nodes.first { $0.path == root.appendingPathComponent("b").path })
        let savedB = try XCTUnwrap(baseline.nodes.first { $0.path == b.path })
        XCTAssertEqual(b.logicalBytes, savedB.logicalBytes, "b was not reported, so it is copied")
        XCTAssertNotNil(patched.nodes.first { $0.path.hasSuffix("/a/deep/new.bin") })
    }

    func testSubtreeEventsRereadTheWholeFolder() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(root)
        let baseline = try await scan(root)
        try write(root.appendingPathComponent("b/inner/deeper/five.bin"), bytes: 40_000)
        let changes = StorageChangeSet(fullScan: [root.appendingPathComponent("b").path])
        let patched = try await scan(root, update: DiskScanUpdate(baseline: baseline, changes: changes))
        let fresh = try await scan(root)
        XCTAssertEqual(summary(patched), summary(fresh))
    }

    func testUnreadableChangedFolderKeepsItsSavedSize() async throws {
        let root = try fixture()
        let locked = root.appendingPathComponent("b")
        defer {
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        try populate(root)
        let baseline = try await scan(root)
        // Like ~/Library/Messages without Full Disk Access: reported as changed, but
        // opening it is refused. The update must not record it as empty.
        XCTAssertEqual(chmod(locked.path, 0o000), 0)
        let changes = StorageChangeSet(
            dirty: [locked.path], fullScan: [locked.appendingPathComponent("inner").path])
        let patched = try await scan(root, update: DiskScanUpdate(baseline: baseline, changes: changes))
        let savedB = try XCTUnwrap(baseline.nodes.first { $0.path == locked.path })
        let b = try XCTUnwrap(patched.nodes.first { $0.path == locked.path })
        XCTAssertEqual(b.allocatedBytes, savedB.allocatedBytes)
        XCTAssertEqual(b.logicalBytes, savedB.logicalBytes)
        XCTAssertNotNil(patched.nodes.first { $0.path == locked.path + "/inner/four.bin" })
        XCTAssertEqual(patched.nodes[0].logicalBytes, baseline.nodes[0].logicalBytes)
        XCTAssertTrue(patched.issues.contains { $0.contains("could not be re-read") }, "\(patched.issues)")
        // chmod gives EACCES, which Full Disk Access would not fix, so no such hint.
        XCTAssertFalse(patched.issues.contains { $0.contains("Full Disk Access") }, "\(patched.issues)")

        // A full scan has nothing saved to fall back on and says so.
        let fresh = try await scan(root)
        let freshB = try XCTUnwrap(fresh.nodes.first { $0.path == locked.path })
        XCTAssertEqual(freshB.logicalBytes, 0)
        XCTAssertTrue(fresh.issues.contains { $0.contains(locked.path) })
    }

    func testDeletedChangedFolderIsDropped() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(root)
        let baseline = try await scan(root)
        try FileManager.default.removeItem(at: root.appendingPathComponent("b/inner"))
        let changes = StorageChangeSet(dirty: [root.appendingPathComponent("b/inner").path])
        let patched = try await scan(root, update: DiskScanUpdate(baseline: baseline, changes: changes))
        let inner = patched.nodes.first { $0.path == root.appendingPathComponent("b/inner").path }
        XCTAssertEqual(inner?.logicalBytes ?? 0, 0)
        XCTAssertNil(patched.nodes.first { $0.path.hasSuffix("/b/inner/four.bin") })
    }

    func testChangeIndexFindsChangesBelowAFolder() {
        let index = StorageChangeIndex(
            StorageChangeSet(dirty: ["/Users/x/a/b", "/Users/x/ab"], fullScan: ["/Users/y"]))
        XCTAssertTrue(index.affects("/Users/x/a"))
        XCTAssertTrue(index.affects("/Users/x/a/b"))
        XCTAssertFalse(index.affects("/Users/x/a/c"))
        XCTAssertTrue(index.affects("/Users/x"))
        XCTAssertTrue(index.affects("/Users/y/z"), "inside a whole-tree rescan")
        XCTAssertFalse(index.affects("/Users/z"))
    }

    func testStoreKeepsOneFilePerRoot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("baselines-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StorageBaselineStore(directory: directory)
        let node = DiskUsageNode(
            id: 0, parentID: nil, path: "/x", name: "x", isDirectory: true, logicalBytes: 1,
            allocatedBytes: 2, children: [], inode: 9)
        let snapshot = DiskUsageSnapshot(
            nodes: [node], rootID: 0, rootPath: "/x", scannedEntries: 0, skippedEntries: 0,
            issues: [], capacityBytes: nil, availableBytes: nil)
        let header = StorageBaseline.Header(
            rootPath: "/x", eventID: 7, journalID: nil, scannedAt: Date(), settingsKey: "k",
            scannedEntries: 0, skippedEntries: 0, issues: [], capacityBytes: nil, availableBytes: nil)
        try store.save(StorageBaseline(header: header, snapshot: snapshot))
        XCTAssertEqual(store.load(rootPath: "/x")?.header.eventID, 7)
        XCTAssertNil(store.load(rootPath: "/y"))
        store.remove(rootPath: "/x")
        XCTAssertNil(store.load(rootPath: "/x"))
    }

    /// Real event history: changes after a recorded event id are reported for their folder.
    func testEventHistoryReportsChangedFolders() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(root)
        let journal = StorageChanges.journalID(for: root.path)
        try XCTSkipIf(journal == nil, "No event journal for this volume")
        // Let events from creating the fixture reach the journal before recording a position.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let since = StorageChanges.currentEventID()
        try write(root.appendingPathComponent("b/inner/later.bin"), bytes: 1_000)
        var found: StorageChangeSet?
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 500_000_000)
            found = StorageChanges.since(since, journalID: journal, rootPath: root.path, timeout: 5)
            if found?.dirty.contains(root.appendingPathComponent("b/inner").path) == true { break }
        }
        let changes = try XCTUnwrap(found)
        XCTAssertTrue(changes.dirty.contains(root.appendingPathComponent("b/inner").path), "\(changes)")
        XCTAssertFalse(changes.dirty.contains(root.appendingPathComponent("c").path))
        XCTAssertNil(
            StorageChanges.since(since, journalID: "not-this-journal", rootPath: root.path),
            "A different journal means the saved position is meaningless")
    }
}

/// The Storage window's flow: first open scans and saves, the next open patches.
final class StorageBaselineFlowTests: XCTestCase {
    func testSecondOpenPatchesAndListsWhatChanged() async throws {
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(FileManager.default.temporaryDirectory.path, &resolved))
        let root = URL(fileURLWithPath: String(cString: resolved))
            .appendingPathComponent("FinderSearch-flow-\(UUID().uuidString)")
        let storeDirectory = root.deletingLastPathComponent()
            .appendingPathComponent("flow-store-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: storeDirectory)
        }
        let grow = root.appendingPathComponent("grow")
        try FileManager.default.createDirectory(at: grow, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("still"), withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: root.appendingPathComponent("still/a.bin"))
        let store = StorageBaselineStore(directory: storeDirectory)
        try XCTSkipIf(StorageChanges.journalID(for: root.path) == nil, "No event journal")
        try await Task.sleep(nanoseconds: 1_500_000_000)

        let first = try await DiskUsageModel.scanUsingBaseline(
            root, full: false, store: store, control: DiskScanControl(), progress: { _ in },
            status: { _ in })
        XCTAssertNil(first.previous, "No saved scan yet: a full scan")
        var saved: StorageBaseline?
        for _ in 0..<40 where saved == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
            saved = store.load(rootPath: first.snapshot.rootPath)
        }
        XCTAssertNotNil(saved)

        var bytes = Data(count: 5_000_000)
        bytes[0] = 1
        try bytes.write(to: grow.appendingPathComponent("big.bin"))
        var second: DiskUsageModel.BaselineScan?
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 500_000_000)
            second = try await DiskUsageModel.scanUsingBaseline(
                root, full: false, store: store, control: DiskScanControl(), progress: { _ in },
                status: { _ in })
            if second?.changes.isEmpty == false { break }
        }
        let patch = try XCTUnwrap(second)
        XCTAssertNotNil(patch.previous, "Patched the saved scan")
        let change = try XCTUnwrap(patch.changes.first)
        XCTAssertEqual(patch.snapshot.nodes[change.id].path, grow.path)
        XCTAssertGreaterThan(change.delta, 4_000_000)
        XCTAssertNotNil(patch.snapshot.exactNode(forPath: root.appendingPathComponent("still").path))
    }
}

/// Opt-in, against the real saved-scan store the app uses:
/// `STORAGE_FLOW_ROOT=/path swift test --filter StorageBaselineMeasure`.
final class StorageBaselineMeasure: XCTestCase {
    func testOpenTwice() async throws {
        guard let path = ProcessInfo.processInfo.environment["STORAGE_FLOW_ROOT"] else {
            throw XCTSkip("Set STORAGE_FLOW_ROOT to measure open, save and reopen")
        }
        let url = URL(fileURLWithPath: path)
        let store = StorageBaselineStore.shared
        for pass in 1...2 {
            let started = Date()
            let result = try await DiskUsageModel.scanUsingBaseline(
                url, full: false, store: store, control: DiskScanControl(), progress: { _ in },
                status: { print("MEASURE pass \(pass) status: \($0)") })
            let stalls = result.snapshot.issues.filter { $0.contains("did not respond") }
            print("MEASURE pass \(pass): patched=\(result.previous != nil) changedFolders=\(result.changedFolders) seconds=\(Int(Date().timeIntervalSince(started))) entries=\(result.snapshot.scannedEntries) nodes=\(result.snapshot.nodes.count) skipped=\(result.snapshot.skippedEntries) stalls=\(stalls.count)")
            for line in stalls.prefix(10) { print("MEASURE stall: \(line)") }
            for change in result.changes.prefix(10) {
                print("MEASURE change: \(result.snapshot.nodes[change.id].path) \(change.delta)")
            }
            // The save runs in the background; wait for it before the next open.
            let file = store.fileURL(forRoot: result.snapshot.rootPath)
            var saved = false
            for _ in 0..<600 where !saved {
                try await Task.sleep(nanoseconds: 500_000_000)
                if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
                    let modified = values.contentModificationDate, modified > started
                {
                    saved = true
                }
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            print("MEASURE pass \(pass) saved=\(saved) bytes=\(size)")
        }
    }
}

/// Opt-in: what macOS reports as changed under a root since an event id.
/// STORAGE_CHANGES_ROOT=/Users/me STORAGE_CHANGES_SINCE=<event id> swift test --filter StorageChangesMeasure
final class StorageChangesMeasure: XCTestCase {
    func testReportChanges() throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["STORAGE_CHANGES_ROOT"], let since = env["STORAGE_CHANGES_SINCE"].flatMap(UInt64.init)
        else { throw XCTSkip("Set STORAGE_CHANGES_ROOT and STORAGE_CHANGES_SINCE") }
        let started = Date()
        let changes = try XCTUnwrap(
            StorageChanges.since(
                since, journalID: StorageChanges.journalID(for: root), rootPath: root, timeout: 60,
                limit: 5_000_000))
        print("CHANGES seconds=\(Date().timeIntervalSince(started)) dirty=\(changes.dirty.count) fullScan=\(changes.fullScan.count)")
        for path in changes.fullScan.prefix(40) { print("CHANGES fullScan \(path)") }
        var groups: [String: Int] = [:]
        for path in changes.dirty {
            let parts = path.dropFirst(root.count).split(separator: "/").prefix(3)
            groups[parts.joined(separator: "/"), default: 0] += 1
        }
        for (key, count) in groups.sorted(by: { $0.value > $1.value }).prefix(30) {
            print("CHANGES dirty \(count) \(key)")
        }
    }
}
