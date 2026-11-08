import XCTest
@testable import FinderSearch

private actor ScanGate {
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func open() {
        opened = true
        waiter?.resume()
        waiter = nil
    }
}

private actor ControlRecorder {
    private(set) var controls: [DiskScanControl] = []
    func add(_ control: DiskScanControl) { controls.append(control) }
}

private actor ScanAttempts {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}

/// A two-level tree: root holds `big` (a folder with one 300-byte file) and `small`.
/// Allocated order is big, small; logical order is small, big.
private func tree(root path: String) -> DiskUsageSnapshot {
    let nodes = [
        DiskUsageNode(
            id: 0, parentID: nil, path: path, name: (path as NSString).lastPathComponent,
            isDirectory: true, logicalBytes: 510, allocatedBytes: 400, children: [1, 2]),
        DiskUsageNode(
            id: 1, parentID: 0, path: path + "/big", name: "big", isDirectory: true,
            logicalBytes: 10, allocatedBytes: 300, children: [3]),
        DiskUsageNode(
            id: 2, parentID: 0, path: path + "/small", name: "small", isDirectory: false,
            logicalBytes: 500, allocatedBytes: 100, children: []),
        DiskUsageNode(
            id: 3, parentID: 1, path: path + "/big/f", name: "f", isDirectory: false,
            logicalBytes: 10, allocatedBytes: 300, children: []),
    ]
    return DiskUsageSnapshot(
        nodes: nodes, rootID: 0, rootPath: path, scannedEntries: 3, skippedEntries: 0,
        issues: [], capacityBytes: nil, availableBytes: nil)
}

