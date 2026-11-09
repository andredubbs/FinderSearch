import AppKit
import Combine
import SwiftUI

// MARK: - Presentation plumbing

/// One request to open the disk usage sheet. The id makes each request a fresh
/// sheet identity, so reopening for the same folder starts a new scan.
struct DiskUsageRequest: Identifiable, Equatable {
    let id = UUID()
    let root: URL
}

/// What the browser window tells the menu bar about its disk usage sheet. While
/// the sheet is open the menu disables every command that acts on the browser
/// behind it, so Delete, Cut, Open and the like can never reach the files there.
struct DiskUsageCommand {
    var isOpen: Bool
    var open: () -> Void
}

private struct DiskUsageCommandKey: FocusedValueKey { typealias Value = DiskUsageCommand }
extension FocusedValues {
    var diskUsage: DiskUsageCommand? {
        get { self[DiskUsageCommandKey.self] }
        set { self[DiskUsageCommandKey.self] = newValue }
    }
}

// MARK: - Scan roots

/// A place the Disks menu can scan. `url` is the exact scan root.
struct DiskUsageSource: Identifiable, Equatable, Sendable {
    let title: String
    let url: URL
    var id: String { url.path }
}

enum DiskUsageRoots {
    /// On a modern Mac the startup volume `/` is the sealed, read-only system
    /// volume. Everything a user stores lives on the separate Data volume, which
    /// `/` only reaches through firmlinks that a one-volume scan does not follow.
    static let dataVolumePath = "/System/Volumes/Data"

    /// One menu entry per mounted volume; the startup volume becomes two entries,
    /// Data first, when the Data volume is present, so neither is mistaken for the
    /// whole disk.
    static func sources(volumes: [MountedVolume], dataVolumePresent: Bool) -> [DiskUsageSource] {
        volumes.flatMap { volume -> [DiskUsageSource] in
            guard volume.url.path == "/", dataVolumePresent else {
                return [DiskUsageSource(title: volume.name, url: volume.url)]
            }
            return [
                DiskUsageSource(
                    title: "\(volume.name) – Data volume (your files and apps)",
                    url: URL(fileURLWithPath: dataVolumePath, isDirectory: true)),
                DiskUsageSource(
                    title: "\(volume.name) – System volume (macOS only)", url: volume.url),
            ]
        }
    }

    static func dataVolumePresent() -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: dataVolumePath, isDirectory: &isDirectory)
            && isDirectory.boolValue && FileManager.default.isReadableFile(atPath: dataVolumePath)
    }

    /// What the exact scan root does and does not cover, when that needs saying.
    static func scopeNote(rootPath: String) -> String? {
        if rootPath == "/" {
            return
                "This scan covers the sealed system volume only. Your files, apps and settings are on the Data volume, which is not included. Choose the Data volume from Disks to scan it."
        }
        if rootPath == dataVolumePath {
            return
                "This scan covers the Data volume, which holds your files, apps and settings. macOS itself is on the separate system volume and is not included, so this is not the whole startup disk."
        }
        return nil
    }

    /// The path FinderSearch should browse for a scanned path. Folders the Data
    /// volume reaches by firmlink (like /Users) are browsed at their normal path
    /// when that path is the same object; anything else keeps its scanned path.
    static func browsePath(_ path: String) -> String {
        guard path.hasPrefix(dataVolumePath + "/") else { return path }
        let stripped = String(path.dropFirst(dataVolumePath.count))
        var scanned = stat()
        var normal = stat()
        guard stat(path, &scanned) == 0, stat(stripped, &normal) == 0,
            scanned.st_dev == normal.st_dev, scanned.st_ino == normal.st_ino
        else { return path }
        return stripped
    }
}

// MARK: - State

struct DiskUsageRow: Identifiable, Equatable {
    let id: Int
    let name: String
    let isDirectory: Bool
    let bytes: UInt64
    /// Share of the focused folder, 0...1.
    let fraction: Double
    var kind: DiskUsageNode.Kind = .entry
    var label: StorageLabel? = nil
    /// Levo would remove this but the review keeps or holds it.
    var levoDisagrees = false
    /// Shown under the name: a location in the Removable and Levo lists.
    var subtitle: String? = nil
    var inBasket = false
    var movedToTrash = false
}

/// What the browser lends the Storage window for acting on files: moving to the
/// Trash goes through the browser's own operation queue, so Edit ▸ Undo puts
/// items back.
struct StorageFileActions {
    /// Moves the URLs to the Trash and calls back with the ones that moved.
    let trash: ([URL], @escaping @MainActor ([URL]) -> Void) -> Void
    let undo: () -> Void
}

/// Owns one disk usage session: the current scan, its result and where the user
/// has focused. Every scan gets a generation; a completion from an older scan,
/// a cancelled scan or a dismissed sheet is dropped and can never replace the
/// current root or result.
@MainActor final class DiskUsageModel: ObservableObject {
    typealias Scan =
        @Sendable (URL, DiskScanControl, @escaping @Sendable (DiskScanProgress) -> Void)
        async throws -> DiskUsageSnapshot
    enum Phase: Equatable { case idle, scanning, finished, cancelled, failed(String) }
    enum ListMode: String, CaseIterable { case contents, removable, levo, changed }

    /// One folder that changed since the saved scan, for the Changed list.
    struct Change: Sendable, Equatable {
        let id: Int
        let previousBytes: UInt64?
        let currentBytes: UInt64
        var delta: Int64 { Int64(clamping: currentBytes) - Int64(clamping: previousBytes ?? 0) }
    }

