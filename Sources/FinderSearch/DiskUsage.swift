import Darwin
import Foundation
import os

/// Which byte count drives sizes in the disk-usage views.
enum DiskUsageMetric: String, CaseIterable {
    /// Blocks the filesystem charges for the entry (`st_blocks * 512`).
    case allocated
    /// File length as reported by `st_size`.
    case logical

    func bytes(in node: DiskUsageNode) -> UInt64 {
        switch self {
        case .allocated: return node.allocatedBytes
        case .logical: return node.logicalBytes
        }
    }
}

/// One entry in a scanned tree. `id` is the node's index in `DiskUsageSnapshot.nodes`.
///
/// Byte counts of a directory include everything beneath it plus the directory's own
/// allocation. Directories contribute no logical bytes of their own: `st_size` of a
/// directory is an implementation detail of the filesystem, not file content.
struct DiskUsageNode: Identifiable, Sendable {
    /// What a node stands for.
    enum Kind: UInt8, Sendable {
        /// A real file or folder at `path`.
        case entry
        /// Small files of the parent folder counted together; `path` is the parent's.
        case smallFiles
        /// A small folder whose contents were counted but not kept as nodes.
        case collapsed
    }

    /// How a file's blocks relate to other files.
    enum Sharing: UInt8, Sendable {
        case none
        /// Another hard link to a file already counted: no bytes here.
        case hardLinkCopy
        /// A full APFS clone of a file already counted: its blocks are counted there.
        case cloneCopy
        /// Counted here, and other full clones share these blocks.
        case cloneOriginal
        /// The file shares some blocks with another file (a clone that was later edited).
        case partlyShared
    }

    let id: Int
    let parentID: Int?
    let path: String
    let name: String
    let isDirectory: Bool
    fileprivate(set) var logicalBytes: UInt64
    fileprivate(set) var allocatedBytes: UInt64
    /// Child node ids, largest allocated bytes first; ties by logical bytes, then by
    /// byte-wise name order. Views sorting by another metric must reorder themselves.
    fileprivate(set) var children: [Int]
    fileprivate(set) var kind: Kind
    fileprivate(set) var sharing: Sharing
    /// Entries this node stands for beneath it: every scanned entry under a folder, or
    /// the number of files in a small-files group.
    fileprivate(set) var descendantCount: UInt32
    /// Markers from the folder's own entries, and from everything beneath it.
    fileprivate(set) var markers: StorageMarkers
    fileprivate(set) var subtreeMarkers: StorageMarkers
    /// `StorageRule.id` of the rule that matched this folder during the scan, 0 for none.
    fileprivate(set) var ruleID: UInt8
    /// Inode seen by the scan (0 for groups), so an action can confirm the item is unchanged.
    let inode: UInt64

    init(
        id: Int, parentID: Int?, path: String, name: String, isDirectory: Bool,
        logicalBytes: UInt64, allocatedBytes: UInt64, children: [Int],
        kind: Kind = .entry, sharing: Sharing = .none, descendantCount: UInt32 = 0,
        markers: StorageMarkers = [], subtreeMarkers: StorageMarkers = [], ruleID: UInt8 = 0,
        inode: UInt64 = 0
    ) {
        self.id = id
        self.parentID = parentID
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.children = children
        self.kind = kind
        self.sharing = sharing
        self.descendantCount = descendantCount
        self.markers = markers
        self.subtreeMarkers = subtreeMarkers
        self.ruleID = ruleID
        self.inode = inode
    }

    /// The rule the scan matched for this folder, if any.
    var rule: StorageRule? { StorageRules.rule(ruleID) }

    /// Used when a saved scan is loaded; child order must already be largest first.
    mutating func setChildren(_ ids: [Int]) { children = ids }
}

/// A saved scan to patch, and the folders that changed since it.
struct DiskScanUpdate: Sendable {
    let baseline: DiskUsageSnapshot
    let changes: StorageChangeSet
}

/// How much detail a scan keeps. Totals are exact either way; only how many
/// nodes are kept changes, which bounds memory on disks with millions of files.
struct DiskScanOptions: Sendable {
    /// Files smaller than this (by both measures) are counted into one
    /// "smaller files" node per folder instead of getting a node each.
    var foldFilesBelow: UInt64 = 0
    /// Folders whose whole contents are smaller than this keep their totals but
    /// drop their descendant nodes once scanned. The scan root is never collapsed.
    var collapseFoldersBelow: UInt64 = 0
    /// Folders are no longer entered once this many nodes exist; they are reported as skipped.
    var maxNodes = Int.max
    /// Match `StorageRules` against every folder.
    var classify = false
    /// Home folder the rules interpret paths against.
    var home = NSHomeDirectory()
    /// Threads listing folders ahead of the walk. Folder metadata reads wait on the
    /// disk, so several in flight keep an SSD busy (DaisyDisk scans concurrently too).
    var listingWorkers = 10

    /// Every entry kept, nothing classified: what tests of the raw walk expect.
    static let exact = DiskScanOptions()
    /// What the Storage window uses for a folder: files under 1 MB grouped, folders
    /// under 1 MB summarised.
    static let storage = DiskScanOptions(
        foldFilesBelow: 1 << 20, collapseFoldersBelow: 1 << 20, maxNodes: 4_000_000,
        classify: true)

    /// Coarser detail for a whole volume or home folder. Measured on ~/Library
    /// (6.0M entries), 1 MB thresholds kept 1.2M nodes and peaked at 709 MB; a
    /// 27M-entry Data volume needs coarser grouping to stay bounded.
    static let storageWholeDisk = DiskScanOptions(
        foldFilesBelow: 8 << 20, collapseFoldersBelow: 32 << 20, maxNodes: 4_000_000,
        classify: true)

