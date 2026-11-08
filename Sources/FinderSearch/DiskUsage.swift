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

    init(
        id: Int, parentID: Int?, path: String, name: String, isDirectory: Bool,
        logicalBytes: UInt64, allocatedBytes: UInt64, children: [Int]
    ) {
        self.id = id
        self.parentID = parentID
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.children = children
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
///   other links appear as zero-byte nodes.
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
    static func scan(
        root: URL, control: DiskScanControl,
        progress: @escaping @Sendable (DiskScanProgress) -> Void,
        willEnumerate: (@Sendable (String) -> Void)? = nil
    ) async throws -> DiskUsageSnapshot {
        try await BackgroundWork.run {
            try DiskTreeWalker(control: control, progress: progress, willEnumerate: willEnumerate)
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
}

private struct PendingDirectory {
    let id: Int
    /// NUL-terminated path components relative to the root ("a\0b\0"; empty for the root).
    /// Raw bytes, so names that are not valid UTF-8 still open, and no path-length limit.
    let relative: [CChar]
    /// Identity the parent listing reported; re-checked after opening.
    let device: dev_t
    let inode: UInt64
}

/// Iterative depth-first walker: deep trees cost heap, not stack, and only one directory
/// listing is held in memory at a time.
private final class DiskTreeWalker {
    private static let openFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    /// Minimum interval between progress callbacks (the first and last are always delivered).
    private static let progressInterval: UInt64 = 100_000_000

    private let control: DiskScanControl
    private let progress: @Sendable (DiskScanProgress) -> Void
    private let willEnumerate: (@Sendable (String) -> Void)?

    private var nodes: [DiskUsageNode] = []
    private var rootDevice: dev_t = 0
    private var rootFD: Int32 = -1
    /// Every node but the root is a scanned entry.
    private var entries: Int { nodes.count - 1 }
    private var skipped = 0
    private var issues: [String] = []
    /// Inodes of multiply linked files already counted. All files share the root's device
    /// (other devices are never entered), so the inode alone identifies a file.
    private var seenLinks = Set<UInt64>()
    private var names: [UInt8] = []
    private var records: [EntryRecord] = []
    private var lastProgress: UInt64 = 0

    init(
        control: DiskScanControl, progress: @escaping @Sendable (DiskScanProgress) -> Void,
        willEnumerate: (@Sendable (String) -> Void)?
    ) {
        self.control = control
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
        rootFD = open(rawRoot, Self.openFlags)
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
                logicalBytes: 0, allocatedBytes: Self.allocated(info), children: []))

        var volume = statfs()
        var capacity: UInt64?
        var available: UInt64?
        if fstatfs(rootFD, &volume) == 0 {
            capacity = volume.f_blocks &* UInt64(volume.f_bsize)
            available = volume.f_bavail &* UInt64(volume.f_bsize)
        }

        reportProgress(force: true, path: rootPath)
        var stack = [PendingDirectory(id: 0, relative: [], device: info.st_dev, inode: info.st_ino)]
        while let item = stack.popLast() {
            try checkCancellation()
            let children = try enumerate(item)
            stack.append(contentsOf: children.reversed())
            reportProgress(force: false, path: nodes[item.id].path)
        }

        try aggregate()
        if skipped > issues.count {
            issues.append("\(skipped - issues.count) more issues not listed.")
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

    /// Opens `relative` one component at a time with `O_NOFOLLOW`, so no symlink anywhere
    /// on the way is followed. Returns -1 with `errno` set on failure.
    private func openDirectory(_ relative: [CChar]) -> Int32 {
        if relative.isEmpty { return openat(rootFD, ".", Self.openFlags) }
        return relative.withUnsafeBufferPointer { buffer in
            var current = rootFD
            var offset = 0
            while offset < buffer.count {
                let component = buffer.baseAddress! + offset
                let next = openat(current, component, Self.openFlags)
                let failure = errno
                if current != rootFD { close(current) }
                if next < 0 {
                    errno = failure
                    return -1
                }
                current = next
                offset += strlen(component) + 1
            }
            return current
        }
    }

    /// Reads one directory, appends its children as nodes, and returns subdirectories to visit
    /// in deterministic (byte-wise name) order.
    private func enumerate(_ item: PendingDirectory) throws -> [PendingDirectory] {
        let parentPath = nodes[item.id].path
        if item.id != 0 { willEnumerate?(parentPath) }
        let fd = openDirectory(item.relative)
        guard fd >= 0 else {
            let code = errno
            if item.id == 0 { throw DiskUsageScanError.unreadableRoot(path: parentPath, code: code) }
            let reason = (code == ELOOP || code == ENOTDIR || code == ENOENT)
                ? "changed during the scan" : describe(code)
            skip("Cannot read \(parentPath): \(reason)")
            return []
        }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == item.device, opened.st_ino == item.inode
        else {
            close(fd)
            skip("Skipped \(parentPath): replaced during the scan.")
            return []
        }
        guard let dir = fdopendir(fd) else {
            let code = errno
            close(fd)
            if item.id == 0 { throw DiskUsageScanError.unreadableRoot(path: parentPath, code: code) }
            skip("Cannot read \(parentPath): \(describe(code))")
            return []
        }
        defer { closedir(dir) }
        names.removeAll(keepingCapacity: true)
        records.removeAll(keepingCapacity: true)

        var listError: Int32 = 0
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                listError = errno
                break
            }
            try checkCancellation()
            let length = Int(entry.pointee.d_namlen)
            var failure: (code: Int32, name: String)?
            withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: CChar.self, capacity: length + 1) { name in
                    if (length == 1 && name[0] == 46)
                        || (length == 2 && name[0] == 46 && name[1] == 46)
                    {
                        return
                    }
                    var info = stat()
                    guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                        failure = (errno, String(cString: name))
                        return
                    }
                    records.append(
                        EntryRecord(
                            nameStart: names.count, nameLength: length, mode: info.st_mode,
                            device: info.st_dev, inode: info.st_ino, links: info.st_nlink,
                            size: UInt64(max(info.st_size, 0)), allocated: Self.allocated(info),
                            flags: info.st_flags))
                    names.append(
                        contentsOf: UnsafeBufferPointer(
                            start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self),
                            count: length))
                }
            }
            if let failure {
                skip("Cannot read \(parentPath)/\(failure.name): \(describe(failure.code))")
            }
        }
        if listError != 0 {
            skip("Listing of \(parentPath) is incomplete: \(describe(listError))")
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
        for index in order {
            try checkCancellation()
            let record = records[index]
            let nameBytes = names[record.nameStart..<record.nameStart + record.nameLength]
            let name = String(decoding: nameBytes, as: UTF8.self)
            let path = prefix + name
            let isDirectory = record.mode & S_IFMT == S_IFDIR
            var logical: UInt64 = 0
            var allocated: UInt64 = 0
            var descend = false

            if isDirectory {
                if record.device != rootDevice {
                    skip("Skipped mount point \(path) (different volume).")
                } else if record.flags & UInt32(SF_DATALESS) != 0 {
                    skip("Skipped cloud placeholder folder \(path).")
                } else {
                    allocated = record.allocated
                    descend = true
                }
            } else if record.links > 1 && !seenLinks.insert(record.inode).inserted {
                // Another link to a file already counted: node exists, bytes do not.
            } else {
                logical = record.size
                allocated = record.allocated
            }

            let id = nodes.count
            nodes.append(
                DiskUsageNode(
                    id: id, parentID: item.id, path: path, name: name,
                    isDirectory: isDirectory, logicalBytes: logical,
                    allocatedBytes: allocated, children: []))
            childIDs.append(id)
            if descend {
                var relative = item.relative
                relative.append(contentsOf: nameBytes.lazy.map { CChar(bitPattern: $0) })
                relative.append(0)
                subdirectories.append(
                    PendingDirectory(
                        id: id, relative: relative, device: record.device, inode: record.inode))
            }
            if entries & 255 == 0 { reportProgress(force: false, path: parentPath) }
        }
        nodes[item.id].children = childIDs
        return subdirectories
    }

    /// Children always get larger ids than their parent, so one reverse pass rolls every
    /// subtree total up to the root without recursion. Then children are ordered.
    private func aggregate() throws {
        for id in stride(from: nodes.count - 1, to: 0, by: -1) {
            if id & 4095 == 0 { try checkCancellation() }
            let parent = nodes[id].parentID!
            nodes[parent].logicalBytes += nodes[id].logicalBytes
            nodes[parent].allocatedBytes += nodes[id].allocatedBytes
        }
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