    @Published private(set) var root: URL
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var snapshot: DiskUsageSnapshot?
    @Published private(set) var progress: DiskScanProgress?
    @Published private(set) var focusID = 0
    @Published private(set) var rows: [DiskUsageRow] = []
    @Published private(set) var sources: [DiskUsageSource] = []
    @Published private(set) var browseError: String?
    @Published private(set) var backStack: [Int] = []
    @Published private(set) var forwardStack: [Int] = []
    @Published var selection: Int?
    @Published var metric: DiskUsageMetric = .allocated {
        didSet { if metric != oldValue { refreshRows() } }
    }
    @Published var listMode: ListMode = .contents {
        didSet { if listMode != oldValue { selection = nil; refreshRows() } }
    }
    @Published private(set) var review: StorageReview?
    @Published private(set) var candidates: [Int] = []
    @Published private(set) var disagreements: [StorageReview.Disagreement] = []
    @Published private(set) var levoOutsideScan = 0
    @Published private(set) var levoStatus: String?
    @Published private(set) var levoCount = 0
    @Published private(set) var reviewing = false
    @Published private(set) var basket: [Int] = []
    @Published private(set) var trashed: Set<Int> = []
    @Published private(set) var actionMessage: String?
    @Published private(set) var trashing = false
    let decisions: StorageDecisionStore
    /// Saved scans. Nil (as in tests) means every scan is full and nothing is saved.
    private let baselines: StorageBaselineStore?
    /// What the last scan was: a full scan, or a patch of a saved one.
    @Published private(set) var scanNote: String?
    /// Shown under the spinner while a saved scan is loaded and checked.
    @Published private(set) var scanStatus: String?
    @Published private(set) var changes: [Change] = []
    @Published private(set) var baselineDate: Date?
    private var levo: [String: LevoFinding] = [:]
    private var reviewGeneration = 0
    private var decisionWatch: AnyCancellable?

    private let scanner: Scan
    private let volumeLoader: @Sendable () async throws -> [MountedVolume]
    private var control: DiskScanControl?
    private(set) var scanTask: Task<Void, Never>?
    private(set) var generation = 0