    static func storage(for root: URL) -> DiskScanOptions {
        let path = root.standardizedFileURL.path
        let wide =
            path == "/" || path == DiskUsageRoots.dataVolumePath || path == NSHomeDirectory()
            || (path.hasPrefix("/Volumes/") && path.split(separator: "/").count == 2)
        return wide ? .storageWholeDisk : .storage
    }
}

/// Result of one scan.
///
/// Precision caveats (all inherent to per-file metadata):
/// - APFS clones share extents, but every clone reports its full `st_blocks`, so allocated
///   totals can exceed the physical space the files occupy and a clone's deletion would
///   not free its shared blocks. Exclusivity is not knowable from `lstat`.
/// - Local snapshots and purgeable space are invisible to a file walk. `capacityBytes` and
///   `availableBytes` come from the volume itself and will not equal the scanned total.
///   The difference is not reclaimable space and must not be presented as such.
/// - Hard-linked files are counted once (first link in deterministic path order); the
///   other links appear as zero-byte nodes. Full APFS clones (same clone id) are treated
///   the same way for allocated bytes; their logical bytes still count, since each copy
///   holds that content. Clones edited after cloning share only some blocks, which file
///   metadata cannot measure; they are marked `partlyShared` and counted in full.
/// - Transparently compressed (decmpfs) files report their compressed `st_blocks` but their
///   uncompressed `st_size`, so logical may be much larger than allocated.
/// - Cloud placeholders (`SF_DATALESS`) are never hydrated; placeholder folders are not
///   entered (reported as skipped) and placeholder files report whatever the filesystem
///   records, typically zero blocks.
struct DiskUsageSnapshot: Sendable {
    let nodes: [DiskUsageNode]
    let rootID: Int
    let rootPath: String
    /// Entries beneath the root that were successfully read (the root itself excluded).
    let scannedEntries: Int
    /// Things the scan could not account for: directories whose contents were not read
    /// (permissions, mount points, placeholders, replaced during the scan), and entries
    /// that vanished or failed `lstat` and so have no node.
    let skippedEntries: Int
    /// Bounded sample of messages describing skipped items (see `DiskUsageScanner.maxIssueSamples`).
    let issues: [String]
    let capacityBytes: UInt64?
    let availableBytes: UInt64?
}

struct DiskScanProgress: Sendable {
    let entries: Int
    let path: String
}

/// Thread-safe cancellation flag shared between the UI and a running scan.
final class DiskScanControl: @unchecked Sendable {
    private let flag = OSAllocatedUnfairLock(initialState: false)

    func cancel() { flag.withLock { $0 = true } }
    var isCancelled: Bool { flag.withLock { $0 } }
}

enum DiskUsageScanError: Error, Equatable, LocalizedError {
    case invalidRoot(path: String, code: Int32)
    case notDirectory(path: String)
    case unreadableRoot(path: String, code: Int32)
    /// The root is a cloud placeholder; listing it would require materializing it.
    case placeholderRoot(path: String)

    var errorDescription: String? {
        switch self {
        case .invalidRoot(let path, let code):
            return "Cannot scan \(path): \(String(cString: strerror(code)))"
        case .notDirectory(let path):
            return "\(path) is not a folder."
        case .unreadableRoot(let path, let code):
            return "Cannot read \(path): \(String(cString: strerror(code)))"
        case .placeholderRoot(let path):
            return "\(path) is a cloud placeholder folder that is not stored on this Mac."
        }
    }
}

/// Read-only walk of one volume using `lstat`-style metadata and directory enumeration only.
/// File contents are never opened, symlinks are never followed, and nothing is hydrated or
/// modified. Every directory is reached through `openat` with `O_NOFOLLOW` from a descriptor
/// on the root, and its identity is checked against what the parent listing reported, so a
/// directory swapped for a symlink or another directory mid-scan is skipped, not followed.
enum DiskUsageScanner {
    /// Upper bound on entries in `DiskUsageSnapshot.issues`, plus one trailing summary line.
    static let maxIssueSamples = 50

    /// `willEnumerate` runs with a queued directory's path just before it is opened; it is a
    /// seam for tests that mutate the tree mid-scan.
    /// With `update`, folders untouched since the saved scan are copied from it and
    /// only changed folders are listed again; totals and rules are recomputed above
    /// them. This mirrors Levo's index maintenance (REA: DiskIndex.handle re-walks
    /// affected paths, DiskIndex.recomputeUp re-sums ancestors from own measurements).
    static func scan(
        root: URL, control: DiskScanControl, options: DiskScanOptions = .exact,
        update: DiskScanUpdate? = nil,
        progress: @escaping @Sendable (DiskScanProgress) -> Void,
        willEnumerate: (@Sendable (String) -> Void)? = nil
    ) async throws -> DiskUsageSnapshot {
        try await BackgroundWork.run {
            try DiskTreeWalker(
                control: control, options: options, update: update, progress: progress,
                willEnumerate: willEnumerate
            )
            .run(root: root)
        }
    }
}

// MARK: - Walker

private struct EntryRecord {
    var nameStart: Int
    var nameLength: Int
    var mode: mode_t
    var device: dev_t
    var inode: UInt64
    var links: nlink_t
    var size: UInt64
    var allocated: UInt64
    var flags: UInt32
    var cloneID: UInt64 = 0
    var cloneRefs: UInt32 = 0
    var extendedFlags: UInt64 = 0
}

private struct PendingDirectory {
    let id: Int
    /// NUL-terminated path components relative to the root ("a\0b\0"; empty for the root).
    /// Raw bytes, so names that are not valid UTF-8 still open, and no path-length limit.
    let relative: [CChar]
    /// Identity the parent listing reported; re-checked after opening.
    let device: dev_t
    let inode: UInt64
    /// Some ancestor (not this folder) holds a `.git` entry.
    let insideProject: Bool
    /// Some ancestor (not this folder) is generated output; see `StorageRules.isGeneratedRoot`.
    var insideGenerated: Bool = false
    /// The same folder in the saved scan being patched, when there is one.
    var baselineID: Int? = nil
}

