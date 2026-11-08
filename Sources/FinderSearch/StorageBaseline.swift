import CoreServices
import CryptoKit
import Foundation

// MARK: - What changed since a scan

/// Folders macOS reports as changed since a saved scan, from the file-system
/// event journal it keeps on disk. Paths use the scan's own spelling.
struct StorageChangeSet: Sendable, Equatable {
    /// Folders whose own entries changed: these are listed again.
    var dirty: Set<String> = []
    /// Folders whose whole subtree must be read again (macOS coalesced or dropped events).
    var fullScan: [String] = []

    var changedFolderCount: Int { dirty.count + fullScan.count }

    /// Sorted for prefix search: a folder is affected if a change is at or below it.
    private var sorted: [String] { (Array(dirty) + fullScan).sorted() }

    func needsFullScan(_ path: String) -> Bool {
        fullScan.contains { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }
    }

    func isDirty(_ path: String) -> Bool { dirty.contains(path) }

    /// A change at or below `path`.
    func affects(_ path: String) -> Bool {
        let prefix = path == "/" ? "/" : path + "/"
        return dirty.contains(path) || fullScan.contains(path)
            || dirty.contains { $0.hasPrefix(prefix) } || fullScan.contains { $0.hasPrefix(prefix) }
    }
}

/// Faster `affects` for large change sets: one sorted array, binary searched.
struct StorageChangeIndex: Sendable {
    let changes: StorageChangeSet
    private let all: [String]

    init(_ changes: StorageChangeSet) {
        self.changes = changes
        all = (Array(changes.dirty) + changes.fullScan).sorted()
    }

    func affects(_ path: String) -> Bool {
        if changes.needsFullScan(path) { return true }
        let prefix = path == "/" ? "/" : path + "/"
        // First entry >= path; anything at or under path sorts at or after it.
        var low = 0
        var high = all.count
        while low < high {
            let mid = (low + high) / 2
            if all[mid] < path { low = mid + 1 } else { high = mid }
        }
        var index = low
        while index < all.count {
            let candidate = all[index]
            if candidate == path || candidate.hasPrefix(prefix) { return true }
            if !candidate.hasPrefix(path) { return false }
            index += 1
        }
        return false
    }
}

enum StorageChanges {
    /// The journal position now, recorded before a scan starts so changes made
    /// while it runs are picked up next time.
    static func currentEventID() -> UInt64 { FSEventsGetCurrentEventId() }

    /// Identity of the event journal for the volume holding `path`. It changes
    /// when macOS resets the journal, which makes saved event ids meaningless.
    static func journalID(for path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0, let uuid = FSEventsCopyUUIDForDevice(info.st_dev) else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private final class Collector: @unchecked Sendable {
        let lock = NSLock()
        var dirty = Set<String>()
        var fullScan: [String] = []
        var overflow = false
        let done = DispatchSemaphore(value: 0)
        var finished = false
        let rootPath: String
        let limit: Int

        init(rootPath: String, limit: Int) {
            self.rootPath = rootPath
            self.limit = limit
        }

        /// Event paths come back as macOS spells them; map them onto the scan root.
        func normalise(_ raw: String) -> String {
            var path = raw
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            let data = DiskUsageRoots.dataVolumePath
            if rootPath == data && !path.hasPrefix(data) { path = path == "/" ? data : data + path }
            return path
        }
    }

    /// Changes under `rootPath` since `eventID`. Nil means "can't tell, scan everything":
    /// the journal was reset, wrapped, dropped events for the root, did not answer in
    /// time, or reported more changed folders than an update is worth.
    static func since(
        _ eventID: UInt64, journalID: String?, rootPath: String, timeout: TimeInterval = 20,
        limit: Int = 200_000
    ) -> StorageChangeSet? {
        guard eventID > 0, eventID <= FSEventsGetCurrentEventId(),
            let journalID, journalID == Self.journalID(for: rootPath)
        else { return nil }
        let collector = Collector(rootPath: rootPath, limit: limit)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(collector).toOpaque(), retain: nil,
            release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let collector = Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self)
            collector.lock.lock()
            defer { collector.lock.unlock() }
            for index in 0..<count {
                let flag = Int(flags[index])
                if flag & kFSEventStreamEventFlagHistoryDone != 0 {
                    if !collector.finished {
                        collector.finished = true
                        collector.done.signal()
                    }
                    continue
                }
                guard let raw = list[index] as? String else { continue }
                let path = collector.normalise(raw)
                let wholeTree =
                    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped
                if flag & (kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged) != 0 {
                    collector.overflow = true
                } else if flag & wholeTree != 0 {
                    collector.fullScan.append(path)
                } else {
                    collector.dirty.insert(path)
                }
                if collector.dirty.count + collector.fullScan.count > collector.limit {
                    collector.overflow = true
                }
            }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard
            let stream = FSEventStreamCreate(
                nil, callback, &context, [rootPath] as CFArray, eventID, 0, flags)
        else { return nil }
        let queue = DispatchQueue(label: "storage.fsevents.replay")
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        let answered = collector.done.wait(timeout: .now() + timeout) == .success
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        collector.lock.lock()
        defer { collector.lock.unlock() }
        guard answered, !collector.overflow else { return nil }
        // A whole-tree event on the root itself is no better than a full scan.
        if collector.fullScan.contains(where: { $0 == rootPath || rootPath.hasPrefix($0 + "/") }) {
            return nil
        }
        return StorageChangeSet(dirty: collector.dirty, fullScan: collector.fullScan)
    }
}