    init(
        root: URL,
        scanner: @escaping Scan = { url, control, progress in
            try await DiskUsageScanner.scan(
                root: url, control: control, options: .storage(for: url), progress: progress)
        },
        volumeLoader: @escaping @Sendable () async throws -> [MountedVolume] = {
            try await MountedVolume.load()
        },
        decisions: StorageDecisionStore? = nil,
        baselines: StorageBaselineStore? = nil
    ) {
        self.root = root.standardizedFileURL
        self.scanner = scanner
        self.volumeLoader = volumeLoader
        self.decisions = decisions ?? StorageDecisionStore()
        self.baselines = baselines
        decisionWatch = self.decisions.$decisions.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.rebuildReview() }
        }
    }

    // MARK: Scan lifecycle

    /// Starts the first scan of the opening root. Later calls are ignored.
    func start() { if phase == .idle { scan(root) } }
    /// Reads everything again, ignoring the saved scan.
    func rescan() { scan(root, full: true) }

    /// Stops a running scan; also used when the sheet goes away.
    func cancel() {
        guard phase == .scanning else { return }
        invalidate(); phase = .cancelled
    }

    /// Reads the mounted volumes again. Called on open and on every mount or unmount.
    func loadVolumes() async {
        let volumes = (try? await volumeLoader()) ?? []
        let present = await Task.detached { DiskUsageRoots.dataVolumePresent() }.value
        if !Task.isCancelled {
            sources = DiskUsageRoots.sources(volumes: volumes, dataVolumePresent: present)
        }
    }

    private func invalidate() {
        generation += 1
        control?.cancel(); control = nil
        scanTask?.cancel(); scanTask = nil
    }

    func scan(_ chosen: URL, full: Bool = false) {
        invalidate()
        let url = chosen.standardizedFileURL
        root = url
        snapshot = nil; rows = []; focusID = 0; selection = nil
        backStack = []; forwardStack = []
        review = nil; candidates = []; disagreements = []; basket = []; trashed = []
        actionMessage = nil; listMode = .contents
        progress = nil; browseError = nil
        scanNote = nil; scanStatus = nil; changes = []; baselineDate = nil
        phase = .scanning
        let token = generation
        let control = DiskScanControl()
        self.control = control
        let scanner = scanner
        let baselines = baselines
        scanTask = Task { [weak self] in
            do {
                let report: (@Sendable (DiskScanProgress) -> Void) = { progress in
                    Task { @MainActor in self?.receive(progress, token: token) }
                }
                guard let baselines else {
                    let snapshot = try await scanner(url, control, report)
                    try Task.checkCancellation()
                    self?.finish(snapshot, token: token)
                    return
                }
                let result = try await Self.scanUsingBaseline(
                    url, full: full, store: baselines, control: control, progress: report,
                    status: { text in Task { @MainActor in self?.receiveStatus(text, token: token) } })
                try Task.checkCancellation()
                self?.finish(result, token: token)
            } catch {
                self?.fail(error, token: token)
            }
        }
    }

    struct BaselineScan: Sendable {
        let snapshot: DiskUsageSnapshot
        /// The saved scan this one patched, when it was a patch.
        let previous: StorageBaseline.Header?
        let changedFolders: Int
        let seconds: Double
        let changes: [Change]
    }

    /// Patches the saved scan of this root with the folders macOS reports as changed
    /// since it, or scans everything when there is no usable saved scan. Then saves
    /// the result as the new baseline, with the event position taken before scanning.
    nonisolated static func scanUsingBaseline(
        _ url: URL, full: Bool, store: StorageBaselineStore, control: DiskScanControl,
        progress: @escaping @Sendable (DiskScanProgress) -> Void,
        status: @escaping @Sendable (String) -> Void
    ) async throws -> BaselineScan {
        let options = DiskScanOptions.storage(for: url)
        let key = StorageBaseline.settingsKey(options)
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        let rootPath = realpath(url.path, &resolved) != nil ? String(cString: resolved) : url.path
        let eventID = StorageChanges.currentEventID()
        let journal = StorageChanges.journalID(for: rootPath)
        var update: DiskScanUpdate?
        var previous: StorageBaseline?
        if !full {
            status("Loading the saved scan…")
            let saved = store.load(rootPath: rootPath)
            if let saved, saved.header.settingsKey == key {
                status("Checking what changed since \(saved.header.scannedAt.formatted(date: .abbreviated, time: .shortened))…")
                if let changes = StorageChanges.since(
                    saved.header.eventID, journalID: saved.header.journalID, rootPath: rootPath)
                {
                    update = DiskScanUpdate(baseline: saved.snapshot, changes: changes)
                    previous = saved
                    status("Re-reading \(counted(changes.changedFolderCount, "changed folder"))…")
                } else {
                    status("The change history can't be trusted for this scan; reading everything…")
                }
            } else if saved != nil {
                status("The saved scan was made with different rules; reading everything once.")
            } else {
                status("No saved scan yet: reading everything once. Later opens re-read only what changed.")
            }
        }
        let started = Date()
        let snapshot = try await DiskUsageScanner.scan(
            root: url, control: control, options: options, update: update, progress: progress)
        let seconds = Date().timeIntervalSince(started)
        var changes: [Change] = []
        if let previous, let update {
            changes = Self.diff(previous.snapshot, snapshot, update.changes)
        }
        let header = StorageBaseline.Header(
            rootPath: snapshot.rootPath, eventID: eventID, journalID: journal, scannedAt: Date(),
            settingsKey: key, scannedEntries: snapshot.scannedEntries,
            skippedEntries: snapshot.skippedEntries, issues: snapshot.issues,
            capacityBytes: snapshot.capacityBytes, availableBytes: snapshot.availableBytes)
        Task.detached(priority: .utility) {
            try? store.save(StorageBaseline(header: header, snapshot: snapshot))
        }
        return BaselineScan(
            snapshot: snapshot, previous: previous?.header,
            changedFolders: update?.changes.changedFolderCount ?? 0, seconds: seconds,
            changes: changes)
    }

    /// Folders that changed size, from the folders macOS reported: old total, new total.
    nonisolated static func diff(
        _ old: DiskUsageSnapshot, _ new: DiskUsageSnapshot, _ changes: StorageChangeSet
    ) -> [Change] {
        var seen = Set<Int>()
        var result: [Change] = []
        for path in changes.dirty.union(changes.fullScan) {
            guard let id = new.deepestNode(forPath: path), seen.insert(id).inserted else { continue }
            let node = new.nodes[id]
            let before = old.exactNode(forPath: node.path).map { old.nodes[$0].allocatedBytes }
            if before == node.allocatedBytes { continue }
            result.append(Change(id: id, previousBytes: before, currentBytes: node.allocatedBytes))
        }
        result.sort { abs($0.delta) > abs($1.delta) }
        return Array(result.prefix(500))
    }

    private func receiveStatus(_ text: String, token: Int) {
        guard token == generation, phase == .scanning else { return }
        scanStatus = text
    }

    private func finish(_ result: BaselineScan, token: Int) {
        guard token == generation, phase == .scanning else { return }
        let elapsed = result.seconds < 10
            ? String(format: "%.1f s", result.seconds) : "\(Int(result.seconds.rounded())) s"
        if let previous = result.previous {
            baselineDate = previous.scannedAt
            scanNote =
                "Updated the saved scan of \(previous.scannedAt.formatted(date: .abbreviated, time: .shortened)): \(counted(result.changedFolders, "changed folder")) re-read in \(elapsed). Full Rescan reads everything again."
        } else {
            scanNote = "Full scan in \(elapsed). Saved, so opening this folder next time re-reads only what changed."
        }
        changes = result.changes
        finish(result.snapshot, token: token)
    }

    private func receive(_ progress: DiskScanProgress, token: Int) {
        guard token == generation, phase == .scanning else { return }
        self.progress = progress
    }

    private func finish(_ snapshot: DiskUsageSnapshot, token: Int) {
        guard token == generation, phase == .scanning else { return }
        control = nil; scanTask = nil
        self.snapshot = snapshot
        focusID = snapshot.rootID; selection = nil
        backStack = []; forwardStack = []
        phase = .finished
        rebuildReview()
    }

    private func fail(_ error: Error, token: Int) {
        guard token == generation, phase == .scanning else { return }
        control = nil; scanTask = nil
        phase = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
    }

    // MARK: Tree access

    /// Scanner ids are positions in `snapshot.nodes`.
    func node(_ id: Int?) -> DiskUsageNode? {
        guard let id, let snapshot, snapshot.nodes.indices.contains(id),
            snapshot.nodes[id].id == id
        else { return nil }
        return snapshot.nodes[id]
    }

    var focus: DiskUsageNode? { node(focusID) }
    var selectedNode: DiskUsageNode? { node(selection) }
    var focusBytes: UInt64 { focus.map { metric.bytes(in: $0) } ?? 0 }

    /// Root-to-focus chain for the breadcrumb bar.
    var breadcrumbs: [DiskUsageNode] {
        var chain: [DiskUsageNode] = []
        var current = focus
        while let node = current, chain.count <= (snapshot?.nodes.count ?? 0) {
            chain.insert(node, at: 0)
            current = node.parentID.flatMap { self.node($0) }
        }
        return chain
    }

    var canGoUp: Bool { focus?.parentID != nil }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// Chart, list and breadcrumbs all navigate through here. Moving to a new
    /// folder records history and drops anything the user had gone back from.
    func drill(_ id: Int) {
        guard let target = node(id), target.isDirectory, target.id != focusID else { return }
        backStack.append(focusID); forwardStack = []
        show(target.id)
    }

    func up() { if let parent = focus?.parentID { drill(parent) } }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(focusID)
        show(previous)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(focusID)
        show(next)
    }

    private func show(_ id: Int) {
        focusID = id; selection = nil
        refreshRows()
    }

    private func refreshRows() {
        guard let focus, let snapshot else { rows = []; return }
        let metric = metric
        let disagreeing = Set(disagreements.map(\.id))
        let basketSet = Set(basket)
        func row(_ node: DiskUsageNode, total: UInt64, subtitle: String? = nil) -> DiskUsageRow {
            let bytes = metric.bytes(in: node)
            return DiskUsageRow(
                id: node.id, name: node.name, isDirectory: node.isDirectory, bytes: bytes,
                fraction: total > 0 ? min(1, Double(bytes) / Double(total)) : 0, kind: node.kind,
                label: review?.label(for: node.id), levoDisagrees: disagreeing.contains(node.id),
                subtitle: subtitle, inBasket: basketSet.contains(node.id),
                movedToTrash: trashed.contains(node.id))
        }
        switch listMode {
        case .contents:
            let total = metric.bytes(in: focus)
            rows = focus.children.compactMap { node($0) }
                .sorted {
                    let left = metric.bytes(in: $0), right = metric.bytes(in: $1)
                    if left != right { return left > right }
                    let order = $0.name.localizedStandardCompare($1.name)
                    return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
                }
                .map { row($0, total: total) }
        case .removable:
            let total = metric.bytes(in: snapshot.nodes[snapshot.rootID])
            rows = candidates.compactMap { node($0) }
                .map { row($0, total: total, subtitle: location(of: $0)) }
        case .changed:
            let since = baselineDate.map { " since \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            rows = changes.compactMap { change in
                node(change.id).map { node in
                    let sign = change.delta >= 0 ? "+" : "−"
                    let amount = formattedBytes(UInt64(change.delta.magnitude))
                    let was = change.previousBytes.map { "was \(formattedBytes($0))" } ?? "new"
                    return row(
                        node, total: max(change.currentBytes, change.previousBytes ?? 0),
                        subtitle: "\(sign)\(amount)\(since), \(was) · \(location(of: node))")
                }
            }
        case .levo:
            let total = metric.bytes(in: snapshot.nodes[snapshot.rootID])
            rows = disagreements.compactMap { item in
                node(item.id).map {
                    row($0, total: total, subtitle: "\(item.finding.recommendationText) · \(location(of: $0))")
                }
            }
        }
    }

    /// Where a node sits, relative to the scanned root, for list subtitles.
    func location(of node: DiskUsageNode) -> String {
        let path = StorageRules.logicalPath(node.path)
        let home = NSHomeDirectory()
        let shown = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        return (shown as NSString).deletingLastPathComponent
    }

    // MARK: Review

    /// Recomputes labels, the removable list and Levo disagreements off the main
    /// thread after a scan, a decision or a Levo import.
    func rebuildReview() {
        guard let snapshot else { return }
        let review = StorageReview(snapshot: snapshot, decisions: decisions.decisions, levo: levo)
        self.review = review
        basket.removeAll { review.removalBlocker(for: $0) != nil }
        refreshRows()
        reviewGeneration += 1
        let token = reviewGeneration
        reviewing = true
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                (review.candidates(), review.levoDisagreements())
            }.value
            guard let self, token == self.reviewGeneration else { return }
            self.candidates = result.0
            self.disagreements = result.1.rows
            self.levoOutsideScan = result.1.outsideScan
            self.reviewing = false
            self.refreshRows()
        }
    }

    /// Reads Levo's findings (read-only) and compares them with this review.
    func loadLevo(
        _ loader: @escaping @Sendable () throws -> [String: LevoFinding] = { try LevoImport.load() }
    ) async {
        do {
            let findings = try await Task.detached(priority: .utility) { try loader() }.value
            levo = findings
            levoCount = findings.values.filter(\.wantsRemoval).count
            levoStatus = nil
            rebuildReview()
        } catch {
            levoStatus = error.localizedDescription
        }
    }

    func label(for id: Int?) -> StorageLabel? { id.flatMap { review?.label(for: $0) } }
    func levoFinding(for id: Int?) -> LevoFinding? { id.flatMap { review?.levoFinding(for: $0) } }
    func removalBlocker(for id: Int) -> String? {
        if trashed.contains(id) { return "Already moved to the Trash." }
        // Not `review?.removalBlocker(for:) ?? …`: that would turn "nothing blocks it"
        // (nil) into "not ready" and refuse every item.
        guard let review else { return "The review is not ready." }
        return review.removalBlocker(for: id)
    }

    func decide(_ verdict: StorageVerdict?, for id: Int) {
        guard let node = node(id), node.kind != .smallFiles else { return }
        decisions.set(verdict, for: StorageRules.logicalPath(node.path))
    }

    func decision(for id: Int?) -> StorageDecision? {
        guard let node = node(id), node.kind != .smallFiles else { return nil }
        return decisions.decisions[StorageRules.logicalPath(node.path)]
    }

    // MARK: Cleanup basket

    var basketBytes: UInt64 { basket.compactMap { node($0)?.allocatedBytes }.reduce(0, +) }

    func addToBasket(_ ids: [Int]) {
        for id in ids where !basket.contains(id) && removalBlocker(for: id) == nil {
            // An item inside one already in the basket is already covered, and a
            // folder replaces anything of its own already there.
            if basket.contains(where: { isAncestor($0, of: id) }) { continue }
            basket.removeAll { isAncestor(id, of: $0) }
            basket.append(id)
        }
        refreshRows()
    }

    func removeFromBasket(_ id: Int) {
        basket.removeAll { $0 == id }
        refreshRows()
    }

    func clearBasket() { basket = []; refreshRows() }

    private func isAncestor(_ ancestor: Int, of id: Int) -> Bool {
        var current = node(id)?.parentID
        while let parent = current {
            if parent == ancestor { return true }
            current = node(parent)?.parentID
        }
        return false
    }

    /// Basket items that still match what the scan saw: same inode, same kind,
    /// still allowed. Anything else is left out and reported.
    func verifiedBasket() -> (urls: [URL], ids: [Int], problems: [String]) {
        var urls: [URL] = []
        var ids: [Int] = []
        var problems: [String] = []
        for id in basket {
            guard let node = node(id) else { continue }
            if let blocker = removalBlocker(for: id) {
                problems.append("\(node.name): \(blocker)"); continue
            }
            var info = stat()
            guard lstat(node.path, &info) == 0 else {
                problems.append("\(node.name): no longer exists."); continue
            }
            guard info.st_ino == node.inode,
                (info.st_mode & S_IFMT == S_IFDIR) == node.isDirectory
            else {
                problems.append("\(node.name): changed since the scan. Rescan first."); continue
            }
            urls.append(URL(fileURLWithPath: node.path, isDirectory: node.isDirectory))
            ids.append(id)
        }
        return (urls, ids, problems)
    }

    func moveBasketToTrash(using actions: StorageFileActions) {
        guard !trashing else { return }
        let checked = verifiedBasket()
        guard !checked.urls.isEmpty else {
            actionMessage = checked.problems.isEmpty
                ? "Nothing to move." : checked.problems.joined(separator: "\n")
            return
        }
        trashing = true
        let byPath = Dictionary(uniqueKeysWithValues: zip(checked.urls.map(\.path), checked.ids))
        actions.trash(checked.urls) { [weak self] moved in
            guard let self else { return }
            self.trashing = false
            let movedIDs = moved.compactMap { byPath[$0.path] }
            self.trashed.formUnion(movedIDs)
            self.basket.removeAll { movedIDs.contains($0) }
            let bytes = movedIDs.compactMap { self.node($0)?.allocatedBytes }.reduce(0, +)
            var lines = [
                Self.movedMessage(moved: movedIDs.count, of: checked.urls.count, bytes: bytes)
            ]
            lines.append(contentsOf: checked.problems)
            self.actionMessage = lines.joined(separator: "\n")
            self.refreshRows()
        }
    }

    /// What the basket reports after moving: how many moved, what that is on disk,
    /// when the space returns and how to undo it.
    nonisolated static func movedMessage(moved: Int, of total: Int, bytes: UInt64) -> String {
        guard moved > 0 else { return "Nothing was moved to the Trash." }
        let what = moved == total ? counted(moved, "item") : "\(moved.formatted()) of \(counted(total, "item"))"
        return
            "Moved \(what) to the Trash (\(formattedBytes(bytes)) on disk). The space comes back when you empty the Trash. Edit ▸ Undo puts \(moved == 1 ? "it" : "them") back."
    }

    /// After Undo the items are back where they were; the scan still describes them.
    func noteUndo() {
        let count = trashed.count
        trashed = []
        actionMessage = "Asked to put \(counted(count, "item")) back. Rescan to confirm \(count == 1 ? "it is where it was" : "they are where they were")."
        refreshRows()
    }

    // MARK: Browsing

    /// The folder FinderSearch should show for a node (the focus when `id` is nil
    /// or unknown): the node itself when it is a folder, otherwise the folder that
    /// holds it. Nil, with `browseError` set, when that folder has disappeared.
    func browseURL(for id: Int?) -> URL? {
        guard let node = node(id) ?? focus else { return nil }
        var path = node.isDirectory ? node.path : (node.path as NSString).deletingLastPathComponent
        if path.isEmpty { path = "/" }
        path = DiskUsageRoots.browsePath(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            browseError = "“\((path as NSString).lastPathComponent)” is no longer available."
            return nil
        }
        browseError = nil
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

// MARK: - Formatting

/// "1 item", "1,204 items": a count with its noun, singular only for exactly one.
/// Pass the plural when it is not the singular plus "s".
func counted(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
    "\(count.formatted()) \(count == 1 ? singular : plural ?? singular + "s")"
}

private func formattedBytes(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}

private func urlLabel(_ url: URL) -> String {
    let name = url.lastPathComponent
    guard name.isEmpty || url.path == "/" else { return name }
    return (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "/"
}

private func nodeLabel(_ node: DiskUsageNode) -> String {
    node.parentID == nil ? urlLabel(URL(fileURLWithPath: node.path)) : node.name
}

extension StorageVerdict {
    var color: Color {
        switch self {
        case .keep: .green
        case .hold: .orange
        case .removable: .blue
        }
    }

    var symbol: String {
        switch self {
        case .keep: "lock.fill"
        case .hold: "pause.circle.fill"
        case .removable: "arrow.3.trianglepath"
        }
    }
}

/// The small Keep / Hold / OK to remove tag on a row.
private struct VerdictChip: View {
    let label: StorageLabel

    var body: some View {
        Text(label.verdict.title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(label.verdict.color)
            .background(label.verdict.color.opacity(0.14), in: Capsule())
            .opacity(label.isInherited ? 0.6 : 1)
            .help("\(label.title). \(label.reason)")
            .accessibilityLabel("\(label.verdict.title): \(label.title)")
    }
}

extension DiskUsageMetric {
    fileprivate var surfaceTitle: String {
        switch self {
        case .allocated: "On Disk"
        case .logical: "File Size"
        }
    }
}

// MARK: - View

/// The Disk Usage tool: scan a folder or volume, explore it as a sunburst with a
/// size-ranked list beside it, and hand a folder back to the browser. Read-only.
struct DiskUsageView: View {
    let onBrowse: (URL) -> Void
    let fileActions: StorageFileActions?
    @StateObject private var model: DiskUsageModel
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFolder = false
    @State private var showingIssues = false
    @State private var showingAbout = false
    @State private var showingBasket = false
    @State private var confirmingTrash = false

    init(rootURL: URL, fileActions: StorageFileActions? = nil, onBrowse: @escaping (URL) -> Void) {
        self.onBrowse = onBrowse
        self.fileActions = fileActions
        _model = StateObject(
            wrappedValue: DiskUsageModel(root: rootURL, baselines: StorageBaselineStore.shared))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomBar
        }
        .frame(minWidth: 900, idealWidth: 1040, minHeight: 600, idealHeight: 720)
        .task {
            model.start()
            await model.loadVolumes()
            await model.loadLevo()
        }
        .sheet(isPresented: $showingBasket) { basketSheet }
        .onDisappear { model.cancel() }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
        ) { _ in Task { await model.loadVolumes() } }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)
        ) { _ in Task { await model.loadVolumes() } }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.scan(url) }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                choosingFolder = true
            } label: {
                Label("Choose Folder…", systemImage: "folder.badge.plus")
            }
            .labelStyle(.iconOnly)
            .help("Scan another folder")
            Menu {
                ForEach(model.sources) { source in
                    Button(source.title) { model.scan(source.url) }
                }
            } label: {
                Label("Disks", systemImage: "externaldrive")
            }
            .fixedSize()
            .disabled(model.sources.isEmpty)
            .help("Scan a mounted disk")
            Divider().frame(height: 18)
            if model.phase == .finished {
                Button {
                    model.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!model.canGoBack).help("Back")
                .keyboardShortcut("[")
                .accessibilityLabel("Back")
                Button {
                    model.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!model.canGoForward).help("Forward")
                .keyboardShortcut("]")
                .accessibilityLabel("Forward")
                Button {
                    model.up()
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(!model.canGoUp).help("Show the enclosing folder")
                .accessibilityLabel("Up one folder")
                breadcrumbs
            } else {
                Text(urlLabel(model.root)).font(.headline).lineLimit(1)
            }
            Spacer(minLength: 8)
            Picker("Size", selection: $model.metric) {
                ForEach(DiskUsageMetric.allCases, id: \.self) { metric in
                    Text(metric.surfaceTitle).tag(metric)
                }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 180)
            .help(
                "On Disk counts the blocks files occupy. File Size counts the bytes they contain."
            )
            .accessibilityLabel("Size to display")
            if model.phase == .finished {
                Button {
                    showingBasket = true
                } label: {
                    Label(
                        model.basket.isEmpty
                            ? "Basket" : "Basket · \(model.basket.count.formatted()) · \(formattedBytes(model.basketBytes))",
                        systemImage: "trash")
                }
                .fixedSize()
                .help("See what is in the basket and move it to the Trash")
            }
            if model.phase == .scanning {
                Button("Stop") { model.cancel() }
            } else {
                Button {
                    model.rescan()
                } label: {
                    Label("Full Rescan", systemImage: "arrow.clockwise")
                }
                .labelStyle(.iconOnly)
                .help("Full Rescan: read everything under \(model.root.path) again instead of only what changed")
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var breadcrumbs: some View {
        let chain = model.breadcrumbs
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(chain.enumerated()), id: \.element.id) { position, node in
                    if position > 0 {
                        Image(systemName: "chevron.right").font(.caption2)
                            .foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    if position == chain.count - 1 {
                        Text(nodeLabel(node)).fontWeight(.semibold).lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Button(nodeLabel(node)) { model.drill(node.id) }
                            .buttonStyle(.link).lineLimit(1)
                            .accessibilityHint("Show this folder")
                    }
                }
            }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle, .scanning: scanningView
        case .cancelled:
            ContentUnavailableView(
                "Scan Stopped", systemImage: "stop.circle",
                description: Text("Scanning \(model.root.path) was stopped before it finished."))
        case .failed(let message):
            ContentUnavailableView(
                "Couldn’t Scan", systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
            .textSelection(.enabled)
        case .finished: resultView
        }
    }

    private var scanningView: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.large)
            Text(model.scanStatus ?? "Scanning \(model.root.path)…").font(.headline)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 520)
            Text(counted(model.progress?.entries ?? 0, "item"))
                .monospacedDigit().foregroundStyle(.secondary)
            Text(model.progress?.path ?? " ")
                .font(.caption).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 520)
        }
        .padding(24)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var resultView: some View {
        if let snapshot = model.snapshot {
            HStack(spacing: 0) {
                chartPane(snapshot).frame(minWidth: 400, maxWidth: .infinity)
                Divider()
                listPane.frame(minWidth: 320, idealWidth: 360, maxWidth: 460)
            }
        }
    }

    @ViewBuilder private func chartPane(_ snapshot: DiskUsageSnapshot) -> some View {
        if model.focusBytes == 0 {
            ContentUnavailableView(
                "Nothing to Chart", systemImage: "chart.pie",
                description: Text("This folder has no content that uses space."))
        } else {
            DiskUsageChart(
                snapshot: snapshot, focusID: model.focusID, metric: model.metric,
                selection: $model.selection,
                navigate: { model.drill($0) }
            )
            .padding(16)
        }
    }

    // MARK: List

    private var listPane: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $model.listMode) {
                Text("Contents").tag(DiskUsageModel.ListMode.contents)
                Text(model.reviewing ? "Removable…" : "Removable (\(model.candidates.count))")
                    .tag(DiskUsageModel.ListMode.removable)
                Text("Levo disagrees (\(model.disagreements.count))").tag(DiskUsageModel.ListMode.levo)
                Text("Changed (\(model.changes.count))").tag(DiskUsageModel.ListMode.changed)
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 14).padding(.top, 10)
            .help("This folder's contents, everything that is OK to remove, where Levo would remove something we keep or hold, or folders that changed size since the saved scan")
            if model.listMode == .contents {
                focusHeader
            } else {
                modeHeader
            }
            Divider()
            if model.rows.isEmpty {
                emptyList
            } else {
                List(selection: $model.selection) {
                    ForEach(model.rows) { row in
                        rowView(row)
                    }
                }
                .onKeyPress(.return) {
                    guard model.listMode == .contents, let id = model.selection,
                        model.node(id)?.isDirectory == true, model.node(id)?.kind == .entry
                    else { return .ignored }
                    model.drill(id); return .handled
                }
                .accessibilityLabel("Items, largest first")
            }
            Divider()
            selectionDetail
        }
    }

    @ViewBuilder private var emptyList: some View {
        switch model.listMode {
        case .contents:
            ContentUnavailableView(
                "Empty Folder", systemImage: "folder",
                description: Text("There is nothing in this folder."))
        case .removable:
            ContentUnavailableView(
                model.reviewing ? "Reviewing…" : "Nothing to Remove", systemImage: "checkmark.shield",
                description: Text(
                    "Only folders a rule recognises as rebuildable or replaceable, or that you marked OK to remove, are listed."))
        case .changed:
            ContentUnavailableView(
                model.baselineDate == nil ? "No Saved Scan Yet" : "Nothing Changed Size",
                systemImage: "clock.arrow.circlepath",
                description: Text(
                    model.baselineDate == nil
                        ? "This was a full scan. Next time, only folders that changed are read again and listed here."
                        : "No folder reported as changed is a different size now."))
        case .levo:
            ContentUnavailableView(
                "No Disagreements", systemImage: "checkmark.circle",
                description: Text(
                    model.levoStatus
                        ?? "Nothing Levo would remove is kept or held here\(model.levoOutsideScan > 0 ? " (\(model.levoOutsideScan.formatted()) of Levo's items \(model.levoOutsideScan == 1 ? "is" : "are") outside this scan)" : "")."))
        }
    }

    private var modeHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                switch model.listMode {
                case .removable:
                    Text("OK to remove").font(.headline)
                    Text("\(removableCount) · \(formattedBytes(model.candidates.compactMap { model.node($0)?.allocatedBytes }.reduce(0, +))) on disk")
                        .font(.caption).foregroundStyle(.secondary)
                case .levo:
                    Text("Levo would remove \(counted(model.disagreements.count, "thing")) we keep or hold").font(.headline)
                    Text(
                        model.levoStatus
                            ?? "\(counted(model.levoCount, "Levo removal")) checked · \(model.levoOutsideScan.formatted()) \(model.levoOutsideScan == 1 ? "is" : "are") outside this scan"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                case .changed:
                    Text("Changed since the saved scan").font(.headline)
                    Text(
                        model.baselineDate.map { "Compared with the scan of \($0.formatted(date: .abbreviated, time: .shortened))" }
                            ?? "No saved scan to compare with yet"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                case .contents:
                    EmptyView()
                }
            }
            Spacer(minLength: 4)
            if model.listMode == .removable {
                Button("Add All") { model.addToBasket(model.candidates) }
                    .disabled(model.candidates.isEmpty)
                    .help("Put everything listed in the basket")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// "128 folders" when every candidate is a folder, otherwise "128 items".
    private var removableCount: String {
        let allFolders = model.candidates.allSatisfy { model.node($0)?.isDirectory == true }
        return counted(model.candidates.count, allFolders ? "folder" : "item")
    }

    private var focusHeader: some View {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.focus.map(nodeLabel) ?? "")
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(counted(model.rows.count, "item"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(formattedBytes(model.focusBytes)).font(.headline).monospacedDigit()
                Button {
                    browse(model.focusID)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .help("Browse this folder in FinderSearch")
                .accessibilityLabel("Browse this folder in FinderSearch")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func rowView(_ row: DiskUsageRow) -> some View {
        HStack(spacing: 8) {
            Image(
                systemName: row.kind == .smallFiles
                    ? "square.stack.3d.down.right" : row.isDirectory ? "folder.fill" : "doc"
            )
            .foregroundStyle(row.isDirectory ? Color.accentColor : Color.secondary)
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                        .strikethrough(row.movedToTrash)
                        .foregroundStyle(row.movedToTrash ? .secondary : .primary)
                    if let label = row.label { VerdictChip(label: label) }
                    if row.levoDisagrees {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption2)
                            .foregroundStyle(.red)
                            .help("Levo would remove this; the review keeps or holds it")
                            .accessibilityLabel("Levo disagrees")
                    }
                    if row.inBasket {
                        Image(systemName: "trash.circle.fill").font(.caption)
                            .foregroundStyle(.blue).help("In the basket")
                            .accessibilityLabel("In the basket")
                    }
                }
                if let subtitle = row.subtitle {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                ProgressView(value: row.fraction).controlSize(.mini)
            }
            Text(row.fraction.formatted(.percent.precision(.fractionLength(0...1))))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Text(formattedBytes(row.bytes)).monospacedDigit()
                .frame(minWidth: 62, alignment: .trailing)
            if row.isDirectory && row.kind == .entry && model.listMode == .contents {
                Button {
                    model.drill(row.id)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.borderless)
                .help("Show the contents of \(row.name)")
                .accessibilityLabel("Show contents of \(row.name)")
            } else {
                Color.clear.frame(width: 16, height: 1)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                if row.isDirectory && row.kind == .entry && model.listMode == .contents {
                    model.drill(row.id)
                }
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            "\(formattedBytes(row.bytes)), \(row.fraction.formatted(.percent.precision(.fractionLength(0))))"
        )
    }

    @ViewBuilder private var selectionDetail: some View {
        if let node = model.selectedNode {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(node.name).font(.subheadline.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(StorageRules.logicalPath(node.path)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Text(sizeLine(node)).font(.caption).monospacedDigit()
                    if let sharing = sharingNote(node) {
                        Text(sharing).font(.caption).foregroundStyle(.secondary)
                    }
                    labelDetail(node)
                    if let finding = model.levoFinding(for: node.id) {
                        Text("\(finding.recommendationText) — “\(finding.title)”, \(finding.group.isEmpty ? "no group" : finding.group). \(finding.comesBackText).")
                            .font(.caption)
                            .foregroundStyle(
                                finding.wantsRemoval && model.label(for: node.id)?.verdict != .removable
                                    ? .red : .secondary)
                    }
                    if node.kind != .smallFiles && node.parentID != nil { decisionButtons(node) }
                    HStack {
                        Button(node.isDirectory ? "Browse in FinderSearch" : "Browse Containing Folder") {
                            browse(node.id)
                        }
                        if node.kind != .smallFiles && node.parentID != nil {
                            basketButton(node)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .frame(maxHeight: 280)
        } else {
            Text("Select something to see why it has its label, make your own call, or put it in the basket.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
    }

    private func sizeLine(_ node: DiskUsageNode) -> String {
        var text = "On disk \(formattedBytes(node.allocatedBytes)) · File size \(formattedBytes(node.logicalBytes))"
        if node.descendantCount > 0 {
            text += " · " + (node.kind == .smallFiles
                ? counted(Int(node.descendantCount), "file") : counted(Int(node.descendantCount), "item") + " inside")
        }
        return text
    }

    private func sharingNote(_ node: DiskUsageNode) -> String? {
        switch node.sharing {
        case .none: return nil
        case .hardLinkCopy: return "Another hard link to a file counted elsewhere: removing this frees nothing."
        case .cloneCopy: return "A clone of a file counted elsewhere: its blocks are shared, so removing it frees almost nothing."
        case .cloneOriginal: return "Clones of this file exist elsewhere: removing only this one frees almost nothing."
        case .partlyShared: return "Shares some blocks with another file, so removing it frees less than its size."
        }
    }

    @ViewBuilder private func labelDetail(_ node: DiskUsageNode) -> some View {
        if let label = model.label(for: node.id) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: label.verdict.symbol).foregroundStyle(label.verdict.color)
                    Text("\(label.verdict.title) — \(label.title)").font(.caption.weight(.semibold))
                }
                Text(label.reason).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("No label. No rule recognises this, so it is never offered for removal.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func decisionButtons(_ node: DiskUsageNode) -> some View {
        let current = model.decision(for: node.id)?.verdict
        return HStack(spacing: 6) {
            Text("Your call:").font(.caption).foregroundStyle(.secondary)
            ForEach(StorageVerdict.allCases, id: \.self) { verdict in
                Button(verdict.title) { model.decide(current == verdict ? nil : verdict, for: node.id) }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .tint(current == verdict ? verdict.color : nil)
                    .help(current == verdict ? "Clear your decision" : "Mark \(verdict.title)")
            }
        }
        .disabled(model.decisions.error != nil)
    }

    @ViewBuilder private func basketButton(_ node: DiskUsageNode) -> some View {
        if model.basket.contains(node.id) {
            Button("Remove from Basket") { model.removeFromBasket(node.id) }
        } else {
            let blocker = model.removalBlocker(for: node.id)
            Button("Add to Basket") { model.addToBasket([node.id]) }
                .disabled(blocker != nil)
                .help(blocker ?? "Put this in the basket")
        }
    }

    // MARK: Cleanup basket

    private var basketSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Basket").font(.title2.weight(.semibold))
                Spacer()
                Text("\(counted(model.basket.count, "item")) · \(formattedBytes(model.basketBytes)) on disk")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            if model.basket.isEmpty {
                ContentUnavailableView(
                    "Nothing Picked", systemImage: "trash",
                    description: Text("Add things from the Removable list, or select one and choose Add to Basket."))
                .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.basket, id: \.self) { id in
                        if let node = model.node(id) {
                            HStack {
                                Image(systemName: node.isDirectory ? "folder.fill" : "doc")
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 5) {
                                        Text(node.name).lineLimit(1)
                                        if let label = model.label(for: id) { VerdictChip(label: label) }
                                    }
                                    Text(StorageRules.logicalPath(node.path)).font(.caption2)
                                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    if let label = model.label(for: id) {
                                        Text(label.reason).font(.caption2).foregroundStyle(.tertiary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer()
                                Text(formattedBytes(node.allocatedBytes)).monospacedDigit()
                                Button {
                                    model.removeFromBasket(id)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless).help("Take this out of the basket")
                            }
                        }
                    }
                }
            }
            Text(
                "Moving to the Trash is recoverable: Undo, or Put Back in Finder, restores items. The space comes back only when you empty the Trash. Each item is checked against the scan before it moves; anything changed since is left alone."
            )
            .font(.caption).foregroundStyle(.secondary)
            if let message = model.actionMessage {
                Text(message).font(.caption).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Button("Empty Basket") { model.clearBasket() }.disabled(model.basket.isEmpty)
                if fileActions != nil && !model.trashed.isEmpty {
                    Button("Undo Move to Trash") { fileActions?.undo(); model.noteUndo() }
                        .help("Puts the last moved items back where they were")
                }
                Spacer()
                Button("Done") { showingBasket = false }.keyboardShortcut(.cancelAction)
                Button(model.basket.isEmpty ? "Move to Trash…" : "Move \(counted(model.basket.count, "Item")) to Trash…") {
                    confirmingTrash = true
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.basket.isEmpty || fileActions == nil || model.trashing)
                    .help(fileActions == nil ? "Open Storage Review from a browser window to move files" : "Move everything in the basket to the Trash")
            }
        }
        .padding(16)
        .frame(minWidth: 620, idealWidth: 700, minHeight: 420, idealHeight: 520)
        .confirmationDialog(
            "Move \(counted(model.basket.count, "item")) (\(formattedBytes(model.basketBytes))) to the Trash?",
            isPresented: $confirmingTrash
        ) {
            Button("Move to Trash", role: .destructive) {
                if let fileActions { model.moveBasketToTrash(using: fileActions) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each one is checked again first. Edit ▸ Undo puts \(model.basket.count == 1 ? "it" : "them") back, and nothing is deleted until you empty the Trash.")
        }
    }

    private func browse(_ id: Int) {
        guard let url = model.browseURL(for: id) else { return }
        onBrowse(url)
        dismiss()
    }

    // MARK: Bottom bar

    @ViewBuilder private var bottomBar: some View {
        if let snapshot = model.snapshot, model.phase == .finished {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                if let message = model.browseError {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).font(.caption)
                }
                if let note = DiskUsageRoots.scopeNote(rootPath: snapshot.rootPath) {
                    Label(note, systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if snapshot.issues.contains(where: { $0.contains("Full Disk Access") }) {
                    HStack(spacing: 6) {
                        Label(
                            "macOS blocked some protected folders (Mail, Messages and similar). Their sizes are missing or from the saved scan.",
                            systemImage: "lock.fill"
                        )
                        .foregroundStyle(.orange)
                        Button("Open Privacy Settings") {
                            if let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                            {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.link)
                        .help("Give FinderSearch Full Disk Access, then run Full Rescan")
                    }
                    .font(.caption)
                }
                if snapshot.skippedEntries > 0 || !snapshot.issues.isEmpty {
                    HStack(spacing: 6) {
                        Label(
                            "Partial scan: \(counted(snapshot.skippedEntries, "item")) \(snapshot.skippedEntries == 1 ? "was" : "were") skipped (unreadable, on another volume or cloud-managed), so totals cover only what was scanned.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .foregroundStyle(.orange)
                        if !snapshot.issues.isEmpty {
                            Button("Details") { showingIssues = true }
                                .buttonStyle(.link)
                                .popover(isPresented: $showingIssues) { issuesList(snapshot) }
                        }
                    }
                    .font(.caption)
                }
                if let note = model.scanNote {
                    Label(note, systemImage: "clock.arrow.circlepath").font(.caption)
                }
                HStack(spacing: 6) {
                    Text(scanSummary(snapshot)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Button("About these numbers") { showingAbout = true }
                        .buttonStyle(.link).font(.caption)
                        .popover(isPresented: $showingAbout) { aboutNumbers(snapshot) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private func scanSummary(_ snapshot: DiskUsageSnapshot) -> String {
        guard let root = model.node(snapshot.rootID) else { return "" }
        return
            "Scanned \(counted(snapshot.scannedEntries, "item")) under \(snapshot.rootPath): \(formattedBytes(model.metric.bytes(in: root))) \(model.metric.surfaceTitle.lowercased())."
    }

    private func volumeSummary(capacity: UInt64, available: UInt64?) -> String {
        var text = "The volume holding the scanned folder reports \(formattedBytes(capacity))"
        if let available { text += " with \(formattedBytes(available)) available" }
        return text
            + ". That is the volume’s own figure. It differs from the scanned total because of unscanned areas, other volumes in the same container, snapshots and purgeable space, and the difference is not reclaimable."
    }

    private func aboutNumbers(_ snapshot: DiskUsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let capacity = snapshot.capacityBytes {
                Text(volumeSummary(capacity: capacity, available: snapshot.availableBytes))
            }
            Text(
                "On Disk counts allocated blocks. Hard links and full APFS clones are counted once; clones edited after copying, snapshots and purgeable space are not accounted for, so a total here can differ from the space deleting it frees."
            )
            Text(
                "Small files are grouped and small folders summarised (1 MB for a folder scan; 8 MB and 32 MB for a whole disk or home folder) so large scans stay within bounded memory."
            )
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        .frame(width: 420, alignment: .leading).padding(14)
    }

    private func issuesList(_ snapshot: DiskUsageSnapshot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(snapshot.issues.enumerated()), id: \.offset) { _, issue in
                    Text(issue).font(.caption).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .frame(width: 460, height: 260)
    }
}
