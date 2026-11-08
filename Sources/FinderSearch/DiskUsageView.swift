import AppKit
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

struct DiskUsageRow: Identifiable, Hashable {
    let id: Int
    let name: String
    let isDirectory: Bool
    let bytes: UInt64
    /// Share of the focused folder, 0...1.
    let fraction: Double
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

    private let scanner: Scan
    private let volumeLoader: @Sendable () async throws -> [MountedVolume]
    private var control: DiskScanControl?
    private(set) var scanTask: Task<Void, Never>?
    private(set) var generation = 0

    init(
        root: URL,
        scanner: @escaping Scan = { url, control, progress in
            try await DiskUsageScanner.scan(root: url, control: control, progress: progress)
        },
        volumeLoader: @escaping @Sendable () async throws -> [MountedVolume] = {
            try await MountedVolume.load()
        }
    ) {
        self.root = root.standardizedFileURL
        self.scanner = scanner
        self.volumeLoader = volumeLoader
    }

    // MARK: Scan lifecycle

    /// Starts the first scan of the opening root. Later calls are ignored.
    func start() { if phase == .idle { scan(root) } }
    func rescan() { scan(root) }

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

    func scan(_ chosen: URL) {
        invalidate()
        let url = chosen.standardizedFileURL
        root = url
        snapshot = nil; rows = []; focusID = 0; selection = nil
        backStack = []; forwardStack = []
        progress = nil; browseError = nil
        phase = .scanning
        let token = generation
        let control = DiskScanControl()
        self.control = control
        let scanner = scanner
        scanTask = Task { [weak self] in
            do {
                let snapshot = try await scanner(url, control) { progress in
                    Task { @MainActor in self?.receive(progress, token: token) }
                }
                try Task.checkCancellation()
                self?.finish(snapshot, token: token)
            } catch {
                self?.fail(error, token: token)
            }
        }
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
        refreshRows()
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
        guard let focus, snapshot != nil else { rows = []; return }
        let metric = metric
        let total = metric.bytes(in: focus)
        rows = focus.children.compactMap { node($0) }
            .map { (node: $0, bytes: metric.bytes(in: $0)) }
            .sorted {
                if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                let order = $0.node.name.localizedStandardCompare($1.node.name)
                return order == .orderedSame ? $0.node.id < $1.node.id : order == .orderedAscending
            }
            .map {
                DiskUsageRow(
                    id: $0.node.id, name: $0.node.name, isDirectory: $0.node.isDirectory,
                    bytes: $0.bytes,
                    fraction: total > 0 ? min(1, Double($0.bytes) / Double(total)) : 0)
            }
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
    @StateObject private var model: DiskUsageModel
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFolder = false
    @State private var showingIssues = false

    init(rootURL: URL, onBrowse: @escaping (URL) -> Void) {
        self.onBrowse = onBrowse
        _model = StateObject(wrappedValue: DiskUsageModel(root: rootURL))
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
        }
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
            .help("Scan another folder")
            Menu {
                ForEach(model.sources) { source in
                    Button(source.title) { model.scan(source.url) }
                }
            } label: {
                Label("Disks", systemImage: "externaldrive")
            }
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
            if model.phase == .scanning {
                Button("Stop") { model.cancel() }
            } else {
                Button {
                    model.rescan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .help("Scan \(model.root.path) again")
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
            Text("Scanning \(model.root.path)…").font(.headline)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 520)
            Text("\((model.progress?.entries ?? 0).formatted()) items")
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
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.focus.map(nodeLabel) ?? "")
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("\(model.rows.count.formatted()) items")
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
            Divider()
            if model.rows.isEmpty {
                ContentUnavailableView(
                    "Empty Folder", systemImage: "folder",
                    description: Text("There is nothing in this folder."))
            } else {
                List(selection: $model.selection) {
                    ForEach(model.rows) { row in
                        rowView(row)
                    }
                }
                .onKeyPress(.return) {
                    guard let id = model.selection, model.node(id)?.isDirectory == true
                    else { return .ignored }
                    model.drill(id); return .handled
                }
                .accessibilityLabel("Contents of the focused folder, largest first")
            }
            Divider()
            selectionDetail
        }
    }

    private func rowView(_ row: DiskUsageRow) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(row.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).lineLimit(1).truncationMode(.middle)
                ProgressView(value: row.fraction).controlSize(.mini)
            }
            Text(row.fraction.formatted(.percent.precision(.fractionLength(0...1))))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Text(formattedBytes(row.bytes)).monospacedDigit()
                .frame(minWidth: 62, alignment: .trailing)
            if row.isDirectory {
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
            TapGesture(count: 2).onEnded { if row.isDirectory { model.drill(row.id) } }
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            "\(formattedBytes(row.bytes)), \(row.fraction.formatted(.percent.precision(.fractionLength(0))))"
        )
    }

    @ViewBuilder private var selectionDetail: some View {
        if let node = model.selectedNode {
            VStack(alignment: .leading, spacing: 6) {
                Text(node.name).font(.subheadline.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                Text(node.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Text(
                    "On disk \(formattedBytes(node.allocatedBytes)) · File size \(formattedBytes(node.logicalBytes))"
                )
                .font(.caption).monospacedDigit()
                Button(node.isDirectory ? "Browse in FinderSearch" : "Browse Containing Folder") {
                    browse(node.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        } else {
            Text("Select an item to see where it is and browse to it.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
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
                if snapshot.skippedEntries > 0 || !snapshot.issues.isEmpty {
                    HStack(spacing: 6) {
                        Label(
                            "Partial scan: \(snapshot.skippedEntries.formatted()) items were skipped (unreadable, on another volume or cloud-managed), so totals cover only what was scanned.",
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
                Text(scanSummary(snapshot)).font(.caption).foregroundStyle(.secondary)
                if let capacity = snapshot.capacityBytes {
                    Text(volumeSummary(capacity: capacity, available: snapshot.availableBytes))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(
                    "On Disk counts allocated blocks. APFS clones and shared blocks are counted for every file that uses them, so a total here is not the space deleting it would free."
                )
                .font(.caption2).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private func scanSummary(_ snapshot: DiskUsageSnapshot) -> String {
        guard let root = model.node(snapshot.rootID) else { return "" }
        return
            "Scanned \(snapshot.scannedEntries.formatted()) items under \(snapshot.rootPath): \(formattedBytes(model.metric.bytes(in: root))) \(model.metric.surfaceTitle.lowercased())."
    }

    private func volumeSummary(capacity: UInt64, available: UInt64?) -> String {
        var text = "The volume holding the scanned folder reports \(formattedBytes(capacity))"
        if let available { text += " with \(formattedBytes(available)) available" }
        return text
            + ". That is the volume’s own figure. It differs from the scanned total because of unscanned areas, other volumes in the same container, snapshots and purgeable space, and the difference is not reclaimable."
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