private enum WalkStep {
    case visit(PendingDirectory)
    /// Every descendant of `id` has been visited; its descendants are `nodes[start...]`.
    case finish(id: Int, start: Int, insideProject: Bool, insideGenerated: Bool)
}

/// Iterative depth-first walker: deep trees cost heap, not stack, and only one directory
/// listing is held in memory at a time.
private final class DiskTreeWalker {
    private static let openFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    /// Minimum interval between progress callbacks (the first and last are always delivered).
    private static let progressInterval: UInt64 = 100_000_000

    private let control: DiskScanControl
    private let options: DiskScanOptions
    private let baseline: [DiskUsageNode]?
    private let changes: StorageChangeIndex?
    private let progress: @Sendable (DiskScanProgress) -> Void
    private let willEnumerate: (@Sendable (String) -> Void)?

    private var nodes: [DiskUsageNode] = []
    private var rootDevice: dev_t = 0
    private var rootFD: Int32 = -1
    /// Entries read beneath the root, whether or not they kept a node.
    private var entries = 0
    private var reachedNodeLimit = false
    /// Clone ids of fully cloned files already counted.
    private var seenClones = Set<UInt64>()
    /// Lists folders ahead of the walk on worker threads. Off when a test hooks
    /// `willEnumerate`, since it must run before the folder is opened.
    private var prefetcher: ListingPrefetcher?
    private var skipped = 0
    /// Folders an update could not re-read, kept as the saved scan had them.
    private var keptSaved = 0
    /// Folders macOS refused to open (privacy protection without Full Disk Access).
    private var permissionDenied = 0
    private var issues: [String] = []
    /// Inodes of multiply linked files already counted. All files share the root's device
    /// (other devices are never entered), so the inode alone identifies a file.
    private var seenLinks = Set<UInt64>()
    private var names: [UInt8] = []
    private var records: [EntryRecord] = []
    private var lastProgress: UInt64 = 0

    init(
        control: DiskScanControl, options: DiskScanOptions, update: DiskScanUpdate?,
        progress: @escaping @Sendable (DiskScanProgress) -> Void,
        willEnumerate: (@Sendable (String) -> Void)?
    ) {
        self.control = control
        self.options = options
        self.baseline = update?.baseline.nodes
        self.changes = update.map { StorageChangeIndex($0.changes) }
        self.progress = progress
        self.willEnumerate = willEnumerate
    }