// MARK: - Saved scans

/// A saved scan and where the event journal stood when it started.
struct StorageBaseline: Sendable {
    struct Header: Codable, Sendable, Equatable {
        var rootPath: String
        var eventID: UInt64
        var journalID: String?
        var scannedAt: Date
        /// Scan options and rule set the nodes were built with; any difference means
        /// the saved tree cannot be patched and a full scan is needed.
        var settingsKey: String
        var scannedEntries: Int
        var skippedEntries: Int
        var issues: [String]
        var capacityBytes: UInt64?
        var availableBytes: UInt64?
    }

    var header: Header
    var snapshot: DiskUsageSnapshot

    static func settingsKey(_ options: DiskScanOptions) -> String {
        "rules\(StorageRules.version)-fold\(options.foldFilesBelow)-collapse\(options.collapseFoldersBelow)-classify\(options.classify)-home\(options.home)"
    }
}

enum StorageBaselineError: Error {
    case unreadable
}

/// Saved scans, one file per scan root, in Application Support.
final class StorageBaselineStore: Sendable {
    static let shared = StorageBaselineStore(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FinderSearch/Storage Baselines", isDirectory: true))

    let directory: URL

    init(directory: URL) { self.directory = directory }

    func fileURL(forRoot rootPath: String) -> URL {
        let digest = SHA256.hash(data: Data(rootPath.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).storagebaseline")
    }

    func load(rootPath: String) -> StorageBaseline? {
        guard let data = try? Data(contentsOf: fileURL(forRoot: rootPath), options: .mappedIfSafe)
        else { return nil }
        return try? StorageBaselineCodec.decode(data)
    }

    func save(_ baseline: StorageBaseline) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try StorageBaselineCodec.encode(baseline)
        try data.write(to: fileURL(forRoot: baseline.header.rootPath), options: .atomic)
    }

    func remove(rootPath: String) {
        try? FileManager.default.removeItem(at: fileURL(forRoot: rootPath))
    }
}

/// Compact binary form: a JSON header, then one fixed record per node with its
/// name. Paths and child lists are rebuilt on load.
enum StorageBaselineCodec {
    private static let magic: [UInt8] = Array("FSSB".utf8)
    private static let formatVersion: UInt32 = 1

    static func encode(_ baseline: StorageBaseline) throws -> Data {
        var out = Data()
        out.reserveCapacity(baseline.snapshot.nodes.count * 64 + 4096)
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: magic)
        put(formatVersion)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let header = try encoder.encode(baseline.header)
        put(UInt32(header.count))
        out.append(header)
        let nodes = baseline.snapshot.nodes
        put(UInt32(nodes.count))
        for node in nodes {
            put(Int32(node.parentID ?? -1))
            let name = Array(node.name.utf8)
            put(UInt32(name.count))
            out.append(contentsOf: name)
            put(UInt8(node.isDirectory ? 1 : 0))
            put(node.kind.rawValue)
            put(node.sharing.rawValue)
            put(node.ruleID)
            put(node.markers.rawValue)
            put(node.subtreeMarkers.rawValue)
            put(node.logicalBytes)
            put(node.allocatedBytes)
            put(node.descendantCount)
            put(node.inode)
        }
        return out
    }