final class DiskUsageSurfaceTests: XCTestCase {
    @MainActor private func waitUntil(
        _ message: String, _ condition: @MainActor () -> Bool
    ) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail(message)
    }

    /// Returns once `count` scans have entered the scanner, so a test never cancels
    /// or replaces a scan that has not started.
    @MainActor private func waitForScans(_ recorder: ControlRecorder, _ count: Int) async throws {
        for _ in 0..<400 {
            if await recorder.controls.count >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Scanner was not entered \(count) time(s)")
    }

    @MainActor private func finishedModel(root: String = "/fixture") async throws
        -> DiskUsageModel
    {
        let snapshot = tree(root: root)
        let model = DiskUsageModel(
            root: URL(fileURLWithPath: root), scanner: { _, _, _ in snapshot },
            volumeLoader: { [] })
        model.start()
        try await waitUntil("scan finishes") { model.phase == .finished }
        return model
    }

    // MARK: Lifecycle races

    @MainActor func testStaleScanCannotReplaceCurrentRootOrProgress() async throws {
        let gate = ScanGate()
        let recorder = ControlRecorder()
        let model = DiskUsageModel(
            root: URL(fileURLWithPath: "/a"),
            scanner: { url, control, progress in
                await recorder.add(control)
                if url.path == "/a" {
                    await gate.wait()
                    progress(DiskScanProgress(entries: 99, path: "/a/late"))
                    return tree(root: "/a")
                }
                return tree(root: "/b")
            }, volumeLoader: { [] })
        model.start()
        try await waitForScans(recorder, 1)
        let oldScan = try XCTUnwrap(model.scanTask)
        model.scan(URL(fileURLWithPath: "/b"))
        try await waitUntil("second scan finishes") { model.phase == .finished }
        let controls = await recorder.controls
        XCTAssertTrue(controls[0].isCancelled, "Replacing a scan cancels the old one")
        await gate.open()
        await oldScan.value
        XCTAssertEqual(model.root.path, "/b")
        XCTAssertEqual(model.snapshot?.rootPath, "/b")
        XCTAssertNil(model.progress, "A superseded scan must not report progress")
        XCTAssertEqual(model.phase, .finished)
    }

    @MainActor func testCancelStopsScanAndLateResultIsDropped() async throws {
        let gate = ScanGate()
        let recorder = ControlRecorder()
        let model = DiskUsageModel(
            root: URL(fileURLWithPath: "/a"),
            scanner: { _, control, _ in
                await recorder.add(control)
                await gate.wait()
                return tree(root: "/a")
            }, volumeLoader: { [] })
        model.start()
        try await waitForScans(recorder, 1)
        let oldScan = try XCTUnwrap(model.scanTask)
        model.cancel()
        XCTAssertEqual(model.phase, .cancelled)
        let controls = await recorder.controls
        XCTAssertEqual(controls.count, 1)
        XCTAssertTrue(controls[0].isCancelled)
        await gate.open()
        await oldScan.value
        XCTAssertEqual(model.phase, .cancelled)
        XCTAssertNil(model.snapshot)
    }

    @MainActor func testStaleFailureCannotReplaceCurrentResult() async throws {
        struct Late: Error {}
        let gate = ScanGate()
        let recorder = ControlRecorder()
        let model = DiskUsageModel(
            root: URL(fileURLWithPath: "/a"),
            scanner: { url, control, _ in
                await recorder.add(control)
                if url.path == "/a" {
                    await gate.wait()
                    throw Late()
                }
                return tree(root: "/b")
            }, volumeLoader: { [] })
        model.start()
        try await waitForScans(recorder, 1)
        let oldScan = try XCTUnwrap(model.scanTask)
        model.scan(URL(fileURLWithPath: "/b"))
        try await waitUntil("second scan finishes") { model.phase == .finished }
        await gate.open()
        await oldScan.value
        XCTAssertEqual(model.phase, .finished)
        XCTAssertEqual(model.snapshot?.rootPath, "/b")
    }

    @MainActor func testCancelAfterFinishKeepsResult() async throws {
        let model = try await finishedModel()
        model.cancel()  // what dismissing the sheet does
        XCTAssertEqual(model.phase, .finished)
        XCTAssertNotNil(model.snapshot)
    }

    @MainActor func testRescanDiscardsOldResultAndHistory() async throws {
        let model = try await finishedModel()
        model.drill(1)
        XCTAssertTrue(model.canGoBack)
        model.rescan()
        XCTAssertEqual(model.phase, .scanning)
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.canGoBack)
        try await waitUntil("rescan finishes") { model.phase == .finished }
        XCTAssertEqual(model.focusID, 0)
        XCTAssertFalse(model.canGoBack)
    }

    @MainActor func testFailedScanIsShownAndRetrySucceeds() async throws {
        struct Boom: LocalizedError { var errorDescription: String? { "Boom" } }
        let attempts = ScanAttempts()
        let model = DiskUsageModel(
            root: URL(fileURLWithPath: "/a"),
            scanner: { _, _, _ in
                if await attempts.next() == 1 { throw Boom() }
                return tree(root: "/a")
            }, volumeLoader: { [] })
        model.start()
        try await waitUntil("scan fails") { model.phase != .scanning }
        XCTAssertEqual(model.phase, .failed("Boom"))
        XCTAssertNil(model.snapshot)
        model.rescan()
        try await waitUntil("retry finishes") { model.phase == .finished }
        XCTAssertEqual(model.snapshot?.rootPath, "/a")
    }

    // MARK: Navigation

    @MainActor func testBackForwardUpAndHistoryReset() async throws {
        let model = try await finishedModel()
        XCTAssertFalse(model.canGoUp)
        model.drill(2)  // a file never becomes the focus
        XCTAssertEqual(model.focusID, 0)
        model.drill(1)
        XCTAssertEqual(model.focusID, 1)
        XCTAssertEqual(model.breadcrumbs.map(\.id), [0, 1])
        XCTAssertTrue(model.canGoUp)
        model.goBack()
        XCTAssertEqual(model.focusID, 0)
        XCTAssertTrue(model.canGoForward)
        model.goForward()
        XCTAssertEqual(model.focusID, 1)
        model.up()
        XCTAssertEqual(model.focusID, 0)
        model.goBack()
        XCTAssertEqual(model.focusID, 1)
        model.goBack()
        model.drill(1)  // a new destination drops forward history
        XCTAssertFalse(model.canGoForward)
    }

    @MainActor func testMetricResortsRows() async throws {
        let model = try await finishedModel()
        XCTAssertEqual(model.rows.map(\.id), [1, 2])
        model.metric = .logical
        XCTAssertEqual(model.rows.map(\.id), [2, 1])
        XCTAssertEqual(model.rows.first?.bytes, 500)
        XCTAssertEqual(model.focusBytes, 510)
    }

    // MARK: Browsing and roots

    @MainActor func testBrowseURLUsesContainingFolderForFilesAndReportsMissing() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("disk-surface-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(
            atPath: root + "/big", withIntermediateDirectories: true)
        let model = try await finishedModel(root: root)
        XCTAssertEqual(model.browseURL(for: 1)?.path, root + "/big")
        XCTAssertEqual(model.browseURL(for: 2)?.path, root, "A file browses its folder")
        XCTAssertEqual(model.browseURL(for: 3)?.path, root + "/big")
        try FileManager.default.removeItem(atPath: root + "/big")
        XCTAssertNil(model.browseURL(for: 1))
        XCTAssertNotNil(model.browseError)
    }

    func testStartupVolumeIsSplitIntoDataAndSystemSources() {
        let startup = MountedVolume(url: URL(fileURLWithPath: "/"), canEject: false)
        let external = MountedVolume(url: URL(fileURLWithPath: "/Volumes/Backup"), canEject: true)
        let split = DiskUsageRoots.sources(
            volumes: [startup, external], dataVolumePresent: true)
        XCTAssertEqual(
            split.map(\.url.path), ["/System/Volumes/Data", "/", "/Volumes/Backup"])
        let plain = DiskUsageRoots.sources(volumes: [startup], dataVolumePresent: false)
        XCTAssertEqual(plain.map(\.url.path), ["/"])
    }

    func testBrowsePathStripsDataVolumePrefixOnlyForTheSameObject() throws {
        XCTAssertEqual(DiskUsageRoots.browsePath("/tmp/elsewhere"), "/tmp/elsewhere")
        XCTAssertEqual(
            DiskUsageRoots.browsePath("/System/Volumes/Data"), "/System/Volumes/Data")
        let users = "/System/Volumes/Data/Users"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: users), "No Data volume")
        XCTAssertEqual(DiskUsageRoots.browsePath(users), "/Users")
        XCTAssertEqual(
            DiskUsageRoots.browsePath("/System/Volumes/Data/definitely-missing-folder"),
            "/System/Volumes/Data/definitely-missing-folder")
    }

    @MainActor func testVolumeRefreshReplacesSources() async throws {
        let first = MountedVolume(url: URL(fileURLWithPath: "/Volumes/One"), canEject: true)
        let second = MountedVolume(url: URL(fileURLWithPath: "/Volumes/Two"), canEject: true)
        actor Mounted {
            var volumes: [MountedVolume]
            init(_ volumes: [MountedVolume]) { self.volumes = volumes }
            func set(_ volumes: [MountedVolume]) { self.volumes = volumes }
            func get() -> [MountedVolume] { volumes }
        }
        let mounted = Mounted([first])
        let model = DiskUsageModel(
            root: URL(fileURLWithPath: "/a"), scanner: { _, _, _ in tree(root: "/a") },
            volumeLoader: { await mounted.get() })
        await model.loadVolumes()
        XCTAssertEqual(model.sources.map(\.url.path), ["/Volumes/One"])
        await mounted.set([second])
        await model.loadVolumes()
        XCTAssertEqual(model.sources.map(\.url.path), ["/Volumes/Two"])
    }
}