    private func checkCancellation() throws {
        if control.isCancelled { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func skip(_ message: String) {
        skipped += 1
        if issues.count < DiskUsageScanner.maxIssueSamples { issues.append(message) }
    }

    private func describe(_ code: Int32) -> String { String(cString: strerror(code)) }

    private func reportProgress(force: Bool, path: @autoclosure () -> String) {
        let time = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        guard force || time &- lastProgress >= Self.progressInterval
        else { return }
        lastProgress = time
        progress(DiskScanProgress(entries: entries, path: path()))
    }

    func run(root: URL) throws -> DiskUsageSnapshot {
        try checkCancellation()
        guard root.isFileURL else {
            throw DiskUsageScanError.invalidRoot(path: root.absoluteString, code: EINVAL)
        }
        let requested = root.path
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(requested, &resolved) != nil else {
            throw DiskUsageScanError.invalidRoot(path: requested, code: errno)
        }
        let rawRoot = Array(resolved.prefix { $0 != 0 }) + [0]
        let rootPath = String(cString: rawRoot)
        var info = stat()
        guard lstat(rawRoot, &info) == 0 else {
            throw DiskUsageScanError.invalidRoot(path: rootPath, code: errno)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw DiskUsageScanError.notDirectory(path: rootPath)
        }
        // A placeholder root cannot be listed without materializing it.
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else {
            throw DiskUsageScanError.placeholderRoot(path: rootPath)
        }
        rootDevice = info.st_dev
        rootFD = DirectoryLister.withoutMaterializing { open(rawRoot, Self.openFlags) }
        guard rootFD >= 0 else {
            throw DiskUsageScanError.unreadableRoot(path: rootPath, code: errno)
        }
        defer { close(rootFD) }
        var opened = stat()
        guard fstat(rootFD, &opened) == 0, opened.st_dev == info.st_dev,
            opened.st_ino == info.st_ino
        else {
            throw DiskUsageScanError.unreadableRoot(path: rootPath, code: ESTALE)
        }

        nodes.append(
            DiskUsageNode(
                id: 0, parentID: nil, path: rootPath,
                name: URL(fileURLWithPath: rootPath).lastPathComponent, isDirectory: true,
                logicalBytes: 0, allocatedBytes: Self.allocated(info), children: [],
                inode: info.st_ino))

        var volume = statfs()
        var capacity: UInt64?
        var available: UInt64?
        if fstatfs(rootFD, &volume) == 0 {
            capacity = volume.f_blocks &* UInt64(volume.f_bsize)
            available = volume.f_bavail &* UInt64(volume.f_bsize)
        }

        reportProgress(force: true, path: rootPath)
        let rootInsideProject = options.classify && Self.ancestorHasGit(rootPath)
        let rootBaseline = baseline.flatMap { $0.first?.inode == info.st_ino ? 0 : nil }
        var stack: [WalkStep] = [
            .visit(
                PendingDirectory(
                    id: 0, relative: [], device: info.st_dev, inode: info.st_ino,
                    insideProject: rootInsideProject, baselineID: rootBaseline))
        ]
        if willEnumerate == nil {
            let fd = rootFD
            prefetcher = ListingPrefetcher(workers: options.listingWorkers) {
                DirectoryLister.list(rootFD: fd, $0)
            }
        }
        defer { prefetcher?.stop(); prefetcher = nil }
        while let step = stack.popLast() {
            try checkCancellation()
            switch step {
            case .visit(let item):
                let start = nodes.count
                let children: [PendingDirectory]
                switch plan(item) {
                case .copy(let source):
                    copySubtree(source, into: item.id)
                    reportProgress(force: false, path: nodes[item.id].path)
                    continue
                case .fromBaseline(let source):
                    children = try childrenFromBaseline(source, item)
                case .list:
                    if let listed = try enumerate(item) {
                        children = listed
                    } else if let source = item.baselineID, baseline != nil {
                        // Could not re-read a folder the saved scan has: keep what was saved
                        // rather than recording it as empty.
                        keptSaved += 1
                        copySubtree(source, into: item.id)
                        reportProgress(force: false, path: nodes[item.id].path)
                        continue
                    } else {
                        children = []
                    }
                }
                prefetcher?.submit(children.reversed().filter { needsListing($0) })
                stack.append(
                    .finish(
                        id: item.id, start: start, insideProject: item.insideProject,
                        insideGenerated: item.insideGenerated))
                stack.append(contentsOf: children.reversed().map { .visit($0) })
                reportProgress(force: false, path: nodes[item.id].path)
            case .finish(let id, let start, let insideProject, let insideGenerated):
                finish(id: id, start: start, insideProject: insideProject, insideGenerated: insideGenerated)
            }
        }
        if reachedNodeLimit {
            issues.insert(
                "Stopped opening more folders after \(options.maxNodes.formatted()) items to keep memory bounded; totals cover what was scanned.",
                at: 0)
        }

        try aggregate()
        if skipped > issues.count {
            issues.append("\(counted(skipped - issues.count, "more issue")) not listed.")
        }
        if keptSaved > 0 {
            issues.insert(
                "\(keptSaved.formatted()) changed \(keptSaved == 1 ? "folder" : "folders") could not be re-read; \(keptSaved == 1 ? "its size is" : "their sizes are") from the saved scan.",
                at: 0)
        }
        if permissionDenied > 0 {
            issues.insert(
                "macOS refused access to \(permissionDenied.formatted()) protected \(permissionDenied == 1 ? "folder" : "folders") (such as Mail or Messages). Give FinderSearch Full Disk Access in System Settings › Privacy & Security to include them.",
                at: 0)
        }

        reportProgress(force: true, path: rootPath)
        // The final callback may itself have cancelled the scan.
        try checkCancellation()
        return DiskUsageSnapshot(
            nodes: nodes, rootID: 0, rootPath: rootPath, scannedEntries: entries,
            skippedEntries: skipped, issues: issues, capacityBytes: capacity,
            availableBytes: available)
    }

    private static func allocated(_ info: stat) -> UInt64 {
        UInt64(max(info.st_blocks, 0)) &* 512
    }

    /// Reads one folder (usually already listed by a prefetch worker) and reports what
    /// could not be read.
    /// Returns nil when the folder could not be read but may still exist, so an update can
    /// keep its saved contents; a folder that is gone or replaced lists as empty.
    private func enumerate(_ item: PendingDirectory) throws -> [PendingDirectory]? {
        let parentPath = nodes[item.id].path
        if item.id != 0 { willEnumerate?(parentPath) }
        try checkCancellation()
        let control = control
        let listing =
            prefetcher?.take(item, cancelled: { control.isCancelled || Task.isCancelled })
            ?? DirectoryLister.list(rootFD: rootFD, item)
        try checkCancellation()
        switch listing.outcome {
        case .openFailed(let code):
            if item.id == 0 { throw DiskUsageScanError.unreadableRoot(path: parentPath, code: code) }
            let reason =
                (code == ELOOP || code == ENOTDIR || code == ENOENT)
                ? "changed during the scan"
                : code == EDEADLK ? "a cloud folder not stored on this Mac" : describe(code)
            skip("Cannot read \(parentPath): \(reason)")
            // EPERM is macOS privacy protection (no Full Disk Access); EACCES is
            // ordinary file permissions, which Full Disk Access does not change.
            if code == EPERM { permissionDenied += 1 }
            let gone = code == ELOOP || code == ENOTDIR || code == ENOENT
            return gone ? [] : nil
        case .replaced:
            skip("Skipped \(parentPath): replaced during the scan.")
            return []
        case .stalled(let seconds):
            if item.id == 0 { throw DiskUsageScanError.unreadableRoot(path: parentPath, code: ETIMEDOUT) }
            skip(
                "Skipped \(parentPath): it did not respond within \(seconds) s (often a stalled cloud, network or virtual folder).")
            return nil
        case .listed:
            break
        }
        names = listing.names
        records = listing.records
        for failure in listing.entryFailures {
            skip("Cannot read \(parentPath)/\(failure.name): \(describe(failure.code))")
        }
        if listing.listError != 0 {
            skip("Listing of \(parentPath) is incomplete: \(describe(listing.listError))")
        }

        var order = Array(0..<records.count)
        // Byte-wise name order is the deterministic traversal order (it decides which hard
        // link owns the bytes), so it is kept; the throwing comparator only adds cancellation.
        var comparisons = 0
        try names.withUnsafeBufferPointer { base in
            try order.sort { a, b in
                comparisons &+= 1
                if comparisons & 8191 == 0 { try checkCancellation() }
                let left = records[a]
                let right = records[b]
                let common = min(left.nameLength, right.nameLength)
                let result = memcmp(
                    base.baseAddress! + left.nameStart, base.baseAddress! + right.nameStart,
                    common)
                return result != 0 ? result < 0 : left.nameLength < right.nameLength
            }
        }

        var childIDs: [Int] = []
        childIDs.reserveCapacity(order.count)
        var subdirectories: [PendingDirectory] = []
        let prefix = parentPath == "/" ? "/" : parentPath + "/"
        var markers: StorageMarkers = []
        var foldedCount: UInt32 = 0
        var foldedLogical: UInt64 = 0
        var foldedAllocated: UInt64 = 0
        let baselineChildren: [String: DiskUsageNode] = {
            guard let source = item.baselineID, let baseline else { return [:] }
            var byName: [String: DiskUsageNode] = [:]
            for child in baseline[source].children where baseline[child].isDirectory {
                byName[baseline[child].name] = baseline[child]
            }
            return byName
        }()
        let childInsideProject: Bool
        if options.classify {
            for record in records {
                let nameBytes = names[record.nameStart..<record.nameStart + record.nameLength]
                markers.formUnion(
                    StorageMarkers.from(
                        entryName: String(decoding: nameBytes, as: UTF8.self),
                        isDirectory: record.mode & S_IFMT == S_IFDIR))
            }
            nodes[item.id].markers = markers
            childInsideProject = item.insideProject || markers.contains(.git)
        } else {
            childInsideProject = false
        }
        let childInsideGenerated = options.classify && generatedBelow(item, markers: markers)
        for index in order {
            try checkCancellation()
            let record = records[index]
            entries += 1
            let nameBytes = names[record.nameStart..<record.nameStart + record.nameLength]
            let isDirectory = record.mode & S_IFMT == S_IFDIR
            var logical: UInt64 = 0
            var allocated: UInt64 = 0
            var descend = false
            var sharing = DiskUsageNode.Sharing.none

            if isDirectory {
                let path = prefix + String(decoding: nameBytes, as: UTF8.self)
                if record.device != rootDevice {
                    skip("Skipped mount point \(path) (different volume).")
                } else if record.flags & UInt32(SF_DATALESS) != 0 {
                    skip("Skipped cloud placeholder folder \(path).")
                } else if nodes.count >= options.maxNodes {
                    reachedNodeLimit = true
                    skipped += 1
                    allocated = record.allocated
                } else {
                    allocated = record.allocated
                    descend = true
                }
            } else if record.links > 1 && !seenLinks.insert(record.inode).inserted {
                // Another link to a file already counted: node exists, bytes do not.
                sharing = .hardLinkCopy
            } else {
                logical = record.size
                allocated = record.allocated
                if record.cloneRefs > 1 {
                    if seenClones.insert(record.cloneID).inserted {
                        sharing = .cloneOriginal
                    } else {
                        sharing = .cloneCopy
                        allocated = 0
                    }
                } else if record.extendedFlags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 {
                    sharing = .partlyShared
                }
            }

            if !isDirectory, sharing == .none || sharing == .hardLinkCopy,
                options.foldFilesBelow > 0, logical < options.foldFilesBelow,
                allocated < options.foldFilesBelow
            {
                foldedCount += 1
                foldedLogical += logical
                foldedAllocated += allocated
                if entries & 255 == 0 { reportProgress(force: false, path: parentPath) }
                continue
            }

            let name = String(decoding: nameBytes, as: UTF8.self)
            let id = nodes.count
            nodes.append(
                DiskUsageNode(
                    id: id, parentID: item.id, path: prefix + name, name: name,
                    isDirectory: isDirectory, logicalBytes: logical,
                    allocatedBytes: allocated, children: [], sharing: sharing,
                    inode: record.inode))
            childIDs.append(id)
            if descend {
                var relative = item.relative
                relative.append(contentsOf: nameBytes.lazy.map { CChar(bitPattern: $0) })
                relative.append(0)
                let previous = baselineChildren[name].flatMap { $0.inode == record.inode ? $0.id : nil }
                subdirectories.append(
                    PendingDirectory(
                        id: id, relative: relative, device: record.device, inode: record.inode,
                        insideProject: childInsideProject, insideGenerated: childInsideGenerated,
                        baselineID: previous))
            }
            if entries & 255 == 0 { reportProgress(force: false, path: parentPath) }
        }
        if foldedCount > 0 {
            let id = nodes.count
            let label = foldedCount == 1 ? "1 smaller file" : "\(foldedCount.formatted()) smaller files"
            nodes.append(
                DiskUsageNode(
                    id: id, parentID: item.id, path: parentPath, name: label,
                    isDirectory: false, logicalBytes: foldedLogical,
                    allocatedBytes: foldedAllocated, children: [], kind: .smallFiles,
                    descendantCount: foldedCount))
            childIDs.append(id)
        }
        nodes[item.id].children = childIDs
        return subdirectories
    }

    /// Post-order step for one folder: roll its children's totals into it, match the
    /// storage rules now that everything beneath it is known, and drop its descendant
    /// nodes if the whole folder is small.
    private func finish(id: Int, start: Int, insideProject: Bool, insideGenerated: Bool) {
        var node = nodes[id]
        var subtree: StorageMarkers = []
        var count: UInt32 = 0
        for child in node.children {
            let childNode = nodes[child]
            node.logicalBytes &+= childNode.logicalBytes
            node.allocatedBytes &+= childNode.allocatedBytes
            subtree.formUnion(childNode.markers)
            subtree.formUnion(childNode.subtreeMarkers)
            if let rule = childNode.rule, rule.protection == .strict { subtree.insert(.containsProtected) }
            switch childNode.kind {
            case .smallFiles: count &+= childNode.descendantCount
            case .entry, .collapsed: count &+= 1 &+ childNode.descendantCount
            }
        }
        node.subtreeMarkers = subtree
        node.descendantCount = count
        if options.classify {
            let parentMarkers = node.parentID.map { nodes[$0].markers } ?? []
            let rule = StorageRules.match(
                StorageRuleInput(
                    path: StorageRules.logicalPath(node.path), name: node.name,
                    markers: node.markers, subtreeMarkers: subtree,
                    parentMarkers: parentMarkers, insideProject: insideProject,
                    insideGenerated: insideGenerated, home: options.home))
            node.ruleID = rule?.id ?? 0
        }
        if id != 0, options.collapseFoldersBelow > 0, !node.children.isEmpty,
            node.allocatedBytes < options.collapseFoldersBelow,
            node.logicalBytes < options.collapseFoldersBelow, start <= nodes.count
        {
            nodes.removeLast(nodes.count - start)
            node.children = []
            node.kind = .collapsed
        }
        nodes[id] = node
    }

    // MARK: Patching a saved scan

    private enum Plan {
        /// Nothing changed at or below: take the saved subtree as it is.
        case copy(Int)
        /// Something below changed but this folder's own entries did not.
        case fromBaseline(Int)
        /// List the folder from disk.
        case list
    }

    private func plan(_ item: PendingDirectory) -> Plan {
        guard let source = item.baselineID, let baseline, let changes else { return .list }
        let path = nodes[item.id].path
        if changes.changes.needsFullScan(path) { return .list }
        guard changes.affects(path) else { return .copy(source) }
        if changes.changes.isDirty(path) || baseline[source].kind == .collapsed { return .list }
        return .fromBaseline(source)
    }

    private func needsListing(_ item: PendingDirectory) -> Bool {
        if case .list = plan(item) { return true }
        return false
    }

    /// Last id in the saved subtree of `id`. A subtree's ids are contiguous, but the
    /// child with the highest id may be a file while an earlier folder's descendants
    /// come later, so the whole subtree is searched.
    private func lastDescendant(_ id: Int, in saved: [DiskUsageNode]) -> Int {
        var last = id
        var pending = [id]
        while let current = pending.popLast() {
            for child in saved[current].children {
                last = max(last, child)
                if !saved[child].children.isEmpty { pending.append(child) }
            }
        }
        return last
    }

    /// Copies a saved folder's totals, rule and whole subtree under the new node `target`.
    private func copySubtree(_ source: Int, into target: Int) {
        guard let saved = baseline else { return }
        let folder = saved[source]
        var node = nodes[target]
        node.logicalBytes = folder.logicalBytes
        node.allocatedBytes = folder.allocatedBytes
        node.kind = folder.kind
        node.descendantCount = folder.descendantCount
        node.markers = folder.markers
        node.subtreeMarkers = folder.subtreeMarkers
        node.ruleID = folder.ruleID
        if let first = folder.children.min() {
            let last = lastDescendant(source, in: saved)
            let offset = nodes.count - first
            nodes.reserveCapacity(nodes.count + last - first + 1)
            for index in first...last {
                let copy = saved[index]
                let parent = copy.parentID == source ? target : copy.parentID! + offset
                nodes.append(
                    DiskUsageNode(
                        id: index + offset, parentID: parent, path: copy.path, name: copy.name,
                        isDirectory: copy.isDirectory, logicalBytes: copy.logicalBytes,
                        allocatedBytes: copy.allocatedBytes,
                        children: copy.children.map { $0 + offset }, kind: copy.kind,
                        sharing: copy.sharing, descendantCount: copy.descendantCount,
                        markers: copy.markers, subtreeMarkers: copy.subtreeMarkers,
                        ruleID: copy.ruleID, inode: copy.inode))
            }
            node.children = folder.children.map { $0 + offset }
        } else {
            node.children = []
        }
        nodes[target] = node
        entries += Int(folder.descendantCount)
    }

    /// The folder's own entries did not change: rebuild its children from the saved scan
    /// and visit its subfolders, where the changes are. Its own bytes are its saved total
    /// minus its children's, so the roll-up does not count them twice (as Levo keeps
    /// own_bytes apart from aggregate bytes).
    private func childrenFromBaseline(_ source: Int, _ item: PendingDirectory) throws
        -> [PendingDirectory]
    {
        guard let saved = baseline else { return [] }
        let folder = saved[source]
        var ownLogical = folder.logicalBytes
        var ownAllocated = folder.allocatedBytes
        for child in folder.children {
            ownLogical -= min(ownLogical, saved[child].logicalBytes)
            ownAllocated -= min(ownAllocated, saved[child].allocatedBytes)
        }
        nodes[item.id].logicalBytes = ownLogical
        nodes[item.id].allocatedBytes = ownAllocated
        nodes[item.id].markers = folder.markers
        let childInsideProject = item.insideProject || folder.markers.contains(.git)
        let childInsideGenerated = options.classify && generatedBelow(item, markers: folder.markers)
        var childIDs: [Int] = []
        var subdirectories: [PendingDirectory] = []
        for child in folder.children.sorted() {
            try checkCancellation()
            let copy = saved[child]
            let id = nodes.count
            let directory = copy.isDirectory && copy.kind != .smallFiles
            nodes.append(
                DiskUsageNode(
                    id: id, parentID: item.id, path: copy.path, name: copy.name,
                    isDirectory: copy.isDirectory,
                    logicalBytes: directory ? 0 : copy.logicalBytes,
                    allocatedBytes: directory ? 0 : copy.allocatedBytes, children: [],
                    kind: directory ? .entry : copy.kind, sharing: copy.sharing,
                    descendantCount: directory ? 0 : copy.descendantCount, inode: copy.inode))
            childIDs.append(id)
            entries += copy.kind == .smallFiles ? Int(copy.descendantCount) : 1
            if directory {
                var relative = item.relative
                relative.append(contentsOf: copy.name.utf8.map { CChar(bitPattern: $0) })
                relative.append(0)
                subdirectories.append(
                    PendingDirectory(
                        id: id, relative: relative, device: rootDevice, inode: copy.inode,
                        insideProject: childInsideProject, insideGenerated: childInsideGenerated,
                        baselineID: child))
            }
        }
        nodes[item.id].children = childIDs
        return subdirectories
    }

    /// Whether this folder's children sit inside generated output.
    private func generatedBelow(_ item: PendingDirectory, markers: StorageMarkers) -> Bool {
        if item.insideGenerated { return true }
        let node = nodes[item.id]
        let parentMarkers = node.parentID.map { nodes[$0].markers } ?? []
        return StorageRules.isGeneratedRoot(
            path: StorageRules.logicalPath(node.path), name: node.name, markers: markers,
            parentMarkers: parentMarkers, home: options.home)
    }

    /// True when a folder above `path` holds a `.git` entry.
    private static func ancestorHasGit(_ path: String) -> Bool {
        var current = (path as NSString).deletingLastPathComponent
        while !current.isEmpty && current != "/" {
            var info = stat()
            if lstat(current + "/.git", &info) == 0 { return true }
            current = (current as NSString).deletingLastPathComponent
        }
        return false
    }


    /// Totals were rolled up as each folder finished; this orders every folder's children.
    private func aggregate() throws {
        for id in nodes.indices where nodes[id].children.count > 1 {
            try checkCancellation()
            var children = nodes[id].children
            nodes[id].children = []
            // Ids follow byte-wise name order within a directory, so id is a stable tie-break.
            var comparisons = 0
            try children.sort { a, b in
                comparisons &+= 1
                if comparisons & 8191 == 0 { try checkCancellation() }
                let leftAllocated = nodes[a].allocatedBytes
                let rightAllocated = nodes[b].allocatedBytes
                if leftAllocated != rightAllocated { return leftAllocated > rightAllocated }
                let leftLogical = nodes[a].logicalBytes
                let rightLogical = nodes[b].logicalBytes
                if leftLogical != rightLogical { return leftLogical > rightLogical }
                return a < b
            }
            nodes[id].children = children
        }
    }
}


// MARK: - Bulk listing

/// One folder's entries, read with `getattrlistbulk`: name, type, device, flags,
/// file id, link count, sizes and APFS clone identity come back in batches, so a
/// folder costs a few system calls instead of one `stat` per entry. This follows
/// the attribute set DaisyDisk's scanner requests (see re-lab storage-suite REA).
private struct DirectoryListing: Sendable {
    enum Outcome: Sendable {
        case listed
        case openFailed(Int32)
        /// The path now leads to a different folder than the parent listing reported.
        case replaced
        /// Opening or reading the folder did not return in time; it was skipped.
        case stalled(seconds: Int)
    }

    var outcome: Outcome
    var records: [EntryRecord] = []
    var names: [UInt8] = []
    var entryFailures: [(name: String, code: Int32)] = []
    var listError: Int32 = 0
}

extension EntryRecord: @unchecked Sendable {}

private enum DirectoryLister {
    // O_NOFOLLOW_ANY refuses a symlink anywhere in the path (it cannot be combined with O_NOFOLLOW).
    static let openFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY
    static let bufferSize = 64 * 1024

    private static func request() -> attrlist {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)
            | attrgroup_t(ATTR_CMN_ERROR)
        list.dirattr = attrgroup_t(ATTR_DIR_ALLOCSIZE)
        list.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)
        list.forkattr = attrgroup_t(
            ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS | ATTR_CMNEXT_CLONE_REFCNT)
        return list
    }

