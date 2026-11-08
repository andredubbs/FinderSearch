import Darwin
import XCTest
@testable import FinderSearch

final class DiskUsageScannerTests: XCTestCase {
    /// Scanner paths are `realpath`-resolved. Foundation's `resolvingSymlinksInPath` keeps the
    /// `/var` spelling of `/private/var`, so fixtures must resolve with `realpath` themselves.
    private func fixture() throws -> URL {
        let base = FileManager.default.temporaryDirectory
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(base.path, &resolved))
        let root = URL(fileURLWithPath: String(cString: resolved))
            .appendingPathComponent("FinderSearch-disk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ url: URL, bytes: Int) throws {
        try Data(repeating: 0x61, count: bytes).write(to: url)
    }

    private func scan(
        _ root: URL, control: DiskScanControl = DiskScanControl(),
        progress: @escaping @Sendable (DiskScanProgress) -> Void = { _ in }
    ) async throws -> DiskUsageSnapshot {
        try await DiskUsageScanner.scan(root: root, control: control, progress: progress)
    }

    private func node(_ snapshot: DiskUsageSnapshot, _ url: URL) throws -> DiskUsageNode {
        try XCTUnwrap(snapshot.nodes.first { $0.path == url.path }, url.path)
    }

    private func allocated(_ url: URL) -> UInt64 {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return UInt64(info.st_blocks) * 512
    }

    private func assertInvariants(_ snapshot: DiskUsageSnapshot, file: StaticString = #filePath, line: UInt = #line) {
        for (index, node) in snapshot.nodes.enumerated() {
            XCTAssertEqual(node.id, index, file: file, line: line)
            XCTAssertEqual(node.parentID == nil, index == snapshot.rootID, file: file, line: line)
            for child in node.children {
                XCTAssertEqual(snapshot.nodes[child].parentID, node.id, file: file, line: line)
            }
            let metrics = node.children.map { snapshot.nodes[$0].allocatedBytes }
            XCTAssertEqual(metrics, metrics.sorted(by: >), file: file, line: line)
        }
    }

    func testHierarchyTotalsIncludeDirectoryAllocation() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let sub = root.appendingPathComponent("sub")
        let deep = sub.appendingPathComponent("deep")
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try write(root.appendingPathComponent("a.bin"), bytes: 10_000)
        try write(sub.appendingPathComponent("b.bin"), bytes: 5_000)
        try write(deep.appendingPathComponent("c.bin"), bytes: 300)

        let snapshot = try await scan(root)
        assertInvariants(snapshot)
        XCTAssertEqual(snapshot.rootPath, root.path)
        XCTAssertEqual(snapshot.scannedEntries, 5)
        XCTAssertEqual(snapshot.skippedEntries, 0)
        XCTAssertTrue(snapshot.issues.isEmpty)