    static func decode(_ data: Data) throws -> StorageBaseline {
        try data.withUnsafeBytes { raw -> StorageBaseline in
            var offset = 0
            func take<T: FixedWidthInteger>(_: T.Type) throws -> T {
                guard offset + MemoryLayout<T>.size <= raw.count else { throw StorageBaselineError.unreadable }
                defer { offset += MemoryLayout<T>.size }
                return T(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: T.self))
            }
            func bytes(_ count: Int) throws -> UnsafeRawBufferPointer {
                guard count >= 0, offset + count <= raw.count else { throw StorageBaselineError.unreadable }
                defer { offset += count }
                return UnsafeRawBufferPointer(rebasing: raw[offset..<offset + count])
            }
            guard Array(try bytes(4)) == magic, try take(UInt32.self) == formatVersion else {
                throw StorageBaselineError.unreadable
            }
            let headerLength = Int(try take(UInt32.self))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let header = try decoder.decode(
                StorageBaseline.Header.self, from: Data(try bytes(headerLength)))
            let count = Int(try take(UInt32.self))
            guard count > 0 else { throw StorageBaselineError.unreadable }
            var nodes: [DiskUsageNode] = []
            nodes.reserveCapacity(count)
            var childLists = [[Int]](repeating: [], count: count)
            for id in 0..<count {
                let parent = Int(try take(Int32.self))
                let name = String(decoding: try bytes(Int(try take(UInt32.self))), as: UTF8.self)
                let isDirectory = try take(UInt8.self) == 1
                guard let kind = DiskUsageNode.Kind(rawValue: try take(UInt8.self)),
                    let sharing = DiskUsageNode.Sharing(rawValue: try take(UInt8.self))
                else { throw StorageBaselineError.unreadable }
                let ruleID = try take(UInt8.self)
                let markers = StorageMarkers(rawValue: try take(UInt16.self))
                let subtree = StorageMarkers(rawValue: try take(UInt16.self))
                let logical = try take(UInt64.self)
                let allocated = try take(UInt64.self)
                let descendants = try take(UInt32.self)
                let inode = try take(UInt64.self)
                let path: String
                if parent < 0 {
                    guard id == 0 else { throw StorageBaselineError.unreadable }
                    path = header.rootPath
                } else {
                    guard parent < id else { throw StorageBaselineError.unreadable }
                    let parentPath = nodes[parent].path
                    path = kind == .smallFiles
                        ? parentPath : (parentPath == "/" ? "/" + name : parentPath + "/" + name)
                    childLists[parent].append(id)
                }
                nodes.append(
                    DiskUsageNode(
                        id: id, parentID: parent < 0 ? nil : parent, path: path, name: name,
                        isDirectory: isDirectory, logicalBytes: logical, allocatedBytes: allocated,
                        children: [], kind: kind, sharing: sharing, descendantCount: descendants,
                        markers: markers, subtreeMarkers: subtree, ruleID: ruleID, inode: inode))
            }
            for id in 0..<count where !childLists[id].isEmpty {
                nodes[id].setChildren(
                    childLists[id].sorted {
                        let a = nodes[$0], b = nodes[$1]
                        if a.allocatedBytes != b.allocatedBytes { return a.allocatedBytes > b.allocatedBytes }
                        if a.logicalBytes != b.logicalBytes { return a.logicalBytes > b.logicalBytes }
                        return $0 < $1
                    })
            }
            let snapshot = DiskUsageSnapshot(
                nodes: nodes, rootID: 0, rootPath: header.rootPath,
                scannedEntries: header.scannedEntries, skippedEntries: header.skippedEntries,
                issues: header.issues, capacityBytes: header.capacityBytes,
                availableBytes: header.availableBytes)
            return StorageBaseline(header: header, snapshot: snapshot)
        }
    }
}

// MARK: - Finding nodes by path

extension DiskUsageSnapshot {
    /// The node at exactly `path`, if the scan kept one.
    func exactNode(forPath path: String) -> Int? {
        guard let id = deepestNode(forPath: path), nodes[id].path == path else { return nil }
        return id
    }

    /// The node at `path`, or the nearest folder above it the scan kept (a small
    /// folder's contents may be summarised into it).
    func deepestNode(forPath path: String) -> Int? {
        guard nodes.indices.contains(rootID) else { return nil }
        if path == rootPath { return rootID }
        let base = rootPath == "/" ? "/" : rootPath + "/"
        guard path.hasPrefix(base) else { return nil }
        var current = rootID
        for component in path.dropFirst(base.count).split(separator: "/") {
            guard
                let next = nodes[current].children.first(where: {
                    nodes[$0].kind != .smallFiles && nodes[$0].name == component
                })
            else { break }
            current = next
        }
        return current
    }
}