    /// Runs `body` with cloud-file downloading turned off for this thread, so opening a
    /// File Provider placeholder (iCloud, Google Drive…) fails at once instead of
    /// blocking until the provider downloads it. fsearch does the same on its workers.
    static func withoutMaterializing<T>(_ body: () -> T) -> T {
        let prior = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if prior >= 0 {
                setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, prior)
            }
        }
        return body()
    }

    /// Thread-safe: touches only its own descriptor and buffers.
    static func list(rootFD: Int32, _ item: PendingDirectory) -> DirectoryListing {
        withoutMaterializing { listMaterializingNothing(rootFD: rootFD, item) }
    }

    private static func listMaterializingNothing(rootFD: Int32, _ item: PendingDirectory)
        -> DirectoryListing
    {
        // One open per folder: the relative path with every symlink refused.
        var path: [CChar] = []
        if item.relative.isEmpty {
            path = [46, 0]
        } else {
            path = item.relative.dropLast().map { $0 == 0 ? 47 : $0 } + [0]
        }
        let fd = openat(rootFD, path, openFlags)
        guard fd >= 0 else { return DirectoryListing(outcome: .openFailed(errno)) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == item.device, opened.st_ino == item.inode
        else { return DirectoryListing(outcome: .replaced) }

        var listing = DirectoryListing(outcome: .listed)
        var attributes = request()
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        while true {
            let count = getattrlistbulk(
                fd, &attributes, buffer, bufferSize, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            if count == 0 { break }
            if count < 0 {
                listing.listError = errno
                break
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                parse(entry, into: &listing)
                entry += length
            }
        }
        return listing
    }

    private static func parse(_ entry: UnsafeRawPointer, into listing: inout DirectoryListing) {
        var offset = 4
        let returned = entry.loadUnaligned(fromByteOffset: offset, as: attribute_set_t.self)
        offset += MemoryLayout<attribute_set_t>.size
        func take<T>(_ type: T.Type) -> T {
            defer { offset += MemoryLayout<T>.size }
            return entry.loadUnaligned(fromByteOffset: offset, as: T.self)
        }
        let common = returned.commonattr
        var namePointer: UnsafePointer<UInt8>?
        var nameLength = 0
        if common & attrgroup_t(ATTR_CMN_NAME) != 0 {
            let reference = take(attrreference_t.self)
            let start = offset - MemoryLayout<attrreference_t>.size + Int(reference.attr_dataoffset)
            namePointer = (entry + start).assumingMemoryBound(to: UInt8.self)
            nameLength = max(Int(reference.attr_length) - 1, 0)  // drop the NUL
            if let name = namePointer { nameLength = min(nameLength, strnlen(UnsafeRawPointer(name).assumingMemoryBound(to: CChar.self), nameLength)) }
        }
        let device = common & attrgroup_t(ATTR_CMN_DEVID) != 0 ? take(dev_t.self) : 0
        let objectType = common & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 ? take(fsobj_type_t.self) : 0
        let flags = common & attrgroup_t(ATTR_CMN_FLAGS) != 0 ? take(UInt32.self) : 0
        let fileID = common & attrgroup_t(ATTR_CMN_FILEID) != 0 ? take(UInt64.self) : 0
        let error = common & attrgroup_t(ATTR_CMN_ERROR) != 0 ? take(UInt32.self) : 0
        guard let namePointer, nameLength > 0 else { return }
        let nameBytes = UnsafeBufferPointer(start: namePointer, count: nameLength)
        if error != 0 {
            listing.entryFailures.append(
                (String(decoding: nameBytes, as: UTF8.self), Int32(bitPattern: error)))
            return
        }
        var allocated: UInt64 = 0
        var size: UInt64 = 0
        var links: UInt32 = 1
        if returned.dirattr & attrgroup_t(ATTR_DIR_ALLOCSIZE) != 0 {
            allocated = UInt64(max(take(off_t.self), 0))
        }
        let file = returned.fileattr
        if file & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { links = take(UInt32.self) }
        if file & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { allocated = UInt64(max(take(off_t.self), 0)) }
        if file & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { size = UInt64(max(take(off_t.self), 0)) }
        let extended = returned.forkattr
        let cloneID = extended & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 ? take(UInt64.self) : 0
        let extendedFlags = extended & attrgroup_t(ATTR_CMNEXT_EXT_FLAGS) != 0 ? take(UInt64.self) : 0
        let cloneRefs = extended & attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT) != 0 ? take(UInt32.self) : 0

        let mode: mode_t
        switch Int(objectType) {
        case Int(VDIR.rawValue): mode = S_IFDIR
        case Int(VREG.rawValue): mode = S_IFREG
        case Int(VLNK.rawValue): mode = S_IFLNK
        default: mode = S_IFIFO
        }
        if mode != S_IFREG { size = mode == S_IFLNK ? size : 0 }
        listing.records.append(
            EntryRecord(
                nameStart: listing.names.count, nameLength: nameLength, mode: mode,
                device: dev_t(device), inode: fileID, links: nlink_t(links), size: size,
                allocated: allocated, flags: flags, cloneID: cloneID,
                cloneRefs: links > 1 ? 0 : cloneRefs, extendedFlags: extendedFlags))
        listing.names.append(contentsOf: nameBytes)
    }
}