        let rootNode = snapshot.nodes[snapshot.rootID]
        XCTAssertEqual(rootNode.logicalBytes, 15_300)
        let files = ["a.bin", "sub/b.bin", "sub/deep/c.bin"].map {
            allocated(root.appendingPathComponent($0))
        }
        let dirs = [root, sub, deep].map(allocated)
        XCTAssertEqual(rootNode.allocatedBytes, files.reduce(0, +) + dirs.reduce(0, +))
        let subNode = try node(snapshot, sub)
        XCTAssertEqual(subNode.logicalBytes, 5_300)
        XCTAssertEqual(subNode.allocatedBytes, files[1] + files[2] + dirs[1] + dirs[2])
        let deepNode = try node(snapshot, deep)
        XCTAssertEqual(deepNode.allocatedBytes, files[2] + dirs[2])
        XCTAssertTrue(deepNode.isDirectory)
        XCTAssertEqual(DiskUsageMetric.logical.bytes(in: subNode), 5_300)
        XCTAssertEqual(DiskUsageMetric.allocated.bytes(in: subNode), subNode.allocatedBytes)
        for id in snapshot.nodes.indices where snapshot.nodes[id].isDirectory {
            let n = snapshot.nodes[id]
            let own = allocated(URL(fileURLWithPath: n.path))
            XCTAssertEqual(
                n.allocatedBytes, own + n.children.map { snapshot.nodes[$0].allocatedBytes }.reduce(0, +))
        }
    }

    func testSparseFileReportsLogicalLargerThanAllocated() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let sparse = root.appendingPathComponent("sparse.img")
        let fd = open(sparse.path, O_CREAT | O_WRONLY, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(ftruncate(fd, 8 << 20), 0)
        close(fd)
        guard allocated(sparse) < 8 << 20 else {
            throw XCTSkip("Temporary volume does not support sparse files")
        }
        let snapshot = try await scan(root)
        let item = try node(snapshot, sparse)
        XCTAssertEqual(item.logicalBytes, 8 << 20)
        XCTAssertEqual(item.allocatedBytes, allocated(sparse))
        XCTAssertLessThan(item.allocatedBytes, item.logicalBytes)
        XCTAssertEqual(snapshot.nodes[snapshot.rootID].logicalBytes, 8 << 20)
    }

    func testHardLinksCountOnceAcrossDirectories() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let other = root.appendingPathComponent("z-other")
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let original = root.appendingPathComponent("a-original.bin")
        try write(original, bytes: 20_000)
        try fm.linkItem(at: original, to: root.appendingPathComponent("b-link.bin"))
        try fm.linkItem(at: original, to: other.appendingPathComponent("link.bin"))

        let snapshot = try await scan(root)
        XCTAssertEqual(snapshot.nodes.count, 1 + 1 + 1 + 1 + 1)
        let rootNode = snapshot.nodes[snapshot.rootID]
        XCTAssertEqual(rootNode.logicalBytes, 20_000)
        XCTAssertEqual(
            rootNode.allocatedBytes, allocated(original) + allocated(root) + allocated(other))
        // The first link in sorted traversal order owns the bytes; the others are zero.
        XCTAssertEqual(try node(snapshot, original).logicalBytes, 20_000)
        XCTAssertEqual(try node(snapshot, root.appendingPathComponent("b-link.bin")).logicalBytes, 0)
        XCTAssertEqual(try node(snapshot, other.appendingPathComponent("link.bin")).allocatedBytes, 0)
    }

    func testSymlinksAreNotFollowed() async throws {
        let root = try fixture()
        let outside = try fixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let fm = FileManager.default
        try write(outside.appendingPathComponent("big.bin"), bytes: 100_000)
        let inside = root.appendingPathComponent("inside")
        try fm.createDirectory(at: inside, withIntermediateDirectories: false)
        try write(inside.appendingPathComponent("file.bin"), bytes: 1_000)
        let toOutside = root.appendingPathComponent("to-outside")
        let toInside = root.appendingPathComponent("to-inside")
        let broken = root.appendingPathComponent("broken")
        try fm.createSymbolicLink(at: toOutside, withDestinationURL: outside)
        try fm.createSymbolicLink(at: toInside, withDestinationURL: inside)
        try fm.createSymbolicLink(
            at: broken, withDestinationURL: root.appendingPathComponent("missing"))

        let snapshot = try await scan(root)
        XCTAssertEqual(snapshot.nodes[snapshot.rootID].logicalBytes, 1_000 + symlinkSize(toOutside)
            + symlinkSize(toInside) + symlinkSize(broken))
        for link in [toOutside, toInside, broken] {
            let item = try node(snapshot, link)
            XCTAssertFalse(item.isDirectory)
            XCTAssertTrue(item.children.isEmpty)
            XCTAssertEqual(item.allocatedBytes, allocated(link))
        }
        XCTAssertNil(snapshot.nodes.first { $0.path.hasSuffix("/to-outside/big.bin") })
        XCTAssertNil(snapshot.nodes.first { $0.path.hasSuffix("/to-inside/file.bin") })
        XCTAssertEqual(snapshot.scannedEntries, 1 + 1 + 3)
    }

    private func symlinkSize(_ url: URL) -> UInt64 {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return UInt64(info.st_size)
    }

    func testSymlinkRootResolvesToItsTarget() async throws {
        let root = try fixture()
        let holder = try fixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: holder)
        }
        try write(root.appendingPathComponent("f.bin"), bytes: 700)
        let link = holder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let snapshot = try await scan(link)
        XCTAssertEqual(snapshot.rootPath, root.path)
        XCTAssertEqual(snapshot.nodes[snapshot.rootID].logicalBytes, 700)
    }

    func testHiddenEntriesAreIncluded() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let hiddenDir = root.appendingPathComponent(".hidden-dir")
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: false)
        try write(hiddenDir.appendingPathComponent("inner.bin"), bytes: 2_000)
        try write(root.appendingPathComponent(".dotfile"), bytes: 3_000)
        let flagged = root.appendingPathComponent("flagged")
        try write(flagged, bytes: 4_000)
        XCTAssertEqual(chflags(flagged.path, UInt32(UF_HIDDEN)), 0)

        let snapshot = try await scan(root)
        XCTAssertEqual(snapshot.nodes[snapshot.rootID].logicalBytes, 9_000)
        XCTAssertEqual(snapshot.scannedEntries, 4)
        XCTAssertNotNil(snapshot.nodes.first { $0.name == "inner.bin" })
        XCTAssertNotNil(snapshot.nodes.first { $0.name == ".dotfile" })
    }

    func testCancelledBeforeStartThrows() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let control = DiskScanControl()
        control.cancel()
        XCTAssertTrue(control.isCancelled)
        do {
            _ = try await scan(root, control: control)
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testCancelFromProgressStopsScan() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<20 {
            let dir = root.appendingPathComponent("d\(index)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            try write(dir.appendingPathComponent("f"), bytes: 10)
        }
        let control = DiskScanControl()
        do {
            // The initial progress callback arrives before any directory is read.
            _ = try await scan(root, control: control) { _ in control.cancel() }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testTaskCancellationStopsScan() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<200 { try write(root.appendingPathComponent("f\(index)"), bytes: 1) }
        let started = expectation(description: "scan started")
        let announced = LockedBox(false)
        let gate = DispatchSemaphore(value: 0)
        let task = Task {
            try await DiskUsageScanner.scan(root: root, control: DiskScanControl()) { _ in
                // Block the walker in its first progress callback until the cancel has landed.
                guard announced.claimFirst() else { return }
                started.fulfill()
                _ = gate.wait(timeout: .now() + 10)
            }
        }
        await fulfillment(of: [started], timeout: 5)
        // The handler that cancels the detached scan runs synchronously inside cancel().
        task.cancel()
        gate.signal()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testCancelRequestedInFinalProgressCallbackStillThrows() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<10 { try write(root.appendingPathComponent("f\(index)"), bytes: 10) }
        let control = DiskScanControl()
        do {
            // Entries only reach 10 once every directory has been read, so this callback is
            // either a late throttled one or the final one; no snapshot may be returned.
            _ = try await scan(root, control: control) { event in
                if event.entries == 10 { control.cancel() }
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testDirectoryReplacedBySymlinkMidScanIsNotFollowed() async throws {
        let root = try fixture()
        let outside = try fixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let fm = FileManager.default
        let victim = root.appendingPathComponent("victim")
        try fm.createDirectory(at: victim, withIntermediateDirectories: false)
        try write(victim.appendingPathComponent("original.bin"), bytes: 1_000)
        try write(outside.appendingPathComponent("secret.bin"), bytes: 90_000)

        let victimPath = victim.path
        let swapped = LockedBox(false)
        let snapshot = try await DiskUsageScanner.scan(
            root: root, control: DiskScanControl(), progress: { _ in },
            willEnumerate: { path in
                guard path == victimPath, swapped.claimFirst() else { return }
                try? FileManager.default.removeItem(atPath: victimPath)
                try? FileManager.default.createSymbolicLink(
                    atPath: victimPath, withDestinationPath: outside.path)
            })
        XCTAssertNil(snapshot.nodes.first { $0.name == "secret.bin" })
        XCTAssertLessThan(snapshot.nodes[snapshot.rootID].logicalBytes, 90_000)
        XCTAssertEqual(snapshot.skippedEntries, 1)
        XCTAssertTrue(swapped.value, "the test never swapped the directory")
        XCTAssertTrue(try XCTUnwrap(snapshot.issues.first).contains(victimPath))
        XCTAssertTrue(try node(snapshot, victim).children.isEmpty)
    }

    func testDirectoryReplacedByDifferentDirectoryMidScanIsSkipped() async throws {
        let root = try fixture()
        let outside = try fixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let fm = FileManager.default
        let victim = root.appendingPathComponent("victim")
        try fm.createDirectory(at: victim, withIntermediateDirectories: false)
        try write(victim.appendingPathComponent("original.bin"), bytes: 1_000)
        let impostor = outside.appendingPathComponent("impostor")
        try fm.createDirectory(at: impostor, withIntermediateDirectories: false)
        try write(impostor.appendingPathComponent("fake.bin"), bytes: 70_000)

        let victimPath = victim.path
        let swapped = LockedBox(false)
        let snapshot = try await DiskUsageScanner.scan(
            root: root, control: DiskScanControl(), progress: { _ in },
            willEnumerate: { path in
                guard path == victimPath, swapped.claimFirst() else { return }
                try? FileManager.default.removeItem(atPath: victimPath)
                try? FileManager.default.moveItem(atPath: impostor.path, toPath: victimPath)
            })
        XCTAssertNil(snapshot.nodes.first { $0.name == "fake.bin" })
        XCTAssertEqual(snapshot.skippedEntries, 1)
        XCTAssertTrue(swapped.value, "the test never swapped the directory")
        XCTAssertTrue(try XCTUnwrap(snapshot.issues.first).contains("replaced"))
        XCTAssertTrue(try node(snapshot, victim).children.isEmpty)
    }

    func testChildOrderIsLargestFirstWithStableTies() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root.appendingPathComponent("small"), bytes: 100)
        try write(root.appendingPathComponent("big"), bytes: 200_000)
        try write(root.appendingPathComponent("tie-b"), bytes: 4_000)
        try write(root.appendingPathComponent("tie-a"), bytes: 4_000)
        try write(root.appendingPathComponent("tie-c"), bytes: 4_000)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("empty"), withIntermediateDirectories: false)

        let first = try await scan(root)
        let second = try await scan(root)
        assertInvariants(first)
        let order = first.nodes[first.rootID].children.map { first.nodes[$0].name }
        XCTAssertEqual(order.first, "big")
        let ties = order.filter { $0.hasPrefix("tie-") }
        XCTAssertEqual(ties, ["tie-a", "tie-b", "tie-c"])
        XCTAssertEqual(first.nodes.map(\.path), second.nodes.map(\.path))
        XCTAssertEqual(first.nodes.map(\.children), second.nodes.map(\.children))
        XCTAssertEqual(first.nodes.map(\.allocatedBytes), second.nodes.map(\.allocatedBytes))
    }

    func testInvalidRootsThrow() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("missing")
        do {
            _ = try await scan(missing)
            XCTFail("Expected invalidRoot")
        } catch let error as DiskUsageScanError {
            guard case .invalidRoot(let path, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(path, missing.path)
            XCTAssertNotNil(error.errorDescription)
        }
        let file = root.appendingPathComponent("file")
        try write(file, bytes: 5)
        do {
            _ = try await scan(file)
            XCTFail("Expected notDirectory")
        } catch let error as DiskUsageScanError {
            XCTAssertEqual(error, .notDirectory(path: file.path))
        }
        do {
            _ = try await scan(URL(string: "https://example.com/")!)
            XCTFail("Expected invalidRoot")
        } catch is DiskUsageScanError {}
    }

    func testUnreadableDirectoryIsReportedAsPartial() async throws {
        try XCTSkipIf(geteuid() == 0, "root can read everything")
        let root = try fixture()
        let locked = root.appendingPathComponent("locked")
        defer {
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try write(locked.appendingPathComponent("hidden-from-scan"), bytes: 9_000)
        try write(root.appendingPathComponent("visible"), bytes: 1_000)
        XCTAssertEqual(chmod(locked.path, 0), 0)

        let snapshot = try await scan(root)
        XCTAssertEqual(snapshot.skippedEntries, 1)
        XCTAssertEqual(snapshot.issues.count, 1)
        XCTAssertTrue(try XCTUnwrap(snapshot.issues.first).contains(locked.path))
        XCTAssertEqual(snapshot.nodes[snapshot.rootID].logicalBytes, 1_000)
        let lockedNode = try node(snapshot, locked)
        XCTAssertTrue(lockedNode.isDirectory)
        XCTAssertTrue(lockedNode.children.isEmpty)
    }

    func testUnreadableRootThrows() async throws {
        try XCTSkipIf(geteuid() == 0, "root can read everything")
        let root = try fixture()
        defer {
            chmod(root.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        XCTAssertEqual(chmod(root.path, 0), 0)
        do {
            _ = try await scan(root)
            XCTFail("Expected unreadableRoot")
        } catch let error as DiskUsageScanError {
            guard case .unreadableRoot = error else { return XCTFail("\(error)") }
        }
    }

    func testIssueSamplesAreBounded() async throws {
        try XCTSkipIf(geteuid() == 0, "root can read everything")
        let root = try fixture()
        let total = DiskUsageScanner.maxIssueSamples + 25
        var locked: [URL] = []
        defer {
            for url in locked { chmod(url.path, 0o755) }
            try? FileManager.default.removeItem(at: root)
        }
        for index in 0..<total {
            let dir = root.appendingPathComponent(String(format: "locked-%03d", index))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            XCTAssertEqual(chmod(dir.path, 0), 0)
            locked.append(dir)
        }
        let snapshot = try await scan(root)
        XCTAssertEqual(snapshot.skippedEntries, total)
        XCTAssertEqual(snapshot.issues.count, DiskUsageScanner.maxIssueSamples + 1)
        XCTAssertEqual(snapshot.issues.last, "25 more issues not listed.")
    }

    func testOtherVolumesAreNotEntered() async throws {
        var parent = stat()
        var data = stat()
        guard lstat("/System/Volumes", &parent) == 0,
            lstat("/System/Volumes/Data", &data) == 0, parent.st_dev != data.st_dev
        else { throw XCTSkip("No mounted sibling volume under /System/Volumes") }
        let snapshot = try await scan(URL(fileURLWithPath: "/System/Volumes"))
        let mount = try XCTUnwrap(snapshot.nodes.first { $0.path == "/System/Volumes/Data" })
        XCTAssertTrue(mount.isDirectory)
        XCTAssertTrue(mount.children.isEmpty)
        XCTAssertEqual(mount.allocatedBytes, 0)
        XCTAssertTrue(snapshot.issues.contains { $0.contains("/System/Volumes/Data") })
        XCTAssertFalse(snapshot.nodes.contains { $0.path.hasPrefix("/System/Volumes/Data/") })
    }

    func testVolumeCapacityIsReportedSeparatelyFromScannedTotal() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root.appendingPathComponent("f"), bytes: 1_000)
        let snapshot = try await scan(root)
        let capacity = try XCTUnwrap(snapshot.capacityBytes)
        let available = try XCTUnwrap(snapshot.availableBytes)
        XCTAssertGreaterThan(capacity, 0)
        XCTAssertLessThanOrEqual(available, capacity)
        XCTAssertLessThan(snapshot.nodes[snapshot.rootID].allocatedBytes, capacity)
    }

    func testProgressIsThrottledAndEndsWithFinalCount() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<300 { try write(root.appendingPathComponent("f\(index)"), bytes: 1) }
        let events = LockedBox<[DiskScanProgress]>([])
        let snapshot = try await scan(root) { event in events.mutate { $0.append(event) } }
        let seen = events.value
        XCTAssertGreaterThanOrEqual(seen.count, 2)
        // 300 entries scan far inside one 100 ms window: start, final, maybe a few more.
        XCTAssertLessThan(seen.count, 10)
        XCTAssertEqual(seen.first?.entries, 0)
        XCTAssertEqual(seen.last?.entries, snapshot.scannedEntries)
        XCTAssertEqual(seen.map(\.entries), seen.map(\.entries).sorted())
    }

    func testDeepTreeDoesNotRecurse() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var path = root
        for _ in 0..<300 { path.appendPathComponent("d") }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        try write(path.appendingPathComponent("leaf.bin"), bytes: 4_321)
        let snapshot = try await scan(root)
        XCTAssertEqual(snapshot.scannedEntries, 301)
        XCTAssertEqual(snapshot.nodes[snapshot.rootID].logicalBytes, 4_321)
        XCTAssertEqual(snapshot.skippedEntries, 0)
        assertInvariants(snapshot)
    }

    func testEmptyDirectoryHasOnlyItsOwnAllocation() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = try await scan(root)
        XCTAssertEqual(snapshot.nodes.count, 1)
        XCTAssertEqual(snapshot.scannedEntries, 0)
        XCTAssertEqual(snapshot.nodes[0].logicalBytes, 0)
        XCTAssertEqual(snapshot.nodes[0].allocatedBytes, allocated(root))
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func mutate(_ change: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&stored)
    }
    /// Returns true exactly once: for the first caller.
    func claimFirst() -> Bool where Value == Bool {
        lock.lock()
        defer { lock.unlock() }
        defer { stored = true }
        return !stored
    }
}