/// Lists folders the walk is about to visit on a few worker threads. Jobs are taken
/// newest first, which matches the depth-first walk. At most `limit` listings are
/// held at once, so memory stays bounded however wide the tree is.
///
/// The walk never touches the disk itself: it waits for a worker, and a folder whose
/// listing has not returned after `stallSeconds` is given up on and replaced by a fresh
/// worker, so one hung folder (a stalled File Provider or network folder) cannot stop
/// the scan. DaisyDisk's recovered scanner keeps a per-task activity time for the same
/// reason (REA: FileScanConcurrentTask calls atomicSaveActivityTime after each read).
private final class ListingPrefetcher: @unchecked Sendable {
    private let condition = NSCondition()
    private var pending: [PendingDirectory] = []
    private var running: [Int: Date] = [:]
    private var done: [Int: DirectoryListing] = [:]
    private var abandoned = Set<Int>()
    private var stopped = false
    private var threads = 0
    private let limit = 256
    private let maxThreads: Int
    private let stallSeconds: Int
    private let list: @Sendable (PendingDirectory) -> DirectoryListing

    init(
        workers: Int, stallSeconds: Int = 30,
        list: @escaping @Sendable (PendingDirectory) -> DirectoryListing
    ) {
        self.list = list
        self.stallSeconds = stallSeconds
        maxThreads = max(workers, 1) * 4
        condition.lock()
        for _ in 0..<max(workers, 1) { startThread() }
        condition.unlock()
    }

    /// Call with the lock held.
    private func startThread() {
        guard threads < maxThreads else { return }
        threads += 1
        let thread = Thread { [weak self] in self?.work() }
        thread.qualityOfService = .userInitiated
        thread.stackSize = 1 << 20
        thread.start()
    }

    /// Queues folders in reverse visiting order (the next to visit last).
    func submit<S: Sequence>(_ directories: S) where S.Element == PendingDirectory {
        condition.lock()
        for directory in directories where pending.count + running.count + done.count < limit {
            pending.append(directory)
        }
        condition.broadcast()
        condition.unlock()
    }

    func take(_ directory: PendingDirectory, cancelled: () -> Bool) -> DirectoryListing {
        condition.lock()
        defer { condition.unlock() }
        if done[directory.id] == nil && running[directory.id] == nil {
            // Not started: put it on top so a worker takes it next.
            pending.removeAll { $0.id == directory.id }
            pending.append(directory)
            condition.broadcast()
        }
        while true {
            if let listing = done.removeValue(forKey: directory.id) { return listing }
            if stopped || cancelled() { return DirectoryListing(outcome: .stalled(seconds: 0)) }
            if let started = running[directory.id],
                Date().timeIntervalSince(started) >= Double(stallSeconds)
            {
                // Leave the stuck worker behind and keep the scan moving.
                abandoned.insert(directory.id)
                running[directory.id] = nil
                threads -= 1
                startThread()
                return DirectoryListing(outcome: .stalled(seconds: stallSeconds))
            }
            condition.wait(until: Date().addingTimeInterval(1))
        }
    }

    func stop() {
        condition.lock()
        stopped = true
        pending.removeAll()
        done.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    private func work() {
        while true {
            condition.lock()
            while pending.isEmpty && !stopped { condition.wait() }
            if stopped {
                threads -= 1
                condition.unlock()
                return
            }
            let directory = pending.removeLast()
            running[directory.id] = Date()
            condition.unlock()
            let listing = list(directory)
            condition.lock()
            if abandoned.remove(directory.id) != nil {
                // This worker was replaced while it was stuck; it rejoins as a spare.
                threads += 1
                if threads > maxThreads {
                    threads -= 1
                    condition.unlock()
                    return
                }
            } else {
                running[directory.id] = nil
                if !stopped { done[directory.id] = listing }
            }
            condition.broadcast()
            condition.unlock()
        }
    }
}
